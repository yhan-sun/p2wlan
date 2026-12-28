use super::*;

mod decryption;
mod emit_index;
mod encryption;
mod kernel_owner;
mod overlay_credit;
pub(crate) use encryption::{
    DeferredEncryptionLog, EncryptedOutboundWithSource, OriginalEchoSessionGuard,
    OriginalEncryptionSource, PreparedEncryptionBuffer, SessionBoundEncryptionWithSource,
};
pub(crate) use kernel_owner::OriginalKernelTransportOwners;
#[cfg(any(target_os = "linux", all(unix, test)))]
pub(crate) use kernel_owner::{OriginalKernelEmitFailure, OriginalKernelTransportCurrent};
pub(crate) use overlay_credit::{OriginalOverlaySessionFailure, OriginalOverlaySessionGuard};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ResponderTokenDisposition {
    /// The exact cached answer may be re-staged after its receive-only slot
    /// expires without authenticated adoption.
    Restageable,
    /// This transaction was promoted, superseded, or explicitly rolled back.
    /// Replaying its cached keys could roll the peer back from a newer session.
    Terminal,
}

struct ResponderTokenState {
    disposition: ResponderTokenDisposition,
    expires_at: Instant,
}

struct TransportSessionSlot {
    session: TransportSession,
    token: Option<String>,
    awaiting_confirmation: bool,
    /// Local identity for this installed receive key. It is deliberately
    /// independent of the WireGuard receiver index and of the network
    /// generation: receiver indexes can overlap during rekey, while this
    /// process-local instance lets the inbound worker detect removal or
    /// replacement between decrypt and evidence processing.
    session_instance: u64,
    /// Original handshake authorization; generic/legacy key installs are unknown.
    /// Packet network generation remains a separate ingress-envelope property.
    authorized_peer_lifecycle: Option<PeerSessionGeneration>,
}

/// Owns the actual displaced slot; restoration never reconstructs its lifecycle
/// from a later PeerManager observation. Previous/pending cleanup keeps its policy.
pub(crate) struct SessionRollback {
    slot: TransportSessionSlot,
    peer_id: String,
    owner: Weak<Mutex<HashMap<String, PeerTransportSessions>>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SessionRollbackIdentityMismatch {
    PeerMismatch,
    OwnerMismatch,
}

/// Rejected restoration keeps ownership of the original slot for a valid retry.
pub(crate) struct SessionRollbackRejection {
    reason: SessionRollbackIdentityMismatch,
    rollback: Box<SessionRollback>,
}

impl std::fmt::Debug for SessionRollbackRejection {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SessionRollbackRejection")
            .field("reason", &self.reason)
            .finish_non_exhaustive()
    }
}

#[allow(dead_code)] // Qualified rollback has no production caller yet.
impl SessionRollbackRejection {
    pub(crate) fn reason(&self) -> SessionRollbackIdentityMismatch {
        self.reason
    }

    pub(crate) fn into_rollback(self) -> SessionRollback {
        *self.rollback
    }
}

impl TransportSessionSlot {
    fn new(
        session: TransportSession,
        token: Option<String>,
        session_instance: u64,
        authorized_peer_lifecycle: Option<PeerSessionGeneration>,
    ) -> Self {
        Self {
            session,
            token,
            awaiting_confirmation: false,
            session_instance,
            authorized_peer_lifecycle,
        }
    }
}

struct RetainedTransportSession {
    slot: TransportSessionSlot,
    expires_at: Instant,
}

struct PendingTransportSession {
    slot: TransportSessionSlot,
    expires_at: Instant,
    answer_committed: bool,
}

pub(super) struct PeerTransportSessions {
    active: Option<TransportSessionSlot>,
    previous: Option<RetainedTransportSession>,
    pending: HashMap<String, PendingTransportSession>,
    responder_token_states: HashMap<String, ResponderTokenState>,
}

impl PeerTransportSessions {
    fn new(active: TransportSessionSlot) -> Self {
        Self {
            active: Some(active),
            previous: None,
            pending: HashMap::new(),
            responder_token_states: HashMap::new(),
        }
    }

    fn pending_only(token: String, pending: PendingTransportSession) -> Self {
        Self {
            active: None,
            previous: None,
            pending: HashMap::from([(token, pending)]),
            responder_token_states: HashMap::new(),
        }
    }

    fn remember_responder_token(
        &mut self,
        token: impl Into<String>,
        disposition: ResponderTokenDisposition,
        now: Instant,
    ) {
        self.responder_token_states.insert(
            token.into(),
            ResponderTokenState {
                disposition,
                expires_at: now + RESPONDER_SESSION_REPLAY_GRACE,
            },
        );
    }

    fn clear_pending_as_terminal(&mut self, now: Instant) {
        let tokens = self.pending.keys().cloned().collect::<Vec<_>>();
        self.pending.clear();
        for token in tokens {
            self.remember_responder_token(token, ResponderTokenDisposition::Terminal, now);
        }
    }

    fn mark_all_responder_tokens_terminal(&mut self, now: Instant) {
        for state in self.responder_token_states.values_mut() {
            state.disposition = ResponderTokenDisposition::Terminal;
            state.expires_at = now + RESPONDER_SESSION_REPLAY_GRACE;
        }
    }

    fn install_with_overlap(&mut self, active: TransportSessionSlot, now: Instant) -> bool {
        let replaced_existing = self.active.is_some();
        if let Some(previous) = self.active.replace(active) {
            self.previous = Some(RetainedTransportSession {
                slot: previous,
                expires_at: now + PREVIOUS_SESSION_GRACE,
            });
        }
        // Installing an initiator answer selects one handshake outcome. Any
        // concurrent responder offers are crossing attempts and must not be
        // allowed to promote later under a different token.
        self.mark_all_responder_tokens_terminal(now);
        self.clear_pending_as_terminal(now);
        replaced_existing
    }

    fn prune_expired(&mut self, now: Instant) {
        if self.previous.as_ref().is_some_and(|previous| {
            previous.expires_at <= now || previous.slot.session.is_expired()
        }) {
            self.previous = None;
        }
        self.pending
            .retain(|_, pending| pending.expires_at > now && !pending.slot.session.is_expired());
        self.responder_token_states
            .retain(|_, state| state.expires_at > now);
    }

    fn promote_pending(&mut self, token: &str, now: Instant) -> bool {
        let Some(pending) = self.pending.remove(token) else {
            return false;
        };
        self.mark_all_responder_tokens_terminal(now);
        self.remember_responder_token(token, ResponderTokenDisposition::Terminal, now);
        if let Some(previous) = self.active.replace(pending.slot) {
            if !previous.session.is_expired() {
                self.previous = Some(RetainedTransportSession {
                    slot: previous,
                    expires_at: now + PREVIOUS_SESSION_GRACE,
                });
            }
        }
        // A peer can only adopt one responder answer at a time. Any other
        // bounded in-flight tokens are now obsolete and must not roll the
        // active session forward again if their delayed packets arrive.
        self.clear_pending_as_terminal(now);
        true
    }

