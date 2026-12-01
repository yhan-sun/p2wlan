use super::*;
use crate::dataplane_resources::{VecOperation, VecSite};

impl WireGuardTransport {
    /// Stable active keys can decrypt directly over the UDP read allocation.
    /// A failed tag check leaves the wire bytes untouched for the regular
    /// pending/previous-key and replay-attribution path.
    pub(in crate::transport) fn open_stable_pooled(
        &self,
        buffer: &mut Option<p2pnet_crypto::packet_buf::PacketBuf>,
        expected_peer: Option<&str>,
        peers: &PeerManager,
        generation: u64,
    ) -> Option<DecryptedInboundWithSource> {
        let storage = buffer.as_mut()?;
        let receiver_index = wire::wire_receiver_index(storage.bytes())?;
        let mut sessions = self.sessions.try_lock().ok()?;
        let (peer_id, slot) = sessions.iter_mut().find_map(|(id, sessions)| {
            let slot = sessions.active.as_mut()?;
            (expected_peer.is_none_or(|peer| peer == id)
                && slot.session.our_index() == receiver_index)
                .then_some((id, slot))
        })?;
        let instance = slot.session_instance;
        let key = crate::transport_tuning::SessionKey {
            generation,
            instance,
        };
        if slot.awaiting_confirmation
            || peers
                .tuning()
                .needs_wire_copy(peer_id, key, peers.transport_config())
        {
            return None;
        }
        slot.session.open_packet(storage).ok()?;
        peers
            .tuning()
            .pooled_rx_packets
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let source = self.original_session_source(
            peer_id,
            instance,
            OriginalSessionRole::Active,
            slot.authorized_peer_lifecycle,
        );
        Some(DecryptedInboundWithSource {
            packet: crate::dataplane_resources::RxOwned::from(InboundPacket {
                authenticated_ingress: None,
                peer_id: peer_id.clone(),
                packet: Vec::new(),
                session_instance: Some(instance),
                from_previous_session: false,
                trace: None,
            })
            .with_pool(buffer.take()),
            source,
        })
    }

    /// Decrypt one inbound WireGuard transport packet.
    pub async fn decrypt_inbound(&self, wire_bytes: &[u8]) -> Result<Option<InboundPacket>> {
        self.decrypt_inbound_classified(wire_bytes)
            .await
            .map_err(|error| DaemonError::Peer(error.to_string()))
    }

    pub(in crate::transport) async fn decrypt_inbound_classified(
        &self,
        wire_bytes: &[u8],
    ) -> std::result::Result<Option<InboundPacket>, InboundDecryptError> {
        self.decrypt_inbound_with_source(wire_bytes)
            .await
            .map(|inbound| inbound.map(|inbound| inbound.packet.into_unobserved()))
    }

    pub(in crate::transport) async fn decrypt_inbound_with_source(
        &self,
        wire_bytes: &[u8],
    ) -> std::result::Result<Option<DecryptedInboundWithSource>, InboundDecryptError> {
        self.decrypt_inbound_for_peer(wire_bytes, None).await
    }

    pub(in crate::transport) async fn decrypt_inbound_for_peer(
        &self,
        wire_bytes: &[u8],
        expected_peer: Option<&str>,
    ) -> std::result::Result<Option<DecryptedInboundWithSource>, InboundDecryptError> {
        let permitted = |(peer_id, _): &(&String, &mut PeerTransportSessions)| {
            expected_peer.is_none_or(|expected| expected == peer_id.as_str())
        };
        let msg = MessageTransport::from_bytes(wire_bytes).map_err(InboundDecryptError::Parse)?;
        if let Some(capture) = self.resource_capture() {
            capture.observe_vec(
                VecSite::RxParsedPayloadCopy,
                VecOperation::SliceCopy,
                Some(msg.encrypted_payload.len()),
                &msg.encrypted_payload,
            );
        }
        let msg = crate::dataplane_resources::RxOwned::observe(
            msg,
            self.resource_capture(),
            crate::dataplane_resources::ResidencyStage::RxParsedPayload,
        );
        let receiver_index = msg.receiver_index;
        let hint_peer = self
            .receiver_index_hints
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&receiver_index)
            .cloned();

        let mut sessions = self.sessions.lock().await;
        let now = Instant::now();

        let mut first_decrypt_error = None;
        // Peers whose session produced a replay-classified decrypt failure.
        // The same WireGuard ciphertext is legitimately delivered twice during
        // the Direct trial window (once per Direct path, once per relay hedge);
        // WireGuard's replay protection then rejects the second copy.  These
        // duplicates are counted and logged rate-limited instead of emitting a
        // warning storm, and they never touch path state.
        let mut replay_attributed_sessions: Vec<(String, u64)> = Vec::new();

