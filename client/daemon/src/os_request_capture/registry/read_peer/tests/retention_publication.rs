//! Full production-path retention regressions. The fixture only supplies a
//! live test device/read through the real `observe_system_read` capture path;
//! every binding, route check, encryption source, `PreparedPhysicalPublication`,
//! actual UDP send fact and `retain_original_full` decision is production code.
use super::*;
use crate::os_request_capture::control::CaptureSetup;
use crate::os_request_capture::device::DeviceLease;
use crate::os_request_capture::FullRetentionLossReason;
use crate::overlay_requests::PreparedPhysicalPublication;
use crate::request_carriage::{
    RawRequestDelivery, RequestBinding, RequestBindingFailure, RequestBindingState,
};
use crate::transport::WireGuardTransport;
use crate::udp::{UdpSendCapture, UdpTransport};
use p2pnet_tun::PacketReadContext;
use serde_json::json;
use std::io::Write;

async fn setup_flow(
    kind: &str,
) -> (
    CaptureSetup,
    std::os::unix::net::UnixStream,
    Arc<PeerManager>,
) {
    let peers = Arc::new(PeerManager::new(
        crate::Config::generate_default("http://ctrl.test", "default").unwrap(),
    ));
    peers.add_peer(&info()).await;
    let value = json!({"schema_version":1,"capture_id":"11111111111111111111111111111111",
        "producer_scope":"22222222222222222222222222222222","flows":[{
            "protocol":"udp","kind":kind,"peer_id":PEER,
            "run_nonce":"33333333333333333333333333333333","round_nonce":"44444444444444444444444444444444",
            "bind_ip":LOCAL,"bind_port":32123,"target_ip":TARGET,"target_port":43210,"payload_bytes":128,
            "request_nonces":["55555555555555555555555555555555"]}]});
    let (mut parent, child) = std::os::unix::net::UnixStream::pair().unwrap();
    child.set_nonblocking(true).unwrap();
    let mut encoded = serde_json::to_vec(&value).unwrap();
    encoded.push(b'\n');
    parent.write_all(&encoded).unwrap();
    let setup = CaptureSetup::from_owned_descriptor(child.into(), &peers)
        .await
        .unwrap();
    (setup, parent, peers)
}

fn packet(request: bool) -> Vec<u8> {
    let mut body = vec![0; 63 + 128];
    body[..8].copy_from_slice(b"P2WUDE1\0");
    body[8] = if request { 0 } else { 1 };
    body[9..25].fill(0x33);
    body[25..41].fill(0x44);
    body[45..61].fill(0x55);
    body[61..63].copy_from_slice(&128u16.to_be_bytes());
    body[63..].fill(0xa5);
    let mut raw = crate::build_udp_overlay_packet(LOCAL, TARGET, 32123, 43210, &body).unwrap();
    let ip = crate::business_mtu::internet_checksum(&raw[..20]);
    raw[10..12].copy_from_slice(&ip.to_be_bytes());
    let mut pseudo = Vec::new();
    pseudo.extend_from_slice(&raw[12..20]);
    pseudo.extend_from_slice(&[0, 17]);
    pseudo.extend_from_slice(&raw[24..26]);
    pseudo.extend_from_slice(&raw[20..]);
    let udp = crate::business_mtu::internet_checksum(&pseudo);
    raw[26..28].copy_from_slice(&if udp == 0 { u16::MAX } else { udp }.to_be_bytes());
    assert!(crate::business_evidence::parse_os_udp(&raw).is_ok());
    raw
}

struct Captured {
    setup: CaptureSetup,
    parent: std::os::unix::net::UnixStream,
    peers: Arc<PeerManager>,
    device: Arc<DeviceLease>,
    _room: Arc<crate::rooms::RoomAuthorization>,
    packet: Vec<u8>,
    routed: OutboundPacket,
    binding: RequestBinding,
}