    fn prepare_active(&mut self, now: Instant) {
        self.prune_expired(now);
    }

    fn status(&self) -> TransportSessionStatus {
        let active = self.active.as_ref();
        TransportSessionStatus {
            has_active: active.is_some(),
            needs_rekey: active.is_some_and(|active| active.session.needs_rekey()),
            expired: active.is_some_and(|active| active.session.is_expired()),
            expires_in: active.map(|active| active.session.expires_in()),
            has_pending_responder: !self.pending.is_empty(),
            active_session_instance: active.map(|active| active.session_instance),
            previous_session_instance: self
                .previous
                .as_ref()
                .map(|previous| previous.slot.session_instance),
            pending_responder_count: self.pending.len(),
        }
    }

    fn has_session_instance(&self, session_instance: u64) -> bool {
        self.active
            .as_ref()
            .is_some_and(|slot| slot.session_instance == session_instance)
            || self
                .previous
                .as_ref()
                .is_some_and(|previous| previous.slot.session_instance == session_instance)
            || self
                .pending
                .values()
                .any(|pending| pending.slot.session_instance == session_instance)
    }
}

impl WireGuardTransport {
    pub(crate) fn with_kernel_capture(
        mut self,
        runtime: crate::os_request_capture::KernelCaptureRuntime,
    ) -> Self {
        self.kernel_capture = Some(Arc::new(runtime));
        self
    }
    pub(crate) fn accepts_request_carriage(&self) -> bool {
        self.accepts_request_carriage
    }

    /// Select the original channel capacity before any worker or clone exists.
    /// Tracked envelopes can carry only observer metadata, without a request
    /// binding; enabling observations never mints delivery authority.
    pub(crate) fn new_for_daemon(
        track_requests: bool,
        capture: Option<Arc<crate::dataplane_resources::ResourceCapture>>,
    ) -> (Self, crate::request_carriage::RawOutboundReceiver) {
        let (mut transport, receiver) = Self::new_with_request_carriage();
        transport.accepts_request_carriage = track_requests || capture.is_some();
        if let Some(capture) = capture {
            transport.outbound_tx = transport.outbound_tx.with_resource_capture(capture.clone());
            transport.resource_capture = Some(capture);
        }
        (transport, receiver.into())
    }

    /// Create a transport adapter and a receiver for RAW routed outbound
    /// packets.  The network outbound worker consumes the receiver and is the
    /// only place that encrypts business packets (under the per-peer emit
    /// lock, holding it through the actual send).
    pub fn new() -> (Self, mpsc::Receiver<OutboundPacket>) {
        let (outbound_tx, outbound_rx) = mpsc::channel(1024);
        (
            Self::with_raw_outbound_sink(crate::request_carriage::RawOutboundSink::Legacy(
                outbound_tx,
            )),
            outbound_rx,
        )
    }

    pub(crate) fn new_with_request_carriage() -> (
        Self,
        mpsc::Receiver<crate::request_carriage::RawRequestDelivery>,
    ) {
        let (outbound_tx, outbound_rx) = mpsc::channel(1024);
        (
            Self::with_raw_outbound_sink(crate::request_carriage::RawOutboundSink::Tracked(
                outbound_tx,
            )),
            outbound_rx,
        )
    }

    #[cfg(test)]
    pub(crate) fn with_request_handoff_probe(
        mut self,
        probe: Arc<crate::request_carriage::test_probe::RequestHandoffArgumentProbe>,
    ) -> Self {
        self.request_handoff_probe = Some(probe);
        self
    }

    #[cfg(test)]
    pub(crate) fn observe_request_handoff_for_test(
        &self,
        packet: &crate::request_carriage::EncryptedRequestDelivery,
        point: crate::request_carriage::test_probe::HandoffArgumentPoint,
    ) {
        if let Some(probe) = self.request_handoff_probe.as_ref() {
            probe.observe(packet, self, point);
        }
    }

    fn with_raw_outbound_sink(outbound_tx: crate::request_carriage::RawOutboundSink) -> Self {
        Self {
            business_padding_16: false,
            resource_capture: None,
            #[cfg(test)]
            resource_queue_gate: None,
            #[cfg(test)]
            request_handoff_probe: None,
            #[cfg(test)]
            previous_overlay_observer: Arc::new(std::sync::Mutex::new(None)),
            rx_business_capture: None,
            kernel_capture: None,
            wg_evidence_owner: crate::business_evidence::WgEvidenceOwnerId::allocate(),
            sessions: Arc::new(Mutex::new(HashMap::new())),
            receiver_index_hints: Arc::new(std::sync::Mutex::new(HashMap::new())),
            last_global_prune: Arc::new(std::sync::Mutex::new(Instant::now())),
            next_session_instance: Arc::new(AtomicU64::new(1)),
            pending_outbound: Arc::new(Mutex::new(HashMap::new())),
            outbound_ingress_locks: Arc::new(Mutex::new(HashMap::new())),
            outbound_emit_locks: Arc::new(emit_gate::EmitRegistry::new()),
            promoted_responder_tokens: Arc::new(std::sync::Mutex::new(HashMap::new())),
            hedge_replay_counters: Arc::new(std::sync::Mutex::new(HashMap::new())),
            accepts_request_carriage: outbound_tx.is_tracked(),
            outbound_tx,
            outbound_loss_sink: Arc::new(std::sync::Mutex::new(None)),
            outbound_loss_context: Arc::new(std::sync::Mutex::new(None)),
        }
    }

    pub(crate) fn with_business_padding_16(mut self, enabled: bool) -> Self {
        self.business_padding_16 = enabled;
        self
    }

    pub(crate) fn business_padding_16_enabled(&self) -> bool {
        self.business_padding_16
    }

    pub(crate) fn business_padding_fits(&self, packet: &[u8], budget: usize) -> bool {
        self.business_padding_16_enabled()
            && p2pnet_wireguard::PreparedTransportBuffer::ip_padding_fits(packet, budget)
            && !super::wire::is_internal_control_packet(packet)
    }

    /// Install one aggregate observer before spawning the transport workers.
    #[allow(dead_code)]
    pub(crate) fn with_resource_capture(
        mut self,
        capture: Arc<crate::dataplane_resources::ResourceCapture>,
    ) -> std::result::Result<Self, crate::dataplane_resources::EnableError> {
        if self.resource_capture.is_some() {
            return Err(crate::dataplane_resources::EnableError::AlreadyEnabled);
        }
        if capture.is_finished() {
            return Err(crate::dataplane_resources::EnableError::CaptureFinished);
        }
        self.outbound_tx = self
            .outbound_tx
            .clone()
            .with_resource_capture(capture.clone());
        self.resource_capture = Some(capture);
        Ok(self)
    }

