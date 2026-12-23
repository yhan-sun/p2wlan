use super::*;
use crate::dataplane::{DeferredFastProfile, FastProfileStage};
use futures_util::FutureExt;

/// Sender-owned extension of [`ActivePathSnapshot`]. The peer manager owns
/// path/generation state; the outbound worker owns the exact session and UDP
/// publication/socket identity used for the handoff.
#[derive(Debug, Clone)]
pub(super) struct DirectFastPathEntry {
    path: ActivePathSnapshot,
    session_instance: u64,
    udp_transport_instance_id: u64,
    publication_owner: u64,
    socket_index: usize,
}

#[derive(Debug, Clone, Copy)]
pub(super) struct FastPathEligibilityToken {
    generation: u64,
    direct_commit_seq: u64,
    peer_session_generation: crate::peer::PeerSessionGeneration,
}

impl FastPathEligibilityToken {
    fn is_current(&self, peers: &PeerManager, peer_id: &str) -> bool {
        peers.current_network_generation_sync() == self.generation
            && peers.peer_session_is_current_sync(peer_id, self.peer_session_generation)
            && peers.direct_commit_seq_sync(peer_id) == Some(self.direct_commit_seq)
    }
}

pub(super) enum FastPathAttempt {
    Sent,
    Fallback(RawRequestDelivery),
    Terminal {
        packet: RawRequestDelivery,
        generation: u64,
        reason_code: &'static str,
        reason: String,
    },
    TerminalBytes {
        peer_id: String,
        path: ActivePathSnapshot,
        local_endpoint: Option<SocketAddr>,
        bytes: usize,
        reason_code: &'static str,
        reason: String,
    },
}

