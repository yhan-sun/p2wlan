use crate::control::EndpointPublicationFence;

impl Daemon {
    /// Build the optional signaling context for fresh-mapping punch
    /// generations.  Present whenever the UDP transport, control plane and
    /// STUN observers are available.
    async fn hole_punch_signal_context(&self) -> Option<HolePunchSignalContext> {
        Some(HolePunchSignalContext {
            control: self.control.clone(),
            candidate_snapshot: self.candidate_snapshot.clone(),
            stun_servers: self.runtime_stun_servers.read().await.clone(),
            stun_timeout: *self.runtime_stun_timeout.read().await,
            boot_epoch_ms: self.boot_epoch_ms,
        })
    }

    async fn current_local_candidate_set(&self) -> (Vec<String>, HashMap<String, String>) {
        self.leased_candidate_set()
            .await
            .unwrap_or_else(|| (Vec::new(), HashMap::new()))
    }

    async fn wait_for_local_candidate_set(&self) -> (Vec<String>, HashMap<String, String>) {
        let mut waited = Duration::ZERO;
        let step = Duration::from_millis(50);
        let timeout = Duration::from_millis(CANDIDATE_READY_TIMEOUT_MS);

        loop {
            let (candidates, candidate_sources) = self.current_local_candidate_set().await;
            if !candidates.is_empty() {
                return (candidates, candidate_sources);
            }
            if waited >= timeout {
                warn!(
                    "Proceeding with WireGuard signaling before UDP candidates are ready after {} ms",
                    timeout.as_millis()
                );
                return (candidates, candidate_sources);
            }
            sleep(step).await;
            waited += step;
        }
    }

    /// Return the first full startup snapshot when it is already committed.
    ///
    /// The UDP startup path intentionally publishes host candidates before
    /// STUN completes. A non-empty lease therefore does not, by itself, mean
    /// that the candidate set is ready for the first peer offer.
    async fn initial_candidate_set_if_ready(
        &self,
    ) -> Option<(Vec<String>, HashMap<String, String>)> {
        let snapshot = self.cached_candidate_snapshot().await?;
        snapshot
            .ready_for_initial_offer()
            .then_some((snapshot.candidates, snapshot.candidate_sources))
    }

    /// Wait briefly for the first full STUN/prediction snapshot, then fall
    /// back to the newest committed set if discovery is unavailable. This is
    /// deliberately separate from `wait_for_local_candidate_set`: responders
    /// and candidate-only publication may use the provisional host snapshot,
    /// while a brand-new offer benefits from the complete startup window.
    async fn wait_for_initial_candidate_set(&self) -> (Vec<String>, HashMap<String, String>) {
        wait_for_initial_candidate_set_from_store(&self.candidate_snapshot).await
    }

    #[cfg_attr(not(test), allow(dead_code))]
    async fn local_candidate_set_for_signal(
        &self,
        reason: &str,
    ) -> (Vec<String>, HashMap<String, String>) {
        // Signal paths prefer the shared snapshot lease: cached candidates
        // are never re-gathered inside the TTL, so concurrent initiators,
        // rekeys and offers share ONE gather instead of each running a live
        // STUN refresh (which would churn the local source/port mapping).
        if let Some(fresh) = self.fresh_candidate_set().await {
            if !fresh.0.is_empty() {
                return fresh;
            }
        }
        let stale = self.leased_candidate_set().await;
        if let Some(udp) = self.udp_transport.read().await.clone() {
            if let Some(refreshed) = self
                .refresh_local_candidates_for_imminent_signal(&udp, reason)
                .await
            {
                return refreshed;
            }
        }
        if let Some(stale) = stale {
            if !stale.0.is_empty() {
                return stale;
            }
        }
        self.wait_for_local_candidate_set().await
    }