async fn capture(request: bool) -> Captured {
    let kind = if request { "request" } else { "response" };
    let (setup, parent, peers) = setup_flow(kind).await;
    let packet = packet(request);
    let device = DeviceLease::live_for_test();
    assert!(setup.session.bind_system_device(&device));
    let room = Arc::new(crate::rooms::RoomAuthorization::new("default"));
    let _runtime = setup.session.inbound_runtime(&room);
    let read_at = Instant::now();
    let kernel = setup
        .session
        .observe_system_read_for_test(&device, 1, read_at, &packet)
        .expect("real read capture");
    let context: PacketReadContext = Box::new(kernel);
    let binding = RequestBinding::from_read_context(Some(context), &packet, &peers, Instant::now())
        .expect("real read binding");
    assert_eq!(binding.state(), RequestBindingState::ReadExact);
    let routed = OutboundPacket {
        room_authorization: None,
        peer_id: PEER.into(),
        dst_ip: TARGET.into(),
        packet: packet.clone(),
        trace: None,
    };
    Captured {
        setup,
        parent,
        peers,
        device,
        _room: room,
        packet,
        routed,
        binding,
    }
}

/// The artifact's real contention window: an outbound_prepare grant owns the
/// original epoch with the connections writer already released, but its read
/// view publication is blocked (pre-publication phase). Route retention must
/// defer only this Epoch lock site.
async fn route_during_real_epoch_holder(f: &mut Captured) {
    let prepared = f
        .peers
        .prepare_original_kernel_read_view(PEER, TARGET)
        .unwrap();
    let (held_tx, held_rx) = std::sync::mpsc::channel();
    let (release_tx, release_rx) = std::sync::mpsc::channel();
    let holder_peers = f.peers.clone();
    let write_holder = std::thread::spawn(move || {
        holder_peers.with_original_kernel_view_write_held_for_test(|| {
            held_tx.send(()).unwrap();
            release_rx
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap();
        });
    });
    held_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .unwrap();
    let grant = f
        .peers
        .lock_original_identity_preparation(Some(prepared))
        .await;
    let generation = grant.current_generation();
    let (epoch, _selection) = grant.select(PEER, false, false, None, generation, false, None);
    f.binding
        .recheck_routed(&f.routed, &f.peers, Instant::now());
    assert_eq!(f.binding.state(), RequestBindingState::RoutedExact);
    assert_eq!(f.binding.original_kernel_rejection(), None);
    release_tx.send(()).unwrap();
    write_holder.join().unwrap();
    drop(epoch);
}

async fn install_transport(peers: &Arc<PeerManager>) -> WireGuardTransport {
    let a = p2pnet_crypto::NodeIdentity::generate();
    let b = p2pnet_crypto::NodeIdentity::generate();
    let mut initiator = p2pnet_wireguard::HandshakeInitiator::new(a, b.public_key(), None);
    let mut responder = p2pnet_wireguard::HandshakeResponder::new(b, None);
    let initiation = initiator.create_initiation().unwrap();
    let (response, local_keys) = responder
        .consume_initiation_and_respond(&initiation)
        .unwrap();
    let _remote_keys = initiator.consume_response(&response).unwrap();
    let (transport, _outbound) = WireGuardTransport::new_with_request_carriage();
    transport
        .replace_session_for_lifecycle(
            PEER,
            p2pnet_wireguard::TransportSession::new(local_keys),
            peers.peer_session_generation_sync(PEER).unwrap(),
        )
        .await;
    transport
}

async fn encrypt_and_prepare(
    peers: &Arc<PeerManager>,
    transport: &WireGuardTransport,
    raw: RawRequestDelivery,
) -> (
    crate::request_carriage::EncryptedRequestDelivery,
    Option<PreparedPhysicalPublication>,
) {
    let emit = transport.acquire_outbound_emit_guard(PEER).await;
    let gate = peers.network_epoch_gate();
    let epoch = gate.lock().await;
    let packet = transport
        .encrypt_request_with_emit_guard(raw)
        .await
        .unwrap()
        .unwrap();
    let prepared = packet.prepare_physical_publication(
        peers,
        transport,
        peers.current_network_generation_sync(),
    );
    drop(epoch);
    drop(emit);
    (packet, prepared)
}

