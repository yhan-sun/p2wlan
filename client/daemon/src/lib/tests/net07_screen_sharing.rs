use super::*;
use crate::control::PeerInfo;
use crate::dataplane::InboundPacket;
use p2pnet_tun::{Ipv4Packet, MockTunDevice};
use std::net::SocketAddr;
use tokio::time::{timeout, Instant};

const PEER: &str = "peer-b";

fn net07_peer(node_id: &str, virtual_ip: &str, endpoint: SocketAddr) -> PeerInfo {
    let mut peer = business_budget_peer(node_id, virtual_ip, endpoint);
    peer.public_key = hex::encode(p2pnet_crypto::NodeIdentity::generate().public_key());
    peer
}

fn tcp_ipv4_packet(
    src: [u8; 4],
    dst: [u8; 4],
    flags: u8,
    mss: Option<u16>,
    total_len: usize,
) -> Vec<u8> {
    let header_len = if mss.is_some() { 24usize } else { 20usize };
    assert!(total_len >= 20 + header_len);
    let mut ip = vec![0u8; total_len];
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&(total_len as u16).to_be_bytes());
    ip[6..8].copy_from_slice(&0x4000u16.to_be_bytes());
    ip[8] = 64;
    ip[9] = 6;
    ip[12..16].copy_from_slice(&src);
    ip[16..20].copy_from_slice(&dst);
    let sum = crate::business_mtu::internet_checksum(&ip[..20]);
    ip[10..12].copy_from_slice(&sum.to_be_bytes());
    let tcp = &mut ip[20..];
    tcp[0..2].copy_from_slice(&5900u16.to_be_bytes());
    tcp[2..4].copy_from_slice(&5901u16.to_be_bytes());
    tcp[4..8].copy_from_slice(&1u32.to_be_bytes());
    tcp[8..12].copy_from_slice(&1u32.to_be_bytes());
    tcp[12] = ((header_len / 4) as u8) << 4;
    tcp[13] = flags;
    tcp[14..16].copy_from_slice(&65535u16.to_be_bytes());
    if let Some(mss) = mss {
        tcp[20..24].copy_from_slice(&[2, 4, (mss >> 8) as u8, mss as u8]);
    }
    for byte in &mut tcp[header_len..] {
        *byte = 0x5a;
    }
    let mut pseudo = ip[12..20].to_vec();
    pseudo.extend_from_slice(&[0, 6]);
    pseudo.extend_from_slice(&((total_len - 20) as u16).to_be_bytes());
    pseudo.extend_from_slice(&ip[20..]);
    let tcp_sum = crate::business_mtu::internet_checksum(&pseudo);
    ip[36..38].copy_from_slice(&tcp_sum.to_be_bytes());
    ip
}

fn tcp_mss(packet: &[u8]) -> Option<u16> {
    let header_len = usize::from(packet[32] >> 4) * 4;
    if header_len <= 20 {
        return None;
    }
    let tcp = &packet[20..];
    let mut cursor = 20usize;
    while cursor < header_len {
        match tcp[cursor] {
            0 => break,
            1 => cursor += 1,
            kind => {
                let len = usize::from(*tcp.get(cursor + 1)?);
                if len < 2 || cursor + len > header_len {
                    return None;
                }
                if kind == 2 && len == 4 {
                    return Some(u16::from_be_bytes([tcp[cursor + 2], tcp[cursor + 3]]));
                }
                cursor += len;
            }
        }
    }
    None
}

fn tcp_checksum_valid(packet: &[u8]) -> bool {
    let tcp_len = packet.len() - 20;
    let mut pseudo = packet[12..20].to_vec();
    pseudo.extend_from_slice(&[0, 6]);
    pseudo.extend_from_slice(&(tcp_len as u16).to_be_bytes());
    pseudo.extend_from_slice(&packet[20..]);
    crate::business_mtu::internet_checksum(&pseudo) == 0
}

async fn drain_receiver(
    receiver: &tokio::net::UdpSocket,
    remote_session: &mut p2pnet_wireguard::TransportSession,
    wire: &mut [u8; 4096],
    received: &mut Vec<Vec<u8>>,
    expected: usize,
) {
    while received.len() < expected {
        let (n, _) = timeout(Duration::from_secs(2), receiver.recv_from(wire))
            .await
            .unwrap_or_else(|_| {
                panic!(
                    "timed out at {}/{} decrypted packets",
                    received.len(),
                    expected
                )
            })
            .unwrap();
        if let Ok(plain) = remote_session.decrypt_from_bytes(&wire[..n]) {
            received.push(plain.to_vec());
        }
    }
}

