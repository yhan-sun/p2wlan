use super::super::queue::{admission_test_hooks as admission_hooks, PeerPendingQueue};
use super::super::test_support::*;
use super::*;
use crate::config::Config;

#[tokio::test]
async fn lan_direct_snapshot_is_generation_and_commit_bound() {
    let manager = PeerManager::new(Config::generate_default("https://ctrl.test", "net1").unwrap());
    let endpoint: SocketAddr = "192.168.2.11:51850".parse().unwrap();
    let local: SocketAddr = "192.168.2.10:51820".parse().unwrap();
    manager.add_peer(&test_peer("peer-lan", endpoint)).await;
    manager
        .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
            "192.168.2.10".parse().unwrap(),
            24,
        )])
        .await;
    manager
        .add_candidates_with_sources(
            "peer-lan",
            &[endpoint.to_string()],
            &std::collections::HashMap::from([(endpoint.to_string(), "host".to_string())]),
        )
        .await;
    manager
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer-lan",
            endpoint,
            Some(Duration::from_millis(2)),
            Some(local),
        )
        .await;
    manager
        .record_direct_success_with_local_endpoint("peer-lan", Some(endpoint), Some(local))
        .await;

    let generation = manager.current_network_generation_sync();
    let snapshot = manager
        .active_direct_path_snapshot("peer-lan", generation, true)
        .await
        .expect("healthy on-link Direct should publish a fast-path snapshot");
    assert_eq!(snapshot.path, NetworkPath::Direct);
    assert_eq!(snapshot.endpoint, endpoint);
    assert!(manager.active_direct_path_snapshot_is_current_sync("peer-lan", snapshot));

    manager
        .advance_network_generation("fast-path-generation-fence")
        .await;
    assert!(!manager.active_direct_path_snapshot_is_current_sync("peer-lan", snapshot));
}

#[tokio::test]
async fn public_direct_does_not_enter_lan_fast_path() {
    let manager = PeerManager::new(Config::generate_default("https://ctrl.test", "net1").unwrap());
    let endpoint: SocketAddr = "198.51.100.50:51850".parse().unwrap();
    manager.add_peer(&test_peer("peer-public", endpoint)).await;
    manager
        .record_direct_probe_success_with_latency(
            "peer-public",
            endpoint,
            Some(Duration::from_millis(8)),
        )
        .await;
    manager
        .record_direct_success("peer-public", Some(endpoint))
        .await;

    let generation = manager.current_network_generation_sync();
    assert!(
        manager
            .active_direct_path_snapshot("peer-public", generation, true)
            .await
            .is_none(),
        "Public Direct remains on the existing selector path"
    );
}

#[tokio::test]
async fn lan_direct_fast_path_sends_with_cached_session_and_socket() {
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net1").unwrap(),
    ));
    let receiver = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let endpoint = receiver.local_addr().unwrap();
    let local_network = p2pnet_nat::LocalNetwork::new("127.0.0.1".parse().unwrap(), 8);
    peers.add_peer(&test_peer("peer-fast", endpoint)).await;
    peers
        .set_local_interface_networks(vec![local_network])
        .await;
    peers
        .add_candidates_with_sources(
            "peer-fast",
            &[endpoint.to_string()],
            &std::collections::HashMap::from([(endpoint.to_string(), "host".to_string())]),
        )
        .await;
    let local_transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    assert!(
        !local_transport.peer_requires_direct_business_budget("peer-fast"),
        "legacy peers must remain unmanaged and use the existing Direct fast path"
    );
    let local_endpoint = local_transport.local_addr().unwrap();
    peers
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer-fast",
            endpoint,
            Some(Duration::from_millis(1)),
            Some(local_endpoint),
        )
        .await;
    peers
        .record_direct_success_with_local_endpoint(
            "peer-fast",
            Some(endpoint),
            Some(local_endpoint),
        )
        .await;

    let (transport, _outbound_rx) = WireGuardTransport::new();
    let (local_session, _remote_session) = establish_sessions();
    transport.add_session("peer-fast", local_session).await;
    let (_, socket) = local_transport
        .socket_for_peer_endpoint(Some("peer-fast"), Some(endpoint))
        .await
        .unwrap();
    socket.writable().await.unwrap();
    let udp_transport = RwLock::new(Some(local_transport));
    let mut fast_paths = HashMap::new();
    let mut ineligible = HashMap::new();
    let counters_before = global_dataplane_profiler().fast_path_counters();
    let attempt = try_lan_direct_fast_path(
        OutboundPacket {
            room_authorization: None,
            peer_id: "peer-fast".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            packet: vec![0x45, 0, 0, 20],
            trace: None,
        },
        &transport,
        &peers,
        true,
        &udp_transport,
        &mut fast_paths,
        &mut ineligible,
    );
    assert!(matches!(attempt, FastPathAttempt::Sent));
    assert_eq!(fast_paths.len(), 1);
    let counters_after_send = global_dataplane_profiler().fast_path_counters();
    assert!(counters_after_send.hits > counters_before.hits);
    assert!(counters_after_send.misses > counters_before.misses);

    let mut received = [0u8; 2048];
    let (received_len, source) =
        tokio::time::timeout(Duration::from_secs(1), receiver.recv_from(&mut received))
            .await
            .expect("LAN Direct fast path must hand the ciphertext to the exact socket")
            .unwrap();
    assert!(received_len > 0);
    assert_eq!(source.ip(), local_endpoint.ip());

    let (replacement_session, _replacement_remote) = establish_sessions();
    transport
        .replace_session("peer-fast", replacement_session)
        .await;
    let stale_session_attempt = try_lan_direct_fast_path(
        OutboundPacket {
            room_authorization: None,
            peer_id: "peer-fast".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            packet: vec![0x45, 0, 0, 20],
            trace: None,
        },
        &transport,
        &peers,
        true,
        &udp_transport,
        &mut fast_paths,
        &mut ineligible,
    );
    assert!(matches!(
        stale_session_attempt,
        FastPathAttempt::Fallback(_)
    ));
    assert!(fast_paths.is_empty());
    assert!(
        global_dataplane_profiler().fast_path_counters().invalidated
            > counters_after_send.invalidated
    );
}

struct LanWorkerFixture {
    peers: Arc<PeerManager>,
    transport: WireGuardTransport,
    udp_transport: Arc<RwLock<Option<UdpTransport>>>,
    relay_transport: Arc<RwLock<Option<RelayTransport>>>,
    receiver_a: tokio::net::UdpSocket,
    receiver_b: tokio::net::UdpSocket,
    remote_a: p2pnet_wireguard::TransportSession,
    remote_b: p2pnet_wireguard::TransportSession,
    _relay_available_tx: watch::Sender<bool>,
    relay_available_rx: watch::Receiver<bool>,
}

