/// Snapshot of the configured and currently valid resolved infrastructure
/// endpoints. Acquire once per candidate traversal so membership checks never
/// take a lock per candidate.
pub(crate) struct ReservedInfrastructureView<'a> {
    configured: &'a HashSet<SocketAddr>,
    resolved: std::sync::RwLockReadGuard<'a, ResolvedInfrastructureEndpoints>,
    current_generation: u64,
}

impl ReservedInfrastructureView<'_> {
    pub(crate) fn contains(&self, endpoint: SocketAddr) -> bool {
        self.configured.contains(&endpoint)
            || (self.resolved.generation == self.current_generation
                && self.resolved.endpoints.contains(&endpoint))
    }

    fn any(&self) -> bool {
        !self.configured.is_empty()
            || (self.resolved.generation == self.current_generation
                && !self.resolved.endpoints.is_empty())
    }

    fn purge_key(&self) -> (u64, u64) {
        if self.resolved.generation == self.current_generation {
            (self.current_generation, self.resolved.sequence)
        } else {
            (self.current_generation, 0)
        }
    }
}

impl PeerManager {
    pub(crate) fn reserved_infrastructure_view(&self) -> ReservedInfrastructureView<'_> {
        let resolved = self
            .resolved_infrastructure_endpoints
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        ReservedInfrastructureView {
            configured: &self.configured_infrastructure_endpoints,
            resolved,
            current_generation: self.current_network_generation_sync(),
        }
    }

    /// Capture the local generation and a request sequence before starting an
    /// asynchronous STUN/observer resolution. Commit uses this ticket to
    /// recheck the generation under the snapshot lock and reject both
    /// stale-generation and same-generation out-of-order results.
    pub(crate) fn begin_resolved_infrastructure_resolution(
        &self,
    ) -> InfrastructureResolutionTicket {
        InfrastructureResolutionTicket {
            generation: self.current_network_generation_sync(),
            sequence: self
                .infrastructure_resolution_sequence
                .fetch_add(1, std::sync::atomic::Ordering::Relaxed)
                .saturating_add(1),
        }
    }

    /// Commit one complete STUN+UDP-observer resolution, never a partial
    /// source list. Rechecks the generation under the snapshot lock so an old
    /// DNS answer cannot label itself with a newer generation, and enforces
    /// request order so a slow older answer cannot overwrite a newer one.
    pub(crate) async fn commit_resolved_infrastructure_endpoints(
        &self,
        ticket: InfrastructureResolutionTicket,
        endpoints: &[SocketAddr],
    ) -> bool {
        let accepted = {
            let mut resolved = self
                .resolved_infrastructure_endpoints
                .write()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let current_generation = self.current_network_generation_sync();
            if ticket.generation != current_generation
                || resolved.generation != current_generation
                || ticket.sequence <= resolved.sequence
            {
                false
            } else {
                resolved.generation = ticket.generation;
                resolved.sequence = ticket.sequence;
                resolved.endpoints = endpoints.iter().copied().collect();
                true
            }
        };
        if accepted {
            self.purge_reserved_infrastructure_candidates_everywhere()
                .await;
        }
        accepted
    }

    /// Clear the resolved snapshot when the local generation advances. The
    /// next accepted resolution must be started after this point with a new
    /// ticket; old-generation endpoints are never promoted by relabeling.
    pub(crate) fn invalidate_resolved_infrastructure_endpoints(&self, generation: u64) {
        let mut resolved = self
            .resolved_infrastructure_endpoints
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if resolved.generation != generation {
            resolved.generation = generation;
            resolved.sequence = 0;
            resolved.endpoints.clear();
        }
    }

    /// Whether a complete resolution has been committed for this exact
    /// generation. Sequence 0 is the default/invalidated state.
    pub(crate) fn has_current_resolved_infrastructure_endpoints(&self, generation: u64) -> bool {
        let resolved = self
            .resolved_infrastructure_endpoints
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        self.current_network_generation_sync() == generation
            && resolved.generation == generation
            && resolved.sequence != 0
            && !resolved.endpoints.is_empty()
    }

    /// Local STUN/observer/firewall-probe endpoints are measurement
    /// infrastructure, never remote peer candidates. This check is synchronous
    /// and uses only precomputed literal endpoints plus the generation-fenced
    /// resolved snapshot; it never performs DNS on a packet/send hot path.
    pub(crate) fn is_reserved_infrastructure_endpoint(&self, endpoint: SocketAddr) -> bool {
        self.reserved_infrastructure_view().contains(endpoint)
    }

    /// Drop previously learned/promoted candidates that point at local
    /// measurement infrastructure so an already-polluted session recovers
    /// without restart. Unknown candidate formats are preserved rather than
    /// misclassified as infrastructure. The reserved view is acquired once;
    /// clearing an active endpoint also retires the Direct path through the
    /// typed path transition so state and Direct caches stay consistent.
    pub(crate) fn purge_reserved_infrastructure_candidates(&self, conn: &mut PeerConnection) {
        let view = self.reserved_infrastructure_view();
        conn.reserved_infrastructure_purge_key = Some(view.purge_key());
        if !view.any() {
            return;
        }
        conn.candidates.retain(|candidate| {
            candidate
                .parse::<SocketAddr>()
                .map_or(true, |endpoint| !view.contains(endpoint))
        });
        conn.candidate_sources.retain(|candidate, _| {
            candidate
                .parse::<SocketAddr>()
                .map_or(true, |endpoint| !view.contains(endpoint))
        });
        conn.candidate_pairs
            .retain(|pair| !view.contains(pair.remote_endpoint));
        let endpoint_was_reserved = conn
            .endpoint
            .is_some_and(|endpoint| view.contains(endpoint));
        if endpoint_was_reserved {
            let local_generation = self.current_network_generation_sync();
            if let Some(peer_session_generation) =
                self.peer_session_generation_any_sync(&conn.node_id)
            {
                conn.mark_remote_transport_handover(
                    local_generation,
                    peer_session_generation,
                    "reserved_infrastructure_endpoint",
                );
            } else {
                conn.endpoint = None;
            }
        }
    }

    fn ensure_reserved_infrastructure_purged(&self, conn: &mut PeerConnection) {
        let key = self.reserved_infrastructure_view().purge_key();
        if conn.reserved_infrastructure_purge_key == Some(key) {
            return;
        }
        self.purge_reserved_infrastructure_candidates(conn);
    }

    async fn purge_reserved_infrastructure_candidates_everywhere(&self) {
        let (_epoch_guard, mut conns) = self.lock_epoch_and_connections_write().await;
        for conn in conns.values_mut() {
            self.purge_reserved_infrastructure_candidates(conn);
        }
    }

    /// Learn an endpoint from an authenticated Probe v2 packet.
    ///
    /// Unlike legacy endpoint learning, this may accept a peer-reflexive source
    /// address that was not present in the control-plane candidate set because
    /// the probe MAC proves the sender controls the peer identity.
    pub async fn learn_authenticated_endpoint(&self, node_id: &str, endpoint: SocketAddr) -> bool {
        self.learn_authenticated_udp_endpoint(node_id, endpoint, None, None, None)
            .await
    }

    pub(crate) async fn learn_authenticated_udp_endpoint(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
        original: Option<&crate::transport::OriginalSessionSource>,
        generation: Option<u64>,
        local: Option<SocketAddr>,
    ) -> bool {
        // Release epoch while waiting for the actual connection writer. The
        // shared helper returns both real guards in their original lock order.
        let (epoch_guard, mut conns) = self.lock_epoch_and_connections_write().await;
        let learned = self.learn_authenticated_endpoint_with_connections(
            &epoch_guard,
            &mut conns,
            node_id,
            endpoint,
        );
        if learned && self.config.network.accelerated_consent {
            if let (Some(original), Some(generation), Some(local), Some(conn)) =
                (original, generation, local, conns.get_mut(node_id))
            {
                if !original.is_previous_session() && original.peer_id() == node_id {
                    conn.observe_direct_source(
                        generation,
                        original.authorized_peer_lifecycle(),
                        local,
                        endpoint,
                        original.authenticated_at(),
                    );
                }
            }
        }
        drop(conns);
        if !learned {
            return false;
        }
        self.finish_authenticated_endpoint_in_epoch(&epoch_guard, node_id)
            .await;
        true
    }

    /// The caller already owns the actual epoch during UDP adoption. Do not
    /// reacquire its non-reentrant gate; retain the original writer and fences.
    pub(crate) async fn learn_authenticated_endpoint_in_epoch(
        &self,
        epoch_guard: &tokio::sync::MutexGuard<'_, ()>,
        node_id: &str,
        endpoint: SocketAddr,
    ) -> bool {
        let mut conns = self.connections.write().await;
        let learned = self.learn_authenticated_endpoint_with_connections(
            epoch_guard,
            &mut conns,
            node_id,
            endpoint,
        );
        drop(conns);
        if !learned {
            return false;
        }
        self.finish_authenticated_endpoint_in_epoch(epoch_guard, node_id)
            .await;
        true
    }

    fn learn_authenticated_endpoint_with_connections(
        &self,
        _epoch_guard: &tokio::sync::MutexGuard<'_, ()>,
        conns: &mut HashMap<String, PeerConnection>,
        node_id: &str,
        endpoint: SocketAddr,
    ) -> bool {
        let generation = self.current_network_generation_sync();
        let Some(conn) = conns.get_mut(node_id) else {
            return false;
        };
        if self.is_reserved_infrastructure_endpoint(endpoint) {
            self.purge_reserved_infrastructure_candidates(conn);
            return false;
        }
        self.ensure_reserved_infrastructure_purged(conn);

        if let Some(previous_endpoint) = conn.endpoint {
            let previous_endpoint_text = previous_endpoint.to_string();
            if !conn.candidates.contains(&previous_endpoint_text) {
                conn.candidates.push(previous_endpoint_text);
            }
        }
        let selected_endpoint = conn
            .selected_direct_endpoint_for_consent(generation)
            .or(conn.endpoint);
        let alternate_direct_candidate = conn.state == ConnectionState::Direct
            && selected_endpoint.is_some_and(|selected| selected != endpoint);
        if !alternate_direct_candidate {
            conn.endpoint = Some(endpoint);
        }
        let endpoint_text = endpoint.to_string();
        if !conn.candidates.contains(&endpoint_text) {
            conn.candidates.push(endpoint_text.clone());
        }
        let source = conn.learned_candidate_source(endpoint, CandidatePairSource::PeerReflexive);
        conn.candidate_sources.insert(endpoint_text, source);
        conn.mark_candidate_pair_probing_with_source(endpoint, generation, source);
        let pruned = conn.prune_stale_peer_reflexive_candidates_for_ip(endpoint, generation);
        if pruned > 0 {
            conn.record_direct_event(
                generation,
                "peer_reflexive_window_pruned",
                Some(endpoint),
                Some(conn.candidates.len()),
                None,
                format!(
                    "pruned {pruned} stale peer-reflexive UDP ports for {}",
                    endpoint.ip()
                ),
            );
        }
        true
    }

    async fn finish_authenticated_endpoint_in_epoch(
        &self,
        epoch_guard: &tokio::sync::MutexGuard<'_, ()>,
        node_id: &str,
    ) {
        // An authenticated inbound punch is authoritative live-path evidence:
        // the peer can reach us RIGHT NOW, so a frozen or quota-exhausted
        // recovery epoch must re-open for one bounded retry instead of
        // waiting out the 30-minute epoch.  The re-open is capped per epoch.
        self.recovery_reopen_on_evidence(node_id, "authenticated_punch")
            .await;
        // The same evidence proves the relay-404 quarantine was wrong (or the
        // peer re-registered): a live authenticated datagram from the peer is
        // the strongest possible recovery signal, strictly stronger than any
        // control-plane heartbeat.  Unquarantine so the learned endpoint can
        // actually be probed instead of being frozen out of the target set.
        self.unquarantine_peer_in_epoch(
            epoch_guard,
            node_id,
            "authenticated inbound punch observed",
        )
        .await;
    }

    /// Whether an endpoint was independently authenticated for this peer in
    /// the current generation. Address/port-dependent NATs can legitimately
    /// move the peer-reflexive source between an encrypted request and its
    /// ACK; only a source already learned from that peer's authenticated probe
    /// evidence may replace the request target in that case.
    pub(crate) async fn is_authenticated_direct_endpoint(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
        generation: u64,
    ) -> bool {
        let conns = self.connections.read().await;
        let Some(conn) = conns.get(node_id) else {
            return false;
        };
        conn.candidate_pairs.iter().any(|pair| {
            pair.remote_endpoint == endpoint
                && pair.local_generation == generation
                && conn.pair_belongs_to_current_remote_epoch(pair)
                && matches!(
                    pair.source,
                    CandidatePairSource::PeerReflexive | CandidatePairSource::Learned
                )
                && matches!(
                    pair.state,
                    CandidatePairState::Probing
                        | CandidatePairState::Succeeded
                        | CandidatePairState::Selected
                )
        })
    }

    /// Learn an endpoint from a legacy ACK correlated to an outstanding nonce.
    ///
    /// The caller must verify the nonce, generation, local socket, and source
    /// IP before using this method. Unlike Probe v2 learning, this endpoint is
    /// deliberately classified as merely learned rather than peer-reflexive.
    pub async fn learn_correlated_probe_endpoint(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
    ) -> bool {
        if self.is_reserved_infrastructure_endpoint(endpoint) {
            return false;
        }
        let generation = self.current_network_generation().await;
        let mut conns = self.connections.write().await;
        let Some(conn) = conns.get_mut(node_id) else {
            return false;
        };
        if self.is_reserved_infrastructure_endpoint(endpoint) {
            self.purge_reserved_infrastructure_candidates(conn);
            return false;
        }
        self.ensure_reserved_infrastructure_purged(conn);

        if let Some(previous_endpoint) = conn.endpoint {
            let previous_endpoint_text = previous_endpoint.to_string();
            if !conn.candidates.contains(&previous_endpoint_text) {
                conn.candidates.push(previous_endpoint_text);
            }
        }
        let selected_endpoint = conn
            .selected_direct_endpoint_for_consent(generation)
            .or(conn.endpoint);
        let alternate_direct_candidate = conn.state == ConnectionState::Direct
            && selected_endpoint.is_some_and(|selected| selected != endpoint);
        if !alternate_direct_candidate {
            conn.endpoint = Some(endpoint);
        }
        let endpoint_text = endpoint.to_string();
        if !conn.candidates.contains(&endpoint_text) {
            conn.candidates.push(endpoint_text.clone());
        }
        let source = conn.learned_candidate_source(endpoint, CandidatePairSource::Learned);
        conn.candidate_sources.insert(endpoint_text, source);
        conn.mark_candidate_pair_probing_with_source(endpoint, generation, source);
        true
    }

    /// Learn a candidate endpoint after receiving a probe or packet from that address.
    ///
    /// This intentionally does not mark the peer as Direct. UDP punch probes only
    /// prove that a candidate address is visible; the direct path is confirmed
    /// only after an encrypted WireGuard packet decrypts successfully.
    pub async fn learn_endpoint_from_addr(&self, endpoint: SocketAddr) -> Option<String> {
        if self.is_reserved_infrastructure_endpoint(endpoint) {
            return None;
        }
        let generation = self.current_network_generation().await;
        let mut conns = self.connections.write().await;

        for (node_id, conn) in conns.iter_mut() {
            let matches_candidate = conn
                .candidates
                .iter()
                .filter_map(|candidate| candidate.parse::<SocketAddr>().ok())
                .any(|candidate| candidate == endpoint)
                && conn.is_current_remote_endpoint(endpoint);
            let matches_current =
                conn.endpoint == Some(endpoint) && conn.is_current_remote_endpoint(endpoint);

            if matches_candidate || matches_current {
                self.ensure_reserved_infrastructure_purged(conn);
                let selected_endpoint = conn
                    .selected_direct_endpoint_for_consent(generation)
                    .or(conn.endpoint);
                let alternate_direct_candidate = conn.state == ConnectionState::Direct
                    && selected_endpoint.is_some_and(|selected| selected != endpoint);
                if !alternate_direct_candidate {
                    conn.endpoint = Some(endpoint);
                }
                let source = conn.learned_candidate_source(endpoint, CandidatePairSource::Learned);
                conn.candidate_sources.insert(endpoint.to_string(), source);
                conn.mark_candidate_pair_probing_with_source(endpoint, generation, source);
                return Some(node_id.clone());
            }
        }

        None
    }

    /// Record an authenticated remote ICE-style nomination check.
    ///
    /// This marks the candidate pair as nominated/trial-ready, but it still does not select
    /// Direct; encrypted data must decrypt successfully before the path becomes confirmed.
    pub async fn record_direct_nomination_check_with_local_endpoint(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
        local_endpoint: Option<SocketAddr>,
    ) -> bool {
        let generation = self.current_network_generation().await;
        let mut conns = self.connections.write().await;
        let Some(conn) = conns.get_mut(node_id) else {
            return false;
        };
        conn.mark_candidate_pair_probing_with_local_endpoint(endpoint, generation, local_endpoint);
        conn.mark_candidate_pair_nominated(
            endpoint,
            generation,
            local_endpoint,
            "received authenticated use_candidate connectivity check",
        )
        .is_some()
    }

    /// Backwards-compatible alias for endpoint learning.
    pub async fn select_endpoint_from_addr(&self, endpoint: SocketAddr) -> Option<String> {
        self.learn_endpoint_from_addr(endpoint).await
    }
}