    #[cfg(test)]
    async fn add_local_peer_reflexive_candidate_unfenced(&self, observed_endpoint: &str) -> bool {
        let _refresh_guard = self.candidate_refresh_lock.lock().await;
        let current = self.cached_candidate_snapshot().await;
        let mut candidates = current
            .as_ref()
            .map(|snapshot| snapshot.candidates.clone())
            .unwrap_or_default();
        let mut candidate_sources = current
            .as_ref()
            .map(|snapshot| snapshot.candidate_sources.clone())
            .unwrap_or_default();
        match add_peer_reflexive_candidate_to_set(
            observed_endpoint,
            &mut candidates,
            &mut candidate_sources,
        ) {
            Ok(true) => {
                let network_identity = current
                    .as_ref()
                    .map(|snapshot| snapshot.network_identity.clone())
                    .unwrap_or_default();
                publish_candidate_snapshot_to_store(
                    &self.candidate_snapshot,
                    candidates.clone(),
                    candidate_sources.clone(),
                    network_identity,
                )
                .await;
                // Compatibility mirrors are written only after the coherent
                // snapshot commit and are never used to assemble signal data.
                *self.local_candidates.write().await = candidates;
                *self.local_candidate_sources.write().await = candidate_sources;
                info!(
                    "Updated relay-assisted peer-reflexive local UDP candidate {}",
                    observed_endpoint
                );
                true
            }
            Ok(false) => false,
            Err(err) => {
                warn!(
                    "Ignoring invalid relay-assisted peer-reflexive endpoint '{}': {err}",
                    observed_endpoint
                );
                false
            }
        }
    }

    /// Bounded, fenced peer-reflexive candidate mutation. Writer acquisition
    /// has a fixed deadline and all identity gates are tried only after local
    /// writers; mutation is synchronous and raw policy stays in the one
    /// authoritative snapshot store.
    async fn add_local_peer_reflexive_candidate(
        &self,
        work: &PendingPeerReflexive,
    ) -> Option<(bool, CandidateSignalSet)> {
        const PUBLICATION_FENCE_ENFORCED: bool = true;
        let endpoint_fence = work.endpoint_fence.as_ref()?;
        let peer_session = work.peer_session_generation?;
        let prepared = tokio::time::timeout(Duration::from_millis(100), async {
            let refresh = self.candidate_refresh_lock.lock().await;
            let snapshot = self.candidate_snapshot.write().await;
            let candidates = self.local_candidates.write().await;
            let sources = self.local_candidate_sources.write().await;
            (refresh, snapshot, candidates, sources)
        })
        .await
        .ok()?;
        let (_refresh, mut snapshot, mut candidates_mirror, mut sources_mirror) = prepared;
        let epoch_gate = self.peers.network_epoch_gate();
        let _epoch = epoch_gate.try_lock().ok()?;
        let publication = self.udp_transport_publication.inner.state.try_lock().ok()?;
        let snapshot_version = snapshot.as_ref().map(|lease| lease.version);
        if PUBLICATION_FENCE_ENFORCED
            && (!endpoint_fence.is_current_with_snapshot_version(snapshot_version)
                || publication.current_owner != Some(UdpTransportOwner(endpoint_fence.owner()))
                || !self
                    .peers
                    .peer_session_is_current_sync(&work.from_node_id, peer_session))
        {
            return None;
        }
        let current = snapshot.as_mut()?;
        let changed = match add_peer_reflexive_candidate_to_set(
            &work.observed_endpoint,
            &mut current.candidates,
            &mut current.candidate_sources,
        ) {
            Ok(changed) => changed,
            Err(err) => {
                warn!("Ignoring invalid relay-assisted peer-reflexive endpoint: {err}");
                return None;
            }
        };
        if changed {
            current.version = current.version.saturating_add(1);
            current.hash = candidate_set_hash(&current.candidates, &current.candidate_sources);
            *candidates_mirror = current.candidates.clone();
            *sources_mirror = current.candidate_sources.clone();
        }
        Some((
            changed,
            CandidateSignalSet::from_snapshot(current.clone(), endpoint_fence.clone()),
        ))
    }