    #[allow(dead_code)]
    pub(crate) fn resource_capture(
        &self,
    ) -> Option<&Arc<crate::dataplane_resources::ResourceCapture>> {
        self.resource_capture.as_ref()
    }

    /// Opt in before cloning/spawning; historical RX facts never gate packets.
    #[allow(dead_code)]
    pub(crate) fn with_rx_business_capture(
        mut self,
        capture: Arc<crate::business_evidence::CaptureOwner>,
    ) -> std::result::Result<Self, crate::business_evidence::EnableError> {
        if self.rx_business_capture.is_some() {
            return Err(crate::business_evidence::EnableError::AlreadyEnabled);
        }
        self.rx_business_capture = Some(capture);
        Ok(self)
    }

    #[allow(dead_code)]
    pub(crate) fn wg_evidence_owner(&self) -> crate::business_evidence::WgEvidenceOwnerId {
        self.wg_evidence_owner
    }

    pub(in crate::transport) fn allocate_session_instance(&self) -> u64 {
        // Zero is reserved for “unset” in diagnostics. A wrapping process is
        // not expected, but skip zero if an extremely long-lived daemon ever
        // exhausts the counter.
        let instance = self.next_session_instance.fetch_add(1, Ordering::Relaxed);
        if instance == 0 {
            self.next_session_instance.fetch_add(1, Ordering::Relaxed)
        } else {
            instance
        }
    }

    /// Return `(retained, current)` for the exact session which authenticated
    /// an inbound datagram. This second lookup intentionally happens after the
    /// decrypt await: control-plane teardown may remove or replace the session
    /// while the datagram is waiting in the inbound worker. A retained
    /// previous key is acceptable only for delivery overlap, never as current
    /// path evidence.
    pub(in crate::transport) async fn session_instance_state(
        &self,
        peer_id: &str,
        session_instance: u64,
    ) -> (bool, bool) {
        let now = Instant::now();
        let mut sessions = self.sessions.lock().await;
        Self::session_instance_state_locked(&mut sessions, peer_id, session_instance, now)
    }

    pub(in crate::transport) fn session_instance_state_locked(
        sessions: &mut HashMap<String, PeerTransportSessions>,
        peer_id: &str,
        session_instance: u64,
        now: Instant,
    ) -> (bool, bool) {
        let Some(peer_sessions) = sessions.get_mut(peer_id) else {
            return (false, false);
        };
        peer_sessions.prune_expired(now);
        let retained = peer_sessions.has_session_instance(session_instance);
        let current = peer_sessions
            .active
            .as_ref()
            .is_some_and(|slot| slot.session_instance == session_instance)
            || peer_sessions
                .pending
                .values()
                .any(|pending| pending.slot.session_instance == session_instance);
        (retained, current)
    }

    /// Try-only form used after the per-peer emit fence has been acquired.
    /// Session lifecycle writers use the canonical `emit -> sessions` order,
    /// so waiting here would stall the serial inbound actor while it owns the
    /// emit guard. Contention is retryable on the next authenticated frame.
    pub(in crate::transport) fn try_session_instance_state(
        &self,
        peer_id: &str,
        session_instance: u64,
    ) -> Option<(bool, bool)> {
        let mut sessions = self.sessions.try_lock().ok()?;
        Some(Self::session_instance_state_locked(
            &mut sessions,
            peer_id,
            session_instance,
            Instant::now(),
        ))
    }

    /// Re-check a decrypted packet's session immediately before it is allowed
    /// to mutate path/evidence state.  The initial check in the inbound loop
    /// only protects the decrypt-to-dispatch boundary; relay-slot and UDP
    /// validation awaits can otherwise let a rekey/remove publish a new
    /// session in between.
    pub(in crate::transport) async fn session_instance_is_current(
        &self,
        peer_id: &str,
        session_instance: Option<u64>,
    ) -> bool {
        let Some(session_instance) = session_instance else {
            // Legacy standalone callers do not attach a process-local session
            // instance. Preserve their historical behavior; production
            // daemon packets always carry one.
            return true;
        };
        let emit_lock = self.outbound_emit_lock(peer_id).await;
        let Ok(_emit_guard) = emit_lock.try_lock() else {
            return false;
        };
        self.try_session_instance_state(peer_id, session_instance)
            .is_some_and(|(_, current)| current)
    }

    /// Acquire the per-peer emit guard and verify that a decrypted packet was
    /// authenticated by the currently published session. The guard remains
    /// held for the caller's evidence commit, so session replacement/removal
    /// cannot cross the check and the corresponding path-state mutation.
    pub(in crate::transport) async fn acquire_current_session_evidence_guard(
        &self,
        peer_id: &str,
        session_instance: Option<u64>,
    ) -> Option<OwnedEmitGuard> {
        match self
            .acquire_current_session_evidence_guard_outcome(peer_id, session_instance)
            .await
        {
            CurrentSessionEvidenceGuardOutcome::Current(guard) => Some(guard),
            CurrentSessionEvidenceGuardOutcome::Contended
            | CurrentSessionEvidenceGuardOutcome::Stale => None,
        }
    }

    pub(in crate::transport) async fn acquire_current_session_evidence_guard_outcome(
        &self,
        peer_id: &str,
        session_instance: Option<u64>,
    ) -> CurrentSessionEvidenceGuardOutcome {
        self.acquire_current_session_evidence_guard_observed(peer_id, session_instance)
            .await
            .0
    }

    // The detail label carries no authorization and never changes the outcome.
    pub(in crate::transport) async fn acquire_current_session_evidence_guard_observed(
        &self,
        peer_id: &str,
        session_instance: Option<u64>,
    ) -> (CurrentSessionEvidenceGuardOutcome, Option<&'static str>) {
        use CurrentSessionEvidenceGuardOutcome::{Contended, Current, Stale};
        let Some(session_instance) = session_instance else {
            return (Stale, None);
        };
        let emit_lock = self.outbound_emit_lock(peer_id).await;
        let Ok(emit_guard) = emit_lock.try_lock_owned() else {
            return (Contended, Some("peer_emit_guard"));
        };
        match self.try_session_instance_state(peer_id, session_instance) {
            Some((_, true)) => (Current(emit_guard), None),
            Some((_, false)) => (Stale, None),
            None => (Contended, Some("sessions_map")),
        }
    }

    /// A validation frame cannot be replayed after decryption consumed its
    /// WireGuard counter. Give simultaneous local control sends one bounded
    /// chance to release the emit fence instead of discarding the only ACK
    /// opportunity. Every retry checks the original instance, and no emit or
    /// session-map lock is held while waiting.
    pub(in crate::transport) async fn acquire_direct_validation_session_guard(
        &self,
        peer_id: &str,
        session_instance: Option<u64>,
    ) -> CurrentSessionEvidenceGuardOutcome {
        tokio::time::timeout(DIRECT_VALIDATION_EMIT_LOCK_TIMEOUT, async {
            loop {
                let outcome = self
                    .acquire_current_session_evidence_guard_outcome(peer_id, session_instance)
                    .await;
                if !matches!(outcome, CurrentSessionEvidenceGuardOutcome::Contended) {
                    return outcome;
                }
                tokio::time::sleep(Duration::from_millis(1)).await;
            }
        })
        .await
        .unwrap_or(CurrentSessionEvidenceGuardOutcome::Contended)
    }

