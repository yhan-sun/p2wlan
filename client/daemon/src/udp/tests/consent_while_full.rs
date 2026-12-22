//! A real matched consent ACK behind an actual pending ciphertext admission.
use super::*;
use crate::dataplane_resources::{EncryptedRxSink, ResidencyStage, ResourceCapture};

#[tokio::test]
async fn original_udp_reader_matches_consent_while_prior_ciphertext_awaits_capacity() {
    check_original_reader_while_full(false).await;
}

#[tokio::test]
async fn pooled_udp_reader_matches_consent_without_materializing_the_data() {
    check_original_reader_while_full(true).await;
}

async fn check_original_reader_while_full(pooled: bool) {
    let local_id = NodeIdentity::generate();
    let remote_id = NodeIdentity::generate();
    let peers = Arc::new(PeerManager::new(config_for_identity(&local_id, "peer-a")));
    let remote = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let endpoint = remote.local_addr().unwrap();
    peers
        .add_peer(&peer_with_public_key(
            "peer-b",
            "10.20.0.2",
            hex::encode(remote_id.public_key()),
            Some(endpoint),
        ))
        .await;
    let capture = ResourceCapture::new([0xc3; 16]);
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a");
    let udp = if pooled {
        udp
    } else {
        udp.with_resource_capture(capture.clone()).unwrap()
    };
    udp.set_inbound_publication_owner(864);
    let addr = udp.local_addr().unwrap();
    peers
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer-b",
            endpoint,
            Some(Duration::from_millis(5)),
            Some(addr),
        )
        .await;
    peers
        .record_direct_success_with_local_endpoint("peer-b", Some(endpoint), Some(addr))
        .await;
    let key = peers.probe_key_for_peer("peer-b").await.unwrap();
    let (tx, mut rx) = if pooled {
        EncryptedRxSink::channel_with_pool(1, None)
    } else {
        EncryptedRxSink::channel(1, Some(capture.clone()))
    };
    let queue = tx.clone();
    let (shutdown, mut stopped) = watch::channel(false);
    let reader = tokio::spawn({
        let udp = udp.clone();
        async move {
            udp.run_inbound_socket_inner(0, udp.socket.clone(), tx, Some(&mut stopped), None)
                .await
        }
    });
    let (mut sender, mut receiver) = establish_sessions();
    let payloads = [
        b"first business datagram".as_slice(),
        b"second business datagram",
        b"third business datagram",
    ];
    for payload in &payloads[..2] {
        let wire = sender.encrypt_to_bytes(payload).unwrap();
        remote.send_to(&wire, addr).await.unwrap();
    }
    timeout(Duration::from_secs(2), async {
        loop {
            if pooled {
                // Both business datagrams have already been written by the same UDP socket.
                // Use channel availability, not resource capture, on the production pool path.
                if queue.capacity() == 0 {
                    break;
                }
                tokio::task::yield_now().await;
                continue;
            }
            let snap = capture.residency_snapshot();
            if snap
                .stage(ResidencyStage::RxWireChannel)
                .is_some_and(|s| s.live_buffers == 1)
                && snap
                    .stage(ResidencyStage::RxWireAdmission)
                    .is_some_and(|s| s.live_buffers == 1)
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("oldest business frame is queued and the next waits at original admission");
    let nonce = udp
        .send_probe_from_socket_with_nomination(
            0,
            Some("peer-b"),
            endpoint,
            false,
            PendingProbePurpose::ConsentCheck,
        )
        .await
        .unwrap();
    let pending = udp
        .pending_probes
        .lock()
        .await
        .get(&nonce)
        .cloned()
        .unwrap();
    assert_eq!(pending.purpose, PendingProbePurpose::ConsentCheck);
    assert_eq!(pending.local_endpoint, Some(addr));
    let mut buf = [0u8; 512];
    let (n, from) = timeout(Duration::from_secs(2), remote.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();
    let probe = decode_authenticated_punch_packet(&buf[..n], &key).unwrap();
    assert_eq!(
        (from, probe.nonce, probe.kind),
        (addr, nonce, PunchPacketKind::Punch)
    );
    let ack =
        build_authenticated_punch_ack(nonce, "peer-b", "peer-a", probe.generation.unwrap(), &key);
    let before = udp.probe_rx_snapshot().await;
    remote.send_to(&ack, addr).await.unwrap();
    let ack_before_drain = tokio::time::timeout_at(pending.expires_at.into(), async {
        loop {
            let now = udp.probe_rx_snapshot().await;
            if now.probe_acks_received == before.probe_acks_received + 1
                && now.authenticated_probe_acks_observed
                    == before.authenticated_probe_acks_observed + 1
                && now.authenticated_probe_acks_unmatched
                    == before.authenticated_probe_acks_unmatched
                && !udp.pending_probes.lock().await.contains_key(&nonce)
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    })
    .await
    .is_ok();
    let wire = sender.encrypt_to_bytes(payloads[2]).unwrap();
    remote.send_to(&wire, addr).await.unwrap();
    let mut delivered = vec![];
    for _ in &payloads {
        let event = timeout(
            Duration::from_secs(2),
            rx.recv((!pooled).then_some(&capture)),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(event.source, Some(endpoint));
        assert_eq!(event.local_endpoint, Some(addr));
        assert_eq!(
            event.udp_transport_owner,
            Some(udp.inbound_publication_owner())
        );
        // Real pooled receive retains the slab; the Vec itself remains empty.
        assert_eq!(event.wire_bytes.is_empty(), pooled);
        delivered.push(receiver.decrypt_from_bytes(event.bytes()).unwrap());
    }
    shutdown.send(true).unwrap();
    timeout(Duration::from_secs(2), reader)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(delivered, payloads);
    assert!(
        ack_before_drain,
        "matched authenticated consent was unread until the business consumer drained"
    );
}

// With the business consumer paused the reader may own one pending admission
// plus one following business datagram. A stop must release both without
// making the consumer provide a slot or transferring either past shutdown.
#[tokio::test]
async fn reader_stop_releases_bounded_lookahead_without_consumer_progress() {
    let capture = ResourceCapture::new([0xc4; 16]);
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peer_manager())
        .await
        .unwrap()
        .with_resource_capture(capture.clone())
        .unwrap();
    let addr = udp.local_addr().unwrap();
    let (tx, mut rx) = EncryptedRxSink::channel(1, Some(capture.clone()));
    let (shutdown, mut stopped) = watch::channel(false);
    let reader = tokio::spawn(async move {
        udp.run_inbound_socket_inner(0, udp.socket.clone(), tx, Some(&mut stopped), None)
            .await
    });
    let remote = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let (mut sender, mut receiver) = establish_sessions();
    for seq in 0u8..8 {
        remote
            .send_to(&sender.encrypt_to_bytes(&[seq]).unwrap(), addr)
            .await
            .unwrap();
    }
    timeout(Duration::from_secs(2), async {
        loop {
            let state = capture.residency_snapshot();
            if state
                .stage(ResidencyStage::RxWireAdmission)
                .is_some_and(|s| s.live_buffers == 2)
                && state
                    .stage(ResidencyStage::RxWireChannel)
                    .is_some_and(|s| s.live_buffers == 1)
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("one queued packet, one original handoff and one lookahead");
    // An ordinary non-stop notification must not discard the pending predecessor.
    shutdown.send(false).unwrap();
    tokio::task::yield_now().await;
    assert!(!reader.is_finished());
    shutdown.send(true).unwrap();
    timeout(Duration::from_secs(2), reader)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let s = capture.residency_snapshot();
    assert!(s.coherent && s.valid);
    assert_eq!(
        s.stage(ResidencyStage::RxWireAdmission)
            .unwrap()
            .live_buffers,
        0
    );
    assert_eq!(
        s.stage(ResidencyStage::RxWireChannel).unwrap().live_buffers,
        1
    );
    let original = rx.recv(Some(&capture)).await.unwrap();
    assert_eq!(
        receiver.decrypt_from_bytes(original.bytes()).unwrap(),
        [0u8]
    );
    drop(original);
    assert!(rx.recv(Some(&capture)).await.is_none());
    assert_eq!(capture.residency_snapshot().total.unwrap().live_buffers, 0);
}

#[tokio::test]
async fn terminal_read_preserves_prior_real_handoff_or_exits_on_owner_stop() {
    for stop_first in [false, true] {
        let (tx, mut rx) = tokio::sync::mpsc::channel(1);
        tx.send(1u8).await.unwrap();
        let mut pending = std::pin::pin!(async {
            tx.send(2).await.unwrap();
            Ok(())
        });
        let (shutdown, mut stopped) = watch::channel(false);
        let error = std::io::Error::other("permanent descriptor failure fixture");
        assert!(!is_ignorable_udp_receive_error(&error));
        let read = std::future::ready(Err(error));
        let mut next = std::pin::pin!(UdpTransport::until_reader_stop(
            Some(&mut stopped),
            UdpTransport::receive_with_pending_handoff(Some(pending.as_mut()), read),
        ));
        assert!(
            futures_util::poll!(next.as_mut()).is_pending(),
            "a terminal lookahead must not overtake a received business frame"
        );
        if stop_first {
            shutdown.send(true).unwrap();
            assert!(timeout(Duration::from_secs(1), next)
                .await
                .unwrap()
                .is_none());
            assert_eq!(rx.try_recv().unwrap(), 1);
            assert!(rx.try_recv().is_err());
        } else {
            assert_eq!(rx.try_recv().unwrap(), 1);
            let result = timeout(Duration::from_secs(1), next)
                .await
                .unwrap()
                .expect("still owned")
                .unwrap()
                .expect("actual socket error");
            let error = result.unwrap_err();
            assert_eq!(error.kind(), std::io::ErrorKind::Other);
            assert_eq!(error.to_string(), "permanent descriptor failure fixture");
            assert_eq!(rx.try_recv().unwrap(), 2);
        }
    }
}
