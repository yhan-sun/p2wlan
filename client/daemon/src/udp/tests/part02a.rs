#[tokio::test]
async fn connectivity_scan_probe_is_not_retransmitted() {
    let receiver = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let receiver_addr = receiver.local_addr().unwrap();

    let peers = peer_manager();
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers)
        .await
        .unwrap();

    let nonce = transport.send_probe(None, receiver_addr).await.unwrap();

    let mut buf = [0u8; 64];
    let (n, _from) = timeout(Duration::from_secs(1), receiver.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();
    let packet = decode_punch_packet(&buf[..n]).unwrap();
    assert_eq!(packet.kind, PunchPacketKind::Punch);
    assert_eq!(packet.nonce, nonce);
    assert!(
        timeout(Duration::from_millis(180), receiver.recv_from(&mut buf))
            .await
            .is_err()
    );
}

#[tokio::test]
async fn inbound_punch_sends_ack_burst() {
    let peers = peer_manager();
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers)
        .await
        .unwrap();
    let local_addr = transport.local_addr().unwrap();
    let (tx, _rx) = mpsc::channel(4);
    let worker = tokio::spawn(transport.run_inbound(tx));

    let sender = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let punch = build_punch_packet();
    let nonce = decode_punch_packet(&punch).unwrap().nonce;
    sender.send_to(&punch, local_addr).await.unwrap();

    let mut buf = [0u8; 64];
    for _ in 0..=PUNCH_ACK_RETRANSMIT_DELAYS_MS.len() {
        let (n, _from) = timeout(Duration::from_secs(1), sender.recv_from(&mut buf))
            .await
            .unwrap()
            .unwrap();
        let packet = decode_punch_packet(&buf[..n]).unwrap();
        assert_eq!(packet.kind, PunchPacketKind::Ack);
        assert_eq!(packet.nonce, nonce);
    }

    worker.abort();
}

#[tokio::test]
async fn send_probe_uses_authenticated_v2_when_key_is_available() {
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let receiver = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let receiver_addr = receiver.local_addr().unwrap();

    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "peer-a",
    )));
    peers
        .add_peer(&peer_with_public_key(
            "peer-b",
            "10.20.0.2",
            hex::encode(peer_identity.public_key()),
            Some(receiver_addr),
        ))
        .await;

    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a");
    transport
        .send_probe(Some("peer-b"), receiver_addr)
        .await
        .unwrap();

    let mut buf = [0u8; 512];
    let (n, _from) = timeout(Duration::from_secs(1), receiver.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();

    assert!(decode_punch_packet(&buf[..n]).is_none());
    let identity = peek_authenticated_punch_identity(&buf[..n]).unwrap();
    assert_eq!(identity.kind, PunchPacketKind::Punch);
    assert_eq!(identity.source_node_id, "peer-a");
    assert_eq!(identity.target_node_id, "peer-b");
    assert!(!identity.use_candidate);

    let key = peers.probe_key_for_peer("peer-b").await.unwrap();
    let packet = decode_authenticated_punch_packet(&buf[..n], &key).unwrap();
    assert_eq!(packet.kind, PunchPacketKind::Punch);
    assert_eq!(packet.source_node_id.as_deref(), Some("peer-a"));
    assert_eq!(packet.target_node_id.as_deref(), Some("peer-b"));
    assert!(!packet.use_candidate);
    assert!(packet.authenticated);

    let mut compat_buf = [0u8; 512];
    let (compat_n, _from) = timeout(Duration::from_secs(1), receiver.recv_from(&mut compat_buf))
        .await
        .unwrap()
        .unwrap();
    let compat_packet = decode_punch_packet(&compat_buf[..compat_n]).unwrap();
    assert_eq!(compat_packet.kind, PunchPacketKind::Punch);
    assert_eq!(compat_packet.nonce, packet.nonce);
}