    /// Install or replace an established transport session for a peer.
    pub async fn add_session(&self, peer_id: impl Into<String>, session: TransportSession) -> bool {
        self.install_active_session(peer_id, None, session).await
    }

    /// Install the initiator side of a completed handshake as the active
    /// outbound session while retaining the former receive key briefly.
    pub async fn install_active_session(
        &self,
        peer_id: impl Into<String>,
        token: Option<String>,
        session: TransportSession,
    ) -> bool {
        let peer_id = peer_id.into();
        let token_present = token.is_some();
        // Session replacement is a lifecycle boundary for the same counter
        // stream.  Wait for any in-flight business/control emission before
        // publishing the new active key; otherwise an old-key ciphertext can
        // be handed to the network after the new key is visible and become a
        // previous-session packet with no current-path evidence.
        let emit_lock = self.outbound_emit_lock(&peer_id).await;
        let emit_lock_started = Instant::now();
        let emit_guard = emit_lock.lock_owned().await;
        let replaced_existing = self
            .install_active_session_locked(&peer_id, token, session)
            .await;
        debug!(
            event = "wireguard_session_installed",
            peer_id = %peer_id,
            replaced_existing,
            token_present,
            emit_lock_wait_ms = emit_lock_started.elapsed().as_millis() as u64,
            "active WireGuard session published after the per-peer emit lock boundary"
        );
        drop(emit_guard);
        self.flush_pending_outbound_for_peer(&peer_id).await;
        replaced_existing
    }

    /// Publish an active session while the caller already owns the peer emit
    /// guard. Callers may compose this with the network-generation gate, but
    /// must acquire locks in the canonical order `emit -> generation ->
    /// sessions`.
    pub(crate) async fn install_active_session_locked(
        &self,
        peer_id: &str,
        token: Option<String>,
        session: TransportSession,
    ) -> bool {
        self.install_active_session_with_lifecycle_locked(peer_id, token, session, None)
            .await
    }

    /// The caller has already validated this original handshake lifecycle under
    /// its emit -> epoch boundary. This API does not observe current membership.
    pub(crate) async fn install_active_session_for_lifecycle_locked(
        &self,
        peer_id: &str,
        token: Option<String>,
        session: TransportSession,
        authorized_peer_lifecycle: PeerSessionGeneration,
    ) -> bool {
        self.install_active_session_with_lifecycle_locked(
            peer_id,
            token,
            session,
            Some(authorized_peer_lifecycle),
        )
        .await
    }

    async fn install_active_session_with_lifecycle_locked(
        &self,
        peer_id: &str,
        token: Option<String>,
        session: TransportSession,
        authorized_peer_lifecycle: Option<PeerSessionGeneration>,
    ) -> bool {
        let now = Instant::now();
        let session_instance = self.allocate_session_instance();
        let replaced_existing = {
            let mut sessions = self.sessions.lock().await;
            if let Some(existing) = sessions.get_mut(peer_id) {
                existing.prune_expired(now);
                existing.install_with_overlap(
                    TransportSessionSlot::new(
                        session,
                        token,
                        session_instance,
                        authorized_peer_lifecycle,
                    ),
                    now,
                )
            } else {
                sessions.insert(
                    peer_id.to_string(),
                    PeerTransportSessions::new(TransportSessionSlot::new(
                        session,
                        token,
                        session_instance,
                        authorized_peer_lifecycle,
                    )),
                );
                false
            }
        };
        debug!(
            event = "wireguard_session_install_locked",
            peer_id = %peer_id,
            session_instance,
            replaced_existing,
            "active WireGuard session published under the caller-owned emit boundary"
        );
        replaced_existing
    }

    /// Stage responder keys before publishing the answer.  Staged keys can
    /// decrypt the initiator's first new-session packet but never replace a
    /// usable active outbound key until that packet confirms peer adoption.
    pub async fn stage_responder_session(
        &self,
        peer_id: impl Into<String>,
        token: String,
        session: TransportSession,
    ) -> ResponderSessionStage {
        self.stage_responder_session_inner(peer_id.into(), token, session, false)
            .await
    }

    /// Re-stage the exact cached responder keys after a committed pending
    /// session expired without receiving adoption traffic. The cache lookup
    /// has already verified identical handshake bytes, so removing the
    /// replay marker and installing the same key is safe and lets a delayed
    /// initiator retry recover instead of waiting for cache eviction.
    pub async fn restage_cached_responder_session(
        &self,
        peer_id: impl Into<String>,
        token: String,
        session: TransportSession,
    ) -> ResponderSessionStage {
        self.stage_responder_session_inner(peer_id.into(), token, session, true)
            .await
    }

    /// Bind newly prepared responder keys to their original verified lifecycle.
    pub(crate) async fn stage_responder_session_for_lifecycle(
        &self,
        peer_id: impl Into<String>,
        token: String,
        session: TransportSession,
        authorized_peer_lifecycle: PeerSessionGeneration,
    ) -> ResponderSessionStage {
        self.stage_responder_session_with_lifecycle(
            peer_id.into(),
            token,
            session,
            false,
            Some(authorized_peer_lifecycle),
        )
        .await
    }

    /// The caller's existing cache has verified exact keys/fingerprint/lifecycle.
    pub(crate) async fn restage_cached_responder_session_for_lifecycle(
        &self,
        peer_id: impl Into<String>,
        token: String,
        session: TransportSession,
        authorized_peer_lifecycle: PeerSessionGeneration,
    ) -> ResponderSessionStage {
        self.stage_responder_session_with_lifecycle(
            peer_id.into(),
            token,
            session,
            true,
            Some(authorized_peer_lifecycle),
        )
        .await
    }

    pub(in crate::transport) async fn stage_responder_session_inner(
        &self,
        peer_id: String,
        token: String,
        session: TransportSession,
        allow_seen_restage: bool,
    ) -> ResponderSessionStage {
        self.stage_responder_session_with_lifecycle(
            peer_id,
            token,
            session,
            allow_seen_restage,
            None,
        )
        .await
    }

