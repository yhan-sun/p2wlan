// Non-LAN ordinary TUN originals and sealed probes must keep distinct ownership policies.
use super::*;
use std::cell::Cell;

fn ordinary(f: &RoutedRequestFixture, seq: u16) -> RawRequestDelivery {
    // One 1062-byte IPv4/UDP datagram, never wire-format tuning traffic.
    let mut bytes = vec![0; 1062];
    let n = bytes.len() as u16;
    bytes[0] = 0x45;
    bytes[2..4].copy_from_slice(&n.to_be_bytes());
    bytes[8] = 64;
    bytes[9] = 17;
    bytes[12..20].copy_from_slice(&f.record.original_packet()[12..20]);
    bytes[20..22].copy_from_slice(&40000u16.to_be_bytes());
    bytes[22..24].copy_from_slice(&40100u16.to_be_bytes());
    bytes[24..26].copy_from_slice(&(n - 20).to_be_bytes());
    bytes[28..30].copy_from_slice(&seq.to_be_bytes());
    // Use incompressible deterministic data, so a real receiver can verify
    // the unwrapped original without relying on compression's savings gate.
    let mut seed = 0xb917_004b_a319_u64 ^ u64::from(seq);
    for byte in &mut bytes[30..] {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        *byte = (seed >> 48) as u8;
    }
    let checksum = crate::business_mtu::internet_checksum(&bytes[..20]);
    bytes[10..12].copy_from_slice(&checksum.to_be_bytes());
    RawRequestDelivery::from(OutboundPacket {
        room_authorization: None,
        peer_id: PEER.into(),
        dst_ip: f.delivery.dst_ip.clone(),
        packet: bytes,
        trace: None,
    })
    .mark_tun_read()
}

#[tokio::test]
async fn ordinary_preparation_reuses_retry_storage_on_actual_direct_send() {
    let (f, transport, udp, receiver, mut remote) = direct_fixture(false).await;
    let udp = RwLock::new(Some(udp));
    let relay = RwLock::new(None);
    assert!(transport.resource_capture().is_none());
    let key = transport_tuning::SessionKey {
        generation: f.record.generation,
        instance: transport.current_send_instance(PEER).await.unwrap(),
    };
    let source = transport_tuning::IngressKey {
        relay: None,
        socket_owner: Some(1),
        socket_index: Some(0),
        address: Some(receiver.local_addr().unwrap()),
    };
    let cfg = f.peers.transport_config();
    assert_eq!(cfg.fec_mode, crate::config::FecMode::Auto);
    // Controlled negotiation/feedback; the following 72 data sends are real UDP.
    f.peers.tuning().input(
        PEER,
        key,
        source,
        Some(transport_tuning::Message::Hello {
            acknowledgement: true,
            fixed_fec: false,
            accept_fec: true,
        }),
        0,
        None,
        cfg,
    );
    let mut observed = Vec::new();
    for i in 0..72u16 {
        if i == 64 {
            f.peers.tuning().input(
                PEER,
                key,
                source,
                Some(transport_tuning::Message::Feedback {
                    loss_bp: 1000,
                    through_counter: 63,
                }),
                1,
                None,
                cfg,
            );
        }
        let sealed = i == 71;
        let packet = if sealed {
            f.delivery.clone()
        } else {
            ordinary(&f, i)
        };
        assert_eq!(packet.tunes_transport(), !sealed);
        let expected = packet.payload().to_vec();
        let (outcome, shares) = PREPARATION_SHARES_RETRY
            .scope(Cell::new(None), async {
                let outcome = encrypt_then_send_with_fec_pressure(
                    packet,
                    &transport,
                    &f.peers,
                    f.record.generation,
                    true,
                    &udp,
                    &relay,
                    false,
                    Some(Instant::now() + Duration::from_secs(1)),
                    None,
                    i >= 64,
                )
                .await;
                (outcome, PREPARATION_SHARES_RETRY.with(Cell::get))
            })
            .await;
        assert!(matches!(
            outcome,
            EncryptSendOutcome::Sent | EncryptSendOutcome::SentWithTuning(_)
        ));
        let mut wire = [0; 2048];
        let (n, _) = tokio::time::timeout(Duration::from_secs(1), receiver.recv_from(&mut wire))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            crate::transport::wire_counter(&wire[..n]),
            Some(u64::from(i))
        );
        assert_eq!(remote.decrypt_from_bytes(&wire[..n]).unwrap(), expected);
        if i >= 64 {
            observed.push(shares);
        }
    }
    // Seven genuine originals requested redundancy and were suppressed; the
    // sealed control stays on its established separate ownership path.
    assert_eq!(
        f.peers
            .tuning()
            .fec_auto_suppressed_originals
            .load(Ordering::Relaxed),
        7
    );
    assert_eq!(
        observed,
        &[
            Some(true),
            Some(true),
            Some(true),
            Some(true),
            Some(true),
            Some(true),
            Some(true),
            Some(false)
        ],
        "ordinary preparation must share retry storage; a sealed original must not"
    );
    let mut wire = [0; 2048];
    assert_eq!(
        receiver.try_recv_from(&mut wire).unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
}

