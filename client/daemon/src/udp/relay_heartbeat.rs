impl UdpTransport {
    /// Low-rate relay-backed recovery heartbeat for one peer.
    ///
    /// The relay carries the data plane while the direct path is down, so a
    /// double-NAT / rotating-egress pair can wait a long time for the rare
    /// five-tuple match that re-establishes Direct.  This task keeps probing
    /// the peer's trusted endpoints at a small sustained rate, independent of
    /// the recovery epoch's one-time credit and plan quotas (a frozen or
    /// quota-exhausted epoch can never silence it).  The heartbeat stops when
    /// the peer turns Direct or the relay safety net closes.
    pub(crate) async fn spawn_relay_backoff_heartbeat(
        &self,
        peer_id: &str,
        interval: Duration,
    ) -> bool {
        self.try_spawn_relay_backoff_heartbeat_worker(peer_id, interval)
    }

    /// Sync spawn entry point shared by the public async wrapper and the
    /// worker's own pending-restart path.
    ///
    /// It must be a plain function: the worker task that a pending restart
    /// spawns calls back into this same function, and a nested async block
    /// calling its own enclosing async fn would make the future type
    /// recursive (the worker block's future would contain the spawn
    /// function's future, which contains the worker block's future, ...)
    /// and could never satisfy `Send`.
    fn try_spawn_relay_backoff_heartbeat_worker(&self, peer_id: &str, interval: Duration) -> bool {
        if interval.is_zero() {
            return false;
        }
        let Some((owner_token, mut cancel_rx)) =
            self.register_relay_backoff_heartbeat(peer_id, interval)
        else {
            return false;
        };

        let transport = self.clone();
        let peers = self.peers.clone();
        let peer_id = peer_id.to_string();
        tokio::spawn(async move {
            let mut beats = 0u32;
            loop {
                if *cancel_rx.borrow()
                    || peers.is_direct_sync(&peer_id)
                    || !peers.peer_exists_sync(&peer_id)
                {
                    break;
                }
                let targets = peers.relay_backoff_heartbeat_targets_for(&peer_id).await;
                let Some(targets) = targets else {
                    // No relay safety net / peer gone: nothing to keep warm.
                    break;
                };
                if targets.is_empty() {
                    // A Relay peer without a trusted target has nothing for
                    // a heartbeat to maintain. Stop and release the owner so
                    // a later candidate signal can safely start a fresh one.
                    break;
                }
                // Per-send owner gate: before EVERY probe the sweep
                // re-validates that this worker is still the registered
                // owner, was not cancelled, and the peer/relay conditions
                // still hold.  A cancelled owner's lease has already been
                // moved to the registry's quitting set, so the gate fails at
                // the next probe boundary even if the worker was inside a
                // beat when the cancellation was requested.
                let owner_gate = {
                    let transport = transport.clone();
                    let peers = peers.clone();
                    let cancel_rx = cancel_rx.clone();
                    let peer_id = peer_id.clone();
                    move || {
                        if *cancel_rx.borrow() {
                            return false;
                        }
                        if !peers.peer_exists_sync(&peer_id)
                            || peers.is_direct_sync(&peer_id)
                            || !peers.relay_backoff_heartbeat_available_sync(&peer_id)
                        {
                            return false;
                        }
                        transport.relay_backoff_heartbeat_owner_valid_sync(&peer_id, owner_token)
                    }
                };
                let _ = transport
                    .punch_candidates_relay_backoff_heartbeat_gated(&peer_id, targets, &owner_gate)
                    .await;
                beats = beats.saturating_add(1);
                if beats.is_multiple_of(15) {
                    peers
                        .record_direct_event(
                            &peer_id,
                            "relay_backoff_heartbeat_active",
                            None,
                            None,
                            None,
                            format!(
                                "relay-backed recovery heartbeat beat {beats}: keeping the direct punch windows warm at {}ms cadence",
                                interval.as_millis()
                            ),
                        )
                        .await;
                }
                tokio::select! {
                    changed = cancel_rx.changed() => {
                        if changed.is_err() || *cancel_rx.borrow_and_update() {
                            break;
                        }
                    }
                    _ = sleep(interval) => {}
                }
            }
            if let Some(interval) =
                transport.complete_relay_backoff_heartbeat_exit(&peer_id, owner_token)
            {
                // A recovery trigger arrived while this worker was quitting:
                // the old worker has now confirmed it stopped sending, so
                // exactly one replacement may take over.
                transport.try_spawn_relay_backoff_heartbeat_worker(&peer_id, interval);
            }
        });
        true
    }

    /// Registration transaction for one heartbeat worker.
    ///
    /// Returns `Some((owner_token, cancel_rx))` only when the registry can
    /// make this worker send-capable immediately: no other worker is active
    /// for the peer, none is still quitting, and the transport has not been
    /// withdrawn.  A recovery trigger arriving while the old worker is still
    /// quitting is NOT lost: it is recorded as a pending restart and the old
    /// worker's exit path starts exactly one replacement.
    fn register_relay_backoff_heartbeat(
        &self,
        peer_id: &str,
        interval: Duration,
    ) -> Option<(u64, watch::Receiver<bool>)> {
        let mut registry = self
            .relay_backoff_heartbeats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if registry.is_closed() {
            return None;
        }
        if registry.active.contains_key(peer_id) {
            return None;
        }
        if registry.quitting.contains_key(peer_id) {
            registry.pending_restarts.insert(
                peer_id.to_string(),
                PendingRelayBackoffHeartbeatRestart { interval },
            );
            return None;
        }
        let owner_token = next_relay_backoff_heartbeat_owner_token();
        #[cfg(test)]
        let started_at = Instant::now();
        let (cancel_tx, cancel_rx) = watch::channel(false);
        registry.active.insert(
            peer_id.to_string(),
            RelayBackoffHeartbeatLease {
                owner_token,
                #[cfg(test)]
                started_at,
                cancel_tx,
            },
        );
        Some((owner_token, cancel_rx))
    }

    #[cfg(test)]
    fn age_relay_backoff_heartbeat_for_test(&self, peer_id: &str, age: Duration) {
        let mut registry = self
            .relay_backoff_heartbeats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(lease) = registry.active.get_mut(peer_id) {
            lease.started_at = Instant::now().checked_sub(age).unwrap_or_else(Instant::now);
        }
    }

    pub(crate) fn relay_backoff_heartbeat_cancel_hook(&self) -> Arc<dyn Fn(&str) + Send + Sync> {
        // The callback must not retain a transport (and its sockets/PeerManager).
        let registry = Arc::downgrade(&self.relay_backoff_heartbeats);
        Arc::new(move |peer_id| {
            if let Some(registry) = registry.upgrade() {
                Self::cancel_heartbeat_in_registry(&registry, peer_id);
            }
        })
    }

    /// Cancel a peer's heartbeat immediately.
    ///
    /// The lease is moved from the send-capable set to the quitting set
    /// BEFORE the worker is signalled: the old worker's per-send owner gate
    /// fails from that instant, and a replacement can only be requested by a
    /// caller or a pending restart after the old worker has confirmed exit.
    /// Returns whether an active lease was revoked.
    #[cfg(test)]
    pub(crate) fn cancel_relay_backoff_heartbeat(&self, peer_id: &str) -> bool {
        Self::cancel_heartbeat_in_registry(&self.relay_backoff_heartbeats, peer_id)
    }

    fn cancel_heartbeat_in_registry(registry: &RelayBackoffHeartbeatState, peer_id: &str) -> bool {
        let mut registry = registry
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(lease) = registry.active.remove(peer_id) else {
            return false;
        };
        let _ = lease.cancel_tx.send(true);
        registry.quitting.insert(peer_id.to_string(), lease);
        true
    }

    /// Cancel every heartbeat owned by this UDP transport instance during
    /// rebind or shutdown.  The registry is closed permanently: no worker may
    /// start or restart after the transport is withdrawn.
    pub(crate) fn cancel_all_relay_backoff_heartbeats(&self) {
        let leases = {
            let mut registry = self
                .relay_backoff_heartbeats
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            registry.mark_closed();
            registry.pending_restarts.clear();
            let mut leases = registry
                .active
                .drain()
                .map(|(_, lease)| lease)
                .collect::<Vec<_>>();
            leases.extend(registry.quitting.drain().map(|(_, lease)| lease));
            leases
        };
        for lease in leases {
            let _ = lease.cancel_tx.send(true);
        }
    }

    /// Worker exit handshake.
    ///
    /// Called exactly once by a worker that has stopped sending.  Removes the
    /// worker's own lease (from the active or the quitting set, owner-typed so
    /// a late exit can never erase a replacement) and returns the interval of
    /// a pending restart that arrived during the quit handshake, so the
    /// caller starts exactly one replacement.
    fn complete_relay_backoff_heartbeat_exit(
        &self,
        peer_id: &str,
        owner_token: u64,
    ) -> Option<Duration> {
        let mut registry = self
            .relay_backoff_heartbeats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let removed = remove_heartbeat_lease_if_owned(&mut registry.active, peer_id, owner_token)
            || remove_heartbeat_lease_if_owned(&mut registry.quitting, peer_id, owner_token);
        if !removed {
            return None;
        }
        registry
            .pending_restarts
            .remove(peer_id)
            .map(|pending| pending.interval)
    }

    /// Whether `owner_token` is the current send-capable owner for the peer.
    ///
    /// The heartbeat's per-send gate calls this synchronously; once the lease
    /// leaves the active set (cancel, shutdown), the worker must stop sending
    /// at the next probe boundary.
    fn relay_backoff_heartbeat_owner_valid_sync(&self, peer_id: &str, owner_token: u64) -> bool {
        let registry = self
            .relay_backoff_heartbeats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        registry
            .active
            .get(peer_id)
            .is_some_and(|lease| lease.owner_token == owner_token)
    }

    /// Park at the final heartbeat send boundary in deterministic tests, then
    /// re-check ownership.  This preserves the quit-handshake invariant: a
    /// replacement is never allowed to overlap an old owner's UDP sends, and
    /// a cancellation while a worker is parked cannot leak one last packet.
    async fn relay_backoff_heartbeat_send_allowed(
        &self,
        peer_id: &str,
        generation: u64,
        owner_gate: &(dyn Fn() -> bool + Send + Sync),
    ) -> bool {
        let path_valid = || {
            owner_gate()
                && self.peers.peer_exists_sync(peer_id)
                && !self.peers.is_direct_sync(peer_id)
                && self.peers.current_network_generation_sync() == generation
        };
        #[cfg(not(test))]
        {
            path_valid()
        }
        #[cfg(test)]
        {
            if !path_valid() {
                return false;
            }
            let gate = self
                .heartbeat_send_gate
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .clone();
            if let Some(gate) = gate {
                gate.reached.notify_one();
                let _ = gate.release.wait().await;
                if !path_valid() {
                    return false;
                }
            }
            true
        }
    }

    /// Emit diagnostics for exactly one relay-backoff heartbeat service beat.
    /// `packets_sent` is physical UDP datagrams accepted by the socket, not a
    /// candidate/socket attempt count.
    async fn record_relay_backoff_heartbeat_beat(
        &self,
        peer_id: &str,
        targets: &crate::peer::RelayBackoffHeartbeatTargetSet,
        target: Option<probe_budget::RelayBackoffHeartbeatTarget>,
        packets_sent: u32,
        budget_skipped: u32,
        reason: &str,
    ) {
        let endpoint = target.map(|target| target.endpoint);
        let socket_index = target.map(|target| target.socket_index);
        let target_group = target.map(|target| target.group.label()).unwrap_or("none");
        let socket0_sent = if socket_index == Some(0) {
            packets_sent
        } else {
            0
        };
        let alt_socket_sent = if socket_index.is_some_and(|index| index != 0) {
            packets_sent
        } else {
            0
        };
        let unique_target_endpoints = u32::from(endpoint.is_some() && packets_sent > 0);
        let unique_target_ports = unique_target_endpoints;
        let stage = if budget_skipped > 0 {
            "relay_backoff_heartbeat_beat_deferred"
        } else if packets_sent == 0 {
            "relay_backoff_heartbeat_send_error"
        } else {
            "relay_backoff_heartbeat_beat_completed"
        };
        self.peers
            .record_direct_event_with_probe_coverage(
                peer_id,
                stage,
                endpoint,
                Some(targets.candidate_count()),
                Some(packets_sent),
                format!(
                    "scan_socket_policy=relay_backoff_heartbeat candidate_count={} priority_candidates={} predicted_candidates={} fallback_candidates={} selected_target_group={target_group} selected_socket_index={} actual_kernel_datagrams={packets_sent} unique_target_endpoints={unique_target_endpoints} budget_skipped={budget_skipped} reason={reason} generation={}",
                    targets.candidate_count(),
                    targets.priority.len(),
                    targets.predicted.len(),
                    targets.fallback.len(),
                    socket_index.map_or_else(|| "none".to_string(), |index| index.to_string()),
                    targets.generation,
                ),
                socket0_sent,
                alt_socket_sent,
                unique_target_ports,
                0,
            )
            .await;
    }

    /// One bounded relay-backed heartbeat beat.  This intentionally selects
    /// the endpoint group before the local socket and sends at most one
    /// logical probe transaction (one or two physical datagrams only for a
    /// legacy peer).  It never constructs a candidate × socket work list.
    async fn punch_relay_backoff_heartbeat_target_set_gated(
        &self,
        peer_id: &str,
        targets: crate::peer::RelayBackoffHeartbeatTargetSet,
        owner_gate: &(dyn Fn() -> bool + Send + Sync),
    ) -> Result<PunchSendReport> {
        if targets.is_empty()
            || !self.peers.peer_exists_sync(peer_id)
            || self.peers.is_direct_sync(peer_id)
            || self.peers.current_network_generation_sync() != targets.generation
            || !owner_gate()
        {
            return Ok(PunchSendReport::default());
        }

        let Some(target) = self.relay_backoff_heartbeat_budget.next_target(
            peer_id,
            targets.generation,
            &targets.priority,
            &targets.predicted,
            &targets.fallback,
            self.socket_count(),
        ) else {
            return Ok(PunchSendReport::default());
        };

        let reservation = match self
            .reserve_relay_backoff_heartbeat_probe(peer_id, target.endpoint)
            .await
        {
            Ok(reservation) => reservation,
            Err(rejection) => {
                self.record_relay_backoff_heartbeat_beat(
                    peer_id,
                    &targets,
                    Some(target),
                    0,
                    1,
                    rejection.reason(),
                )
                .await;
                trace!(
                    peer_id,
                    target = %target.endpoint,
                    socket_index = target.socket_index,
                    target_group = target.group.label(),
                    reason = rejection.reason(),
                    "Deferred relay-backoff heartbeat endpoint group"
                );
                return Ok(PunchSendReport {
                    budget_skipped: 1,
                    ..PunchSendReport::default()
                });
            }
        };

        // Reservation is deliberately obtained before this final owner gate
        // so concurrent workers cannot oversubscribe.  A revoked owner drops
        // it without committing a phantom packet.
        if !self
            .relay_backoff_heartbeat_send_allowed(peer_id, targets.generation, owner_gate)
            .await
        {
            self.record_relay_backoff_heartbeat_beat(
                peer_id,
                &targets,
                Some(target),
                0,
                0,
                "heartbeat_owner_or_path_revoked_before_send",
            )
            .await;
            return Ok(PunchSendReport::default());
        }

        match self
            .send_heartbeat_probe_from_socket(target.socket_index, peer_id, target.endpoint)
            .await
        {
            Ok(sent) => {
                let packets_sent = u32::from(sent.datagrams_sent);
                reservation.commit(usize::from(sent.datagrams_sent));
                self.peers
                    .record_direct_probe_sent(peer_id, target.endpoint)
                    .await;
                self.record_relay_backoff_heartbeat_beat(
                    peer_id,
                    &targets,
                    Some(target),
                    packets_sent,
                    0,
                    "actual_kernel_datagrams_committed",
                )
                .await;
                Ok(PunchSendReport {
                    packets_sent,
                    unique_target_endpoints: 1,
                    first_send_at_ms: sent.first_send_at_ms,
                    per_socket_sent: vec![(sent.socket_index, packets_sent)],
                    ..PunchSendReport::default()
                })
            }
            Err(error) => {
                // The reservation's Drop implementation releases every
                // packet slot because no UDP datagram was accepted.
                debug!(
                    peer_id,
                    target = %target.endpoint,
                    socket_index = target.socket_index,
                    target_group = target.group.label(),
                    error = %error,
                    "Relay-backoff heartbeat UDP send failed"
                );
                self.record_relay_backoff_heartbeat_beat(
                    peer_id,
                    &targets,
                    Some(target),
                    0,
                    0,
                    "udp_send_error_reservation_released",
                )
                .await;
                Ok(PunchSendReport::default())
            }
        }
    }

    /// One heartbeat beat with a per-send owner gate.  The worker passes the
    /// categorized target snapshot so candidate refreshes cannot recreate the
    /// old generic sweep.
    pub(crate) async fn punch_candidates_relay_backoff_heartbeat_gated(
        &self,
        peer_id: &str,
        targets: crate::peer::RelayBackoffHeartbeatTargetSet,
        owner_gate: &(dyn Fn() -> bool + Send + Sync),
    ) -> Result<PunchSendReport> {
        self.punch_relay_backoff_heartbeat_target_set_gated(peer_id, targets, owner_gate)
            .await
    }

    /// Test-only convenience wrapper.  Its raw endpoint list is treated as a
    /// predicted window, which lets deterministic tests exercise cursor
    /// coverage without needing a control-plane candidate snapshot.
    #[cfg(test)]
    pub(crate) async fn punch_candidates_relay_backoff_heartbeat(
        &self,
        peer_id: &str,
        candidates: Vec<SocketAddr>,
        _attempts: u32,
    ) -> Result<PunchSendReport> {
        self.punch_relay_backoff_heartbeat_target_set_gated(
            peer_id,
            crate::peer::RelayBackoffHeartbeatTargetSet {
                generation: self.peers.current_network_generation_sync(),
                priority: Vec::new(),
                predicted: candidates,
                fallback: Vec::new(),
            },
            &|| true,
        )
        .await
    }
}