    async fn stage_responder_session_with_lifecycle(
        &self,
        peer_id: String,
        token: String,
        session: TransportSession,
        allow_seen_restage: bool,
        authorized_peer_lifecycle: Option<PeerSessionGeneration>,
    ) -> ResponderSessionStage {
        // Staging is a session-lifecycle mutation even though it does not
        // publish an outbound key yet. Serialize it with remove/flush/live
        // ingress so a late responder answer cannot recreate a pending
        // session after the peer was removed.
        let ingress_lock = self.outbound_ingress_lock(&peer_id).await;
        let _ingress_guard = ingress_lock.lock().await;
        let now = Instant::now();
        let session_instance = self.allocate_session_instance();
        let mut sessions = self.sessions.lock().await;
        if let Some(existing) = sessions.get_mut(&peer_id) {
            existing.prune_expired(now);
            let had_active = existing.active.is_some();
            if existing
                .active
                .as_ref()
                .and_then(|active| active.token.as_deref())
                == Some(token.as_str())
            {
                if existing.active.as_ref().is_some_and(|active| {
                    active.authorized_peer_lifecycle != authorized_peer_lifecycle
                }) {
                    return ResponderSessionStage::StaleDuplicate;
                }
                return ResponderSessionStage::ReplayableDuplicate { had_active };
            }
            if let Some(pending) = existing.pending.get_mut(&token) {
                // A replay may extend delivery, never re-authorize the old key.
                if pending.slot.authorized_peer_lifecycle != authorized_peer_lifecycle {
                    return ResponderSessionStage::StaleDuplicate;
                }
                // Give an exact cached-answer replay a fresh delivery window.
                // The cached key is still installed, so replaying the same
                // answer remains safe and can recover an ambiguous send.
                pending.expires_at = now + PENDING_RESPONDER_SESSION_GRACE;
                return ResponderSessionStage::ReplayableDuplicate { had_active };
            }
            let token_disposition = existing
                .responder_token_states
                .get(&token)
                .map(|state| state.disposition);
            if existing
                .previous
                .as_ref()
                .and_then(|previous| previous.slot.token.as_deref())
                == Some(token.as_str())
            {
                // Never replay an answer whose receive key is no longer the
                // active or staged responder session. Doing so can make the
                // initiator install a key that this responder has discarded.
                return ResponderSessionStage::StaleDuplicate;
            }
            if let Some(disposition) = token_disposition {
                if disposition == ResponderTokenDisposition::Terminal || !allow_seen_restage {
                    return ResponderSessionStage::StaleDuplicate;
                }
                if existing.pending.len() >= MAX_PENDING_RESPONDER_SESSIONS_PER_PEER {
                    return ResponderSessionStage::Busy;
                }
            }
            if existing.pending.len() >= MAX_PENDING_RESPONDER_SESSIONS_PER_PEER {
                return ResponderSessionStage::Busy;
            }
            let pending_session_instance = session_instance;
            existing.pending.insert(
                token.clone(),
                PendingTransportSession {
                    slot: TransportSessionSlot::new(
                        session,
                        Some(token.clone()),
                        pending_session_instance,
                        authorized_peer_lifecycle,
                    ),
                    expires_at: now + PENDING_RESPONDER_SESSION_GRACE,
                    answer_committed: false,
                },
            );
            existing.remember_responder_token(token, ResponderTokenDisposition::Restageable, now);
            ResponderSessionStage::Staged { had_active }
        } else {
            let mut peer_sessions = PeerTransportSessions::pending_only(
                token.clone(),
                PendingTransportSession {
                    slot: TransportSessionSlot::new(
                        session,
                        Some(token.clone()),
                        session_instance,
                        authorized_peer_lifecycle,
                    ),
                    expires_at: now + PENDING_RESPONDER_SESSION_GRACE,
                    answer_committed: false,
                },
            );
            peer_sessions.remember_responder_token(
                token,
                ResponderTokenDisposition::Restageable,
                now,
            );
            sessions.insert(peer_id, peer_sessions);
            ResponderSessionStage::Staged { had_active: false }
        }
    }

    /// Extend the receive-only responder window after the control-plane
    /// answer delivery attempt completes. Signaling latency must not consume
    /// the authenticated adoption window.
    pub async fn refresh_responder_session_grace(&self, peer_id: &str, token: &str) -> bool {
        let started = Instant::now();
        info!(
            event = "responder_session_grace_refresh_started",
            peer_id = %peer_id,
            "responder post-answer WireGuard grace refresh started"
        );
        let ingress_wait_started = Instant::now();
        let ingress_lock = self.outbound_ingress_lock(peer_id).await;
        let _ingress_guard = ingress_lock.lock().await;
        let ingress_wait_us = ingress_wait_started.elapsed().as_micros() as u64;
        info!(
            event = "responder_session_grace_outbound_ingress_acquired",
            peer_id = %peer_id,
            wait_us = ingress_wait_us,
            "responder post-answer outbound ingress lock acquired"
        );
        let sessions_wait_started = Instant::now();
        let mut sessions = self.sessions.lock().await;
        let sessions_wait_us = sessions_wait_started.elapsed().as_micros() as u64;
        let Some(existing) = sessions.get_mut(peer_id) else {
            info!(
                event = "responder_session_grace_refresh_finished",
                peer_id = %peer_id,
                outcome = "peer_missing",
                ingress_wait_us,
                sessions_wait_us,
                total_us = started.elapsed().as_micros() as u64,
                "responder post-answer WireGuard grace refresh finished"
            );
            return false;
        };
        let Some(pending) = existing.pending.get_mut(token) else {
            info!(
                event = "responder_session_grace_refresh_finished",
                peer_id = %peer_id,
                outcome = "pending_session_missing",
                ingress_wait_us,
                sessions_wait_us,
                total_us = started.elapsed().as_micros() as u64,
                "responder post-answer WireGuard grace refresh finished"
            );
            return false;
        };
        pending.expires_at = Instant::now() + PENDING_RESPONDER_SESSION_GRACE;
        info!(
            event = "responder_session_grace_refresh_finished",
            peer_id = %peer_id,
            outcome = "refreshed",
            ingress_wait_us,
            sessions_wait_us,
            total_us = started.elapsed().as_micros() as u64,
            "responder post-answer WireGuard grace refresh finished"
        );
        true
    }

    /// Mark a staged responder answer as durably published.  Initial
    /// handshakes have no old path to preserve and become active now; rekeys
    /// remain pending until authenticated new-session traffic arrives.
    pub async fn commit_responder_session(
        &self,
        peer_id: &str,
        token: &str,
    ) -> ResponderSessionCommit {
        let emit_lock = self.outbound_emit_lock(peer_id).await;
        let emit_guard = emit_lock.lock_owned().await;
        let result = self.commit_responder_session_locked(peer_id, token).await;
        let flush_pending = result == ResponderSessionCommit::ActivatedInitial;
        drop(emit_guard);
        if flush_pending {
            self.flush_pending_outbound_for_peer(peer_id).await;
        }
        result
    }

    /// Commit a staged responder session while the caller already owns the
    /// peer emit guard. This lets a handshake compose the operation with the
    /// network-generation gate without ever waiting for emit while holding
    /// that gate.
    pub(crate) async fn commit_responder_session_locked(
        &self,
        peer_id: &str,
        token: &str,
    ) -> ResponderSessionCommit {
        let mut sessions = self.sessions.lock().await;
        Self::commit_responder_session_in(&mut sessions, peer_id, token, Instant::now())
    }

