use super::*;
use crate::transport::EncryptedPeerPacket;
use p2pnet_crypto::NodeIdentity;
use p2pnet_wireguard::{HandshakeInitiator, HandshakeResponder, TransportSession};
use tokio::net::UdpSocket;

fn context(
    config: Arc<Config>,
    peers: Arc<PeerManager>,
    udp: Option<UdpTransport>,
) -> DiagnosticsContext {
    let health = HealthState::new();
    let tasks = TaskManager::new(health.clone());
    let (stop, _) = tokio::sync::watch::channel(false);
    DiagnosticsContext::new(
        config,
        peers,
        Arc::new(RwLock::new(udp)),
        Default::default(),
        Default::default(),
        Default::default(),
        Default::default(),
        Default::default(),
        health,
        tasks,
        Arc::new(crate::route::RouteManager::new("test".into())),
        stop,
        ConnectionTimeline::new("test", 0),
        StatusEventBus::new(),
        None,
        None,
        None,
    )
}

fn config_peers() -> (Arc<Config>, Arc<PeerManager>) {
    let config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    let peers = Arc::new(PeerManager::new(config.clone()));
    (Arc::new(config), peers)
}

fn sessions() -> (TransportSession, TransportSession) {
    let a = NodeIdentity::generate();
    let b = NodeIdentity::generate();
    let mut i = HandshakeInitiator::new(a, b.public_key(), None);
    let mut r = HandshakeResponder::new(b, None);
    let (reply, recv) = r
        .consume_initiation_and_respond(&i.create_initiation().unwrap())
        .unwrap();
    (
        TransportSession::new(i.consume_response(&reply).unwrap()),
        TransportSession::new(recv),
    )
}

async fn exchange_on_dedicated_socket(udp: &UdpTransport, dedicated: std::net::SocketAddr) {
    let remote = UdpSocket::bind("[::1]:0").await.unwrap();
    let (mut sender, mut receiver) = sessions();
    let (tx, mut rx) = tokio::sync::mpsc::channel(2);
    let reader = udp.clone().run_inbound(tx);
    tokio::pin!(reader);

    let exchange = async {
        let payload = b"dedicated IPv6 diagnostics outbound";
        let packet = EncryptedPeerPacket {
            room_authorization: None,
            peer_id: "test-peer".into(),
            dst_ip: "198.18.0.2".into(),
            wire_bytes: sender.encrypt_to_bytes(payload).unwrap(),
            is_business: true,
        };
        let actual = udp
            .send_packet_to(&packet, remote.local_addr().unwrap())
            .await
            .unwrap();
        assert_eq!(actual, packet.wire_bytes.len());

        let mut buf = [0u8; 256];
        let (n, origin) = remote.recv_from(&mut buf).await.unwrap();
        assert_eq!(origin, dedicated);
        assert_eq!(receiver.decrypt_from_bytes(&buf[..n]).unwrap(), payload);

        let reply = b"dedicated IPv6 diagnostics inbound";
        let wire = receiver.encrypt_to_bytes(reply).unwrap();
        remote.send_to(&wire, origin).await.unwrap();
        let got = rx.recv().await.expect("reader delivered the datagram");
        assert_eq!(got.socket_index, Some(crate::udp::IPV6_SOCKET_INDEX));
        assert_eq!(sender.decrypt_from_bytes(&got.wire_bytes).unwrap(), reply);

        // The reader updates diagnostics after channel admission, not before it.
        loop {
            let counters = udp.ipv6_socket_diagnostics().await.unwrap();
            if counters.encrypted_packets_received == 1 && counters.encrypted_packets_sent == 1 {
                break;
            }
            tokio::task::yield_now().await;
        }
    };
    tokio::select! {
        () = exchange => {}
        result = &mut reader => panic!("reader ended before traffic: {result:?}"),
    }
}

#[tokio::test]
async fn dedicated_ipv6_snapshot_reports_real_wire_without_changing_the_pool() {
    let (config, peers) = config_peers();
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    let dedicated = udp
        .ipv6_local_addr()
        .expect("a dedicated native IPv6 loopback socket");
    let ctx = context(config, peers, Some(udp.clone()));
    let before = serde_json::to_value(build_snapshot(ctx.clone(), 1).await).unwrap();
    timeout(
        Duration::from_secs(5),
        exchange_on_dedicated_socket(&udp, dedicated),
    )
    .await
    .expect("dedicated IPv6 diagnostic test timed out");
    let mut after = serde_json::to_value(build_snapshot(ctx, 2).await).unwrap();

    // A dedicated socket exchanging traffic must not change the pool count,
    // membership, metrics or activation state.
    for key in [
        "udp_socket_pool",
        "udp_socket_count",
        "udp_socket_pool_active",
    ] {
        assert_eq!(before[key], after[key], "{key}");
    }
    let reported = after
        .get("udp_ipv6_socket")
        .expect("status must expose counters from the dedicated IPv6 socket");
    assert_eq!(reported["socket_index"], crate::udp::IPV6_SOCKET_INDEX);
    assert_eq!(reported["encrypted_packets_sent"], 1);
    assert_eq!(reported["encrypted_packets_received"], 1);
    assert_eq!(reported["datagrams_received"], 1);
    assert!(
        reported
            .as_object()
            .unwrap()
            .values()
            .all(serde_json::Value::is_u64),
        "do not expose endpoints or peer metadata"
    );

    after.as_object_mut().unwrap().remove("udp_ipv6_socket");
    let _: DiagnosticsSnapshot =
        serde_json::from_value(after).expect("older status remains readable");
}

#[tokio::test]
async fn dedicated_ipv6_snapshot_omits_unbound_socket() {
    let (config, peers) = config_peers();
    let udp = UdpTransport::bind_with_interfaces(
        "127.0.0.1:0".parse().unwrap(),
        peers.clone(),
        None,
        crate::netenv::Ipv6SocketBindPlan::Disabled,
    )
    .await
    .unwrap();
    assert!(udp.ipv6_local_addr().is_none());
    for transport in [Some(udp), None] {
        let status = serde_json::to_value(
            build_snapshot(context(config.clone(), peers.clone(), transport), 1).await,
        )
        .unwrap();
        assert!(status.get("udp_ipv6_socket").is_none());
    }
}
