/// Contention-only witness for an already authenticated application frame.
/// It does not grant session, route or transport authority on its own.
pub(crate) struct DeferredDirectPath {
    generation: u64,
    lifecycle: PeerSessionGeneration,
    commit_seq: u64,
    endpoint: SocketAddr,
}

impl DeferredDirectPath {
    pub(crate) fn matches_original_lifecycle(
        &self,
        lifecycle: Option<PeerSessionGeneration>,
    ) -> bool {
        lifecycle == Some(self.lifecycle)
    }
}

impl PeerManager {
    pub(crate) fn capture_deferred_direct_path(
        &self,
        peer: &str,
        generation: u64,
        endpoint: SocketAddr,
    ) -> Option<DeferredDirectPath> {
        let _epoch = self.network_epoch_gate.try_lock().ok()?;
        let conns = self.connections.try_read().ok()?;
        let membership = self.peer_membership.try_read().ok()?;
        let lifecycle = membership.active_generation(peer)?;
        let conn = conns.get(peer)?;
        (self.current_network_generation_sync() == generation
            && conn.online
            && conn.state == ConnectionState::Direct
            && conn.direct_generation == generation
            && conn.selected_direct_endpoint_for_consent(generation) == Some(endpoint))
        .then_some(DeferredDirectPath {
            generation,
            lifecycle,
            commit_seq: conn.direct_commit_seq,
            endpoint,
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn commit_deferred_direct_ingress(
        &self,
        peer: &str,
        path: &DeferredDirectPath,
        udp: &crate::udp::UdpTransport,
        original: &crate::udp::OriginalUdpIngressSource,
        deadline: Instant,
        received: Instant,
        timeline: &crate::connection_timeline::ConnectionTimeline,
        detail: &str,
    ) -> Option<()> {
        // The caller already holds the original emit/session fence and live slot.
        let _epoch = self.network_epoch_gate.try_lock().ok()?;
        let mut conns = self.connections.try_write().ok()?;
        let conn = conns.get_mut(peer)?;
        let membership = self.peer_membership.try_read().ok()?;
        if self.current_network_generation_sync() != path.generation
            || !membership.active_generation_is_current(peer, path.lifecycle)
            || !conn.online
            || conn.state != ConnectionState::Direct
            || conn.direct_generation != path.generation
            || conn.direct_commit_seq != path.commit_seq
            || conn.selected_direct_endpoint_for_consent(path.generation) != Some(path.endpoint)
        {
            return None;
        }
        let _publication = udp
            .try_original_direct_publication_guard(peer, path.generation, Some(original), None)
            .ok()?;
        let fallback = conn
            .verified_first_usable_policy(path.generation, NetworkPath::Direct, None)
            .ok()?;
        if Instant::now() >= deadline {
            return None;
        }
        if !conn.record_first_usable(NetworkPath::Direct, path.generation)
            && conn.first_usable_path != Some(NetworkPath::Direct)
        {
            return None;
        }
        drop(_publication);
        drop(membership);
        drop(conns);
        timeline.emit_deferred_direct_business(peer, path.generation, received, detail, fallback);
        Some(())
    }
}