    /// Try-only responder commit used while the handshake owns both the peer
    /// emit fence and the network epoch. A busy session actor is a typed retry
    /// outcome; it must never become an `emit -> epoch -> sessions` waiter.
    pub(crate) fn try_commit_responder_session_locked(
        &self,
        peer_id: &str,
        token: &str,
    ) -> Option<ResponderSessionCommit> {
        let mut sessions = self.sessions.try_lock().ok()?;
        Some(Self::commit_responder_session_in(
            &mut sessions,
            peer_id,
            token,
            Instant::now(),
        ))
    }

    pub(in crate::transport) fn commit_responder_session_in(
        sessions: &mut HashMap<String, PeerTransportSessions>,
        peer_id: &str,
        token: &str,
        now: Instant,
    ) -> ResponderSessionCommit {
        let Some(existing) = sessions.get_mut(peer_id) else {
            return ResponderSessionCommit::Missing;
        };
        existing.prune_expired(now);
        if existing
            .active
            .as_ref()
            .and_then(|active| active.token.as_deref())
            == Some(token)
        {
            ResponderSessionCommit::AlreadyPromoted
        } else if let Some(pending) = existing.pending.get_mut(token) {
            let activate_initial = existing.active.is_none();
            pending.answer_committed = true;
            if activate_initial {
                pending.slot.awaiting_confirmation = true;
            }
            existing.remember_responder_token(token, ResponderTokenDisposition::Restageable, now);
            if activate_initial {
                existing.promote_pending(token, now);
                ResponderSessionCommit::ActivatedInitial
            } else {
                ResponderSessionCommit::PendingConfirmation
            }
        } else {
            ResponderSessionCommit::Missing
        }
    }

    /// Discard an unpublished responder session. Returns false when the token
    /// was already promoted by authenticated traffic, which proves the answer
    /// reached the peer despite a control-plane response error.
    pub async fn discard_responder_session(&self, peer_id: &str, token: &str) -> bool {
        let ingress_lock = self.outbound_ingress_lock(peer_id).await;
        let _ingress_guard = ingress_lock.lock().await;
        let mut sessions = self.sessions.lock().await;
        let Some(existing) = sessions.get_mut(peer_id) else {
            return true;
        };
        if existing
            .active
            .as_ref()
            .and_then(|active| active.token.as_deref())
            == Some(token)
        {
            return false;
        }
        existing.pending.remove(token);
        existing.remember_responder_token(
            token,
            ResponderTokenDisposition::Terminal,
            Instant::now(),
        );
        true
    }

    /// Confirm a responder session from an authenticated Probe-v2 packet.
    /// Probe authentication is bound to the same handshake token and therefore
    /// proves that the peer received and adopted the corresponding WireGuard
    /// answer. Promote WireGuard first; the UDP layer then promotes Probe-v2.
    #[cfg(test)]
    pub async fn confirm_responder_session(
        &self,
        peer_id: &str,
        token: &str,
    ) -> ResponderSessionConfirmation {
        let emit_guard = self.acquire_outbound_emit_guard(peer_id).await;
        self.confirm_responder_session_with_emit_guard(peer_id, token, &emit_guard)
            .await
    }

    /// Confirm a responder session while the caller already owns the peer's
    /// counter-ordering guard. Cross-layer UDP adoption uses this form so its
    /// lock order stays `emit -> adoption -> epoch -> sessions`; acquiring
    /// emit after the global epoch gate would invert the outbound data path.
    pub(crate) async fn confirm_responder_session_with_emit_guard(
        &self,
        peer_id: &str,
        token: &str,
        _emit_guard: &tokio::sync::OwnedMutexGuard<()>,
    ) -> ResponderSessionConfirmation {
        let now = Instant::now();
        let (result, flush_pending) = {
            let mut sessions = self.sessions.lock().await;
            let Some(existing) = sessions.get_mut(peer_id) else {
                return ResponderSessionConfirmation::Missing;
            };
            // The caller has already authenticated a Probe-v2 packet under
            // this exact token's pending key. Treat that proof as authoritative
            // even at the TTL boundary; pruning first would discard the WG key
            // a few microseconds before the matching transaction can commit.
            let active_matches = existing
                .active
                .as_ref()
                .is_some_and(|active| active.token.as_deref() == Some(token));
            if active_matches {
                if existing
                    .active
                    .as_ref()
                    .is_some_and(|active| active.session.is_expired())
                {
                    (ResponderSessionConfirmation::Expired, false)
                } else {
                    if let Some(active) = existing.active.as_mut() {
                        active.awaiting_confirmation = false;
                    }
                    (ResponderSessionConfirmation::AlreadyActive, false)
                }
            } else if existing
                .pending
                .get(token)
                .is_some_and(|pending| pending.slot.session.is_expired())
            {
                existing.pending.remove(token);
                existing.remember_responder_token(
                    token,
                    ResponderTokenDisposition::Restageable,
                    now,
                );
                (ResponderSessionConfirmation::Expired, false)
            } else if existing.pending.contains_key(token) {
                existing.promote_pending(token, now);
                (ResponderSessionConfirmation::Promoted, true)
            } else {
                existing.prune_expired(now);
                (ResponderSessionConfirmation::Missing, false)
            }
        };
        if flush_pending {
            // Probe-v2 still has to commit the matching key before the caller
            // can ACK or learn Direct. Do not make that cross-layer commit
            // wait behind queued user traffic or a slow network egress retry.
            let transport = self.clone();
            let peer_id = peer_id.to_string();
            tokio::spawn(async move {
                transport.flush_pending_outbound_for_peer(&peer_id).await;
            });
        }
        if matches!(
            result,
            ResponderSessionConfirmation::Promoted | ResponderSessionConfirmation::AlreadyActive
        ) {
            self.remember_promoted_responder_token(peer_id, token.to_string());
        }
        result
    }

    pub(in crate::transport) fn remember_promoted_responder_token(
        &self,
        peer_id: &str,
        token: String,
    ) {
        const MAX_PENDING_CONFIRMATIONS: usize = 8;
        let now = Instant::now();
        let mut promoted = self
            .promoted_responder_tokens
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let queue = promoted.entry(peer_id.to_string()).or_default();
        queue.retain(|item| item.expires_at > now);
        if queue.iter().any(|item| item.token == token) {
            return;
        }
        while queue.len() >= MAX_PENDING_CONFIRMATIONS {
            queue.pop_front();
        }
        queue.push_back(PromotedResponderToken {
            token,
            expires_at: now + RESPONDER_SESSION_REPLAY_GRACE,
        });
    }

    pub(in crate::transport) fn pending_promoted_responder_tokens(
        &self,
        peer_id: &str,
    ) -> Vec<String> {
        let now = Instant::now();
        let mut promoted = self
            .promoted_responder_tokens
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(queue) = promoted.get_mut(peer_id) else {
            return Vec::new();
        };
        queue.retain(|item| item.expires_at > now);
        let tokens = queue
            .iter()
            .map(|item| item.token.clone())
            .collect::<Vec<_>>();
        if tokens.is_empty() {
            promoted.remove(peer_id);
        }
        tokens
    }