async fn publish_actual(
    peers: &Arc<PeerManager>,
    packet: &crate::request_carriage::EncryptedRequestDelivery,
    prepared: PreparedPhysicalPublication,
) {
    let mut publisher = prepared.open().unwrap();
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    let receiver = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let mut capture = UdpSendCapture::new();
    udp.send_packet_to_with_origin(packet, receiver.local_addr().unwrap(), Some(&mut capture))
        .await
        .unwrap();
    let mut bytes = [0u8; 2048];
    let (n, _) = receiver.recv_from(&mut bytes).await.unwrap();
    assert_eq!(&bytes[..n], packet.wire_bytes.as_slice());
    let fact = capture.take().expect("actual UDP full fact");
    crate::os_request_capture::clock::with_test_monotonic_ns(Some(200), || {
        publisher.publish(fact).unwrap();
    });
}

fn snapshot(scope: &CaptureSession) -> serde_json::Value {
    serde_json::to_value(scope.snapshot().unwrap()).unwrap()
}

fn assert_no_full(scope: &CaptureSession, reason: &str) {
    let value = snapshot(scope);
    assert_eq!(value["historical_full_packets"], json!([]));
    assert_eq!(value["original_full_retention_complete"], false);
    assert_eq!(value["first_original_full_retention_loss"], reason);
    assert_eq!(
        value["requests"][0]["historical_frame_full_complete"],
        false
    );
    assert_eq!(value["system_tun_full_writes"], json!([]));
    assert_eq!(value["canonical_current_owner_verified"], false);
}

#[tokio::test]
async fn deferred_epoch_contention_retains_full_through_actual_publication() {
    let mut f = capture(true).await;
    route_during_real_epoch_holder(&mut f).await;
    let transport = install_transport(&f.peers).await;
    let raw = RawRequestDelivery::routed(f.routed, Some(f.binding));
    let (packet, prepared) = encrypt_and_prepare(&f.peers, &transport, raw).await;
    let prepared = prepared.expect("strict current-state check must pass unchanged peer");
    publish_actual(&f.peers, &packet, prepared).await;
    let value = snapshot(&f.setup.session);
    assert_eq!(value["original_full_retention_complete"], true);
    assert!(value["first_original_full_retention_loss"].is_null());
    let fulls = value["historical_full_packets"].as_array().unwrap();
    assert_eq!(fulls.len(), 1);
    assert_eq!(fulls[0]["flow"], 0);
    assert_eq!(fulls[0]["read_ordinal"], 1);
    assert_eq!(fulls[0]["full_observed_monotonic_ns"], 200);
    assert_eq!(value["requests"][0]["historical_frame_full_complete"], true);
    assert_eq!(value["canonical_current_owner_verified"], false);
    let _ = (&f.parent, &f.device, &f.packet);
}

async fn deferred_then_prepare_before_retention(
) -> (Captured, WireGuardTransport, RawRequestDelivery) {
    let mut f = capture(true).await;
    route_during_real_epoch_holder(&mut f).await;
    let transport = install_transport(&f.peers).await;
    let raw = RawRequestDelivery::routed(
        OutboundPacket {
            room_authorization: None,
            peer_id: PEER.into(),
            dst_ip: TARGET.into(),
            packet: f.packet.clone(),
            trace: None,
        },
        Some(f.binding.clone()),
    );
    (f, transport, raw)
}

#[tokio::test]
async fn deferred_epoch_contention_rejects_same_lifecycle_offline_closed_and_vip_drift() {
    for (name, online, closed, virtual_ip, reason) in [
        ("offline", false, false, None, "read_peer_state_rejected"),
        ("closed", true, true, None, "read_peer_state_rejected"),
        (
            "virtual_ip",
            true,
            false,
            Some("10.21.1.4"),
            "read_peer_state_rejected",
        ),
    ] {
        let (f, transport, raw) = deferred_then_prepare_before_retention().await;
        f.peers
            .test_mutate_original_kernel_peer_connection(PEER, online, closed, virtual_ip)
            .await;
        let (packet, prepared) = encrypt_and_prepare(&f.peers, &transport, raw).await;
        assert!(
            prepared.is_none(),
            "{name} must fail closed before retention"
        );
        assert_no_full(&f.setup.session, reason);
        drop(packet);
    }
}

#[tokio::test]
async fn deferred_epoch_contention_rejects_membership_change_before_retention() {
    let (f, transport, raw) = deferred_then_prepare_before_retention().await;
    f.peers
        .remove_original_kernel_peer_membership_for_test(PEER);
    let (packet, prepared) = encrypt_and_prepare(&f.peers, &transport, raw).await;
    assert!(prepared.is_none());
    assert_no_full(&f.setup.session, "read_peer_lifecycle_changed");
    drop(packet);
}