impl LanWorkerFixture {
    async fn new() -> Self {
        let peers = Arc::new(PeerManager::new(
            Config::generate_default("https://ctrl.test", "net1").unwrap(),
        ));
        let receiver_a = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let receiver_b = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
            .await
            .unwrap();
        let local_endpoint = udp.local_addr().unwrap();
        for (peer_id, receiver) in [("peer-a", &receiver_a), ("peer-b", &receiver_b)] {
            let endpoint = receiver.local_addr().unwrap();
            peers.add_peer(&test_peer(peer_id, endpoint)).await;
            // The manager copies this evidence into existing connections;
            // publish it after add_peer so each new connection is on-link.
            peers
                .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
                    "127.0.0.1".parse().unwrap(),
                    8,
                )])
                .await;
            peers
                .add_candidates_with_sources(
                    peer_id,
                    &[endpoint.to_string()],
                    &HashMap::from([(endpoint.to_string(), "host".to_string())]),
                )
                .await;
            peers
                .record_direct_probe_success_with_latency_and_local_endpoint(
                    peer_id,
                    endpoint,
                    Some(Duration::from_millis(1)),
                    Some(local_endpoint),
                )
                .await;
            peers
                .record_direct_success_with_local_endpoint(
                    peer_id,
                    Some(endpoint),
                    Some(local_endpoint),
                )
                .await;
            assert!(!udp.peer_requires_direct_business_budget(peer_id));
            assert!(
                peers
                    .active_direct_path_snapshot(
                        peer_id,
                        peers.current_network_generation_sync(),
                        true,
                    )
                    .await
                    .is_some()
            );
        }
        let (transport, _unused_outbound_rx) = WireGuardTransport::new();
        let (local_a, remote_a) = establish_sessions();
        let (local_b, remote_b) = establish_sessions();
        transport.add_session("peer-a", local_a).await;
        transport.add_session("peer-b", local_b).await;
        let (_relay_available_tx, relay_available_rx) = watch::channel(false);
        Self {
            peers,
            transport,
            udp_transport: Arc::new(RwLock::new(Some(udp))),
            relay_transport: Arc::new(RwLock::new(None)),
            receiver_a,
            receiver_b,
            remote_a,
            remote_b,
            _relay_available_tx,
            relay_available_rx,
        }
    }

    fn spawn(&self) -> (mpsc::Sender<OutboundPacket>, tokio::task::JoinHandle<()>) {
        let (tx, rx) = mpsc::channel(8);
        let (probe_kick_tx, _probe_kick_rx) = watch::channel(0u64);
        let worker = tokio::spawn(run_network_outbound(
            rx,
            self.transport.clone(),
            self.peers.clone(),
            true,
            self.udp_transport.clone(),
            self.relay_transport.clone(),
            self.relay_available_rx.clone(),
            RelayStartupWait {
                relay_expected: false,
                timeout: None,
            },
            probe_kick_tx,
            ConnectionTimeline::new("fast-path-isolation", 0),
        ));
        (tx, worker)
    }
}

fn isolated_packet(peer_id: &str, sequence: u8) -> OutboundPacket {
    OutboundPacket {
        room_authorization: None,
        peer_id: peer_id.to_string(),
        dst_ip: "10.20.0.2".to_string(),
        packet: vec![0x45, 0, 0, sequence],
        trace: None,
    }
}

async fn receive_wire(
    receiver: &tokio::net::UdpSocket,
) -> std::result::Result<Vec<u8>, tokio::time::error::Elapsed> {
    timeout(Duration::from_secs(1), async {
        let mut bytes = [0u8; 2048];
        let (len, _) = receiver.recv_from(&mut bytes).await.unwrap();
        bytes[..len].to_vec()
    })
    .await
}

#[tokio::test]
async fn lan_fast_path_contended_peer_does_not_block_other_peer_and_preserves_fifo() {
    let mut fixture = LanWorkerFixture::new().await;
    // Hold an actual protocol-ordering guard before either packet enters the
    // shared actor. No scheduling delay or socket-buffer saturation is needed
    // to keep A blocked throughout B's complete physical handoff.
    let emit_a = fixture
        .transport
        .acquire_outbound_emit_guard("peer-a")
        .await;
    let (tx, mut worker) = fixture.spawn();
    tx.send(isolated_packet("peer-a", 1)).await.unwrap();
    tx.send(isolated_packet("peer-b", 9)).await.unwrap();
    tx.send(isolated_packet("peer-a", 2)).await.unwrap();
    let wire_b = receive_wire(&fixture.receiver_b).await;
    if wire_b.is_err() {
        worker.abort();
        let _ = (&mut worker).await;
    }
    let wire_b = wire_b.expect("peer B must send while peer A's emit guard is still held");
    assert_eq!(
        fixture.remote_b.decrypt_from_bytes(&wire_b).unwrap(),
        isolated_packet("peer-b", 9).packet,
    );
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());

    drop(emit_a);
    let first = receive_wire(&fixture.receiver_a).await.unwrap();
    let second = receive_wire(&fixture.receiver_a).await.unwrap();
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&first).unwrap(),
        isolated_packet("peer-a", 1).packet
    );
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&second).unwrap(),
        isolated_packet("peer-a", 2).packet
    );
    assert!(
        crate::transport::wire_counter(&first).unwrap()
            < crate::transport::wire_counter(&second).unwrap()
    );
    drop(tx);
    timeout(Duration::from_secs(1), worker)
        .await
        .unwrap()
        .unwrap();
    assert!(
        fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err(),
        "a deferred plaintext packet must never replay an earlier ciphertext"
    );
}

#[tokio::test]
async fn lan_fast_path_deferred_peer_is_cancelled_by_network_generation_change() {
    let fixture = LanWorkerFixture::new().await;
    let emit_a = fixture
        .transport
        .acquire_outbound_emit_guard("peer-a")
        .await;
    let (tx, mut worker) = fixture.spawn();
    tx.send(isolated_packet("peer-a", 1)).await.unwrap();
    tx.send(isolated_packet("peer-b", 9)).await.unwrap();
    let wire_b = receive_wire(&fixture.receiver_b).await;
    if wire_b.is_err() {
        worker.abort();
        let _ = (&mut worker).await;
    }
    wire_b.expect("peer B's handoff must prove A was deferred without blocking ingress");
    fixture
        .peers
        .advance_network_generation("deferred-fast-path-cancellation")
        .await;
    drop(emit_a);
    timeout(Duration::from_secs(1), async {
        loop {
            let loss = fixture.peers.outbound_loss_stats().await;
            if loss
                .drops
                .get(REASON_OUTBOUND_GENERATION_CHANGED)
                .is_some_and(|drop| drop.packets == 1)
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("the old-generation plaintext must terminate with a counted cancellation");
    drop(tx);
    timeout(Duration::from_secs(1), worker)
        .await
        .unwrap()
        .unwrap();
    assert!(
        fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err(),
        "a generation-cancelled peer must never allocate or emit stale ciphertext"
    );
}

#[tokio::test]
async fn lan_fast_path_socket_backpressure_does_not_block_other_peer_or_replay_ciphertext() {
    let mut fixture = LanWorkerFixture::new().await;
    let udp = fixture.udp_transport.read().await.clone().unwrap();
    let mut attempts = udp.inject_udp_send_pending_for_test("peer-a");
    let (tx, mut worker) = fixture.spawn();
    tx.send(isolated_packet("peer-a", 1)).await.unwrap();
    timeout(Duration::from_secs(1), attempts.changed())
        .await
        .unwrap()
        .unwrap();
    assert!(
        *attempts.borrow() > 0,
        "A must reach the exact physical send seam"
    );
    tx.send(isolated_packet("peer-b", 9)).await.unwrap();
    tx.send(isolated_packet("peer-a", 2)).await.unwrap();
    let wire_b = receive_wire(&fixture.receiver_b).await;
    if wire_b.is_err() {
        worker.abort();
        let _ = (&mut worker).await;
    }
    let wire_b = wire_b.expect("B must send while A's socket remains backpressured");
    assert_eq!(
        fixture.remote_b.decrypt_from_bytes(&wire_b).unwrap(),
        isolated_packet("peer-b", 9).packet
    );
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    udp.release_udp_send_pending_for_test("peer-a");
    let first = receive_wire(&fixture.receiver_a).await.unwrap();
    let second = receive_wire(&fixture.receiver_a).await.unwrap();
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&first).unwrap(),
        isolated_packet("peer-a", 1).packet
    );
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&second).unwrap(),
        isolated_packet("peer-a", 2).packet
    );
    assert!(
        crate::transport::wire_counter(&first).unwrap()
            < crate::transport::wire_counter(&second).unwrap()
    );
    drop(tx);
    timeout(Duration::from_secs(1), worker)
        .await
        .unwrap()
        .unwrap();
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
}