#[tokio::test]
async fn net07_bidirectional_tcp_syn_mss_clamped_with_valid_checksum() {
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net07-mss").unwrap(),
    ));
    let endpoint: SocketAddr = "127.0.0.1:59000".parse().unwrap();
    peers
        .add_peer(&net07_peer(PEER, "10.20.0.2", endpoint))
        .await;
    let (tun, ctrl) = MockTunDevice::new_pair("net07-a", 1500, "10.20.0.1");
    let (mut dataplane, mut outbound_rx, inbound_tx) =
        DataPlane::new_bidirectional(tun, peers.clone());
    let task = tokio::spawn(async move { dataplane.run().await });

    let syn = tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x02, Some(1460), 44);
    ctrl.inject(syn).await.unwrap();
    let routed = timeout(Duration::from_secs(2), outbound_rx.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(tcp_mss(&routed.packet), Some(1124));
    assert!(tcp_checksum_valid(&routed.packet));
    assert_eq!(peers.mss_clamped_count(), 1);

    let syn_ack = tcp_ipv4_packet([10, 20, 0, 2], [10, 20, 0, 1], 0x12, Some(1460), 44);
    inbound_tx
        .send(InboundPacket {
            peer_id: PEER.into(),
            packet: syn_ack,
            session_instance: None,
            from_previous_session: false,
            authenticated_ingress: None,
            trace: None,
        })
        .await
        .unwrap();
    let written = timeout(Duration::from_secs(2), ctrl.recv_written())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(tcp_mss(&written), Some(1124));
    assert!(tcp_checksum_valid(&written));
    assert_eq!(peers.mss_clamped_count(), 2);
    task.abort();
}