#[tokio::test(start_paused = true)]
async fn ordinary_preparation_generation_retry_preserves_original_bytes_and_counter() {
    check_ordinary_retry(false).await;
}

#[tokio::test(start_paused = true)]
async fn ordinary_preparation_timeout_preserves_original_bytes_and_counter() {
    check_ordinary_retry(true).await;
}

async fn check_ordinary_retry(expire: bool) {
    let (f, transport, udp, receiver, mut remote) = direct_fixture(false).await;
    let udp = RwLock::new(Some(udp));
    let relay = RwLock::new(None);
    let mut packet = ordinary(&f, 42);
    // On timeout hold the epoch gate reached *after* compression, not the
    // earlier UDP slot. Returning the transformed scratch would corrupt retry.
    let epoch = f.peers.network_epoch_gate();
    let epoch_guard = if expire {
        packet.packet[30..].fill(42);
        let key = transport_tuning::SessionKey {
            generation: f.record.generation,
            instance: transport.current_send_instance(PEER).await.unwrap(),
        };
        let cfg = f.peers.transport_config();
        let source = transport_tuning::IngressKey {
            relay: None,
            socket_owner: Some(1),
            socket_index: Some(0),
            address: Some(receiver.local_addr().unwrap()),
        };
        f.peers.tuning().input(
            PEER,
            key,
            source,
            Some(transport_tuning::Message::Hello {
                acknowledgement: true,
                fixed_fec: false,
                accept_fec: true,
            }),
            0,
            None,
            cfg,
        );
        assert!(transport_tuning::Compression::default()
            .encode(packet.payload(), tokio::time::Instant::now())
            .is_some());
        Some(epoch.lock().await)
    } else {
        None
    };
    let expected = packet.payload().to_vec();
    let writer = if expire {
        None
    } else {
        Some(udp.write().await)
    };
    let mut future = Box::pin(encrypt_then_send_with_fec_pressure(
        packet,
        &transport,
        &f.peers,
        f.record.generation,
        true,
        &udp,
        &relay,
        false,
        Some(Instant::now() + Duration::from_secs(1)),
        None,
        true,
    ));
    assert!(matches!(
        futures_util::poll!(future.as_mut()),
        std::task::Poll::Pending
    ));
    let (outcome, expected_code) = if expire {
        assert!(transport.try_acquire_outbound_emit_guard(PEER).is_none());
        tokio::time::advance(Duration::from_secs(2)).await;
        let outcome = future.await;
        drop(epoch_guard);
        (outcome, REASON_OUTBOUND_ADMISSION_TIMEOUT)
    } else {
        f.peers
            .advance_network_generation("ordinary-preparation-retry")
            .await;
        drop(writer);
        (future.await, REASON_OUTBOUND_GENERATION_CHANGED)
    };
    let EncryptSendOutcome::Retryable {
        packet,
        reason_code,
        ..
    } = outcome
    else {
        panic!("stale authority must return retryable plaintext");
    };
    assert_eq!(reason_code, expected_code);
    assert_eq!(packet.payload(), expected);
    assert!(packet.tunes_transport());
    let mut wire = [0; 2048];
    assert_eq!(
        receiver.try_recv_from(&mut wire).unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
    assert!(transport.try_acquire_outbound_emit_guard(PEER).is_some());
    let control = transport
        .encrypt_outbound(OutboundPacket {
            room_authorization: None,
            peer_id: PEER.into(),
            dst_ip: f.delivery.dst_ip.clone(),
            packet: expected.clone(),
            trace: None,
        })
        .await
        .unwrap()
        .unwrap();
    assert_eq!(crate::transport::wire_counter(&control.wire_bytes), Some(0));
    assert_eq!(
        remote.decrypt_from_bytes(&control.wire_bytes).unwrap(),
        expected
    );
}