#[tokio::test]
async fn deferred_epoch_contention_rejects_expired_scope_and_retired_device() {
    let (f, transport, raw) = deferred_then_prepare_before_retention().await;
    f.setup.session.retire();
    let (packet, prepared) = encrypt_and_prepare(&f.peers, &transport, raw).await;
    assert!(prepared.is_none());
    assert_no_full(&f.setup.session, "input_scope_not_live");
    drop(packet);

    let (f, transport, raw) = deferred_then_prepare_before_retention().await;
    f.device.retire_for_test();
    let (packet, prepared) = encrypt_and_prepare(&f.peers, &transport, raw).await;
    assert!(prepared.is_none());
    assert_no_full(&f.setup.session, "input_device_retired");
    drop(packet);
}

#[tokio::test]
async fn deferred_epoch_contention_publication_lock_contention_fails_closed() {
    for (lock, reason) in [
        ("connections", "read_peer_connections_contended"),
        ("membership", "read_peer_membership_contended"),
    ] {
        let (f, transport, raw) = deferred_then_prepare_before_retention().await;
        let (held_tx, held_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let holder_peers = f.peers.clone();
        let holder = std::thread::spawn(move || {
            let hold = || {
                held_tx.send(()).unwrap();
                release_rx
                    .recv_timeout(std::time::Duration::from_secs(5))
                    .unwrap();
            };
            match lock {
                "connections" => {
                    holder_peers.with_original_kernel_peer_connections_held_for_test(hold);
                }
                "membership" => {
                    holder_peers.with_original_kernel_peer_membership_held_for_test(hold);
                }
                _ => unreachable!(),
            }
        });
        held_rx
            .recv_timeout(std::time::Duration::from_secs(5))
            .unwrap();
        let (packet, prepared) = encrypt_and_prepare(&f.peers, &transport, raw).await;
        release_tx.send(()).unwrap();
        holder.join().unwrap();
        assert!(prepared.is_none(), "{lock} contention must fail closed");
        assert_no_full(&f.setup.session, reason);
        drop(packet);
    }
}

async fn assert_non_epoch_lock_rejects_route_and_full(
    lock: &str,
    expected: FullRetentionLossReason,
) {
    let mut f = capture(true).await;
    let peers = f.peers.clone();
    let routed = &f.routed;
    let binding = &mut f.binding;
    match lock {
        "connections" => {
            peers.with_original_kernel_peer_connections_held_for_test(|| {
                binding.recheck_routed(routed, &peers, Instant::now());
            });
        }
        "membership" => {
            peers.with_original_kernel_peer_membership_held_for_test(|| {
                binding.recheck_routed(routed, &peers, Instant::now());
            });
        }
        _ => unreachable!(),
    }
    assert_eq!(
        f.binding.state(),
        RequestBindingState::Invalid(RequestBindingFailure::OriginalKernelSource)
    );
    assert_eq!(f.binding.original_kernel_rejection(), Some(expected));
    let transport = install_transport(&f.peers).await;
    let raw = RawRequestDelivery::routed(f.routed, Some(f.binding));
    let (packet, prepared) = encrypt_and_prepare(&f.peers, &transport, raw).await;
    assert!(prepared.is_none());
    let reason = match expected {
        FullRetentionLossReason::ReadPeerConnectionsContended => "read_peer_connections_contended",
        FullRetentionLossReason::ReadPeerMembershipContended => "read_peer_membership_contended",
        _ => unreachable!(),
    };
    assert_no_full(&f.setup.session, reason);
    drop(packet);
}

#[tokio::test]
async fn connections_lock_contention_remains_strict_at_route_and_publication() {
    assert_non_epoch_lock_rejects_route_and_full(
        "connections",
        FullRetentionLossReason::ReadPeerConnectionsContended,
    )
    .await;
}

#[tokio::test]
async fn membership_lock_contention_remains_strict_at_route_and_publication() {
    assert_non_epoch_lock_rejects_route_and_full(
        "membership",
        FullRetentionLossReason::ReadPeerMembershipContended,
    )
    .await;
}