#[tokio::test]
async fn net07_fixed_vs_resolution_burst_mtu_boundary_control_and_progress() {
    const UDP_OWNER: u64 = 907;
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net07-actor").unwrap(),
    ));
    let receiver = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let endpoint = receiver.local_addr().unwrap();
    peers
        .add_peer(&net07_peer(PEER, "10.20.0.2", endpoint))
        .await;
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    udp.set_inbound_publication_owner(UDP_OWNER);
    let (_identity, _lease) =
        business_budget_install_confirmed_direct(&peers, &udp, PEER, endpoint, 9071, 9073).await;
    let runtime = udp.dplpmtud_runtime();
    assert_eq!(
        runtime
            .direct_business_budget_entry(PEER)
            .unwrap()
            .update
            .budget
            .unwrap()
            .overlay_payload_budget
            .0,
        1168
    );

    let (transport, outbound_rx) = WireGuardTransport::new();
    let outbound_loss = Arc::new(tokio::sync::Mutex::new(
        crate::peer::OutboundLossCounters::default(),
    ));
    peers.set_outbound_loss_sink(outbound_loss.clone());
    transport.set_outbound_loss_sink(Some(outbound_loss));
    let (session, remote_session) = part03_establish_sessions();
    transport.add_session(PEER, session).await;
    let (dataplane_tx, dataplane_rx) = mpsc::channel::<OutboundPacket>(1024);
    let forwarder = tokio::spawn({
        let transport = transport.clone();
        async move { transport.run_outbound(dataplane_rx).await }
    });
    let (_relay_available_tx, relay_available_rx) = watch::channel(false);
    let (probe_tx, _probe_rx) = watch::channel(0u64);
    let timeline = ConnectionTimeline::new("net07-node-a", 0);
    let mut feedback = peers.subscribe_local_mtu_feedback();
    let worker = tokio::spawn(run_network_outbound(
        outbound_rx,
        transport,
        peers.clone(),
        true,
        Arc::new(RwLock::new(Some(udp.clone()))),
        Arc::new(RwLock::new(None)),
        relay_available_rx,
        RelayStartupWait {
            relay_expected: false,
            timeout: None,
        },
        probe_tx,
        timeline.clone(),
    ));

    let mut remote_session = remote_session;
    let mut wire = [0u8; 4096];
    let mut received = Vec::<Vec<u8>>::new();
    // Fixed-flow baseline: 12 frames at 60fps, each exact-boundary 1168-byte
    // TCP bulk data followed by a small pure ACK control packet.
    let fixed_started = Instant::now();
    let fixed_frames = 12usize;
    for frame in 0..fixed_frames {
        let target = fixed_started + Duration::from_micros(frame as u64 * 16_667);
        tokio::time::sleep_until(target).await;
        for packet in [
            tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x18, None, 1168),
            tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x10, None, 40),
        ] {
            dataplane_tx
                .send(OutboundPacket {
                    room_authorization: None,
                    peer_id: PEER.into(),
                    dst_ip: "10.20.0.2".into(),
                    packet,
                    trace: None,
                })
                .await
                .unwrap();
        }
    }
    drain_receiver(
        &receiver,
        &mut remote_session,
        &mut wire,
        &mut received,
        fixed_frames * 2,
    )
    .await;
    let fixed_elapsed = fixed_started.elapsed();
    assert!(received.iter().all(|packet| tcp_checksum_valid(packet)));
    assert!(peers.outbound_loss_stats().await.drops.is_empty());

    // Resolution-change-like burst: an over-budget large TCP packet, then a
    // rapid sequence of exact-boundary large packets interleaved with pure
    // ACK/control packets, including FIN and RST. Every non-oversize packet
    // must still flow; the oversize packet alone is rejected locally with an
    // IPv4 PTB 1168 and no host unreachable.
    received.clear();
    let burst_started = Instant::now();
    let oversize = tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x18, None, 1200);
    let boundary = tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x18, None, 1168);
    let ack = tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x10, None, 40);
    let fin = tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x11, None, 40);
    let rst = tcp_ipv4_packet([10, 20, 0, 1], [10, 20, 0, 2], 0x04, None, 40);
    for control in [&ack, &fin, &rst] {
        assert_eq!(
            p2pnet_tun::packet::traffic_class(control),
            p2pnet_tun::packet::TrafficClass::Control,
            "pure ACK/FIN/RST must be Control lane on both burst and fixed path"
        );
    }
    let mut burst_attempted = 1usize;
    let mut expected = Vec::new();
    dataplane_tx
        .send(OutboundPacket {
            room_authorization: None,
            peer_id: PEER.into(),
            dst_ip: "10.20.0.2".into(),
            packet: oversize,
            trace: None,
        })
        .await
        .unwrap();
    for index in 0..24 {
        for packet in [&boundary, &ack] {
            burst_attempted += 1;
            expected.push(packet.clone());
            dataplane_tx
                .send(OutboundPacket {
                    room_authorization: None,
                    peer_id: PEER.into(),
                    dst_ip: "10.20.0.2".into(),
                    packet: packet.clone(),
                    trace: None,
                })
                .await
                .unwrap();
        }
        if index == 5 || index == 23 {
            burst_attempted += 1;
            expected.push(fin.clone());
            dataplane_tx
                .send(OutboundPacket {
                    room_authorization: None,
                    peer_id: PEER.into(),
                    dst_ip: "10.20.0.2".into(),
                    packet: fin.clone(),
                    trace: None,
                })
                .await
                .unwrap();
        }
        if index == 11 {
            burst_attempted += 1;
            expected.push(rst.clone());
            dataplane_tx
                .send(OutboundPacket {
                    room_authorization: None,
                    peer_id: PEER.into(),
                    dst_ip: "10.20.0.2".into(),
                    packet: rst.clone(),
                    trace: None,
                })
                .await
                .unwrap();
        }
    }
    drain_receiver(
        &receiver,
        &mut remote_session,
        &mut wire,
        &mut received,
        expected.len(),
    )
    .await;
    let burst_elapsed = burst_started.elapsed();
    assert_eq!(received, expected);
    let ptb = timeout(Duration::from_secs(2), feedback.recv())
        .await
        .expect("oversize must produce local ICMP Packet Too Big")
        .unwrap();
    let ptb_ip = Ipv4Packet::new(&ptb).unwrap();
    assert_eq!(&ptb_ip.payload()[..2], &[3, 4]);
    assert_eq!(
        u16::from_be_bytes([ptb_ip.payload()[6], ptb_ip.payload()[7]]),
        1168
    );
    assert!(
        matches!(
            feedback.try_recv(),
            Err(tokio::sync::broadcast::error::TryRecvError::Empty)
        ),
        "no extra host-unreachable feedback for local budget reject"
    );
    let losses = peers.outbound_loss_stats().await;
    assert_eq!(
        losses.drops[crate::network_outbound::REASON_DIRECT_BUDGET_OVERSIZE].packets,
        1
    );
    assert_eq!(losses.drops.len(), 1);
    assert!(!losses
        .drops
        .contains_key(crate::network_outbound::REASON_OUTBOUND_DELIVERY_DEADLINE));
    assert_eq!(peers.mss_clamped_count(), 0);
    assert!(fixed_elapsed >= Duration::from_millis(150));
    assert!(burst_elapsed < Duration::from_secs(2));
    eprintln!(
        "NET07_FIXTURE_EVIDENCE fixed_frames=12 fixed_packets=24 fixed_elapsed_us={} burst_attempted={} burst_forwarded={} oversize_dropped=1 oversize_reason=direct_business_budget_oversize ptb_mtu=1168 ptb_count=1 host_unreachable_feedback=0 burst_elapsed_us={} progress_forwarded={}",
        fixed_elapsed.as_micros(),
        burst_attempted,
        expected.len(),
        burst_elapsed.as_micros(),
        received.len(),
    );
    worker.abort();
    forwarder.abort();
    let _ = worker.await;
    let _ = forwarder.await;
}