#[tokio::test]
async fn send_nomination_probe_sets_use_candidate_flag() {
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let receiver = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let receiver_addr = receiver.local_addr().unwrap();

    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "peer-a",
    )));
    let mut peer = peer_with_public_key(
        "peer-b",
        "10.20.0.2",
        hex::encode(peer_identity.public_key()),
        Some(receiver_addr),
    );
    peer.app_version = "0.1.70".to_string();
    peers.add_peer(&peer).await;

    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a");
    transport
        .send_nomination_probe("peer-b", receiver_addr)
        .await
        .unwrap();

    let mut buf = [0u8; 512];
    let (n, _from) = timeout(Duration::from_secs(1), receiver.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();

    let key = peers.probe_key_for_peer("peer-b").await.unwrap();
    let packet = decode_authenticated_punch_packet(&buf[..n], &key).unwrap();
    assert_eq!(packet.kind, PunchPacketKind::Punch);
    assert!(packet.use_candidate);
    assert!(packet.authenticated);

    for _ in PUNCH_PROBE_RETRANSMIT_DELAYS_MS {
        let (n, _from) = timeout(Duration::from_secs(1), receiver.recv_from(&mut buf))
            .await
            .unwrap()
            .unwrap();
        let retransmission = decode_authenticated_punch_packet(&buf[..n], &key).unwrap();
        assert_eq!(retransmission.nonce, packet.nonce);
        assert!(retransmission.use_candidate);
    }
    assert_eq!(
        transport.socket_pool_diagnostics().await[0].probe_retransmissions_sent,
        PUNCH_PROBE_RETRANSMIT_DELAYS_MS.len() as u64
    );
}

#[tokio::test]
async fn modern_authenticated_peer_does_not_receive_legacy_probe_copy() {
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let receiver = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let receiver_addr = receiver.local_addr().unwrap();
    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "peer-a",
    )));
    let mut peer = peer_with_public_key(
        "peer-b",
        "10.20.0.2",
        hex::encode(peer_identity.public_key()),
        Some(receiver_addr),
    );
    peer.app_version = "0.1.70".to_string();
    peers.add_peer(&peer).await;

    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers)
        .await
        .unwrap()
        .with_local_node_id("peer-a");
    transport
        .send_probe(Some("peer-b"), receiver_addr)
        .await
        .unwrap();

    let mut buf = [0u8; 512];
    let (n, _from) = timeout(Duration::from_secs(1), receiver.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();
    assert!(peek_authenticated_punch_identity(&buf[..n]).is_some());
    assert!(
        timeout(Duration::from_millis(180), receiver.recv_from(&mut buf))
            .await
            .is_err()
    );
}