#[tokio::test]
async fn lan_fast_path_accepted_handoff_ignores_diagnostics_contention_without_replay() {
    let mut fixture = LanWorkerFixture::new().await;
    let udp = fixture.udp_transport.read().await.clone().unwrap();
    let diagnostics = udp.hold_primary_socket_diagnostics_for_test().await;
    let (tx, mut worker) = fixture.spawn();
    tx.send(isolated_packet("peer-a", 1)).await.unwrap();
    // A really crossed the UDP handoff boundary before B enters the actor.
    // Cancelling a pending post-send diagnostics future and re-parking A1
    // would therefore replay application plaintext and fail the FIFO checks.
    let first = receive_wire(&fixture.receiver_a).await.unwrap();
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&first).unwrap(),
        isolated_packet("peer-a", 1).packet
    );
    tx.send(isolated_packet("peer-b", 9)).await.unwrap();
    tx.send(isolated_packet("peer-a", 2)).await.unwrap();
    let wire_b = receive_wire(&fixture.receiver_b).await;
    if wire_b.is_err() {
        worker.abort();
        let _ = (&mut worker).await;
    }
    wire_b.expect("B must send while accepted A1's diagnostics mutex remains held");
    drop(diagnostics);
    let second = receive_wire(&fixture.receiver_a).await.unwrap();
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&second).unwrap(),
        isolated_packet("peer-a", 2).packet
    );
    assert!(
        crate::transport::wire_counter(&first).unwrap()
            < crate::transport::wire_counter(&second).unwrap()
    );
    drop(tx);
    timeout(Duration::from_secs(1), worker)
        .await
        .unwrap()
        .unwrap();
    assert!(
        fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err(),
        "A1 was already accepted and must never be re-encrypted or replayed"
    );
}

fn install_loss_sink(
    fixture: &LanWorkerFixture,
) -> Arc<tokio::sync::Mutex<crate::peer::OutboundLossCounters>> {
    let sink = Arc::new(tokio::sync::Mutex::new(
        crate::peer::OutboundLossCounters::default(),
    ));
    fixture.transport.set_outbound_loss_sink(Some(sink.clone()));
    fixture.peers.set_outbound_loss_sink(sink.clone());
    sink
}

#[tokio::test(start_paused = true)]
async fn lan_terminal_report_deadline_does_not_claim_blocked_accounting() {
    let fixture = LanWorkerFixture::new().await;
    let sink = install_loss_sink(&fixture);
    let held = sink.lock().await;
    let timeline = ConnectionTimeline::new("terminal-accounting-deadline", 0);
    let report = tokio::spawn({
        let transport = fixture.transport.clone();
        let peers = fixture.peers.clone();
        let timeline = timeline.clone();
        async move {
            super::super::queue::report_fast_path_terminal(
                &transport,
                &peers,
                "peer-a",
                peers.current_network_generation_sync(),
                4,
                REASON_OUTBOUND_ENCRYPT_FAILED,
                "test terminal".into(),
                &timeline,
                None,
            )
            .await;
        }
    });
    tokio::task::yield_now().await;
    assert!(!report.is_finished());
    tokio::time::advance(OUTBOUND_SEND_TIMEOUT).await;
    report.await.unwrap();
    assert!(held.drops.is_empty());
    let events = timeline.snapshot().events;
    assert!(events.iter().any(|event| event
        .detail
        .as_deref()
        .is_some_and(|detail| detail.contains("accounting_complete=false")
            && detail.contains("phase=loss_accounting"))));
}

#[tokio::test(start_paused = true)]
async fn lan_terminal_report_counts_loss_before_bounded_health_wait() {
    let fixture = LanWorkerFixture::new().await;
    let sink = install_loss_sink(&fixture);
    let generation = fixture.peers.current_network_generation_sync();
    let path = fixture
        .peers
        .active_direct_path_snapshot("peer-a", generation, true)
        .await
        .unwrap();
    let epoch = fixture.peers.network_epoch_gate();
    let held = epoch.lock().await;
    let timeline = ConnectionTimeline::new("terminal-health-deadline", 0);
    let report = tokio::spawn({
        let transport = fixture.transport.clone();
        let peers = fixture.peers.clone();
        let timeline = timeline.clone();
        async move {
            super::super::queue::report_fast_path_terminal(
                &transport,
                &peers,
                "peer-a",
                generation,
                4,
                REASON_DIRECT_DELIVERY_UNCERTAIN,
                "test terminal".into(),
                &timeline,
                Some((path, None)),
            )
            .await;
        }
    });
    tokio::task::yield_now().await;
    assert_eq!(
        sink.lock().await.drops[REASON_DIRECT_DELIVERY_UNCERTAIN].packets,
        1
    );
    assert!(!report.is_finished());
    tokio::time::advance(OUTBOUND_SEND_TIMEOUT).await;
    report.await.unwrap();
    let events = timeline.snapshot().events;
    assert!(events.iter().any(|event| event
        .detail
        .as_deref()
        .is_some_and(|detail| detail.contains("accounting_complete=true")
            && detail.contains("phase=path_health"))));
    drop(held);
    assert!(fixture
        .peers
        .active_direct_path_snapshot_is_current_sync("peer-a", path));
}

#[tokio::test]
async fn lan_business_handoff_rejects_a_detached_dynamic_socket() {
    let fixture = LanWorkerFixture::new().await;
    let (inbound_tx, _inbound_rx) = mpsc::channel(8);
    let udp = fixture
        .udp_transport
        .read()
        .await
        .clone()
        .unwrap()
        .with_inbound_channel(inbound_tx);
    let generation = fixture.peers.current_network_generation_sync();
    let (index, socket) = udp.bind_fresh_punch_socket().await.unwrap();
    let lease = udp
        .attach_dynamic_punch_socket("peer-a", index, socket.clone(), generation, 1, None)
        .await
        .unwrap();
    assert!(
        lease
            .commit_and_pin_for_test(&udp, "peer-a", index, generation, 1)
            .await
    );
    assert!(lease.finalize().await);
    socket.writable().await.unwrap();
    let endpoint = fixture.receiver_a.local_addr().unwrap();
    let encrypted = EncryptedPeerPacket {
        room_authorization: None,
        peer_id: "peer-a".into(),
        dst_ip: "10.20.0.2".into(),
        wire_bytes: vec![4, 0, 1, 2],
        is_business: true,
    };
    let epoch = fixture.peers.network_epoch_gate();
    let held = epoch.lock().await;
    assert!(udp
        .try_send_lan_business_packet_on_socket(
            &socket,
            index,
            &encrypted,
            endpoint,
            udp.inbound_publication_owner()
        )
        .is_ok());
    drop(held);
    assert_eq!(
        receive_wire(&fixture.receiver_a).await.unwrap(),
        encrypted.wire_bytes
    );
    udp.detach_dynamic_socket_by_index(index, "test-retained-business-arc")
        .await;
    let held = epoch.lock().await;
    assert!(matches!(
        udp.try_send_lan_business_packet_on_socket(
            &socket,
            index,
            &encrypted,
            endpoint,
            udp.inbound_publication_owner()
        ),
        Err(DirectBusinessUdpSendError::StaleToken)
    ));
    drop(held);
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
}

#[tokio::test]
async fn lan_business_publication_contention_returns_known_not_sent() {
    let fixture = LanWorkerFixture::new().await;
    let udp = fixture.udp_transport.read().await.clone().unwrap();
    let endpoint = fixture.receiver_a.local_addr().unwrap();
    let (index, socket) = udp
        .socket_for_peer_endpoint(Some("peer-a"), Some(endpoint))
        .await
        .unwrap();
    socket.writable().await.unwrap();
    let encrypted = EncryptedPeerPacket {
        room_authorization: None,
        peer_id: "peer-a".into(),
        dst_ip: "10.20.0.2".into(),
        wire_bytes: vec![4, 0, 1, 2],
        is_business: true,
    };
    let runtime = udp.dplpmtud_runtime();
    runtime.with_business_publication_gate(|| {
        assert!(matches!(
            udp.try_send_lan_business_packet_on_socket(
                &socket,
                index,
                &encrypted,
                endpoint,
                udp.inbound_publication_owner()
            ),
            Err(DirectBusinessUdpSendError::WouldBlock)
        ));
    });
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
}