    pub(crate) fn acknowledge_promoted_responder_token(&self, peer_id: &str, token: &str) {
        let mut promoted = self
            .promoted_responder_tokens
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(queue) = promoted.get_mut(peer_id) {
            queue.retain(|item| item.token != token);
            if queue.is_empty() {
                promoted.remove(peer_id);
            }
        }
    }

    /// Legacy replacement returns only a key, deliberately without authorization.
    pub async fn replace_session(
        &self,
        peer_id: impl Into<String>,
        session: TransportSession,
    ) -> Option<TransportSession> {
        self.replace_session_with_lifecycle(peer_id.into(), session, None)
            .await
            .map(|previous| previous.slot.session)
    }

    /// Transactional companion for callers with original handshake authorization.
    /// The returned opaque value owns the old key and all its slot metadata.
    #[allow(dead_code)] // No production rollback caller yet; legacy API stays intact.
    pub(crate) async fn replace_session_for_lifecycle(
        &self,
        peer_id: impl Into<String>,
        session: TransportSession,
        authorized_peer_lifecycle: PeerSessionGeneration,
    ) -> Option<SessionRollback> {
        self.replace_session_with_lifecycle(
            peer_id.into(),
            session,
            Some(authorized_peer_lifecycle),
        )
        .await
    }

    async fn replace_session_with_lifecycle(
        &self,
        peer_id: String,
        session: TransportSession,
        authorized_peer_lifecycle: Option<PeerSessionGeneration>,
    ) -> Option<SessionRollback> {
        let emit_lock = self.outbound_emit_lock(&peer_id).await;
        let _emit_guard = emit_lock.lock().await;
        let now = Instant::now();
        let mut sessions = self.sessions.lock().await;
        if let Some(existing) = sessions.get_mut(&peer_id) {
            existing.previous = None;
            existing.mark_all_responder_tokens_terminal(now);
            existing.clear_pending_as_terminal(now);
            existing
                .active
                .replace(TransportSessionSlot::new(
                    session,
                    None,
                    self.allocate_session_instance(),
                    authorized_peer_lifecycle,
                ))
                .map(|slot| SessionRollback {
                    slot,
                    peer_id: peer_id.clone(),
                    owner: Arc::downgrade(&self.sessions),
                })
        } else {
            sessions.insert(
                peer_id,
                PeerTransportSessions::new(TransportSessionSlot::new(
                    session,
                    None,
                    self.allocate_session_instance(),
                    authorized_peer_lifecycle,
                )),
            );
            None
        }
    }

    /// Legacy raw-key restoration remains unqualified; no current-lifecycle lookup.
    pub async fn restore_session(&self, peer_id: &str, previous: Option<TransportSession>) {
        self.restore_session_slot(
            peer_id,
            previous.map(|session| TransportSessionSlot::new(session, None, 0, None)),
        )
        .await;
    }

    /// Restore only to the original peer and actual session-map owner. Identity
    /// rejection precedes every lock/mutation and returns the untouched token.
    /// A valid restore keeps original authorization and allocates a fresh instance.
    #[allow(dead_code)]
    pub(crate) async fn restore_session_rollback(
        &self,
        peer_id: &str,
        previous: Option<SessionRollback>,
    ) -> std::result::Result<(), SessionRollbackRejection> {
        let previous = match previous {
            Some(previous) => {
                let reason = if previous.peer_id != peer_id {
                    Some(SessionRollbackIdentityMismatch::PeerMismatch)
                } else if !Weak::ptr_eq(&previous.owner, &Arc::downgrade(&self.sessions)) {
                    Some(SessionRollbackIdentityMismatch::OwnerMismatch)
                } else {
                    None
                };
                if let Some(reason) = reason {
                    return Err(SessionRollbackRejection {
                        reason,
                        rollback: Box::new(previous),
                    });
                }
                Some(previous.slot)
            }
            None => None,
        };
        self.restore_session_slot(peer_id, previous).await;
        Ok(())
    }

    async fn restore_session_slot(&self, peer_id: &str, previous: Option<TransportSessionSlot>) {
        let emit_lock = self.outbound_emit_lock(peer_id).await;
        let _emit_guard = emit_lock.lock().await;
        let restored_previous = previous.is_some();
        let mut sessions = self.sessions.lock().await;
        if let Some(mut previous) = previous {
            previous.session_instance = self.allocate_session_instance();
            sessions.insert(peer_id.to_string(), PeerTransportSessions::new(previous));
        } else {
            sessions.remove(peer_id);
        }
        drop(sessions);
        drop(_emit_guard);
        drop(emit_lock);
        if restored_previous {
            self.flush_pending_outbound_for_peer(peer_id).await;
        } else {
            self.remove_idle_outbound_emit_lock(peer_id).await;
        }
    }

    /// Remove a peer session with a structured lifecycle cause.
    pub async fn remove_session_with_reason(
        &self,
        peer_id: &str,
        reason: &'static str,
        caller: &'static str,
    ) {
        // A session flush may already have removed its queue and be forwarding
        // raw packets. Wait for that per-peer ingress turn before clearing the
        // session/backlog, so a live packet cannot be inserted behind a
        // removal and later resurrect an obsolete session queue.
        let ingress_lock = self.outbound_ingress_lock(peer_id).await;
        let _ingress_guard = ingress_lock.lock().await;
        // Keep active-session removal and the legacy pending queue removal
        // behind the same per-peer emit lock used by encryption.  A packet
        // that already owns the lock is allowed to finish; after this point
        // no old-key packet can be created or handed to a transport.
        let emit_lock = self.outbound_emit_lock(peer_id).await;
        let emit_lock_started = Instant::now();
        let _emit_guard = emit_lock.lock().await;
        let removed_session = self.sessions.lock().await.remove(peer_id).is_some();
        let removed = self.pending_outbound.lock().await.remove(peer_id);
        let removed_queue_packets = removed.as_ref().map_or(0, |queue| queue.len());
        let removed_queue_bytes = removed.as_ref().map_or(0, |queue| {
            queue
                .iter()
                .map(|item| item.packet.packet.len())
                .sum::<usize>()
        });
        info!(
            event = "wireguard_session_removed",
            peer_id = %peer_id,
            reason,
            caller,
            removed_session,
            removed_queue_packets,
            removed_queue_bytes,
            emit_lock_wait_ms = emit_lock_started.elapsed().as_millis() as u64,
            "WireGuard session and legacy session backlog were removed at one per-peer lifecycle boundary"
        );
        drop(_emit_guard);
        drop(emit_lock);
        if let Some(queue) = removed {
            let bytes = queue
                .iter()
                .map(|item| item.packet.packet.len())
                .sum::<usize>();
            self.record_outbound_drop(REASON_SESSION_QUEUE_REMOVED, queue.len(), bytes)
                .await;
            self.record_outbound_queue_event(
                "drop",
                peer_id,
                REASON_SESSION_QUEUE_REMOVED,
                queue.len(),
                bytes,
            )
            .await;
        }
        self.promoted_responder_tokens
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(peer_id);
        self.remove_idle_outbound_emit_lock(peer_id).await;
    }