#[tokio::test]
async fn legacy_probe_ack_confirms_authenticated_probe_for_old_peer() {
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let remote_candidate = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let remote_candidate_addr = remote_candidate.local_addr().unwrap();

    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "peer-a",
    )));
    peers
        .add_peer(&peer_with_public_key(
            "peer-b",
            "10.20.0.2",
            hex::encode(peer_identity.public_key()),
            Some(remote_candidate_addr),
        ))
        .await;

    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a");
    let local_addr = transport.local_addr().unwrap();
    let (tx, _rx) = mpsc::channel(4);
    let worker = tokio::spawn(transport.clone().run_inbound(tx));

    transport
        .send_probe(Some("peer-b"), remote_candidate_addr)
        .await
        .unwrap();

    let mut buf = [0u8; 512];
    let (n, _from) = timeout(Duration::from_secs(1), remote_candidate.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();
    assert!(peek_authenticated_punch_identity(&buf[..n]).is_some());

    let (legacy_n, _from) = timeout(Duration::from_secs(1), remote_candidate.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();
    let legacy_probe = decode_punch_packet(&buf[..legacy_n]).unwrap();
    assert_eq!(legacy_probe.kind, PunchPacketKind::Punch);

    remote_candidate
        .send_to(&build_punch_ack(legacy_probe.nonce), local_addr)
        .await
        .unwrap();

    timeout(Duration::from_secs(1), async {
        loop {
            let conn = peers.get_connection("peer-b").await.unwrap();
            if conn.endpoint == Some(remote_candidate_addr)
                && conn.direct_health.consecutive_failures == 0
                && conn.candidate_pairs.iter().any(|pair| {
                    pair.remote_endpoint == remote_candidate_addr && pair.success_count > 0
                })
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();

    let diagnostics = transport.socket_pool_diagnostics().await;
    assert_eq!(diagnostics[0].probe_acks_received, 1);
    let conn = peers.get_connection("peer-b").await.unwrap();
    assert_eq!(
        conn.candidate_sources
            .get(&remote_candidate_addr.to_string()),
        Some(&crate::peer::CandidatePairSource::Learned)
    );

    worker.abort();
}

#[tokio::test]
async fn ordinary_ipv6_host_sweep_emits_one_real_probe_per_family_not_per_v4_socket() {
    let receiver = UdpSocket::bind("[::1]:0").await.unwrap();
    let remote = receiver.local_addr().unwrap();
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "local-dual",
    )));
    peers
        .add_peer(&peer_with_public_key(
            "remote-dual",
            "10.20.0.2",
            hex::encode(peer_identity.public_key()),
            Some(remote),
        ))
        .await;
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_socket_pool(3)
        .await
        .unwrap()
        .with_local_node_id("local-dual");
    let local_v6 = transport
        .ipv6_local_addr()
        .expect("test requires IPv6 loopback");
    transport.set_socket_pool_active(true);
    let report = transport
        .punch_candidates_until_not_direct_report("remote-dual", vec![remote], Duration::ZERO, 1)
        .await
        .unwrap();
    let (mut buf, deadline) = ([0_u8; 512], Duration::from_secs(1));
    let mut authenticated_packets = 0;
    let physical_sends = report
        .per_socket_sent
        .iter()
        .find(|(index, _)| *index == IPV6_SOCKET_INDEX)
        .unwrap()
        .1;
    for _ in 0..physical_sends {
        let (n, origin) = timeout(deadline, receiver.recv_from(&mut buf))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(origin, local_v6);
        if let Some(packet) = peek_authenticated_punch_identity(&buf[..n]) {
            assert_eq!(packet.source_node_id, "local-dual");
            assert_eq!(packet.target_node_id, "remote-dual");
            authenticated_packets += 1;
        } else {
            // Compatibility copies, when enabled, are not extra logical probes.
            assert_eq!(
                decode_punch_packet(&buf[..n]).unwrap().kind,
                PunchPacketKind::Punch
            );
        }
    }
    assert!(!peers.is_direct_sync("remote-dual"));
    assert_eq!(report.packets_sent, authenticated_packets);
    assert_eq!(
        authenticated_packets, 1,
        "one actual IPv6 socket cannot form three different NAT bindings"
    );
    assert!(
        matches!(receiver.try_recv_from(&mut buf),Err(e) if e.kind()==std::io::ErrorKind::WouldBlock)
    );
    let disabled = UdpTransport::bind_with_interfaces(
        "127.0.0.1:0".parse().unwrap(),
        peers,
        None,
        crate::netenv::Ipv6SocketBindPlan::Disabled,
    )
    .await
    .unwrap()
    .with_local_node_id("local-dual");
    let report = disabled
        .punch_candidates_until_not_direct_report("remote-dual", vec![remote], Duration::ZERO, 1)
        .await
        .unwrap();
    assert_eq!(report.packets_sent, 0);
    assert!(
        matches!(receiver.try_recv_from(&mut buf),Err(e) if e.kind()==std::io::ErrorKind::WouldBlock)
    );
}

#[tokio::test]
async fn remote_scatter_pool_ipv6_emits_one_real_probe_not_per_v4_socket() {
    let receiver = UdpSocket::bind("[::1]:0").await.unwrap();
    let remote = receiver.local_addr().unwrap();
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "local-dual",
    )));
    peers
        .add_peer(&peer_with_public_key(
            "remote-dual",
            "10.20.0.2",
            hex::encode(peer_identity.public_key()),
            Some(remote),
        ))
        .await;
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_socket_pool(3)
        .await
        .unwrap()
        .with_local_node_id("local-dual");
    transport.set_socket_pool_active(true);
    let report = transport
        .punch_candidates_remote_scatter_pool_until_not_direct_report(
            "remote-dual",
            vec![remote],
            Duration::ZERO,
            1,
        )
        .await
        .unwrap();
    assert_eq!(
        report.packets_sent, 1,
        "RemoteScatterPool must not fan one IPv6 target across the IPv4 socket pool: {report:?}"
    );
    let physical_sends = report
        .per_socket_sent
        .iter()
        .find(|(index, _)| *index == IPV6_SOCKET_INDEX)
        .expect("the IPv6 socket must carry the probe")
        .1;
    let mut buf = [0u8; 512];
    let mut authenticated_packets = 0;
    for _ in 0..physical_sends {
        let (n, _) = timeout(Duration::from_secs(1), receiver.recv_from(&mut buf))
            .await
            .unwrap()
            .unwrap();
        if peek_authenticated_punch_identity(&buf[..n]).is_some() {
            authenticated_packets += 1;
        } else {
            assert!(decode_punch_packet(&buf[..n]).is_some());
        }
    }
    assert_eq!(authenticated_packets, 1);
    assert!(
        matches!(receiver.try_recv_from(&mut buf), Err(e) if e.kind() == std::io::ErrorKind::WouldBlock),
        "a single IPv6 socket must not emit duplicate probes for one target"
    );
}