    async fn publish_current_candidates_to_peer(
        &self,
        node_id: &str,
        reason: &str,
        (network_generation, peer_session): (u64, PeerSessionGeneration),
    ) {
        // A deferred lifecycle replay must never retag itself with a newer
        // peer registration or network after it has waited in the work lane.
        if self.peers.current_network_generation_sync() != network_generation
            || !self
                .peers
                .peer_session_is_current_sync(node_id, peer_session)
        {
            return;
        }
        let Some(udp) = self.udp_transport.read().await.clone() else {
            debug!(
                "UDP transport is not ready; skipping {reason} candidate publication to {node_id}"
            );
            return;
        };
        // Publication reuses the snapshot lease: a fresh lease means the
        // current committed set is already live — no re-gather, no endpoint
        // re-publish (the gather path already published it).
        let (candidates, candidate_sources) = if self
            .cached_candidate_snapshot()
            .await
            .is_some_and(|snapshot| !snapshot.initial_gather_complete)
        {
            debug!(
                "Waiting for the full startup candidate snapshot before publishing {reason} candidates to {node_id}"
            );
            wait_for_initial_candidate_set_from_store(&self.candidate_snapshot).await
        } else if let Some(leased) = self.fresh_candidate_set().await {
            leased
        } else if let Some(refreshed) = self
            .refresh_local_candidates_for_imminent_signal(&udp, reason)
            .await
        {
            refreshed
        } else if let Some(stale) = self.leased_candidate_set().await {
            stale
        } else {
            self.current_local_candidate_set().await
        };
        if candidates.is_empty() {
            debug!("Local UDP candidates are not ready; skipping {reason} candidate publication to {node_id}");
            return;
        }

        let candidate_version = self
            .candidate_snapshot
            .read()
            .await
            .as_ref()
            .map(|snapshot| snapshot.version);
        let publication = crate::control::CandidatePublicationFence::new_lifecycle_replay(
            self.peers.clone(),
            self.candidate_snapshot.clone(),
            node_id.to_string(),
            network_generation,
            peer_session,
            candidate_set_hash(&candidates, &candidate_sources),
        );
        let publication = match candidate_version {
            Some(version) => {
                let endpoint = crate::control::EndpointPublicationFence::with_snapshot(
                    &udp,
                    &self.peers,
                    &self.candidate_snapshot,
                    Some(version),
                );
                publication.with_endpoint(endpoint, Some(version))
            }
            None => publication,
        };
        if !publication.is_current().await {
            return;
        }
        if self.peers.hard_hard_experiment_only() {
            // The dedicated Hard↔Hard matrix must not let the ordinary offer
            // lane advance candidate epochs or consume the shared recovery
            // quota before the planner sees both live NAT profiles. This does
            // not force Hard↔Hard: the regular worker still runs every
            // planner/generation/session gate and Relay remains the fallback.
            self.peers
                .record_direct_event(
                    node_id,
                    "hard_hard_experiment_trigger",
                    None,
                    Some(candidates.len()),
                    None,
                    format!(
                        "suppressed ordinary {reason} candidate offer; invoking planner-gated Hard↔Hard experiment lane"
                    ),
                )
                .await;
            let attempts = self
                .peers
                .recommended_punch_attempts(self.config.network.punch_attempts)
                .await;
            let signal = self.hole_punch_signal_context().await;
            spawn_hole_punch_task_with_lifecycle(
                udp,
                self.peers.clone(),
                self.punch_attempts.clone(),
                node_id.to_string(),
                Duration::from_millis(self.config.network.punch_interval_ms),
                attempts,
                None,
                signal,
                None,
                None,
                None,
                Some(publication),
            )
            .await;
            return;
        }
        let punch_at_ms = Some(relay_assisted_punch_at_ms());

        if let Err(error) = self
            .control
            .send_peer_offer_with_sources_and_punch_at_fenced(
                node_id,
                &candidates,
                &candidate_sources,
                &[],
                punch_at_ms,
                None,
                Some(publication.clone()),
            )
            .await
        {
            warn!("Failed to publish {reason} UDP candidates to peer {node_id}: {error}");
            return;
        }

        info!(
            "Published {reason} UDP candidates to peer {node_id} ({} candidates) punch_at_ms={punch_at_ms:?}",
            candidates.len()
        );
        if self.peers.should_defer_relay_assisted_punch(node_id).await {
            debug!(
                "Skipping relay-assisted punch for {node_id}: healthy confirmed Direct path is active"
            );
            return;
        }
        let attempts = self
            .peers
            .recommended_punch_attempts(self.config.network.punch_attempts)
            .await;
        let signal = self.hole_punch_signal_context().await;
        spawn_hole_punch_task_with_lifecycle(
            udp,
            self.peers.clone(),
            self.punch_attempts.clone(),
            node_id.to_string(),
            Duration::from_millis(self.config.network.punch_interval_ms),
            attempts,
            punch_at_ms,
            signal,
            None,
            None,
            None,
            Some(publication),
        )
        .await;
    }