#[tokio::test]
async fn lan_fast_path_emsgsize_reports_local_mtu_without_degrading_direct() {
    let fixture = LanWorkerFixture::new().await;
    let udp = fixture.udp_transport.read().await.clone().unwrap();
    let endpoint = fixture.receiver_a.local_addr().unwrap();
    let (_, socket) = udp
        .socket_for_peer_endpoint(Some("peer-a"), Some(endpoint))
        .await
        .unwrap();
    socket.writable().await.unwrap();
    let generation = fixture.peers.current_network_generation_sync();
    let path = fixture
        .peers
        .active_direct_path_snapshot("peer-a", generation, true)
        .await
        .unwrap();
    let mut feedback_rx = fixture.peers.subscribe_local_mtu_feedback();
    let mut packet = isolated_packet("peer-a", 1);
    packet.packet = Ipv4Packet::build_icmp_echo_request(
        "10.20.0.1".parse().unwrap(),
        "10.20.0.2".parse().unwrap(),
        1,
        1,
        &[7; 128],
    );
    let expected_mtu = (packet.packet.len() - 1) as u16;
    udp.inject_direct_business_emsgsize_once_for_test();
    let outcome = try_lan_direct_fast_path(
        packet,
        &fixture.transport,
        &fixture.peers,
        true,
        &fixture.udp_transport,
        &mut HashMap::new(),
        &mut HashMap::new(),
    );
    assert!(matches!(
        outcome,
        FastPathAttempt::Terminal {
            reason_code: REASON_DIRECT_BUSINESS_EMSGSIZE,
            ..
        }
    ));
    let feedback = feedback_rx.try_recv().unwrap();
    assert_eq!(&feedback[20..22], &[3, 4]);
    assert_eq!(
        u16::from_be_bytes([feedback[26], feedback[27]]),
        expected_mtu
    );
    assert!(fixture
        .peers
        .active_direct_path_snapshot_is_current_sync("peer-a", path));
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
}

#[tokio::test]
async fn delayed_terminal_report_cannot_degrade_a_replacement_direct_commit() {
    let fixture = LanWorkerFixture::new().await;
    let sink = install_loss_sink(&fixture);
    let generation = fixture.peers.current_network_generation_sync();
    let old = fixture
        .peers
        .active_direct_path_snapshot("peer-a", generation, true)
        .await
        .unwrap();
    let endpoint = fixture.receiver_b.local_addr().unwrap();
    let udp = fixture.udp_transport.read().await.clone().unwrap();
    let local = udp.local_addr().unwrap();
    fixture
        .peers
        .add_candidates_with_sources(
            "peer-a",
            &[endpoint.to_string()],
            &HashMap::from([(endpoint.to_string(), "host".to_string())]),
        )
        .await;
    fixture
        .peers
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer-a",
            endpoint,
            Some(Duration::from_millis(1)),
            Some(local),
        )
        .await;
    fixture
        .peers
        .record_direct_success_with_local_endpoint("peer-a", Some(endpoint), Some(local))
        .await;
    let current = fixture
        .peers
        .active_direct_path_snapshot("peer-a", generation, true)
        .await
        .unwrap();
    assert_ne!(old.direct_commit_seq, current.direct_commit_seq);
    assert_ne!(old.endpoint, current.endpoint);
    super::super::queue::report_fast_path_terminal(
        &fixture.transport,
        &fixture.peers,
        "peer-a",
        generation,
        4,
        REASON_DIRECT_DELIVERY_UNCERTAIN,
        "late old-path terminal".into(),
        &ConnectionTimeline::new("delayed-terminal-fence", 0),
        Some((old, Some(local))),
    )
    .await;
    assert_eq!(
        sink.lock().await.drops[REASON_DIRECT_DELIVERY_UNCERTAIN].packets,
        1
    );
    assert!(fixture
        .peers
        .active_direct_path_snapshot_is_current_sync("peer-a", current));
    assert!(
        fixture
            .peers
            .record_direct_failure_for_active_path_snapshot(
                "peer-a",
                current,
                REASON_DIRECT_SEND_FAILED,
                "current-path failure",
                Some(local)
            )
            .await
    );
    assert!(!fixture.peers.is_direct_sync("peer-a"));
}

struct AdmissionWorker {
    tx: mpsc::Sender<OutboundPacket>,
    task: tokio::task::JoinHandle<()>,
    hook: Arc<admission_hooks::WorkerHook>,
    events: mpsc::UnboundedReceiver<Option<admission_hooks::Scan>>,
    timeline: Arc<ConnectionTimeline>,
}

#[derive(Clone, Copy)]
struct AdmissionIdentity {
    path_a: ActivePathSnapshot,
    path_b: ActivePathSnapshot,
    session_a: u64,
    session_b: u64,
}

impl LanWorkerFixture {
    async fn admission_identity(&self) -> AdmissionIdentity {
        let generation = self.peers.current_network_generation_sync();
        AdmissionIdentity {
            path_a: self
                .peers
                .active_direct_path_snapshot("peer-a", generation, true)
                .await
                .unwrap(),
            path_b: self
                .peers
                .active_direct_path_snapshot("peer-b", generation, true)
                .await
                .unwrap(),
            session_a: self
                .transport
                .try_session_status("peer-a")
                .unwrap()
                .active_session_instance
                .unwrap(),
            session_b: self
                .transport
                .try_session_status("peer-b")
                .unwrap()
                .active_session_instance
                .unwrap(),
        }
    }

    async fn spawn_admission_worker(
        &self,
        initial_pending: HashMap<String, PeerPendingQueue>,
        pause_scan: Option<admission_hooks::Scan>,
    ) -> AdmissionWorker {
        let (tx, rx) = mpsc::channel(2);
        let (probe_kick_tx, _probe_kick_rx) = watch::channel(0u64);
        let (hook, mut events) = admission_hooks::WorkerHook::new(initial_pending, pause_scan);
        let timeline = ConnectionTimeline::new("admission-isolation", 0);
        let task = tokio::spawn(admission_hooks::WORKER.scope(
            hook.clone(),
            run_network_outbound(
                rx,
                self.transport.clone(),
                self.peers.clone(),
                true,
                self.udp_transport.clone(),
                self.relay_transport.clone(),
                self.relay_available_rx.clone(),
                RelayStartupWait {
                    relay_expected: false,
                    timeout: None,
                },
                probe_kick_tx,
                timeline.clone(),
            ),
        ));
        assert_eq!(
            timeout(Duration::from_secs(1), events.recv())
                .await
                .expect("instrumented worker must reach its idle select")
                .expect("worker readiness event"),
            None,
        );
        AdmissionWorker {
            tx,
            task,
            hook,
            events,
            timeline,
        }
    }
}

/// Capacity, rather than a dequeue notification alone, proves both original
/// entries left the bounded ingress channel. The wire assertions below then
/// rule out implementations which drain by losing or misidentifying entries.
async fn admission_channel_drained(worker: &mut AdmissionWorker) -> bool {
    let drained = matches!(
        timeout(Duration::from_secs(1), worker.tx.reserve_many(2)).await,
        Ok(Ok(_)),
    );
    if !drained {
        worker.task.abort();
        let _ = (&mut worker.task).await;
    }
    drained
}

fn enqueue_admission_head(worker: &AdmissionWorker) {
    worker.tx.try_send(isolated_packet("peer-a", 1)).unwrap();
    worker.tx.try_send(isolated_packet("peer-b", 9)).unwrap();
    assert_eq!(worker.tx.capacity(), 0, "the input must start full");
}