/// Try the specialized LAN Direct sender. The caller has already established
/// that this peer has no older pending FIFO or in-flight flush task, so a
/// successful fast send cannot overtake an earlier plaintext packet.
#[allow(clippy::too_many_arguments)]
pub(super) fn try_lan_direct_fast_path(
    packet: impl Into<RawRequestDelivery>,
    transport: &WireGuardTransport,
    peers: &PeerManager,
    prefer_direct: bool,
    udp_transport: &RwLock<Option<UdpTransport>>,
    fast_paths: &mut HashMap<String, DirectFastPathEntry>,
    ineligible: &mut HashMap<String, FastPathEligibilityToken>,
) -> FastPathAttempt {
    let packet = packet.into();
    // The managed Direct sender can carry the TUN slab through the syscall.
    if packet.packet.is_empty() && !packet.payload().is_empty() {
        return FastPathAttempt::Fallback(packet);
    }
    // A sourced echo needs the original receive fence at the final syscall.
    // The general sender owns that boundary; the cache carries no RX source.
    if packet.original_echo().is_some() {
        return FastPathAttempt::Fallback(packet);
    }
    let peer_id = packet.peer_id.as_str();
    if crate::transport_tuning::is_internal(&packet.packet) {
        return FastPathAttempt::Fallback(packet);
    }
    if packet.tunes_transport() && transport.resource_capture().is_none() {
        let needs_tuning = transport
            .try_session_status(peer_id)
            .and_then(|status| status.active_session_instance)
            .is_none_or(|instance| {
                peers.tuning().needs_tuning(
                    peer_id,
                    crate::transport_tuning::SessionKey {
                        generation: peers.current_network_generation_sync(),
                        instance,
                    },
                    packet.packet.len(),
                    peers.transport_config(),
                )
            });
        if needs_tuning {
            return FastPathAttempt::Fallback(packet);
        }
    }
    let profiler = global_dataplane_profiler();
    let fast_path_lookup_started = Instant::now();
    let mut udp_socket_lookup_us = 0u64;
    let mut entry = fast_paths.get(peer_id).cloned();

    if let Some(cached) = entry.as_ref() {
        if !peers.active_direct_path_snapshot_is_current_sync(peer_id, cached.path) {
            fast_paths.remove(peer_id);
            profiler.record_fast_path_invalidation();
            entry = None;
        }
    }

    if entry.is_none() {
        if peers.effective_path_policy(prefer_direct) == crate::config::PathPolicy::RelayOnly
            || !peers.is_direct_sync(peer_id)
        {
            return FastPathAttempt::Fallback(packet);
        }
        profiler.record_fast_path_miss();
        if ineligible
            .get(peer_id)
            .is_some_and(|token| token.is_current(peers, peer_id))
        {
            return FastPathAttempt::Fallback(packet);
        }
        ineligible.remove(peer_id);

        let generation = peers.current_network_generation_sync();
        let Some(path) = peers
            .active_direct_path_snapshot(peer_id, generation, prefer_direct)
            .now_or_never()
        else {
            return FastPathAttempt::Fallback(packet);
        };
        let Some(path) = path else {
            if let (Some(direct_commit_seq), Some(peer_session_generation)) = (
                peers.direct_commit_seq_sync(peer_id),
                peers.peer_session_generation_sync(peer_id),
            ) {
                ineligible.insert(
                    peer_id.to_owned(),
                    FastPathEligibilityToken {
                        generation,
                        direct_commit_seq,
                        peer_session_generation,
                    },
                );
            }
            return FastPathAttempt::Fallback(packet);
        };
        let session_status_started = Instant::now();
        let session_instance = transport
            .try_session_status(peer_id)
            .and_then(|status| status.active_session_instance);
        if let Some(trace) = packet.trace.as_ref() {
            profiler.record(
                trace.sampled,
                "tx_fast_path_session_status_us",
                session_status_started.elapsed(),
            );
        }
        let Some(session_instance) = session_instance else {
            return FastPathAttempt::Fallback(packet);
        };
        let udp_read_started = Instant::now();
        let Ok(udp_guard) = udp_transport.try_read() else {
            return FastPathAttempt::Fallback(packet);
        };
        let udp_read_acquired = Instant::now();
        let udp = udp_guard.clone();
        let udp_read_hold = udp_read_acquired.elapsed();
        drop(udp_guard);
        if let Some(trace) = packet.trace.as_ref() {
            profiler.record(
                trace.sampled,
                "tx_udp_transport_rwlock_wait_us",
                udp_read_acquired.duration_since(udp_read_started),
            );
            profiler.record(
                trace.sampled,
                "tx_udp_transport_rwlock_hold_us",
                udp_read_hold,
            );
        }
        let Some(udp) = udp else {
            return FastPathAttempt::Fallback(packet);
        };
        let socket_lookup_started = Instant::now();
        let socket = udp.try_socket_for_peer_endpoint(peer_id, path.endpoint);
        let socket_lookup_completed = Instant::now();
        let cache_socket_lookup_us = socket_lookup_completed
            .duration_since(socket_lookup_started)
            .as_micros() as u64;
        udp_socket_lookup_us = udp_socket_lookup_us.saturating_add(cache_socket_lookup_us);
        if let Some(trace) = packet.trace.as_ref() {
            profiler.record(
                trace.sampled,
                "udp_socket_lookup_us",
                Duration::from_micros(cache_socket_lookup_us),
            );
        }
        let Some((socket_index, _)) = socket else {
            return FastPathAttempt::Fallback(packet);
        };
        entry = Some(DirectFastPathEntry {
            path,
            session_instance,
            udp_transport_instance_id: udp.transport_instance_id(),
            publication_owner: udp.inbound_publication_owner(),
            socket_index,
        });
        fast_paths.insert(
            peer_id.to_string(),
            entry
                .as_ref()
                .expect("fast-path entry was just built")
                .clone(),
        );
        ineligible.remove(peer_id);
    }

    let Some(entry) = entry else {
        return FastPathAttempt::Fallback(packet);
    };
    if let Some(trace) = packet.trace.as_ref() {
        profiler.record(
            trace.sampled,
            "tx_fast_path_lookup_us",
            fast_path_lookup_started.elapsed(),
        );
    }
    let packet_bytes = packet.packet.len();
    let sampled_trace = packet.trace.clone();
    let overlay_identity = overlay_packet_identity(&packet.packet);
    let prepared_read_view = peers.prepare_original_kernel_read_view(peer_id, &packet.dst_ip);
    let encrypt_started = Instant::now();
    let mut epoch_gate_wait_us = 0u64;
    // These diagnostics outlive every original guard and PhysicalAttempt.
    let mut crypto_profile = crate::dataplane::DeferredCryptoProfile::new(profiler);
    let mut encryption_log = crate::transport::DeferredEncryptionLog::new(peer_id.to_owned());
    let mut fast_profile = DeferredFastProfile::new(profiler);
    let emit_guard_wait_started = Instant::now();
    let Some(emit_guard) = transport.try_acquire_outbound_emit_guard(peer_id) else {
        return FastPathAttempt::Fallback(packet);
    };
    let mut physical_attempt = PhysicalAttempt::new(emit_guard, None);
    let emit_guard_acquired = Instant::now();
    if let Some(trace) = sampled_trace.as_ref() {
        fast_profile.record(
            trace.sampled,
            FastProfileStage::EmitWait,
            emit_guard_acquired.duration_since(emit_guard_wait_started),
        );
    }

    // Keep the lock order identical to the existing business path:
    // per-peer emit -> network epoch -> socket state/session. Every admission
    // is nonblocking. Retain epoch/slot through the single nonblocking syscall
    // so path replacement cannot slip between encryption and physical handoff.
    let epoch_gate = peers.network_epoch_gate();
    let (
        udp,
        socket,
        prepared_budget,
        encrypted,
        plaintext,
        session_lock_wait_us,
        crypto_us,
        epoch_gate_acquired,
        epoch_guard,
        udp_guard,
        physical_preparation,
    ) = {
        let epoch_gate_wait_started = Instant::now();
        let Ok(epoch_guard) = epoch_gate.try_lock() else {
            return FastPathAttempt::Fallback(packet);
        };
        let epoch_gate_acquired = Instant::now();
        epoch_guard.note_outbound_phase(crate::peer::OutboundEpochPhase::FastPathReadView);
        let Some(epoch_guard) =
            peers.bind_fast_path_original_identity_epoch(epoch_guard, prepared_read_view)
        else {
            physical_attempt.finish(false);
            return FastPathAttempt::Fallback(packet);
        };
        if let Some(trace) = sampled_trace.as_ref() {
            epoch_gate_wait_us = epoch_gate_acquired
                .duration_since(epoch_gate_wait_started)
                .as_micros() as u64;
            fast_profile.record(
                trace.sampled,
                FastProfileStage::EpochWait,
                Duration::from_micros(epoch_gate_wait_us),
            );
        }
        if !peers.active_direct_path_snapshot_is_current_sync(peer_id, entry.path) {
            physical_attempt.finish(false);
            profiler.record_fast_path_invalidation();
            fast_paths.remove(peer_id);
            return FastPathAttempt::Fallback(packet);
        }

        let udp_read_started = Instant::now();
        let Ok(udp_guard) = udp_transport.try_read() else {
            return FastPathAttempt::Fallback(packet);
        };
        let udp_read_acquired = Instant::now();
        let udp = udp_guard.clone();
        let udp_read_hold = udp_read_acquired.elapsed();
        if let Some(trace) = sampled_trace.as_ref() {
            fast_profile.record(
                trace.sampled,
                FastProfileStage::UdpWait,
                udp_read_acquired.duration_since(udp_read_started),
            );
            fast_profile.record(trace.sampled, FastProfileStage::UdpHold, udp_read_hold);
        }
        let Some(udp) = udp else {
            physical_attempt.finish(false);
            profiler.record_fast_path_invalidation();
            fast_paths.remove(peer_id);
            return FastPathAttempt::Fallback(packet);
        };
        if udp.transport_instance_id() != entry.udp_transport_instance_id
            || udp.inbound_publication_owner() != entry.publication_owner
        {
            physical_attempt.finish(false);
            profiler.record_fast_path_invalidation();
            fast_paths.remove(peer_id);
            return FastPathAttempt::Fallback(packet);
        }
        epoch_guard.note_outbound_phase(crate::peer::OutboundEpochPhase::DirectBudget);
        let prepared_budget =
            match udp.try_prepare_direct_business_send_sync(peer_id, entry.path.endpoint) {
                Ok(crate::udp::DirectBusinessBudgetGate::Unmanaged) => None,
                Ok(crate::udp::DirectBusinessBudgetGate::Ready(prepared)) => {
                    let Some(inner_len) = complete_inner_ip_packet_len(&packet.packet) else {
                        physical_attempt.finish(false);
                        return FastPathAttempt::Fallback(packet);
                    };
                    let overlay_budget = prepared.token.max_overlay_payload_size.0 as usize;
                    let is_ipv6 = packet.packet.first().copied().unwrap_or(0) >> 4 == 6;
                    // The bounded sender prepares padded wire storage and rechecks the
                    // current budget before consuming a counter.
                    if (is_ipv6 && overlay_budget < crate::business_mtu::IPV6_MINIMUM_MTU as usize)
                        || inner_len > overlay_budget
                        || transport.business_padding_fits(&packet.packet, overlay_budget)
                    {
                        physical_attempt.finish(false);
                        return FastPathAttempt::Fallback(packet);
                    }
                    Some(prepared)
                }
                Ok(crate::udp::DirectBusinessBudgetGate::ManagedPending { .. }) | Err(()) => {
                    physical_attempt.finish(false);
                    return FastPathAttempt::Fallback(packet);
                }
            };
        let socket_lookup_started = Instant::now();
        let socket = match prepared_budget.as_ref() {
            Some(prepared) => Some(prepared.socket.clone()),
            None => udp
                .socket_for_inbound_peer_index(peer_id, entry.socket_index)
                .now_or_never()
                .flatten(),
        };
        let socket_lookup_completed = Instant::now();
        let socket_lookup_us = socket_lookup_completed
            .duration_since(socket_lookup_started)
            .as_micros() as u64;
        udp_socket_lookup_us = udp_socket_lookup_us.saturating_add(socket_lookup_us);
        if let Some(trace) = sampled_trace.as_ref() {
            fast_profile.record(
                trace.sampled,
                FastProfileStage::SocketLookup,
                Duration::from_micros(socket_lookup_us),
            );
        }
        let Some(socket) = socket else {
            physical_attempt.finish(false);
            profiler.record_fast_path_invalidation();
            fast_paths.remove(peer_id);
            return FastPathAttempt::Fallback(packet);
        };

        epoch_guard.note_outbound_phase(crate::peer::OutboundEpochPhase::Encryption);
        let (encrypted, plaintext, session_lock_wait_us, crypto_us) = match transport
            .try_encrypt_request_with_emit_guard_diagnostics(
                packet,
                entry.session_instance,
                Some(&mut crypto_profile),
                Some(&mut encryption_log),
            ) {
            RequestEncryptionAttempt::Encrypted {
                packet: encrypted,
                plaintext,
                session_lock_wait_us,
                crypto_us,
            } => (encrypted, plaintext, session_lock_wait_us, crypto_us),
            RequestEncryptionAttempt::Contended(packet) => {
                return FastPathAttempt::Fallback(packet);
            }
            RequestEncryptionAttempt::Unavailable { packet, reason } => {
                debug!(
                    event = "wireguard_session_unavailable",
                    peer_id = %packet.peer_id,
                    reason = reason.as_str(),
                    expected_session_instance = entry.session_instance,
                    "LAN Direct FastPath cache could not bind the packet to its expected session"
                );
                physical_attempt.finish(false);
                profiler.record_fast_path_invalidation();
                fast_paths.remove(packet.peer_id.as_str());
                return FastPathAttempt::Fallback(packet);
            }
            RequestEncryptionAttempt::Failed { packet, error } => {
                physical_attempt.finish(false);
                fast_paths.remove(packet.peer_id.as_str());
                return FastPathAttempt::Terminal {
                    packet,
                    generation: entry.path.generation,
                    reason_code: REASON_OUTBOUND_ENCRYPT_FAILED,
                    reason: error.to_string(),
                };
            }
        };
        let physical_preparation = encrypted.prepare_physical_publication(
            peers,
            transport,
            peers.current_network_generation_sync(),
        );
        (
            udp,
            socket,
            prepared_budget,
            encrypted,
            plaintext,
            session_lock_wait_us,
            crypto_us,
            epoch_gate_acquired,
            epoch_guard,
            udp_guard,
            physical_preparation,
        )
    };
    physical_attempt.arm(physical_preparation);

    let peer_id = encrypted.peer_id.as_str();
    let encrypt_completed = Instant::now();
    if let Some(trace) = sampled_trace.as_ref() {
        fast_profile.record(
            trace.sampled,
            FastProfileStage::TunToEncrypt,
            encrypt_started.duration_since(trace.tun_read_completed),
        );
        if let Some(route_ready) = trace.route_ready {
            fast_profile.record(
                trace.sampled,
                FastProfileStage::RouteToEncrypt,
                encrypt_started.duration_since(route_ready),
            );
        }
        fast_profile.record(
            trace.sampled,
            FastProfileStage::Encrypt,
            encrypt_completed.duration_since(encrypt_started),
        );
        fast_profile.record(
            trace.sampled,
            FastProfileStage::FastEncrypt,
            encrypt_completed.duration_since(encrypt_started),
        );
    }

    let transport_handoff_started = Instant::now();
    let local_endpoint = udp.local_addr().ok();
    debug!(
        event = "lan_direct_fast_path_send_started",
        peer_id = %peer_id,
        generation = entry.path.generation,
        remote_endpoint = %entry.path.endpoint,
        local_endpoint = ?local_endpoint,
        socket_index = entry.socket_index,
        udp_transport_instance_id = entry.udp_transport_instance_id,
        session_instance = entry.session_instance,
        counter = ?crate::transport::wire_counter(&encrypted.wire_bytes),
        "encrypted packet entered the LAN Direct fast path"
    );
    #[cfg(test)]
    transport.observe_request_handoff_for_test(
        &encrypted,
        crate::request_carriage::test_probe::HandoffArgumentPoint::FastUdpCall,
    );
    epoch_guard.note_outbound_phase(crate::peer::OutboundEpochPhase::FastPathSend);
    let send_result = match prepared_budget.as_ref() {
        Some(prepared) => {
            if !peers.dplpmtud_path_is_current_sync(&prepared.token.path_identity) {
                Err(DirectBusinessUdpSendError::StaleToken)
            } else {
                udp.try_send_direct_business_packet_with_origin(
                    prepared,
                    &encrypted,
                    physical_attempt.capture(),
                )
            }
        }
        None => match physical_attempt.capture() {
            Some(origin) => udp.try_send_lan_business_packet_on_socket_with_origin(
                &socket,
                entry.socket_index,
                &encrypted,
                entry.path.endpoint,
                entry.publication_owner,
                Some(origin),
            ),
            None => udp.try_send_lan_business_packet_on_socket(
                &socket,
                entry.socket_index,
                &encrypted,
                entry.path.endpoint,
                entry.publication_owner,
            ),
        },
    };
    drop(udp_guard);
    let epoch_gate_hold_us = epoch_gate_acquired.elapsed().as_micros() as u64;
    drop(epoch_guard);
    let transport_handoff_completed = Instant::now();
    let udp_send_call_us = transport_handoff_completed
        .duration_since(transport_handoff_started)
        .as_micros() as u64;
    let emit_guard_hold_us = transport_handoff_completed
        .duration_since(emit_guard_acquired)
        .as_micros() as u64;
    let definitely_not_handed = matches!(
        &send_result,
        Err(DirectBusinessUdpSendError::StaleToken
            | DirectBusinessUdpSendError::WouldBlock
            | DirectBusinessUdpSendError::LocalPacketTooLarge
            | DirectBusinessUdpSendError::CiphertextTooLarge)
    );
    // The original UDP call and its slot/epoch guards have ended. Seal that
    // result and release emit before profiler locks or diagnostic callbacks.
    physical_attempt.finish(definitely_not_handed);
    drop(fast_profile);
    if let Some(trace) = sampled_trace.as_ref() {
        profiler.record(
            trace.sampled,
            "tx_epoch_gate_hold_us",
            Duration::from_micros(epoch_gate_hold_us),
        );
        profiler.record(
            trace.sampled,
            "udp_send_call_us",
            Duration::from_micros(udp_send_call_us),
        );
        profiler.record(
            trace.sampled,
            "tx_emit_guard_hold_us",
            Duration::from_micros(emit_guard_hold_us),
        );
    }
    if let Some(trace) = sampled_trace.as_ref() {
        let total_userspace_tx =
            transport_handoff_completed.duration_since(trace.tun_read_completed);
        profiler.record(
            trace.sampled,
            "encrypt_to_send_us",
            transport_handoff_started.duration_since(encrypt_completed),
        );
        profiler.record(trace.sampled, "total_userspace_tx_us", total_userspace_tx);
        profiler.record(
            trace.sampled,
            "tx_fast_path_total_userspace_us",
            total_userspace_tx,
        );
        let queue_wait_us = trace
            .dataplane_queue_send_started
            .zip(trace.transport_queue_dequeued)
            .map(|(start, end)| end.duration_since(start).as_micros() as u64)
            .unwrap_or_default()
            .saturating_add(
                trace
                    .transport_queue_send_started
                    .zip(trace.network_queue_dequeued)
                    .map(|(start, end)| end.duration_since(start).as_micros() as u64)
                    .unwrap_or_default(),
            );
        profiler.record_tail_event(
            "tx",
            peer_id,
            "lan_direct",
            total_userspace_tx,
            DataplaneTailMetrics {
                queue_wait_us,
                emit_guard_wait_us: emit_guard_acquired
                    .duration_since(emit_guard_wait_started)
                    .as_micros() as u64,
                emit_guard_hold_us,
                epoch_gate_wait_us,
                epoch_gate_hold_us,
                session_lock_wait_us,
                crypto_us,
                udp_socket_lookup_us,
                udp_send_call_us,
                ..DataplaneTailMetrics::default()
            },
            profiler.candidate_gather_active(),
            entry.path.generation,
        );
        if total_userspace_tx >= crate::dataplane::DATAPLANE_STALL_THRESHOLD {
            debug!(
                event = "dataplane_stall",
                peer_id = %peer_id,
                active_path = "direct",
                tun_to_send_us = total_userspace_tx.as_micros() as u64,
                receive_to_tun_us = 0u64,
                candidate_gather_active = profiler.candidate_gather_active(),
                network_generation = entry.path.generation,
                "LAN Direct fast-path packet exceeded the diagnostic stall threshold"
            );
        }
    }

    let outcome = match send_result {
        Ok(_) => {
            if plaintext.tunes_transport() && transport.resource_capture().is_none() {
                if let Some(counter) = crate::transport::wire_counter(&encrypted.wire_bytes) {
                    let key = crate::transport_tuning::SessionKey {
                        generation: entry.path.generation,
                        instance: entry.session_instance,
                    };
                    let path = peers
                        .committed_business_path_snapshot_sync(peer_id)
                        .map(|path| path.active);
                    peers.tuning().sent_unmodified(peer_id, key, path, counter);
                }
            }
            profiler.record_fast_path_hit();
            FastPathAttempt::Sent
        }
        Err(DirectBusinessUdpSendError::WouldBlock) => FastPathAttempt::Fallback(plaintext),
        Err(DirectBusinessUdpSendError::StaleToken) => {
            fast_paths.remove(peer_id);
            profiler.record_fast_path_invalidation();
            FastPathAttempt::Fallback(plaintext)
        }
        Err(DirectBusinessUdpSendError::LocalPacketTooLarge) => {
            let (inner_ip_mtu, reason) = if let Some(prepared) = prepared_budget.as_ref() {
                let invalidated = udp.invalidate_direct_business_budget(&prepared.token);
                let mtu = prepared.token.max_overlay_payload_size.0;
                (
                    mtu,
                    format!(
                        "LAN managed Direct UDP returned EMSGSIZE; budget invalidated={invalidated}"
                    ),
                )
            } else {
                let inner_len = complete_inner_ip_packet_len(&plaintext.packet)
                    .unwrap_or(plaintext.packet.len());
                let mtu = inner_len
                    .saturating_sub(1)
                    .min(
                        crate::dplpmtud::DPLPMTUD_BASE_UDP_DATAGRAM_SIZE as usize
                            - crate::dplpmtud::WIREGUARD_UDP_DATAGRAM_OVERHEAD as usize,
                    )
                    .max(68) as u32;
                (
                    mtu,
                    "LAN unmanaged Direct UDP returned EMSGSIZE before handoff; no budget token to invalidate".to_string(),
                )
            };
            let feedback = peers.emit_local_mtu_feedback(
                &plaintext.peer_id,
                &plaintext.packet,
                crate::business_mtu::LocalMtuFeedbackKind::PacketTooBig { inner_ip_mtu },
            );
            FastPathAttempt::Terminal {
                packet: plaintext,
                generation: entry.path.generation,
                reason_code: REASON_DIRECT_BUSINESS_EMSGSIZE,
                reason: format!("{reason}; feedback={feedback:?}"),
            }
        }
        Err(error) => {
            let reason = format!("LAN Direct UDP send result uncertain: {error}");
            fast_paths.remove(peer_id);
            FastPathAttempt::TerminalBytes {
                peer_id: encrypted.peer_id.clone(),
                path: entry.path,
                local_endpoint,
                bytes: packet_bytes,
                reason_code: REASON_DIRECT_DELIVERY_UNCERTAIN,
                reason,
            }
        }
    };
    if let Some((nonce, sequence, direction)) = overlay_identity {
        let outcome_label = match &outcome {
            FastPathAttempt::Sent => "sent",
            FastPathAttempt::Fallback(_) => "fallback",
            FastPathAttempt::Terminal { .. } | FastPathAttempt::TerminalBytes { .. } => "terminal",
        };
        debug!(
            event = "outbound_overlay_transport_result",
            peer_id = %peer_id,
            nonce = format_args!("{nonce:#x}"),
            sequence,
            direction,
            wire_fp = format_args!("{:016x}", crate::transport::wire_fingerprint(&encrypted.wire_bytes)),
            counter = ?crate::transport::wire_counter(&encrypted.wire_bytes),
            outcome = outcome_label,
            "encrypted overlay packet reached the LAN Direct fast-path outcome"
        );
    }
    outcome
}

#[cfg(test)]
#[path = "tests/fast_path.rs"]
mod tests;

#[cfg(test)]
#[path = "tests/request_carriage_fast.rs"]
mod request_carriage_tests;