    async fn refresh_local_candidates_for_imminent_signal(
        &self,
        udp: &UdpTransport,
        reason: &str,
    ) -> Option<(Vec<String>, HashMap<String, String>)> {
        // Single-flight lease: cached candidates are never re-gathered inside
        // the TTL, so multiple peers' offers cannot rewrite the local
        // source/port mapping in a tight loop.  A non-empty committed
        // snapshot remains usable after the lease expires; signal paths must
        // not start an inline STUN gather and join a startup convoy.  The
        // periodic candidate-refresh worker owns refreshes.  Only the
        // no-snapshot bootstrap case gathers synchronously here.
        if let Some(leased) = self.leased_candidate_set().await {
            if !leased.0.is_empty() {
                if self.candidate_snapshot_is_fresh().await {
                    debug!(
                        "Pre-signal UDP candidates reused from the fresh snapshot lease for {reason} ({} candidates); no live STUN gather",
                        leased.0.len()
                    );
                } else {
                    // A peer event must not join a convoy of live STUN
                    // gathers after the short lease expires.  The UDP
                    // candidate-refresh worker owns refreshes; the signal
                    // path can use the bounded last snapshot immediately and
                    // let that worker publish the newer set asynchronously.
                    // This is especially important during startup when the
                    // control roster can enqueue dozens of peer events while
                    // the first gather still owns candidate_refresh_lock.
                    debug!(
                        "Pre-signal UDP candidates reused from the stale snapshot for {reason} ({} candidates); avoiding an inline STUN refresh convoy",
                        leased.0.len()
                    );
                }
                return Some(leased);
            }
        }
        let refreshed = self.refresh_local_candidates_core(udp, reason).await?;
        let snapshot_version = self
            .candidate_snapshot
            .read()
            .await
            .as_ref()
            .map(|snapshot| snapshot.version);
        let publication_fence = crate::control::EndpointPublicationFence::with_snapshot(
            udp,
            &self.peers,
            &self.candidate_snapshot,
            snapshot_version,
        );
        if let Some(endpoint) = control_udp_endpoint_from_candidates(&refreshed.0, &refreshed.1) {
            let nat_type = self
                .nat_profile
                .read()
                .await
                .as_ref()
                .map(|profile| {
                    profile.control_label_with_generation_and_observation(
                        self.peers.current_local_profile_generation_sync(),
                        self.peers.current_local_profile_observation_sync(),
                    )
                })
                .unwrap_or_else(|| "unknown".to_string());
            // The endpoint publish travels the handshake control lane with a
            // short caller budget: the ordinary lane may be congested by
            // candidate-only traffic and must never delay the signal that
            // follows this refresh.
            match tokio::time::timeout(
                Duration::from_millis(PRE_SIGNAL_ENDPOINT_PUBLISH_BUDGET_MS),
                self.control.update_endpoint_for_handshake_fenced(
                    &endpoint,
                    &nat_type,
                    publication_fence,
                ),
            )
            .await
            {
                Ok(Ok(())) => {}
                Ok(Err(err)) => {
                    warn!("Failed to publish pre-signal UDP endpoint '{endpoint}': {err}")
                }
                Err(_) => {
                    debug!("Pre-signal UDP endpoint publish '{endpoint}' exceeded its budget")
                }
            }
        }
        Some(refreshed)
    }