#[tokio::test]
async fn relay_backoff_heartbeat_ipv6_uses_unique_native_socket_across_rotated_socket_indices() {
    let receiver = UdpSocket::bind("[::1]:0").await.unwrap();
    let remote = receiver.local_addr().unwrap();
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "local-dual",
    )));
    let mut peer = peer_with_public_key(
        "remote-dual",
        "10.20.0.2",
        hex::encode(peer_identity.public_key()),
        Some(remote),
    );
    peer.app_version = "0.1.25".to_string();
    peers.add_peer(&peer).await;
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_socket_pool(3)
        .await
        .unwrap()
        .with_local_node_id("local-dual")
        .with_global_heartbeat_budget(Arc::new(GlobalRelayBackoffHeartbeatBudget::new()));

    let mut buf = [0u8; 512];
    let mut authenticated = 0;
    // Each beat rotates the requested socket index (0, 1, 2). An IPv6 target
    // must always resolve to the single native IPv6 socket and emit exactly
    // one datagram, never one per IPv4 pool member.
    for slot in 0..3u64 {
        transport
            .relay_backoff_heartbeat_budget
            .set_service_slot_for_test(slot);
        let report = transport
            .punch_candidates_relay_backoff_heartbeat("remote-dual", vec![remote], 1)
            .await
            .unwrap();
        assert_eq!(
            report.packets_sent, 1,
            "heartbeat IPv6 beat {slot} must emit one logical probe: {report:?}"
        );
        assert_eq!(
            report.per_socket_sent,
            vec![(IPV6_SOCKET_INDEX, 1)],
            "IPv6 heartbeat must use the native IPv6 socket regardless of requested socket index"
        );
        let (n, _) = timeout(Duration::from_secs(1), receiver.recv_from(&mut buf))
            .await
            .unwrap()
            .unwrap();
        assert!(peek_authenticated_punch_identity(&buf[..n]).is_some());
        authenticated += 1;
    }
    assert_eq!(authenticated, 3);
    assert!(matches!(
        receiver.try_recv_from(&mut buf),
        Err(e) if e.kind() == std::io::ErrorKind::WouldBlock
    ));
}

#[tokio::test]
async fn relay_backoff_heartbeat_policy_deduplicates_ipv6_candidate_order() {
    let remote: SocketAddr = "[::1]:40001".parse().unwrap();
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "local-dual",
    )));
    peers
        .add_peer(&peer_with_public_key(
            "remote-dual",
            "10.20.0.2",
            hex::encode(peer_identity.public_key()),
            Some(remote),
        ))
        .await;
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_socket_pool(3)
        .await
        .unwrap()
        .with_local_node_id("local-dual");
    let report = transport
        .punch_candidates_relay_backoff_policy_for_test("remote-dual", vec![remote])
        .await
        .unwrap();
    // The generic RelayBackoffHeartbeat branch never sends (closed in
    // admission), but an IPv6 candidate must still appear once in the order,
    // not once per IPv4 socket. Each rejected candidate increments
    // budget_skipped.
    assert_eq!(report.packets_sent, 0);
    assert_eq!(
        report.budget_skipped, 1,
        "one IPv6 target must be enumerated once for all socket policies: {report:?}"
    );
}

#[test]
fn hard_hard_birthday_wave_count_is_bounded_to_two_waves() {
    assert_eq!(hard_hard_birthday_wave_count(0), 0);
    assert_eq!(hard_hard_birthday_wave_count(1), 1);
    for socket_count in [2usize, 3, 4, 8, 32, usize::MAX] {
        assert_eq!(
            hard_hard_birthday_wave_count(socket_count),
            2,
            "bounded birthday scheduling must never plan concurrent future waves"
        );
    }
}