        // Prefer the active session if an extremely unlikely receiver-index
        // collision occurs. Successfully receiving the new key confirms the
        // peer has completed the rekey, so the prior key can be retired early.
        let mut confirmed_active = None;
        if let Some(ref peer_id) = hint_peer {
            if expected_peer.is_none_or(|expected| expected == peer_id.as_str()) {
                if let Some(peer_sessions) = sessions.get_mut(peer_id) {
                    peer_sessions.prune_expired(now);
                    confirmed_active = self.try_decrypt_active_slot(
                        peer_id,
                        peer_sessions,
                        receiver_index,
                        &msg,
                        false,
                        &mut replay_attributed_sessions,
                        &mut first_decrypt_error,
                    );
                }
            }
        }

        if confirmed_active.is_some() {
            if self.take_global_prune_turn(now) {
                for (peer_id, peer_sessions) in sessions.iter_mut() {
                    if hint_peer.as_deref() != Some(peer_id.as_str()) {
                        peer_sessions.prune_expired(now);
                    }
                }
            }
        } else {
            for peer_sessions in sessions.values_mut() {
                peer_sessions.prune_expired(now);
            }
            for (peer_id, peer_sessions) in sessions.iter_mut().filter(permitted) {
                if let Some(hit) = self.try_decrypt_active_slot(
                    peer_id,
                    peer_sessions,
                    receiver_index,
                    &msg,
                    true,
                    &mut replay_attributed_sessions,
                    &mut first_decrypt_error,
                ) {
                    confirmed_active = Some(hit);
                    break;
                }
            }
            if let Some(ref hit) = confirmed_active {
                self.record_receiver_index_hint(receiver_index, &hit.peer_id);
            }
        }
        if let Some(hit) = confirmed_active {
            drop(sessions);
            if let Some(token) = hit.token {
                self.remember_promoted_responder_token(&hit.peer_id, token);
            }
            return Ok(Some(DecryptedInboundWithSource {
                packet: hit.packet.map(|packet| InboundPacket {
                    authenticated_ingress: None,
                    peer_id: hit.peer_id,
                    packet,
                    session_instance: Some(hit.session_instance),
                    from_previous_session: false,
                    trace: None,
                }),
                source: hit.source,
            }));
        }