async fn verify_admission_fifo_and_identity(
    fixture: &mut LanWorkerFixture,
    worker: AdmissionWorker,
    identity: AdmissionIdentity,
) {
    let first = match receive_wire(&fixture.receiver_a).await {
        Ok(first) => first,
        Err(err) => {
            let losses = timeout(
                Duration::from_millis(100),
                fixture.peers.outbound_loss_stats(),
            )
            .await;
            panic!(
                "original A1 must survive contention and reach the wire: {err:?}; worker_finished={} epoch_available={} path_a={:?} session_a={:?} losses={losses:?} timeline={:?}",
                worker.task.is_finished(),
                fixture.peers.network_epoch_gate().try_lock().is_ok(),
                fixture.peers.committed_business_path_snapshot_sync("peer-a"),
                fixture.transport.try_session_status("peer-a"),
                worker.timeline.snapshot().events,
            );
        }
    };
    let second = receive_wire(&fixture.receiver_a)
        .await
        .expect("newer A2 must share A1's FIFO after contention");
    let other = receive_wire(&fixture.receiver_b)
        .await
        .expect("B must survive admission contention and reach its own wire");
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&first).unwrap(),
        isolated_packet("peer-a", 1).packet,
    );
    assert_eq!(
        fixture.remote_a.decrypt_from_bytes(&second).unwrap(),
        isolated_packet("peer-a", 2).packet,
    );
    assert_eq!(
        fixture.remote_b.decrypt_from_bytes(&other).unwrap(),
        isolated_packet("peer-b", 9).packet,
    );
    assert!(
        crate::transport::wire_counter(&first).unwrap()
            < crate::transport::wire_counter(&second).unwrap(),
        "A's FIFO must preserve ascending authenticated counters",
    );
    assert!(fixture
        .peers
        .active_direct_path_snapshot_is_current_sync("peer-a", identity.path_a));
    assert!(fixture
        .peers
        .active_direct_path_snapshot_is_current_sync("peer-b", identity.path_b));
    assert_eq!(
        fixture
            .transport
            .try_session_status("peer-a")
            .unwrap()
            .active_session_instance,
        Some(identity.session_a),
    );
    assert_eq!(
        fixture
            .transport
            .try_session_status("peer-b")
            .unwrap()
            .active_session_instance,
        Some(identity.session_b),
    );
    drop(worker.tx);
    timeout(Duration::from_secs(1), worker.task)
        .await
        .expect("worker shutdown must finish after authority locks release")
        .unwrap();
    assert!(fixture.peers.outbound_loss_stats().await.drops.is_empty());
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert!(fixture.receiver_b.try_recv(&mut [0u8; 2048]).is_err());
}

#[tokio::test]
async fn direct_fallback_drains_ingress_while_network_epoch_is_held() {
    let mut fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let identity = fixture.admission_identity().await;
    let mut worker = fixture.spawn_admission_worker(HashMap::new(), None).await;
    let epoch = fixture.peers.network_epoch_gate();
    let held = epoch.lock().await;
    enqueue_admission_head(&worker);
    let drained = admission_channel_drained(&mut worker).await;
    if drained {
        worker.tx.try_send(isolated_packet("peer-a", 2)).unwrap();
    }
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert!(fixture.receiver_b.try_recv(&mut [0u8; 2048]).is_err());
    drop(held);
    assert!(drained, "epoch contention must not occupy shared ingress");
    verify_admission_fifo_and_identity(&mut fixture, worker, identity).await;
}

#[tokio::test]
async fn direct_fallback_drains_ingress_while_connection_writer_is_held() {
    let mut fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let identity = fixture.admission_identity().await;
    let mut worker = fixture.spawn_admission_worker(HashMap::new(), None).await;
    // The worker has no cached fast entry. Its read-only snapshot attempt
    // therefore falls back while this actual authority writer is held.
    let held = fixture.peers.hold_connections_writer_for_test().await;
    enqueue_admission_head(&worker);
    let drained = admission_channel_drained(&mut worker).await;
    if drained {
        worker.tx.try_send(isolated_packet("peer-a", 2)).unwrap();
    }
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert!(fixture.receiver_b.try_recv(&mut [0u8; 2048]).is_err());
    drop(held);
    assert!(
        drained,
        "connection-map writer contention must not occupy shared ingress",
    );
    verify_admission_fifo_and_identity(&mut fixture, worker, identity).await;
}

#[tokio::test]
async fn direct_fallback_drains_ingress_while_udp_slot_writer_is_held() {
    let mut fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let identity = fixture.admission_identity().await;
    let mut worker = fixture.spawn_admission_worker(HashMap::new(), None).await;
    let held = fixture.udp_transport.write().await;
    enqueue_admission_head(&worker);
    let drained = admission_channel_drained(&mut worker).await;
    if drained {
        worker.tx.try_send(isolated_packet("peer-a", 2)).unwrap();
    }
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert!(fixture.receiver_b.try_recv(&mut [0u8; 2048]).is_err());
    drop(held);
    assert!(
        drained,
        "UDP slot replacement must not occupy shared ingress"
    );
    verify_admission_fifo_and_identity(&mut fixture, worker, identity).await;
}

#[tokio::test]
async fn direct_fallback_drains_ingress_while_relay_slot_writer_is_held() {
    let mut fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let identity = fixture.admission_identity().await;
    let mut worker = fixture.spawn_admission_worker(HashMap::new(), None).await;
    // Existing emit contention already has a nonblocking fast fallback.
    // Holding both guards forces both LAN peers through that fallback, so
    // this test reaches the otherwise unnecessary shared Relay slot read.
    let emit_a = fixture
        .transport
        .acquire_outbound_emit_guard("peer-a")
        .await;
    let emit_b = fixture
        .transport
        .acquire_outbound_emit_guard("peer-b")
        .await;
    let held = fixture.relay_transport.write().await;
    enqueue_admission_head(&worker);
    let drained = admission_channel_drained(&mut worker).await;
    if drained {
        worker.tx.try_send(isolated_packet("peer-a", 2)).unwrap();
    }
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert!(fixture.receiver_b.try_recv(&mut [0u8; 2048]).is_err());
    drop(held);
    drop(emit_a);
    drop(emit_b);
    assert!(
        drained,
        "Relay slot replacement must not occupy Direct fallback ingress",
    );
    verify_admission_fifo_and_identity(&mut fixture, worker, identity).await;
}

#[tokio::test]
async fn session_registry_contention_remains_per_peer_after_direct_fallback() {
    let mut fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let identity = fixture.admission_identity().await;
    let mut worker = fixture.spawn_admission_worker(HashMap::new(), None).await;
    let held = fixture.transport.hold_session_registry_for_test().await;
    enqueue_admission_head(&worker);
    let drained = admission_channel_drained(&mut worker).await;
    if drained {
        worker.tx.try_send(isolated_packet("peer-a", 2)).unwrap();
    }
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert!(fixture.receiver_b.try_recv(&mut [0u8; 2048]).is_err());
    drop(held);
    assert!(
        drained,
        "session registry waits must remain in per-peer tasks"
    );
    verify_admission_fifo_and_identity(&mut fixture, worker, identity).await;
}

async fn shared_scan_must_drain_ingress(scan: admission_hooks::Scan) {
    let mut fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let identity = fixture.admission_identity().await;
    let pending = admission_hooks::confirmed_direct_queue(
        identity.path_a.generation,
        isolated_packet("peer-a", 1),
    );
    let mut worker = fixture.spawn_admission_worker(pending, Some(scan)).await;
    if scan == admission_hooks::Scan::DirectNotify {
        // A stored permit is a real advisory wakeup; no path truth is changed.
        fixture.peers.direct_commit_notify().notify_one();
    }
    assert_eq!(
        timeout(Duration::from_secs(1), worker.events.recv())
            .await
            .expect("target scan must be selected before taking authority lock")
            .expect("scan barrier event"),
        Some(scan),
    );
    // The scan already owns the actor, before input becomes ready. Releasing
    // its barrier under this lock rules out select scheduling as a false pass.
    let epoch = fixture.peers.network_epoch_gate();
    let held = epoch.lock().await;
    worker.tx.try_send(isolated_packet("peer-a", 2)).unwrap();
    worker.tx.try_send(isolated_packet("peer-b", 9)).unwrap();
    assert_eq!(worker.tx.capacity(), 0);
    worker.hook.release_scan();
    let drained = admission_channel_drained(&mut worker).await;
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert!(fixture.receiver_b.try_recv(&mut [0u8; 2048]).is_err());
    drop(held);
    assert!(
        drained,
        "selected {scan:?} shared scan must not wait on epoch before draining ingress",
    );
    verify_admission_fifo_and_identity(&mut fixture, worker, identity).await;
}

#[tokio::test]
async fn maintenance_scan_does_not_stop_ingress_drain() {
    shared_scan_must_drain_ingress(admission_hooks::Scan::Ticker).await;
}

