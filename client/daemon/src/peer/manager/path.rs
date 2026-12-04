include!("path/admission.rs");

impl PeerManager {
    /// Subscribe to DirectFirst deadline-set changes. The authoritative
    /// deadlines remain inside each connection's path state machine; this is
    /// only a latest-value wakeup for the single supervised timer owner.
    pub(crate) fn subscribe_direct_first_deadline_changes(
        &self,
    ) -> tokio::sync::watch::Receiver<u64> {
        self.direct_first_deadline_change_tx.subscribe()
    }

    /// Read the earliest pending DirectFirst deadline without joining
    /// Tokio's fair reader queue. A contended connection map is retried by the
    /// supervised timer owner, so this observer can never stand in front of a
    /// lifecycle writer.
    pub(crate) fn try_next_direct_first_deadline(&self) -> Result<Option<Instant>, ()> {
        let connections = self.connections.try_read().map_err(|_| ())?;
        Ok(connections
            .values()
            .filter_map(|connection| connection.path_state_machine.direct_first_deadline())
            .min())
    }

    /// Commit every due DirectFirst deadline under the canonical
    /// network-epoch -> connection-writer transaction. This is deliberately
    /// try-only: the supervised owner retries after a short cancellable delay
    /// rather than adding another fair writer waiter during lifecycle churn.
    pub(crate) fn try_advance_direct_first_deadlines_at(&self, now: Instant) -> Result<usize, ()> {
        // A sleeping timer can outlive the window that armed it. Check for
        // work before contending with packet reads for the exclusive epoch.
        if self
            .try_next_direct_first_deadline()?
            .is_none_or(|deadline| deadline > now)
        {
            return Ok(0);
        }
        let _epoch_guard = self.network_epoch_gate.try_lock().map_err(|_| ())?;
        let mut connections = self.connections.try_write().map_err(|_| ())?;
        let generation = self.current_network_generation_sync();
        let mut advanced = 0usize;
        for connection in connections.values_mut() {
            if connection.online && connection.advance_direct_first_deadline_at(generation, now) {
                advanced = advanced.saturating_add(1);
            }
        }
        Ok(advanced)
    }

    /// Select the data path for one outbound encrypted packet.
    pub async fn select_path_for_data(
        &self,
        node_id: &str,
        prefer_direct: bool,
        relay_available: bool,
    ) -> PathSelection {
        self.select_path_for_data_with_local_endpoint(node_id, prefer_direct, relay_available, None)
            .await
    }

    /// Select the data path and include the local UDP endpoint in transition diagnostics.
    pub(crate) async fn select_path_for_data_with_local_endpoint(
        &self,
        node_id: &str,
        prefer_direct: bool,
        relay_available: bool,
        local_endpoint: Option<SocketAddr>,
    ) -> PathSelection {
        // Drop after the real connection writer and epoch on every exit.
        let mut path_log = DeferredPathSelectionLog::default();
        let (_epoch_guard, mut conns) = self.lock_epoch_and_connections_write().await;
        let generation = self.current_network_generation_sync();
        self.select_path_for_data_with_local_endpoint_in_epoch_with_conns(
            &mut conns,
            node_id,
            prefer_direct,
            relay_available,
            local_endpoint,
            generation,
            false,
            Some(&mut path_log),
        )
    }