    async fn refresh_local_candidates_core(
        &self,
        udp: &UdpTransport,
        reason: &str,
    ) -> Option<(Vec<String>, HashMap<String, String>)> {
        let _refresh_guard = self.candidate_refresh_lock.lock().await;
        // Another initiator may have completed the gather while this caller
        // waited for the single-flight lock. Re-check the lease after lock
        // acquisition or concurrent offers will serialize duplicate STUN
        // gathers and churn the public mapping again.
        if let Some(leased) = self.fresh_candidate_set().await {
            if !leased.0.is_empty() {
                debug!(
                    "Pre-signal UDP candidates reused after refresh lock handoff for {reason} ({} candidates)",
                    leased.0.len()
                );
                return Some(leased);
            }
        }
        let gather_fence = crate::candidate_refresh::CandidateGatherFence::capture(
            &_refresh_guard,
            udp,
            &self.peers,
            &self.candidate_snapshot,
        )
        .await;
        let stun_servers = self.runtime_stun_servers.read().await.clone();
        if stun_servers.is_empty() {
            return None;
        }
        let stun_timeout = *self.runtime_stun_timeout.read().await;
        let report = match udp
            .gather_candidate_report_live_parallel(stun_servers, stun_timeout)
            .await
        {
            Ok(report) => report,
            Err(err) => {
                warn!("Pre-signal UDP candidate refresh failed for {reason}: {err}");
                return None;
            }
        };

        let (mut candidates, mut candidate_sources) = candidate_endpoints_from_report(&report);
        let include_host_candidate = self.peers.gather_host_candidates().await;
        if let Some(endpoint) = udp.local_addr().ok().and_then(|local_addr| {
            advertised_udp_endpoint(
                local_addr,
                self.config.network.udp_advertise.as_deref(),
                &candidates,
                &candidate_sources,
                include_host_candidate,
            )
        }) {
            // The advertised endpoint is the peer's PRIMARY punch target and
            // must be FIRST in the signaled order; the public mapping is
            // already present from gathering, so move it to the front (see
            // the same fix in `udp_direct` / `candidate_refresh`).
            if let Some(index) = candidates.iter().position(|c| c == &endpoint) {
                candidates.remove(index);
            }
            candidates.insert(0, endpoint.clone());
            candidate_sources
                .entry(endpoint.clone())
                .or_insert_with(|| {
                    if self
                        .config
                        .network
                        .udp_advertise
                        .as_deref()
                        .is_some_and(|configured| {
                            !configured.trim().is_empty() && configured.trim() == endpoint
                        })
                    {
                        "manual".to_string()
                    } else {
                        "host".to_string()
                    }
                });
        }

        let previous_snapshot = self.cached_candidate_snapshot().await;
        let previous_candidates = previous_snapshot
            .as_ref()
            .map(|snapshot| snapshot.candidates.clone())
            .unwrap_or_default();
        let previous_candidate_sources = previous_snapshot
            .as_ref()
            .map(|snapshot| snapshot.candidate_sources.clone())
            .unwrap_or_default();
        let previous_network_identity = previous_snapshot
            .as_ref()
            .map(|snapshot| snapshot.network_identity.clone())
            .unwrap_or_default();
        let next_network_identity =
            prepare_signal_candidates_and_network_identity_with_previous_identity(
                &previous_network_identity,
                &previous_candidates,
                &previous_candidate_sources,
                &mut candidates,
                &mut candidate_sources,
            );
        let should_advance_generation =
            network_identity_changed(&previous_network_identity, &next_network_identity);
        let change_reason = candidate_set_change_reason(
            &previous_candidates,
            &candidates,
            &previous_candidate_sources,
            &candidate_sources,
        );
        let old_hash = candidate_set_hash(&previous_candidates, &previous_candidate_sources);
        let new_hash = candidate_set_hash(&candidates, &candidate_sources);
        let old_candidate_count = previous_candidates.len();
        let new_candidate_count = candidates.len();
        // The committed set becomes the shared snapshot lease only through
        // the same fenced transaction as the periodic refresh. A stale
        // pre-signal gather must never overwrite a newer snapshot/profile or
        // advance the generation after its transport/owner was replaced.
        drop(_refresh_guard);
        let _commit = match crate::candidate_refresh::commit_candidate_gather(
            &gather_fence,
            udp,
            &self.peers,
            &self.candidate_snapshot,
            &self.nat_profile,
            &self.local_candidates,
            &self.local_candidate_sources,
            &self.local_network_identity,
            report.nat_profile.clone(),
            Some((
                candidates.clone(),
                candidate_sources.clone(),
                next_network_identity.clone(),
            )),
            should_advance_generation.then_some("pre-signal UDP network identity changed"),
        )
        .await
        {
            Ok(commit) => commit,
            Err(crate::candidate_refresh::CandidateGatherCommitFailure::Stale(reason)) => {
                debug!(
                    "Pre-signal UDP candidate refresh discarded after fence changed for {reason}: {reason:?}"
                );
                return None;
            }
            Err(crate::candidate_refresh::CandidateGatherCommitFailure::LockContentionDeadline) => {
                debug!(
                    "Pre-signal UDP candidate refresh discarded after commit lock deadline for {reason}"
                );
                return None;
            }
        };
        info!(
            "Pre-signal UDP candidates refreshed for {reason}; {} candidates (mapping={:?}, public={:?}, old_hash={old_hash}, new_hash={new_hash}, changed_reason={change_reason}, old_candidate_count={old_candidate_count}, new_candidate_count={new_candidate_count})",
            candidates.len(),
            report.nat_profile.mapping_behavior,
            report.nat_profile.public_endpoint
        );
        debug!(
            "Pre-signal UDP candidate set diff for {reason}: changed_reason={change_reason} old_candidates={previous_candidates:?} new_candidates={candidates:?}"
        );

        Some((candidates, candidate_sources))
    }