#[tokio::test]
async fn direct_notification_scan_does_not_stop_ingress_drain() {
    shared_scan_must_drain_ingress(admission_hooks::Scan::DirectNotify).await;
}

#[tokio::test]
async fn shutdown_during_emit_admission_never_starts_a_physical_handoff() {
    let fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let generation = fixture.peers.current_network_generation_sync();
    let queue = admission_hooks::confirmed_direct_queue(generation, isolated_packet("peer-a", 1))
        .remove("peer-a")
        .unwrap();
    let held = fixture
        .transport
        .acquire_outbound_emit_guard("peer-a")
        .await;
    let stopping = Arc::new(AtomicBool::new(false));
    let mut work = Box::pin(super::super::queue::flush_one_peer_until_stopped(
        "peer-a".into(),
        queue,
        fixture.transport.clone(),
        fixture.peers.clone(),
        true,
        fixture.udp_transport.clone(),
        fixture.relay_transport.clone(),
        false,
        ConnectionTimeline::new("stop-during-admission", 0),
        stopping.clone(),
    ));
    // All authority reads are uncontended. A single poll reaches the actual
    // held emit guard in the bounded preparation future, without a sleep.
    assert!(work.as_mut().now_or_never().is_none());
    stopping.store(true, Ordering::Release);
    drop(held);
    let (_, remaining) = timeout(Duration::from_secs(1), work).await.unwrap();
    assert!(admission_hooks::queue_view(&remaining).1.is_empty());
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    let stats = fixture.peers.outbound_loss_stats().await;
    assert_eq!(stats.drops[REASON_OUTBOUND_WORKER_STOPPED].packets, 1);
}

#[tokio::test]
async fn original_delivery_deadline_bounds_emit_admission_and_never_renews_plaintext() {
    let fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let generation = fixture.peers.current_network_generation_sync();
    let mut queue =
        admission_hooks::confirmed_direct_queue(generation, isolated_packet("peer-a", 1))
            .remove("peer-a")
            .unwrap();
    let deadline = Instant::now() + Duration::from_millis(30);
    admission_hooks::set_delivery_deadline(&mut queue, deadline);
    let held = fixture
        .transport
        .acquire_outbound_emit_guard("peer-a")
        .await;
    let mut work = Box::pin(super::super::queue::flush_one_peer_until_stopped(
        "peer-a".into(),
        queue,
        fixture.transport.clone(),
        fixture.peers.clone(),
        true,
        fixture.udp_transport.clone(),
        fixture.relay_transport.clone(),
        false,
        ConnectionTimeline::new("deadline-during-admission", 0),
        Arc::new(AtomicBool::new(false)),
    ));
    assert!(work.as_mut().now_or_never().is_none());
    // The real preparation deadline drives completion while the guard stays
    // held; no artificial scheduling sleep or socket saturation is involved.
    let (_, remaining) = timeout(Duration::from_secs(1), work).await.unwrap();
    let (retained_deadline, packets) = admission_hooks::queue_view(&remaining);
    assert_eq!(retained_deadline, Some(deadline));
    assert_eq!(packets, vec![isolated_packet("peer-a", 1).packet]);
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    drop(held);
    let (_, expired) = super::super::queue::flush_one_peer(
        "peer-a".into(),
        remaining,
        fixture.transport.clone(),
        fixture.peers.clone(),
        true,
        fixture.udp_transport.clone(),
        fixture.relay_transport.clone(),
        false,
        ConnectionTimeline::new("expired-original-deadline", 0),
    )
    .await;
    assert!(admission_hooks::queue_view(&expired).1.is_empty());
    assert!(fixture.receiver_a.try_recv(&mut [0u8; 2048]).is_err());
    assert_eq!(
        fixture.peers.outbound_loss_stats().await.drops[REASON_OUTBOUND_DELIVERY_DEADLINE].packets,
        1
    );
}

struct ConfirmedDplpmtudLanPeer {
    udp: UdpTransport,
    receiver: tokio::net::UdpSocket,
    remote_endpoint: SocketAddr,
    remote_session: p2pnet_wireguard::TransportSession,
    confirmed_budget: usize,
    runtime: crate::dplpmtud::DplpmtudRuntime,
    now: tokio::time::Instant,
}

async fn setup_confirmed_dplpmtud_lan_peer(
    fixture: &LanWorkerFixture,
    peer_id: &str,
) -> ConfirmedDplpmtudLanPeer {
    let udp = fixture.udp_transport.read().await.clone().unwrap();
    udp.set_inbound_publication_owner(707);
    let receiver = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let remote_endpoint = receiver.local_addr().unwrap();
    let local_endpoint = udp.local_addr().unwrap();

    fixture
        .peers
        .add_peer(&test_peer(peer_id, remote_endpoint))
        .await;
    fixture
        .peers
        .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
            "127.0.0.1".parse().unwrap(),
            8,
        )])
        .await;
    fixture
        .peers
        .add_candidates_with_sources(
            peer_id,
            &[remote_endpoint.to_string()],
            &HashMap::from([(remote_endpoint.to_string(), "host".to_string())]),
        )
        .await;
    let (local_c, remote_session) = establish_sessions();
    fixture.transport.add_session(peer_id, local_c).await;

    let generation = fixture.peers.current_network_generation_sync();
    let peer_session_generation = fixture.peers.peer_session_generation_sync(peer_id).unwrap();
    let remote_candidate_epoch = fixture
        .peers
        .current_remote_candidate_epoch(peer_id)
        .await
        .unwrap();
    let epoch =
        crate::peer::PathEpoch::new(generation, peer_session_generation, remote_candidate_epoch);
    let validation = crate::peer::DirectValidationIdentity::authenticated_ack(
        epoch,
        91,
        17,
        Some(remote_endpoint),
        remote_endpoint,
    );
    assert!(
        fixture
            .peers
            .mark_direct_validation_started(
                peer_id,
                crate::peer::DirectValidationIdentity::owned(
                    epoch,
                    91,
                    Some(17),
                    Some(remote_endpoint),
                ),
            )
            .await
    );
    fixture
        .peers
        .record_direct_probe_success_with_latency_and_local_endpoint(
            peer_id,
            remote_endpoint,
            Some(Duration::from_millis(1)),
            Some(local_endpoint),
        )
        .await;
    {
        let epoch_gate = fixture.peers.network_epoch_gate();
        let epoch_guard = epoch_gate.lock().await;
        assert!(
            fixture
                .peers
                .record_direct_success_for_generation_with_local_endpoint_and_latency_in_epoch_for_remote_epoch(
                    &epoch_guard,
                    peer_id,
                    Some(remote_endpoint),
                    generation,
                    Some(local_endpoint),
                    Some(Duration::from_millis(1)),
                    Some(remote_candidate_epoch),
                    Some(validation),
                )
                .await
        );
    }

    assert!(udp.mark_peer_dplpmtud_supported(peer_id, peer_session_generation));
    assert!(udp.peer_requires_direct_business_budget(peer_id));
    let identity = crate::dplpmtud::DplpmtudPathIdentity::from_committed_validation(
        peer_id,
        validation,
        remote_endpoint,
        local_endpoint,
        udp.transport_instance_id(),
        0,
    )
    .unwrap();
    let runtime = udp.dplpmtud_runtime();
    let now = tokio::time::Instant::now();
    let lease = runtime
        .install_path(identity.clone(), true, now)
        .worker
        .unwrap();
    let plan = runtime
        .schedule_probe(peer_id, &identity, lease.worker_owner_token, now)
        .unwrap();
    assert!(runtime.begin_probe_send(&plan, now));
    runtime.finish_probe_send(&plan, Ok(()), now + Duration::from_millis(1));
    assert_eq!(
        runtime.try_accept_ack(
            peer_id,
            &identity,
            plan.wire_token,
            crate::dplpmtud::DplpmtudAckIngress {
                remote_endpoint,
                local_endpoint,
                socket: identity.socket,
            },
            now + Duration::from_millis(2),
        ),
        crate::dplpmtud::DplpmtudTransitionDecision::Applied
    );
    let (_, socket) = udp
        .socket_for_peer_endpoint(Some(peer_id), Some(remote_endpoint))
        .await
        .unwrap();
    socket.writable().await.unwrap();
    assert!(matches!(
        udp.try_prepare_direct_business_send_sync(peer_id, remote_endpoint),
        Ok(crate::udp::DirectBusinessBudgetGate::Ready(_))
    ));
    let confirmed_budget = runtime
        .direct_business_budget_entry(peer_id)
        .and_then(|entry| entry.update.budget)
        .unwrap()
        .overlay_payload_budget
        .0 as usize;
    ConfirmedDplpmtudLanPeer {
        udp,
        receiver,
        remote_endpoint,
        remote_session,
        confirmed_budget,
        runtime,
        now,
    }
}

