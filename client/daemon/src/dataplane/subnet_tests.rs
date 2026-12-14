use super::*;
use crate::config::Config;
use crate::control::PeerInfo;
use crate::rooms::LiveSendScope;
use crate::subnet_policy::{SubnetGrant, SubnetPrefix, SubnetRole};
use p2pnet_tun::{mock::MockTunController, Ipv4Packet, MockTunDevice};
use std::time::{Duration, Instant};

const LOCAL: &str = "10.20.0.10";
const PEER: &str = "10.20.0.11";
const LAN: &str = "192.168.50.42";

async fn plane(
    role: SubnetRole,
) -> (
    DataPlane<MockTunDevice>,
    MockTunController,
    mpsc::Receiver<OutboundPacket>,
    Arc<SubnetPolicy>,
) {
    let prefix = SubnetPrefix::private("192.168.50.0/24", "10.20.0.0/16").unwrap();
    let policy = Arc::new(SubnetPolicy::new(
        prefix,
        matches!(role, SubnetRole::Client { .. }),
    ));
    policy.set(Some(SubnetGrant {
        role,
        deadline: Instant::now() + Duration::from_secs(5),
        scope: Arc::new(LiveSendScope::guarded(|| true)),
    }));
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://control.example", "default").unwrap(),
    ));
    peers
        .add_peer(&PeerInfo {
            node_id: "peer".into(),
            virtual_ip: PEER.into(),
            registration_seq: 5,
            capabilities: Default::default(),
            public_key: "fixture-key".into(),
            device_name: String::new(),
            app_version: String::new(),
            endpoint: String::new(),
            nat_type: String::new(),
            online: true,
            last_seen: 0,
            relay_rtt_ms: None,
        })
        .await;
    let (tun, controller) = MockTunDevice::new_pair("p2subtest", 1420, LOCAL);
    let (plane, outbound) = DataPlane::new(tun, peers);
    (
        plane
            .with_overlay_cidr("10.20.0.0/16")
            .with_subnet_policy(policy.clone()),
        controller,
        outbound,
        policy,
    )
}

fn echo(src: &str, dst: &str) -> Vec<u8> {
    Ipv4Packet::build_icmp_echo_request(src.parse().unwrap(), dst.parse().unwrap(), 8, 9, b"subnet")
}

fn packet(src: &str, dst: &str, from_previous_session: bool) -> InboundPacket {
    InboundPacket {
        peer_id: "peer".into(),
        packet: echo(src, dst),
        session_instance: Some(1),
        from_previous_session,
        authenticated_ingress: None,
        trace: None,
    }
}

#[tokio::test]
async fn subnet_client_routes_original_lan_ip_with_overlay_next_hop() {
    let (mut plane, tun, mut queue, policy) = plane(SubnetRole::Client {
        gateway: "peer".into(),
        registration_seq: 5,
    })
    .await;
    tun.inject(echo(LOCAL, LAN)).await.unwrap();
    plane.read_and_route_once(&mut [0; 2048]).await.unwrap();
    let outgoing = queue.try_recv().unwrap();
    assert_eq!(outgoing.dst_ip, PEER);
    assert_eq!(outgoing.packet, echo(LOCAL, LAN));
    let permit = outgoing.room_authorization.unwrap();
    plane.write_inbound(packet(LAN, LOCAL, true)).await.unwrap();
    assert!(
        tokio::time::timeout(Duration::from_millis(10), tun.recv_written())
            .await
            .is_err()
    );
    plane
        .write_inbound(packet(LAN, LOCAL, false))
        .await
        .unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(1), tun.recv_written())
            .await
            .unwrap()
            .unwrap(),
        echo(LAN, LOCAL)
    );

    policy.set(None);
    assert!(
        !permit.is_valid(),
        "revocation must invalidate queued packet"
    );
    plane
        .write_inbound(packet(LAN, LOCAL, false))
        .await
        .unwrap();
    assert!(
        tokio::time::timeout(Duration::from_millis(10), tun.recv_written())
            .await
            .is_err()
    );
}

#[tokio::test]
async fn subnet_gateway_routes_request_into_tun_and_preserves_lan_reply_source() {
    let (mut plane, tun, mut queue, _) = plane(SubnetRole::Gateway).await;
    plane
        .write_inbound(packet("10.20.0.12", LAN, false))
        .await
        .unwrap();
    assert!(
        tokio::time::timeout(Duration::from_millis(10), tun.recv_written())
            .await
            .is_err()
    );
    plane.write_inbound(packet(PEER, LAN, false)).await.unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(1), tun.recv_written())
            .await
            .unwrap()
            .unwrap(),
        echo(PEER, LAN)
    );
    tun.inject(echo(LAN, PEER)).await.unwrap();
    plane.read_and_route_once(&mut [0; 2048]).await.unwrap();
    let reply = queue.try_recv().unwrap();
    assert_eq!(reply.peer_id, "peer");
    assert_eq!(reply.packet, echo(LAN, PEER));
    assert!(reply.room_authorization.unwrap().is_valid());
}
