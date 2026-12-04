impl PeerManager {
    /// Refresh only the canonical display timestamp of an unchanged online
    /// peer. This does not publish membership, routing, NAT or path evidence.
    /// Structural updates retain the original epoch-fenced transaction.
    fn try_refresh_peer_last_seen(&self, info: &PeerInfo) -> Option<PeerUpdate> {
        if !info.online {
            return None;
        }
        let endpoint = if info.endpoint.trim().is_empty() {
            None
        } else {
            Some(info.endpoint.parse::<SocketAddr>().ok()?)
        };
        let connections = self.connections.try_read().ok()?;
        let conn = connections.get(&info.node_id)?;
        let observed_last_seen = conn.last_seen.get();
        if !conn.online
            || conn.state == ConnectionState::Closed
            || info.last_seen <= observed_last_seen
            || conn.virtual_ip != info.virtual_ip
            || conn.public_key != info.public_key
            || conn.registration_seq != info.registration_seq
            || conn.capabilities != info.capabilities
            || conn.signaled_endpoint != endpoint
            || conn.device_name != info.device_name
            || conn.app_version != info.app_version
            || conn.nat_type != info.nat_type
            || conn.remote_relay_rtt_ms != info.relay_rtt_ms
            || conn.remote_nat_profile.is_none()
            || !conn.remote_nat_profile_matches_candidate_epoch()
        {
            return None;
        }
        let membership = self.peer_membership.try_read().ok()?;
        let lifecycle = membership.active_generation(&info.node_id)?;
        drop(membership);
        let epoch = PathEpoch::new(
            self.current_network_generation_sync(),
            lifecycle,
            conn.remote_candidate_epoch(),
        );
        if conn.path_state_machine.current_epoch() != Some(epoch)
            || (self
                .config
                .relay
                .effective_path_policy(true)
                .starts_direct_first()
                && !conn.path_state_machine.direct_first_configured())
            || self.ip_to_node_snapshot.borrow().get(&info.virtual_ip) != Some(&info.node_id)
        {
            return None;
        }
        {
            let identities = self.remote_identity_ledger.try_lock().ok()?;
            let identity = identities.get(&info.node_id)?;
            if identity.public_key != info.public_key
                || identity.registration_seq > info.registration_seq
            {
                return None;
            }
        }
        // All fallible checks precede this sole advisory mutation. The
        // connection reader excludes removal/replacement; a concurrent network
        // generation change cannot turn this timestamp into an epoch fact.
        let previous_virtual_ip = (!conn.virtual_ip.is_empty()).then(|| conn.virtual_ip.clone());
        if !conn
            .last_seen
            .try_advance(observed_last_seen, info.last_seen)
        {
            return None;
        }
        // A stable path still needs new daemon-owned samples. Control's
        // last_seen is only the wake trigger; read the committed reducer here.
        // The advisory fast path must not wait for an epoch owner or refresh
        // old path evidence while a network handover is invalidating it.
        // Release the epoch guard immediately after checking the generation:
        // the held connection reader already excludes `advance_network_generation`
        // from mutating or clearing path state until `sync_path_telemetry()`
        // finishes enqueuing this snapshot.
        let sync_in_current_generation =
            self.network_epoch_gate
                .try_lock()
                .ok()
                .is_some_and(|_epoch_guard| {
                    self.current_network_generation_sync() == epoch.network_generation
                });
        if sync_in_current_generation {
            #[cfg(test)]
            pause_before_sync_path_telemetry_for_test();
            conn.sync_path_telemetry();
        }
        Some(PeerUpdate {
            last_seen_only: true,
            previous_virtual_ip,
            ..PeerUpdate::default()
        })
    }
}

#[cfg(test)]
struct HeartbeatTelemetryGate {
    entered: std::sync::mpsc::SyncSender<()>,
    release: std::sync::mpsc::Receiver<()>,
}

#[cfg(test)]
thread_local! {
    static HEARTBEAT_TELEMETRY_GATE: std::cell::RefCell<Option<HeartbeatTelemetryGate>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
fn pause_before_sync_path_telemetry_for_test() {
    HEARTBEAT_TELEMETRY_GATE.with(|cell| {
        if let Some(gate) = cell.borrow_mut().take() {
            let _ = gate.entered.send(());
            let _ = gate.release.recv();
        }
    });
}