    async fn start_hole_punch(&self, node_id: &str) {
        self.start_hole_punch_at(node_id, None, None, None).await;
    }

    /// Start a synchronized hole punch for `node_id`.
    ///
    /// `frozen_targets` is only Some for a fresh-mapping prediction session:
    /// the immutable candidate snapshot frozen when the fresh signal arrived.
    /// A later ordinary refresh may update the shared candidate set, but it
    /// must never change the target of a running fresh session.
    async fn start_hole_punch_at(
        &self,
        node_id: &str,
        punch_at_ms: Option<u64>,
        fresh_prediction: Option<FreshPredictionId>,
        frozen_targets: Option<Vec<SocketAddr>>,
    ) {
        let _ = self
            .start_hole_punch_at_with_lock_policy(
                node_id,
                punch_at_ms,
                fresh_prediction,
                frozen_targets,
                false,
                None,
            )
            .await;
    }

    async fn start_hole_punch_at_with_publication_fence(
        &self,
        node_id: &str,
        punch_at_ms: Option<u64>,
        fresh_prediction: Option<FreshPredictionId>,
        frozen_targets: Option<Vec<SocketAddr>>,
        invocation_shutdown_rx: watch::Receiver<bool>,
        publication_fence: Option<Arc<control::CandidatePublicationFence>>,
    ) -> HolePunchStartOutcome {
        let _ = invocation_shutdown_rx;
        self.start_hole_punch_at_with_lock_policy(
            node_id,
            punch_at_ms,
            fresh_prediction,
            frozen_targets,
            false,
            publication_fence,
        )
        .await
    }

    /// Candidate work is polled cooperatively by the control-event loop. It
    /// must report connection-map contention to its bounded owner instead of
    /// queueing a lock waiter that can block an inline PeerUpdated commit.
    async fn start_hole_punch_at_for_candidate_work(
        &self,
        node_id: &str,
        punch_at_ms: Option<u64>,
        fresh_prediction: Option<FreshPredictionId>,
        frozen_targets: Option<Vec<SocketAddr>>,
    ) -> HolePunchStartOutcome {
        self.start_hole_punch_at_with_lock_policy(
            node_id,
            punch_at_ms,
            fresh_prediction,
            frozen_targets,
            true,
            None,
        )
        .await
    }