    /// Compatibility wrapper for tests and legacy callers. Production
    /// lifecycle boundaries should use `remove_session_with_reason` so a
    /// session disappearance can be correlated with the caller that caused it.
    pub async fn remove_session(&self, peer_id: &str) {
        self.remove_session_with_reason(peer_id, "unspecified", "legacy_callsite")
            .await;
    }

    /// The caller uses the same emit fence through the physical write.
    pub(crate) async fn current_send_instance(&self, peer_id: &str) -> Option<u64> {
        let sessions = self.sessions.lock().await;
        let active = sessions.get(peer_id)?.active.as_ref()?;
        (!active.session.is_expired()).then_some(active.session_instance)
    }

    pub(crate) fn queue_tuning_record(
        &self,
        peer_id: &str,
        dst_ip: &str,
        room_authorization: Option<crate::rooms::RoomSendPermit>,
        key: crate::transport_tuning::SessionKey,
        mut record: Vec<u8>,
    ) -> bool {
        crate::transport_tuning::stamp(&mut record, key);
        self.outbound_tx
            .try_send(OutboundPacket {
                room_authorization,
                peer_id: peer_id.to_owned(),
                dst_ip: dst_ip.to_owned(),
                packet: record,
                trace: None,
            })
            .is_ok()
    }

    /// Return whether a peer has an encrypting session.
    pub async fn has_session(&self, peer_id: &str) -> bool {
        self.session_status(peer_id).await.has_active
    }

    /// Return one consistent active/pending snapshot under a single lock.
    pub async fn session_status(&self, peer_id: &str) -> TransportSessionStatus {
        let now = Instant::now();
        let (status, remove_idle_emit_lock) = {
            let mut sessions = self.sessions.lock().await;
            let Some(existing) = sessions.get_mut(peer_id) else {
                drop(sessions);
                self.remove_idle_outbound_emit_lock(peer_id).await;
                return TransportSessionStatus::default();
            };
            existing.prepare_active(now);
            let status = existing.status();
            let remove_empty = !status.has_active
                && !status.has_pending_responder
                && existing.previous.is_none()
                && existing.responder_token_states.is_empty();
            if remove_empty {
                sessions.remove(peer_id);
            }
            (status, remove_empty)
        };
        if remove_idle_emit_lock {
            self.remove_idle_outbound_emit_lock(peer_id).await;
        }
        status
    }

    /// Read the active/pending session state without joining the session
    /// mutex wait queue. Handshake publication calls this while it owns the
    /// per-peer emit fence; returning `None` lets the exact prepared
    /// transaction retry after releasing that fence instead of creating an
    /// `emit -> sessions` wait edge.
    pub(crate) fn try_session_status(&self, peer_id: &str) -> Option<TransportSessionStatus> {
        let now = Instant::now();
        let mut sessions = self.sessions.try_lock().ok()?;
        let Some(existing) = sessions.get_mut(peer_id) else {
            return Some(TransportSessionStatus::default());
        };
        existing.prepare_active(now);
        Some(existing.status())
    }

    /// Return whether a peer's session needs rekey.
    pub async fn session_needs_rekey(&self, peer_id: &str) -> bool {
        self.session_status(peer_id).await.needs_rekey
    }

    /// Return whether a peer's session has expired (reject threshold exceeded).
    pub async fn session_is_expired(&self, peer_id: &str) -> bool {
        self.session_status(peer_id).await.expired
    }
}
#[cfg(test)]
impl WireGuardTransport {
    /// Hold the actual registry without exposing its private session entries.
    /// Admission tests use this guard to distinguish per-peer session waits
    /// from waits that still occupy the shared outbound actor.
    pub(crate) async fn hold_session_registry_for_test(&self) -> impl Drop + '_ {
        self.sessions.lock().await
    }

    pub(crate) fn with_resource_queue_gate_for_test(
        mut self,
        gate: Arc<ResourceQueueTestGate>,
    ) -> Self {
        self.resource_queue_gate = Some(gate);
        self
    }

    pub(crate) async fn pause_resource_queue_for_test(&self) {
        if let Some(gate) = self.resource_queue_gate.as_ref() {
            gate.pause_once().await;
        }
    }

    pub(crate) fn observe_resource_queue_task_for_test(&self, task: tokio::task::AbortHandle) {
        if let Some(gate) = self.resource_queue_gate.as_ref() {
            gate.observe_task(task);
        }
    }

    pub(crate) async fn pause_worker_loss_for_test(
        &self,
        point: super::WorkerLossPoint,
        deadline: Option<Instant>,
    ) {
        if let Some(gate) = self.resource_queue_gate.as_ref() {
            gate.pause_worker_loss(point, deadline).await;
        }
    }

    pub(crate) async fn observe_worker_loss_for_test(
        &self,
        observed: super::WorkerLossObservation,
    ) {
        if let Some(gate) = self.resource_queue_gate.as_ref() {
            gate.observe_loss(observed).await;
        }
    }

    pub(crate) fn abort_worker_loss_children_for_test(&self) -> bool {
        self.resource_queue_gate
            .as_ref()
            .is_some_and(|gate| gate.children_abort_requested())
    }

    pub(crate) fn observe_worker_loss_join_for_test(&self, id: tokio::task::Id) {
        if let Some(gate) = self.resource_queue_gate.as_ref() {
            gate.note_joined(id);
        }
    }

    pub(super) async fn expire_pending_responder_for_test(&self, peer_id: &str, token: &str) {
        let mut sessions = self.sessions.lock().await;
        sessions
            .get_mut(peer_id)
            .unwrap()
            .pending
            .get_mut(token)
            .unwrap()
            .expires_at = Instant::now();
    }
    pub(super) async fn expire_previous_session_for_test(&self, peer_id: &str) {
        let mut sessions = self.sessions.lock().await;
        sessions
            .get_mut(peer_id)
            .unwrap()
            .previous
            .as_mut()
            .unwrap()
            .expires_at = Instant::now();
    }
    pub(super) async fn last_pending_responder_token_for_test(&self, peer_id: &str) -> String {
        self.sessions
            .lock()
            .await
            .get(peer_id)
            .unwrap()
            .pending
            .keys()
            .last()
            .unwrap()
            .clone()
    }
    pub(super) async fn active_responder_token_for_test(&self, peer_id: &str) -> Option<String> {
        self.sessions
            .lock()
            .await
            .get(peer_id)
            .unwrap()
            .active
            .as_ref()
            .and_then(|slot| slot.token.clone())
    }
}