    /// Select a path while the caller already owns the network epoch gate.
    /// This is used by the outbound counter/send transaction; taking the
    /// public wrapper there would attempt to lock the same async mutex twice.
    /// `force_relay` implements the Relay make-before-break handover: a
    /// confirmed Relay keeps carrying business while the committed Direct
    /// path is still waiting for its authoritative business budget.
    pub(crate) async fn select_path_for_data_with_local_endpoint_in_epoch(
        &self,
        node_id: &str,
        prefer_direct: bool,
        relay_available: bool,
        local_endpoint: Option<SocketAddr>,
        generation: u64,
        force_relay: bool,
    ) -> PathSelection {
        let mut conns = self.connections.write().await;
        self.select_path_for_data_with_local_endpoint_in_epoch_with_conns(
            &mut conns,
            node_id,
            prefer_direct,
            relay_available,
            local_endpoint,
            generation,
            force_relay,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn select_path_for_data_with_local_endpoint_in_epoch_with_conns(
        &self,
        conns: &mut HashMap<String, PeerConnection>,
        node_id: &str,
        prefer_direct: bool,
        relay_available: bool,
        local_endpoint: Option<SocketAddr>,
        generation: u64,
        force_relay: bool,
        deferred_log: Option<&mut DeferredPathSelectionLog>,
    ) -> PathSelection {
        match conns.get_mut(node_id) {
            Some(conn) => {
                conn.advance_direct_first_deadline(generation);
                if force_relay && conn.direct_first_pending() {
                    return PathSelection::unavailable(
                        REASON_PATH_DIRECT_FIRST_WAIT,
                        "initial Direct business budget is pending; Relay remains standby",
                    );
                }
                if force_relay {
                    // Make-before-break evidence: the committed Direct path is
                    // not business-ready yet, so the same plaintext rides the
                    // confirmed Relay instead of parking behind a budget that
                    // only the Direct commit can publish.
                    let mut selection = PathSelection::relay(
                        crate::network_outbound::REASON_DIRECT_BUDGET_PENDING,
                        "Direct business budget is pending; confirmed Relay carries business until the authoritative Direct commit",
                    );
                    selection.relay_server = conn.relay_server.clone();
                    if let Some(log) = deferred_log {
                        log.record(conn.capture_path_selection_event(
                            generation,
                            &selection,
                            local_endpoint,
                        ));
                    } else {
                        conn.record_path_selection_event(generation, &selection, local_endpoint);
                    }
                    conn.last_path_selection = Some(selection.clone());
                    return selection;
                }
                conn.expire_stale_trial_nominations(generation, local_endpoint);
                let policy = self.config.relay.effective_path_policy(prefer_direct);
                let mut selection =
                    self.select_business_path(conn, generation, policy, relay_available);
                if selection.path == Some(NetworkPath::Relay) {
                    selection.relay_server = conn.relay_server.clone();
                }
                if selection.path == Some(NetworkPath::Direct)
                    && !selection.direct_confirmed
                    && selection.reason_code == REASON_PATH_DIRECT_TRIAL
                {
                    if let Some(endpoint) = selection.direct_endpoint {
                        conn.mark_candidate_pair_nominated(
                            endpoint,
                            generation,
                            local_endpoint,
                            &selection.reason,
                        );
                    }
                }
                if let Some(log) = deferred_log {
                    log.record(conn.capture_path_selection_event(
                        generation,
                        &selection,
                        local_endpoint,
                    ));
                } else {
                    conn.record_path_selection_event(generation, &selection, local_endpoint);
                }
                conn.last_path_selection = Some(selection.clone());
                selection
            }
            None => {
                if relay_available {
                    PathSelection::relay(
                        REASON_PATH_DIRECT_NO_ENDPOINT,
                        "peer has no direct state; using relay",
                    )
                } else {
                    PathSelection::unavailable(
                        REASON_PATH_UNAVAILABLE,
                        "peer has no direct state and relay is unavailable",
                    )
                }
            }
        }
    }

    /// Whether encrypted data should use direct UDP for this peer right now.
    pub async fn should_use_direct_for_data(
        &self,
        node_id: &str,
        prefer_direct: bool,
        relay_available: bool,
    ) -> bool {
        self.select_path_for_data(node_id, prefer_direct, relay_available)
            .await
            .path
            == Some(NetworkPath::Direct)
    }

    /// Publish the cheap immutable state needed to enter the LAN Direct fast
    /// path.  This is intentionally narrower than ordinary data-path
    /// selection: only a selected, recently healthy, on-link Host pair is
    /// eligible.  Public Direct and relay-first Direct continue through the
    /// existing selector/admission path until a later phase proves they are
    /// safe to specialize as well.
    pub(crate) async fn active_direct_path_snapshot(
        &self,
        node_id: &str,
        generation: u64,
        prefer_direct: bool,
    ) -> Option<ActivePathSnapshot> {
        let (_epoch_guard, connections) = self.lock_epoch_and_connections_read().await;
        self.active_direct_path_snapshot_with_connections(
            &connections,
            node_id,
            generation,
            prefer_direct,
        )
    }

    fn active_direct_path_snapshot_with_connections(
        &self,
        connections: &HashMap<String, PeerConnection>,
        node_id: &str,
        generation: u64,
        prefer_direct: bool,
    ) -> Option<ActivePathSnapshot> {
        if generation != self.current_network_generation_sync()
            || self.config.relay.effective_path_policy(prefer_direct)
                == crate::config::PathPolicy::RelayOnly
        {
            return None;
        }

        let peer_session_generation = self.peer_session_generation_sync(node_id)?;
        let connection = connections.get(node_id)?;
        if !connection.online
            || connection.state != ConnectionState::Direct
            || connection.direct_generation != generation
            || !connection.direct_is_healthy_confirmed()
        {
            return None;
        }

        // Use the already-selected pair, not the general candidate sorter.
        // The sorter is exactly the per-packet work this snapshot removes.
        let endpoint = connection.selected_direct_endpoint_for_consent(generation)?;
        if !connection.is_on_link_host_candidate(endpoint) {
            return None;
        }

        Some(ActivePathSnapshot {
            path: NetworkPath::Direct,
            generation,
            direct_commit_seq: connection.direct_commit_seq,
            peer_session_generation,
            endpoint,
        })
    }

    /// Short synchronous validation for a cached LAN Direct snapshot. Every
    /// mirror consulted here is published under the same network-epoch
    /// critical section as its authoritative state transition, so a successful
    /// check cannot allocate a counter for an already-committed stale
    /// generation, lifecycle or Direct commit. The mirrors use short
    /// process-local mutexes; no async connection-map lock or network await is
    /// taken on the steady-state path.
    pub(crate) fn active_direct_path_snapshot_is_current_sync(
        &self,
        node_id: &str,
        snapshot: ActivePathSnapshot,
    ) -> bool {
        snapshot.path == NetworkPath::Direct
            && snapshot.generation == self.current_network_generation_sync()
            && self.peer_session_is_current_sync(node_id, snapshot.peer_session_generation)
            && self.is_direct_sync(node_id)
            && self.direct_commit_seq_sync(node_id) == Some(snapshot.direct_commit_seq)
    }

    /// Whether direct retry suppression has expired for diagnostics/probing.
    pub async fn direct_retry_due(&self, node_id: &str, retry_after: Duration) -> bool {
        let Some(conn) = self.connections.read().await.get(node_id).cloned() else {
            return false;
        };

        conn.direct_retry_due(retry_after)
    }

    /// Whether the peer is inside the aggressive Direct reclaim window.
    pub async fn direct_reclaim_active(&self, node_id: &str) -> bool {
        self.connections
            .read()
            .await
            .get(node_id)
            .is_some_and(PeerConnection::direct_reclaim_active)
    }

    /// Whether the peer currently has a verified direct path.
    pub async fn is_direct(&self, node_id: &str) -> bool {
        self.connections
            .read()
            .await
            .get(node_id)
            .map(|conn| conn.state == ConnectionState::Direct)
            .unwrap_or(false)
    }

    /// Node IDs of every peer with a verified direct path.
    ///
    /// Used by the dynamic socket cap to pre-compute the nonevictable set
    /// before taking the socket-state lock, so eviction selection never awaits
    /// peer state while holding the lock.
    pub(crate) async fn direct_peer_ids(&self) -> HashSet<String> {
        self.connections
            .read()
            .await
            .values()
            .filter(|conn| conn.state == ConnectionState::Direct)
            .map(|conn| conn.node_id.clone())
            .collect()
    }

    /// Whether the peer is Direct, synchronously, via the mirror.  Updated
    /// by every `ConnectionState` transition, so it is always at least as
    /// fresh as the last committed transition.
    pub(crate) fn is_direct_sync(&self, node_id: &str) -> bool {
        self.direct_peers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .contains(node_id)
    }

    pub(crate) async fn direct_committed_since(
        &self,
        node: &str,
        epoch: PathEpoch,
        original: Option<u64>,
    ) -> bool {
        self.connections.read().await.get(node).is_some_and(|conn| {
            conn.path_state_machine
                .active_direct_validation()
                .is_some_and(|active| active.epoch == epoch)
                && original != Some(conn.direct_commit_seq)
        })
    }

    /// Whether a peer is still eligible to receive a newly allocated
    /// direct-validation worker. This deliberately distinguishes an offline
    /// peer retained for diagnostics from a live peer: lifecycle cleanup can
    /// cancel an old owner, and queued observations must not immediately
    /// recreate one for a Closed/offline connection.
    #[allow(dead_code)]
    pub(crate) async fn is_direct_validation_eligible(&self, node_id: &str) -> bool {
        self.connections
            .read()
            .await
            .get(node_id)
            .is_some_and(|connection| {
                connection.online && connection.state != ConnectionState::Closed
            })
    }

    /// Whether an encrypted validation may establish `endpoint` as a new
    /// Direct path.  A confirmed public/UU path remains eligible for a
    /// directly-connected LAN endpoint, or a recently changed,
    /// authenticated receive port on the committed local socket.
    pub(crate) async fn is_direct_validation_eligible_for_endpoint(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
    ) -> bool {
        let generation = self.current_network_generation().await;
        self.connections
            .read()
            .await
            .get(node_id)
            .is_some_and(|connection| {
                connection.online
                    && connection.state != ConnectionState::Closed
                    && (connection.state != ConnectionState::Direct
                        || connection.may_validate_alternate(generation, endpoint))
            })
    }

    /// Rank a Direct-validation endpoint by reachability evidence.  A
    /// directly-connected LAN endpoint is strongest, a public endpoint is
    /// next for Internet hole punching, and an RFC1918/ULA endpoint that is
    /// not on one of our local prefixes is weakest.  Address class alone must
    /// never make an off-link private endpoint outrank a usable public one.
    fn direct_validation_target_priority(connection: &PeerConnection, endpoint: SocketAddr) -> u8 {
        if connection.is_on_link_host_candidate(endpoint) {
            2
        } else if crate::peer::is_public_probe_endpoint(endpoint) {
            1
        } else {
            0
        }
    }

    /// Decide whether a same-generation Direct-validation observation should
    /// replace the worker's current target.  The priority order is LAN,
    /// public, then off-link private; within one class, retain the historical
    /// newest-observation behavior.
    pub(crate) async fn should_replace_direct_validation_target(
        &self,
        node_id: &str,
        current_endpoint: SocketAddr,
        candidate_endpoint: SocketAddr,
    ) -> bool {
        if current_endpoint == candidate_endpoint {
            return true;
        }
        let connections = self.connections.read().await;
        let Some(connection) = connections.get(node_id) else {
            // The admission lifecycle gate already rejects a missing peer.
            // Preserve newest-wins if the peer disappears between that gate
            // and this merge rather than pinning a stale target forever.
            return true;
        };
        Self::direct_validation_target_priority(connection, candidate_endpoint)
            >= Self::direct_validation_target_priority(connection, current_endpoint)
    }

    /// Whether replacing a validation target is an upgrade from a public or
    /// otherwise non-on-link endpoint to a directly-connected LAN endpoint.
    /// Only this class change invalidates an in-flight ACK expectation; newer
    /// endpoints within the same class retain the existing ACK semantics.
    pub(crate) async fn is_direct_validation_target_on_link_upgrade(
        &self,
        node_id: &str,
        current_endpoint: SocketAddr,
        candidate_endpoint: SocketAddr,
    ) -> bool {
        let connections = self.connections.read().await;
        let Some(connection) = connections.get(node_id) else {
            return false;
        };
        Self::direct_validation_target_priority(connection, current_endpoint) < 2
            && Self::direct_validation_target_priority(connection, candidate_endpoint) == 2
    }

    /// Synchronous priority lookup for the non-awaiting UDP validation
    /// ingress.  A contended/missing peer returns `None`; callers then use a
    /// conservative public-vs-private fallback rather than treating every
    /// private address as LAN.
    pub(crate) fn direct_validation_target_priority_sync(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
    ) -> Option<u8> {
        let connections = self.connections.try_read().ok()?;
        let connection = connections.get(node_id)?;
        Some(Self::direct_validation_target_priority(
            connection, endpoint,
        ))
    }

    /// Lock-free/try-lock counterpart used by the synchronous UDP ingress
    /// gate.  A Direct peer's ordinary matched ACKs must be dropped before
    /// they wake the scheduler; only an eligible alternate may pass through to
    /// the async registry check.
    pub(crate) fn is_direct_validation_eligible_for_endpoint_sync(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
    ) -> bool {
        if !self.is_direct_sync(node_id) {
            return true;
        }
        let Ok(connections) = self.connections.try_read() else {
            return false;
        };
        let generation = self.current_network_generation_sync();
        connections.get(node_id).is_some_and(|connection| {
            connection.online
                && connection.state != ConnectionState::Closed
                && (connection.state != ConnectionState::Direct
                    || connection.may_validate_alternate(generation, endpoint))
        })
    }

    /// Whether relay-assisted punching should be deferred for a peer that is
    /// already on a healthy confirmed Direct path.
    ///
    /// While the selected Direct pair has recent success and zero consecutive
    /// failures, repeated peer-reflexive observations and peer offers must not
    /// schedule new relay-assisted punch sessions, full offer re-advertisements,
    /// or speculative candidate sweeps. Consent keepalive continues separately.
    pub async fn should_defer_relay_assisted_punch(&self, node_id: &str) -> bool {
        self.connections
            .read()
            .await
            .get(node_id)
            .is_some_and(PeerConnection::direct_is_healthy_confirmed)
    }

    /// The currently selected direct endpoint for consent keepalive, if any.
    pub async fn selected_direct_endpoint_for_consent(&self, node_id: &str) -> Option<SocketAddr> {
        let generation = self.current_network_generation().await;
        self.connections
            .read()
            .await
            .get(node_id)
            .and_then(|conn| conn.selected_direct_endpoint_for_consent(generation))
    }

    /// Whether the peer is currently in Relay state.
    pub async fn is_relay(&self, node_id: &str) -> bool {
        self.connections
            .read()
            .await
            .get(node_id)
            .map(|conn| conn.state == ConnectionState::Relay)
            .unwrap_or(false)
    }

    /// Whether a relay path already covers this peer during a direct probe
    /// failure window.
    ///
    /// Unlike [`Self::is_relay`], this also recognizes the FallbackToRelay
    /// handover and an active relay traffic path, so a synchronized punch
    /// no-ACK during fallback still enters batch failure learning. It is
    /// deliberately a separate predicate because handshake offer/answer logic
    /// keeps using `is_relay` and must not be broadened.
    pub async fn has_relay_safety_net(&self, node_id: &str) -> bool {
        self.connections
            .read()
            .await
            .get(node_id)
            .map(|conn| {
                matches!(
                    conn.state,
                    ConnectionState::Relay | ConnectionState::FallbackToRelay
                ) || conn.active_path() == Some(NetworkPath::Relay)
            })
            .unwrap_or(false)
    }

    /// Whether a candidate endpoint has recently returned an authenticated
    /// but too-slow ACK in the current generation.  This is intentionally a
    /// point query used by the UDP sender immediately before emission: target
    /// planning can race a late ACK, so filtering only at plan construction
    /// still allows the already-built sweep to keep sending into the delayed
    /// mapping.
    pub(crate) async fn direct_probe_endpoint_quarantined(
        &self,
        node_id: &str,
        endpoint: SocketAddr,
        generation: u64,
    ) -> bool {
        if generation != self.current_network_generation_sync() {
            return true;
        }
        self.connections
            .read()
            .await
            .get(node_id)
            .is_some_and(|conn| {
                conn.direct_probe_endpoint_quarantined(endpoint, generation, Instant::now())
            })
    }

    /// Whether this IP is known as a peer public candidate before any packet
    /// content is parsed.
    ///
    /// The match covers the current endpoint, the signaled endpoint, signaled
    /// candidates, and candidate-pair remote endpoints. Used by the UDP
    /// inbound path to prove that datagrams from a known peer public IP
    /// reached this daemon at all, independently of Probe v1/v2 decoding.
    pub async fn has_known_public_candidate_ip(&self, ip: IpAddr) -> bool {
        self.connections.read().await.values().any(|conn| {
            conn.endpoint.is_some_and(|endpoint| endpoint.ip() == ip)
                || conn
                    .signaled_endpoint
                    .is_some_and(|endpoint| endpoint.ip() == ip)
                || conn
                    .candidates
                    .iter()
                    .filter_map(|candidate| candidate.parse::<SocketAddr>().ok())
                    .any(|endpoint| endpoint.ip() == ip)
                || conn
                    .candidate_pairs
                    .iter()
                    .any(|pair| pair.remote_endpoint.ip() == ip)
        })
    }
}

impl PeerManager {
    /// Business eligibility is stricter than Relay authentication. Do not use
    /// this predicate for control probes: warm standby must remain possible.
    pub(crate) async fn is_relay_business_admitted_for_generation(
        &self,
        peer_id: &str,
        generation: u64,
    ) -> bool {
        let gate = self.network_epoch_gate();
        let guard = gate.lock().await;
        self.is_relay_business_admitted_in_epoch(&guard, peer_id, generation)
            .await
    }

    pub(crate) fn effective_path_policy(&self, prefer_direct: bool) -> crate::config::PathPolicy {
        self.config.relay.effective_path_policy(prefer_direct)
    }

    pub(crate) fn relay_business_admitted_in_conn(
        conn: &PeerConnection,
        generation: u64,
    ) -> bool {
        conn.online
            && conn.state != ConnectionState::Closed
            && !conn.direct_first_pending()
            && conn.relay_peer_confirmed_for_generation(generation)
    }

    /// Resolve a steady-state Relay outbound handoff under a shared connection
    /// reader without taking `network_epoch_gate` or mutating state.
    pub(crate) async fn select_steady_relay_handoff_without_epoch(
        &self,
        node_id: &str,
        expected_generation: u64,
        prefer_direct: bool,
        relay_available: bool,
        original_relay_echo: bool,
    ) -> Option<(u64, bool, PathSelection)> {
        let generation = self.current_network_generation_sync();
        if generation != expected_generation {
            return None;
        }
        let connections = self.connections.read().await;
        if generation != self.current_network_generation_sync() {
            return None;
        }
        let conn = connections.get(node_id)?;
        let now = Instant::now();
        if conn.path_state_machine.direct_first_deadline_due(now) {
            return None;
        }
        let policy = self.effective_path_policy(prefer_direct);
        if !original_relay_echo && conn.has_expired_trial_nominations(generation) {
            return None;
        }
        let relay_peer_confirmed = Self::relay_business_admitted_in_conn(conn, generation);
        let selection = if original_relay_echo {
            PathSelection::relay(
                "original_relay_echo_return",
                "sealed Relay REQUEST echo retains its original return writer",
            )
        } else {
            let mut selected = self.select_business_path(conn, generation, policy, relay_available);
            if selected.path == Some(NetworkPath::Relay) {
                selected.relay_server = conn.relay_server.clone();
            }
            selected
        };
        if selection.path != Some(NetworkPath::Relay) || selection.direct_confirmed {
            return None;
        }
        if !original_relay_echo && !conn.relay_path_selection_unchanged(&selection) {
            return None;
        }
        Some((generation, relay_peer_confirmed, selection))
    }

    /// Counter allocation and send paths already own the network epoch gate.
    /// Require the guard explicitly so deadline commits cannot race an epoch.
    pub(crate) async fn is_relay_business_admitted_in_epoch(
        &self,
        _epoch_guard: &tokio::sync::MutexGuard<'_, ()>,
        peer_id: &str,
        generation: u64,
    ) -> bool {
        let mut conns = self.connections.write().await;
        if generation != self.current_network_generation_sync() {
            return false;
        }
        let Some(conn) = conns.get_mut(peer_id) else {
            return false;
        };
        conn.advance_direct_first_deadline(generation);
        Self::relay_business_admitted_in_conn(conn, generation)
    }
}

impl PeerManager {
    /// Complete only the initial preference window after the actual outbound
    /// owner has both ciphertext and an eligible Direct business budget. A
    /// later budget revocation may then use warm Relay without another wait.
    pub(crate) async fn satisfy_direct_first_in_epoch(
        &self,
        _epoch_guard: &tokio::sync::MutexGuard<'_, ()>,
        peer_id: &str,
        generation: u64,
        endpoint: SocketAddr,
    ) {
        let mut conns = self.connections.write().await;
        if generation != self.current_network_generation_sync() {
            return;
        }
        let Some(conn) = conns.get_mut(peer_id) else {
            return;
        };
        if !conn.online || !conn.direct_first_pending() {
            return;
        }
        let crate::peer::path_state_machine::ActiveBusinessPath::Direct(validation) =
            conn.path_state_machine.snapshot().state.active
        else {
            return;
        };
        if validation.epoch.network_generation == generation
            && validation.commit_endpoint() == Some(endpoint)
        {
            conn.commit_path_transition(PathEvent::DirectFirstSatisfied { validation }, |_| {});
        }
    }
}