    async fn start_hole_punch_at_with_lock_policy(
        &self,
        node_id: &str,
        punch_at_ms: Option<u64>,
        fresh_prediction: Option<FreshPredictionId>,
        frozen_targets: Option<Vec<SocketAddr>>,
        non_queuing_peer_commit: bool,
        publication_fence: Option<Arc<control::CandidatePublicationFence>>,
    ) -> HolePunchStartOutcome {
        let Some(udp) = self.udp_transport.read().await.clone() else {
            debug!("UDP transport is not ready; skipping hole punch for {node_id}");
            return HolePunchStartOutcome::NotReady;
        };

        if !non_queuing_peer_commit && self.peers.get_connection(node_id).await.is_none() {
            debug!("No peer connection for {node_id}; skipping hole punch");
            return HolePunchStartOutcome::PeerMissing;
        }
        let observed_generation = self.peers.current_network_generation_sync();
        let observed_commit_seq = self.peers.direct_commit_seq_sync(node_id);

        if !non_queuing_peer_commit && self.peers.should_defer_relay_assisted_punch(node_id).await {
            debug!(
                "Skipping relay-assisted punch for {node_id}: healthy confirmed Direct path is active"
            );
            return HolePunchStartOutcome::HealthyDirect;
        }

        if self
            .leased_candidate_set()
            .await
            .is_none_or(|(candidates, _)| candidates.is_empty())
        {
            self.peers
                .record_direct_event(
                    node_id,
                    "punch_delayed_local_candidates_not_ready",
                    None,
                    Some(0),
                    None,
                    "delayed UDP punch until local candidates are ready",
                )
                .await;
            debug!("Local UDP candidates are not ready; delaying hole punch for {node_id}");
            return HolePunchStartOutcome::NotReady;
        }

        // The UDP supervisor publishes a provisional host-only snapshot as
        // soon as the socket binds. Do not start a synchronized punch from
        // that snapshot: the corresponding first offer may still be waiting
        // for the public/predicted candidates that the startup gather commits
        // a moment later. Relay-first signaling can establish the encrypted
        // session immediately; the initial candidate publication will start
        // the Direct punch once this readiness fence is open.
        if self
            .cached_candidate_snapshot()
            .await
            .is_some_and(|snapshot| !snapshot.initial_gather_complete)
        {
            self.peers
                .record_direct_event(
                    node_id,
                    "punch_delayed_initial_candidates_not_ready",
                    None,
                    None,
                    None,
                    "delayed synchronized UDP punch until the first full candidate snapshot was committed",
                )
                .await;
            debug!(
                "Initial UDP candidate snapshot is provisional; delaying hole punch for {node_id}"
            );
            return HolePunchStartOutcome::NotReady;
        }

        let begin_outcome = if non_queuing_peer_commit {
            self.peers.try_begin_hole_punch_if_current(
                node_id,
                observed_generation,
                observed_commit_seq,
            )
        } else if self
            .peers
            .begin_hole_punch_if_current(node_id, observed_generation, observed_commit_seq)
            .await
        {
            HolePunchStartOutcome::Started
        } else {
            HolePunchStartOutcome::Stale
        };
        match begin_outcome {
            HolePunchStartOutcome::Started => {}
            HolePunchStartOutcome::ContendedEpoch
            | HolePunchStartOutcome::ContendedConnections
            | HolePunchStartOutcome::PeerMissing
            | HolePunchStartOutcome::HealthyDirect => return begin_outcome,
            HolePunchStartOutcome::Stale => {
                self.peers
                    .record_direct_event(
                        node_id,
                        "hole_punch_start_skipped_stale_state",
                        None,
                        None,
                        None,
                        format!(
                            "state/generation/commit changed before punch start; observed_generation={observed_generation} observed_direct_commit_seq={observed_commit_seq:?}"
                        ),
                    )
                    .await;
                return HolePunchStartOutcome::Stale;
            }
            HolePunchStartOutcome::NotReady => unreachable!("begin never returns NotReady"),
        }

        let peer_id = node_id.to_string();
        let peers = self.peers.clone();
        let attempts = peers
            .recommended_punch_attempts(self.config.network.punch_attempts)
            .await;
        let signal = self.hole_punch_signal_context().await;
        spawn_hole_punch_task_with_lifecycle(
            udp,
            peers,
            self.punch_attempts.clone(),
            peer_id,
            Duration::from_millis(self.config.network.punch_interval_ms),
            attempts,
            punch_at_ms,
            signal,
            fresh_prediction,
            frozen_targets,
            None,
            publication_fence,
        )
        .await;
        HolePunchStartOutcome::Started
    }
}

/// Select the candidate payload for the relay-first handshake fast path.
///
/// A committed candidate snapshot is safe to signal immediately.  When no
/// snapshot exists, an already connected relay still permits an encrypted
/// WireGuard session to be established with an empty candidate list; later
/// candidate refreshes are a Direct-upgrade concern.  `None` means the caller
/// should wait briefly for the first candidate snapshot while relay selection
/// is still racing startup.
pub(crate) fn relay_first_candidate_shortcut(
    candidates: Vec<String>,
    candidate_sources: HashMap<String, String>,
    relay_available: bool,
) -> Option<(Vec<String>, HashMap<String, String>)> {
    if !candidates.is_empty() {
        Some((candidates, candidate_sources))
    } else if relay_available {
        Some((Vec::new(), HashMap::new()))
    } else {
        None
    }
}

#[cfg(test)]
include!("candidate_signal_handover_tests.rs");