#[tokio::test]
async fn lan_direct_fast_path_supports_confirmed_dplpmtud_budget_and_enforces_limits() {
    let fixture = LanWorkerFixture::new().await;
    let peer_id = "peer-dpl";
    let mut setup = setup_confirmed_dplpmtud_lan_peer(&fixture, peer_id).await;
    let _ = setup.udp;

    let mut fast_paths = HashMap::new();
    let mut ineligible = HashMap::new();
    let hits_before = global_dataplane_profiler().fast_path_counters().hits;
    let valid_payload = Ipv4Packet::build_icmp_echo_request(
        "10.20.0.1".parse().unwrap(),
        "10.20.0.2".parse().unwrap(),
        7,
        1,
        &[0x33; 32],
    );
    let mut valid_packet = isolated_packet(peer_id, 1);
    valid_packet.packet = valid_payload.clone();
    let attempt = try_lan_direct_fast_path(
        valid_packet,
        &fixture.transport,
        &fixture.peers,
        true,
        &fixture.udp_transport,
        &mut fast_paths,
        &mut ineligible,
    );
    assert!(matches!(attempt, FastPathAttempt::Sent));
    assert!(global_dataplane_profiler().fast_path_counters().hits > hits_before);
    let wire = receive_wire(&setup.receiver).await.unwrap();
    assert_eq!(
        setup.remote_session.decrypt_from_bytes(&wire).unwrap(),
        valid_payload
    );

    // Oversize packets exceeding confirmed overlay budget must NOT take the fast path.
    let mut oversized_packet = isolated_packet(peer_id, 2);
    oversized_packet.packet = Ipv4Packet::build_icmp_echo_request(
        "10.20.0.1".parse().unwrap(),
        "10.20.0.2".parse().unwrap(),
        7,
        2,
        &vec![0x44; setup.confirmed_budget + 10],
    );
    assert!(matches!(
        try_lan_direct_fast_path(
            oversized_packet,
            &fixture.transport,
            &fixture.peers,
            true,
            &fixture.udp_transport,
            &mut fast_paths,
            &mut ineligible,
        ),
        FastPathAttempt::Fallback(_)
    ));
    assert!(setup.receiver.try_recv(&mut [0u8; 2048]).is_err());

    // Revoking the DPLPMTUD budget stops fast-path transmission without bypassing gate.
    setup.runtime.cancel_peer(
        peer_id,
        "fast_path_budget_revoked",
        setup.now + Duration::from_secs(1),
    );
    assert!(matches!(
        try_lan_direct_fast_path(
            isolated_packet(peer_id, 3),
            &fixture.transport,
            &fixture.peers,
            true,
            &fixture.udp_transport,
            &mut fast_paths,
            &mut ineligible,
        ),
        FastPathAttempt::Fallback(_)
    ));
    assert!(setup.receiver.try_recv(&mut [0u8; 2048]).is_err());
    let _ = setup.remote_endpoint;
}