        // A responder stages the new receive key before publishing its answer.
        // The first authenticated packet under that key is the peer's commit
        // acknowledgement and atomically promotes it for outbound traffic.
        let mut promoted = None;
        'pending_sessions: for (peer_id, peer_sessions) in sessions.iter_mut().filter(permitted) {
            for (pending_token, pending) in &mut peer_sessions.pending {
                if pending.slot.session.our_index() != receiver_index {
                    continue;
                }
                match pending.slot.session.decrypt(&msg) {
                    Ok(packet) => {
                        if let Some(capture) = self.resource_capture() {
                            capture.observe_vec(
                                VecSite::RxAuthenticatedPlaintext,
                                VecOperation::CryptoOutput,
                                None,
                                &packet,
                            );
                        }
                        let packet = crate::dataplane_resources::RxOwned::observe(
                            packet,
                            self.resource_capture(),
                            crate::dataplane_resources::ResidencyStage::RxAuthenticatedPlaintext,
                        );
                        let source = self.original_session_source(
                            peer_id,
                            pending.slot.session_instance,
                            OriginalSessionRole::Pending,
                            pending.slot.authorized_peer_lifecycle,
                        );
                        promoted = Some((
                            peer_id.clone(),
                            packet,
                            pending_token.clone(),
                            pending.slot.session_instance,
                            source,
                        ));
                        break 'pending_sessions;
                    }
                    Err(error) => {
                        if is_replay_decrypt_error(&error)
                            && !replay_attributed_sessions
                                .contains(&(peer_id.clone(), pending.slot.session_instance))
                        {
                            replay_attributed_sessions
                                .push((peer_id.clone(), pending.slot.session_instance));
                        }
                        first_decrypt_error.get_or_insert(error);
                    }
                }
            }
        }
        if let Some((peer_id, packet, token, session_instance, source)) = promoted {
            drop(sessions);
            // The first packet under a staged responder key promotes that key
            // to active.  Do not perform that replacement while only the
            // sessions mutex is held: an outbound packet for the old active
            // key may already own the per-peer emit lock.  Recheck the exact
            // session instance after acquiring the lock; a concurrent
            // remove/replace is then a terminal stale packet rather than an
            // old-key packet published after the new key.
            let emit_lock = self.outbound_emit_lock(&peer_id).await;
            let _emit_guard = emit_lock.lock().await;
            let (promoted_now, still_retained) = {
                let mut sessions = self.sessions.lock().await;
                match sessions.get_mut(&peer_id) {
                    None => (false, false),
                    Some(existing) => {
                        // The key can expire while the outbound ordering lock is held.
                        // Revalidate its lifetime with the sessions lock reacquired.
                        let promotion_time = Instant::now();
                        existing.prune_expired(promotion_time);
                        if existing.pending.get(&token).is_some_and(|pending| {
                            pending.slot.session_instance == session_instance
                        }) {
                            let promoted = existing.promote_pending(&token, promotion_time);
                            (promoted, promoted)
                        } else {
                            (false, existing.has_session_instance(session_instance))
                        }
                    }
                }
            };
            drop(_emit_guard);
            drop(emit_lock);
            if !still_retained {
                debug!(
                    peer_id = %peer_id,
                    session_instance,
                    "dropping responder packet whose staged session was replaced before promotion"
                );
                return Ok(None);
            }
            self.remember_promoted_responder_token(&peer_id, token);
            if promoted_now {
                info!(
                    event = "wireguard_responder_session_promoted",
                    peer_id = %peer_id,
                    session_instance,
                    "authenticated inbound packet promoted the staged responder session"
                );
                self.flush_pending_outbound_for_peer(&peer_id).await;
            }
            return Ok(Some(DecryptedInboundWithSource {
                packet: packet.map(|packet| InboundPacket {
                    authenticated_ingress: None,
                    peer_id,
                    packet,
                    session_instance: Some(session_instance),
                    from_previous_session: false,
                    trace: None,
                }),
                source,
            }));
        }

        for (peer_id, peer_sessions) in sessions.iter_mut().filter(permitted) {
            let Some(previous) = peer_sessions.previous.as_mut() else {
                continue;
            };
            if previous.slot.session.our_index() != receiver_index {
                continue;
            }
            match previous.slot.session.decrypt(&msg) {
                Ok(packet) => {
                    if let Some(capture) = self.resource_capture() {
                        capture.observe_vec(
                            VecSite::RxAuthenticatedPlaintext,
                            VecOperation::CryptoOutput,
                            None,
                            &packet,
                        );
                    }
                    let packet = crate::dataplane_resources::RxOwned::observe(
                        packet,
                        self.resource_capture(),
                        crate::dataplane_resources::ResidencyStage::RxAuthenticatedPlaintext,
                    );
                    let source = self.original_session_source(
                        peer_id,
                        previous.slot.session_instance,
                        OriginalSessionRole::Previous,
                        previous.slot.authorized_peer_lifecycle,
                    );
                    return Ok(Some(DecryptedInboundWithSource {
                        packet: packet.map(|packet| InboundPacket {
                            authenticated_ingress: None,
                            peer_id: peer_id.clone(),
                            packet,
                            session_instance: Some(previous.slot.session_instance),
                            from_previous_session: true,
                            trace: None,
                        }),
                        source,
                    }));
                }
                Err(error) => {
                    if is_replay_decrypt_error(&error)
                        && !replay_attributed_sessions
                            .contains(&(peer_id.clone(), previous.slot.session_instance))
                    {
                        replay_attributed_sessions
                            .push((peer_id.clone(), previous.slot.session_instance));
                    }
                    first_decrypt_error.get_or_insert(error);
                }
            }
        }

        if let Some(error) = first_decrypt_error {
            let replay_sessions = std::mem::take(&mut replay_attributed_sessions);
            if !replay_sessions.is_empty() {
                self.note_hedge_duplicate_replay(
                    &replay_sessions,
                    receiver_index,
                    msg.counter,
                    wire_fingerprint(wire_bytes),
                );
            }
            return Err(InboundDecryptError::Decrypt(error));
        }

        debug!(
            "No WireGuard session for receiver index {}; dropping inbound packet",
            receiver_index
        );
        Ok(None)
    }

    /// Number of replay-classified decrypt duplicates attributed to a peer.
    #[cfg(test)]
    pub(crate) fn hedge_replay_count(&self, peer_id: &str) -> u64 {
        self.hedge_replay_counters
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(peer_id)
            .map_or(0, |counter| counter.count)
    }

    /// Count a relay-hedge attributable replay for each peer and log
    /// rate-limited.
    ///
    /// WireGuard's counter-based replay protection already drops the duplicate
    /// copy of a ciphertext delivered on both the Direct and the relay hedge
    /// path.  The duplicate is a proof of duplicate delivery, not of an
    /// attack: it never changes Direct/Relay path state, never establishes
    /// affinity and never triggers validation (the decryption itself failed
    /// before any observation was created).  Counting it keeps the storm out
    /// of the WARN log while security-class errors (parse failures, unknown
    /// receiver index, wrong key) still log at WARN through the ordinary
    /// error path.
    pub(in crate::transport) fn note_hedge_duplicate_replay(
        &self,
        sessions: &[(String, u64)],
        receiver_index: u32,
        counter: u64,
        wire_fp: u64,
    ) {
        let mut counters = self
            .hedge_replay_counters
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        for (peer_id, session_instance) in sessions {
            let replay_counter = counters.entry(peer_id.clone()).or_default();
            replay_counter.count = replay_counter.count.saturating_add(1);
            let loud = replay_counter
                .last_loud_at
                .is_none_or(|at| at.elapsed() >= HEDGE_REPLAY_WARN_INTERVAL);
            if loud {
                replay_counter.last_loud_at = Some(Instant::now());
                warn!(
                    event = "hedge_duplicate_replay",
                    peer_id = %peer_id,
                    receiver_index,
                    session_instance,
                    wireguard_counter = counter,
                    wire_fp = format_args!("{wire_fp:016x}"),
                    total = replay_counter.count,
                    "WireGuard replay protection dropped a duplicate copy of an already-decrypted ciphertext; no path state changes"
                );
            } else {
                debug!(
                    event = "hedge_duplicate_replay",
                    peer_id = %peer_id,
                    receiver_index,
                    session_instance,
                    wireguard_counter = counter,
                    wire_fp = format_args!("{wire_fp:016x}"),
                    total = replay_counter.count,
                    "duplicate ciphertext copy dropped; no path state changes"
                );
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn try_decrypt_active_slot(
        &self,
        peer_id: &str,
        peer_sessions: &mut PeerTransportSessions,
        receiver_index: u32,
        msg: &MessageTransport,
        record_failure: bool,
        replay_attributed_sessions: &mut Vec<(String, u64)>,
        first_decrypt_error: &mut Option<p2pnet_wireguard::WireGuardError>,
    ) -> Option<ConfirmedActiveSlotDecrypt> {
        let active = peer_sessions.active.as_mut()?;
        if active.session.our_index() != receiver_index {
            return None;
        }
        match active.session.decrypt(msg) {
            Ok(packet) => {
                if let Some(capture) = self.resource_capture() {
                    capture.observe_vec(
                        VecSite::RxAuthenticatedPlaintext,
                        VecOperation::CryptoOutput,
                        None,
                        &packet,
                    );
                }
                let packet = crate::dataplane_resources::RxOwned::observe(
                    packet,
                    self.resource_capture(),
                    crate::dataplane_resources::ResidencyStage::RxAuthenticatedPlaintext,
                );
                let token = active
                    .awaiting_confirmation
                    .then(|| active.token.clone())
                    .flatten();
                active.awaiting_confirmation = false;
                let source = self.original_session_source(
                    peer_id,
                    active.session_instance,
                    OriginalSessionRole::Active,
                    active.authorized_peer_lifecycle,
                );
                Some(ConfirmedActiveSlotDecrypt {
                    peer_id: peer_id.to_string(),
                    packet,
                    token,
                    session_instance: active.session_instance,
                    source,
                })
            }
            Err(error) => {
                if record_failure {
                    if is_replay_decrypt_error(&error)
                        && !replay_attributed_sessions
                            .contains(&(peer_id.to_string(), active.session_instance))
                    {
                        replay_attributed_sessions
                            .push((peer_id.to_string(), active.session_instance));
                    }
                    first_decrypt_error.get_or_insert(error);
                }
                None
            }
        }
    }

    fn record_receiver_index_hint(&self, receiver_index: u32, peer_id: &str) {
        const MAX_RECEIVER_INDEX_HINTS: usize = 4096;
        let mut hints = self
            .receiver_index_hints
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if hints.len() >= MAX_RECEIVER_INDEX_HINTS && !hints.contains_key(&receiver_index) {
            hints.clear();
        }
        hints.insert(receiver_index, peer_id.to_string());
    }

    fn take_global_prune_turn(&self, now: Instant) -> bool {
        const GLOBAL_PRUNE_INTERVAL: Duration = Duration::from_millis(250);
        let Ok(mut last) = self.last_global_prune.try_lock() else {
            return false;
        };
        if now.saturating_duration_since(*last) >= GLOBAL_PRUNE_INTERVAL {
            *last = now;
            true
        } else {
            false
        }
    }
}

struct ConfirmedActiveSlotDecrypt {
    peer_id: String,
    packet: crate::dataplane_resources::RxOwned<Vec<u8>>,
    token: Option<String>,
    session_instance: u64,
    source: OriginalSessionSource,
}

#[cfg(test)]
#[path = "tests/decryption.rs"]
mod tests;

#[cfg(test)]
#[path = "tests/rx_ownership.rs"]
mod rx_ownership_tests;