#[tokio::test]
async fn lan_direct_worker_applies_opt_in_business_padding_16() {
    let mut fixture = LanWorkerFixture::new().await;
    fixture.transport = fixture.transport.with_business_padding_16(true);
    let peer_id = "peer-dpl";
    let mut setup = setup_confirmed_dplpmtud_lan_peer(&fixture, peer_id).await;
    let (tx, rx) = mpsc::channel(1);
    let (probe_kick, _probe_rx) = watch::channel(0);
    let worker = tokio::spawn(run_network_outbound_with_request_carriage(
        RawOutboundReceiver::from(rx),
        fixture.transport.clone(),
        fixture.peers.clone(),
        true,
        fixture.udp_transport.clone(),
        fixture.relay_transport.clone(),
        fixture.relay_available_rx.clone(),
        RelayStartupWait {
            relay_expected: false,
            timeout: None,
        },
        probe_kick,
        ConnectionTimeline::new("lan-business-padding", 0),
    ));

    let pool = p2pnet_crypto::packet_buf::BufPool::default();
    for pooled in [false, true] {
        let original = Ipv4Packet::build_icmp_echo_request(
            "10.20.0.1".parse().unwrap(),
            "10.20.0.2".parse().unwrap(),
            7,
            u16::from(pooled),
            b"x",
        );
        assert_eq!(original.len(), 29);
        assert!(setup.confirmed_budget >= 32);
        let mut packet = isolated_packet(peer_id, 0);
        let delivery = if pooled {
            let mut buffer = pool.acquire(original.len()).unwrap();
            buffer.read_space().copy_from_slice(&original);
            assert!(buffer.set_read_len(original.len()));
            packet.packet.clear();
            RawRequestDelivery::pooled(packet, buffer)
        } else {
            packet.packet = original.clone();
            packet.into()
        };
        tx.send(delivery).await.unwrap();
        let wire = receive_wire(&setup.receiver).await.unwrap();
        assert_eq!(wire.len(), 64, "pooled={pooled}");
        assert_eq!(
            setup.remote_session.decrypt_from_bytes(&wire).unwrap(),
            original
        );
    }
    drop(tx);
    timeout(Duration::from_secs(1), worker)
        .await
        .unwrap()
        .unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn lan_direct_fast_path_publishes_and_retires_kernel_read_view_for_dplpmtud_peer() {
    use std::sync::atomic::{AtomicBool, Ordering};
    use tracing_subscriber::prelude::*;

    struct CaptureDuringFastSend {
        peers: Arc<PeerManager>,
        peer_id: &'static str,
        captured: Arc<std::sync::Mutex<Option<crate::peer::OriginalKernelReadPeer>>>,
    }
    impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for CaptureDuringFastSend {
        fn on_event(
            &self,
            event: &tracing::Event<'_>,
            _: tracing_subscriber::layer::Context<'_, S>,
        ) {
            #[derive(Default)]
            struct FastSendEvent(bool);
            impl tracing::field::Visit for FastSendEvent {
                fn record_str(&mut self, field: &tracing::field::Field, value: &str) {
                    if field.name() == "event" && value == "lan_direct_fast_path_send_started" {
                        self.0 = true;
                    }
                }
                fn record_debug(&mut self, _: &tracing::field::Field, _: &dyn std::fmt::Debug) {}
            }
            let mut matched = FastSendEvent::default();
            event.record(&mut matched);
            if !matched.0 {
                return;
            }
            assert!(self.peers.network_epoch_gate().try_lock().is_err());
            let read_peer = self
                .peers
                .try_capture_original_kernel_read_peer(
                    self.peer_id,
                    "10.20.0.2".parse().unwrap(),
                    None,
                )
                .expect("concurrent kernel read peer must observe published fast-path ReadView");
            assert!(matches!(
                read_peer.try_identity_at(&self.peers, Instant::now()),
                Err(crate::overlay_requests::OverlayCreditOutcome::Contended(
                    crate::overlay_requests::OverlayCreditLockSite::Epoch
                ))
            ));
            *self.captured.lock().unwrap() = Some(read_peer);
        }
    }

    let fixture = LanWorkerFixture::new().await;
    let peer_id = "peer-dpl-view";
    let mut setup = setup_confirmed_dplpmtud_lan_peer(&fixture, peer_id).await;
    let active = Arc::new(AtomicBool::new(true));
    fixture.peers.register_original_kernel_read_observer(
        Arc::downgrade(&active),
        Instant::now() + Duration::from_secs(30),
    );

    let captured = Arc::new(std::sync::Mutex::new(None));
    let subscriber = tracing_subscriber::registry().with(CaptureDuringFastSend {
        peers: fixture.peers.clone(),
        peer_id,
        captured: captured.clone(),
    });
    let mut fast_paths = HashMap::new();
    let mut ineligible = HashMap::new();
    let payload = Ipv4Packet::build_icmp_echo_request(
        "10.20.0.1".parse().unwrap(),
        "10.20.0.2".parse().unwrap(),
        7,
        9,
        &[0x55; 32],
    );
    let mut packet = isolated_packet(peer_id, 9);
    packet.packet = payload.clone();
    let attempt = tracing::subscriber::with_default(subscriber, || {
        try_lan_direct_fast_path(
            packet,
            &fixture.transport,
            &fixture.peers,
            true,
            &fixture.udp_transport,
            &mut fast_paths,
            &mut ineligible,
        )
    });
    assert!(matches!(attempt, FastPathAttempt::Sent));
    let wire = receive_wire(&setup.receiver).await.unwrap();
    assert_eq!(
        setup.remote_session.decrypt_from_bytes(&wire).unwrap(),
        payload
    );

    let read_peer = captured
        .lock()
        .unwrap()
        .take()
        .expect("fast-path send event did not fire");
    assert!(read_peer
        .try_identity_at(&fixture.peers, Instant::now())
        .is_ok());
    let epoch_gate = fixture.peers.network_epoch_gate();
    let held_epoch = epoch_gate.lock().await;
    assert!(fixture
        .peers
        .try_capture_original_kernel_read_peer(peer_id, "10.20.0.2".parse().unwrap(), None)
        .is_err());
    drop(held_epoch);

    let fallback = fixture
        .peers
        .with_original_kernel_peer_connections_held_for_test(|| {
            let fallback = try_lan_direct_fast_path(
                isolated_packet(peer_id, 10),
                &fixture.transport,
                &fixture.peers,
                true,
                &fixture.udp_transport,
                &mut fast_paths,
                &mut ineligible,
            );
            assert!(fixture.peers.network_epoch_gate().try_lock().is_ok());
            fallback
        });
    assert!(matches!(fallback, FastPathAttempt::Fallback(_)));
    assert!(setup.receiver.try_recv(&mut [0u8; 2048]).is_err());
    active.store(false, Ordering::Release);
    let _ = (setup.udp, setup.remote_endpoint);
}

#[path = "fast_profile_blocked.rs"]
mod fast_profile_blocked;

/// No elapsed-time threshold: inspect the real bounded actor batch, its next
/// wakeup, the terminal accounting, local ICMP, and the remote UDP wire.
#[tokio::test]
async fn preflight_oversize_does_not_repark_other_packets_or_exceed_work_quota() {
    let fixture = LanWorkerFixture::new().await;
    let _loss = install_loss_sink(&fixture);
    let peer_id = "peer-batch-size";
    let mut setup = setup_confirmed_dplpmtud_lan_peer(&fixture, peer_id).await;
    let gen = fixture.peers.current_network_generation_sync();
    let mut ptb = fixture.peers.subscribe_local_mtu_feedback();
    let inner = |size: usize, tag: u8| {
        // Valid IPv4 UDP with DF, no optional UDP checksum.
        let mut ip = vec![tag; size];
        ip[..28].fill(0);
        ip[0] = 0x45;
        ip[2..4].copy_from_slice(&(size as u16).to_be_bytes());
        ip[6] = 0x40;
        ip[8] = 64;
        ip[9] = 17;
        ip[12..20].copy_from_slice(&[192, 0, 2, 1, 192, 0, 2, 2]);
        ip[20..24].copy_from_slice(&[128, 1, 128, 2]);
        ip[24..26].copy_from_slice(&((size - 20) as u16).to_be_bytes());
        let checksum = crate::business_mtu::internet_checksum(&ip[..20]);
        ip[10..12].copy_from_slice(&checksum.to_be_bytes());
        ip
    };
    let packet = |ip| {
        let mut p = isolated_packet(peer_id, 0);
        p.dst_ip = "192.0.2.2".into();
        p.packet = ip;
        p
    };
    let oversize = inner(setup.confirmed_budget + 1, 3);
    let ok1 = inner(960, 7);
    let ok2 = inner(920, 8);
    let mut queue = admission_hooks::confirmed_direct_queue(gen, packet(oversize.clone()))
        .remove(peer_id)
        .unwrap();
    for _ in 1..MAX_FLUSH_PER_PEER_PER_TICK {
        admission_hooks::append_test_packet(&mut queue, packet(oversize.clone()));
    }
    admission_hooks::append_test_packet(&mut queue, packet(ok1.clone()));
    // A second mixed pair proves a preflight rejection can be followed by a
    // valid packet in the very same flush without the old fixed sleep.
    admission_hooks::append_test_packet(&mut queue, packet(oversize.clone()));
    admission_hooks::append_test_packet(&mut queue, packet(ok2.clone()));
    let timeline = ConnectionTimeline::new("oversize-queue", 0);
    let flush = |queue| {
        super::super::queue::flush_one_peer(
            peer_id.into(),
            queue,
            fixture.transport.clone(),
            fixture.peers.clone(),
            true,
            fixture.udp_transport.clone(),
            fixture.relay_transport.clone(),
            false,
            timeline.clone(),
        )
    };
    let (_, rest) = flush(queue).await;
    let drops = fixture.peers.outbound_loss_stats().await;
    assert_eq!(
        drops.drops[REASON_DIRECT_BUDGET_OVERSIZE].packets,
        MAX_FLUSH_PER_PEER_PER_TICK as u64
    );
    assert_eq!(
        admission_hooks::queue_view(&rest).1,
        vec![ok1.clone(), oversize, ok2.clone()]
    );
    assert!(!admission_hooks::has_retry_deadline(&rest));
    assert_eq!(
        timeline
            .snapshot()
            .hot_path_observations
            .outbound_flush_batches,
        0
    );
    assert!(setup.receiver.try_recv(&mut [0; 2048]).is_err());
    let icmp = ptb
        .try_recv()
        .expect("local Packet Too Big still generated");
    assert_eq!(&icmp[20..22], &[3, 4]);
    assert_eq!(
        u16::from_be_bytes([icmp[26], icmp[27]]) as usize,
        setup.confirmed_budget
    );
    let (_, rest) = flush(rest).await;
    assert!(admission_hooks::queue_view(&rest).1.is_empty());
    assert_eq!(
        timeline
            .snapshot()
            .hot_path_observations
            .outbound_flush_batches,
        1
    );
    for expected in [ok1, ok2] {
        let wire = receive_wire(&setup.receiver).await.unwrap();
        assert_eq!(
            setup.remote_session.decrypt_from_bytes(&wire).unwrap(),
            expected
        );
    }
    assert!(setup.receiver.try_recv(&mut [0; 2048]).is_err());
    let drops = fixture.peers.outbound_loss_stats().await;
    assert_eq!(
        drops.drops[REASON_DIRECT_BUDGET_OVERSIZE].packets,
        MAX_FLUSH_PER_PEER_PER_TICK as u64 + 1
    );
    // A distinct terminal reason still stops the original batch and parks
    // its suffix. Do not loosen uncertain handoff/retry policy to obtain speed.
    let mut malformed = inner(64, 1);
    malformed[2..4].copy_from_slice(&400u16.to_be_bytes());
    let next = inner(960, 9);
    let mut queue = admission_hooks::confirmed_direct_queue(gen, packet(malformed))
        .remove(peer_id)
        .unwrap();
    admission_hooks::append_test_packet(&mut queue, packet(next.clone()));
    let (_, parked) = flush(queue).await;
    assert!(admission_hooks::has_retry_deadline(&parked));
    assert_eq!(admission_hooks::queue_view(&parked).1, vec![next]);
    let drops = fixture.peers.outbound_loss_stats().await;
    assert_eq!(drops.drops[REASON_DIRECT_BUSINESS_MALFORMED].packets, 1);
    assert!(setup.receiver.try_recv(&mut [0; 2048]).is_err());
}
