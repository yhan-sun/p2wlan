use super::super::super::test_support::test_peer;
use super::*;
use crate::business_mtu::{internet_checksum, LocalMtuFeedbackKind, LocalMtuFeedbackOutcome};
use crate::config::Config;
use crate::dataplane::DataplaneTxTrace;

const PEER: &str = "queue-feedback-peer";

async fn context(direct: bool) -> PeerWorkContext {
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net1").unwrap(),
    ));
    let remote = "127.0.0.2:41000".parse().unwrap();
    let local = "127.0.0.1:42000".parse().unwrap();
    let mut peer = test_peer(PEER, remote);
    peer.public_key = hex::encode(p2pnet_crypto::NodeIdentity::generate().public_key());
    peers.add_peer(&peer).await;
    if direct {
        peers
            .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
                "127.0.0.1".parse().unwrap(),
                8,
            )])
            .await;
        let candidate = remote.to_string();
        peers
            .add_candidates_with_sources(
                PEER,
                std::slice::from_ref(&candidate),
                &HashMap::from([(candidate.clone(), "host".to_string())]),
            )
            .await;
        peers
            .record_direct_probe_success_with_latency_and_local_endpoint(
                PEER,
                remote,
                Some(Duration::from_millis(1)),
                Some(local),
            )
            .await;
        peers
            .record_direct_success_with_local_endpoint(PEER, Some(remote), Some(local))
            .await;
        assert!(peers
            .committed_business_path_snapshot_sync(PEER)
            .is_some_and(|path| matches!(path.active, ActiveBusinessPath::Direct(_))));
    }
    let (transport, _) = WireGuardTransport::new();
    PeerWorkContext {
        transport,
        peers,
        prefer_direct: true,
        udp_transport: Arc::new(RwLock::new(None)),
        relay_transport: Arc::new(RwLock::new(None)),
        startup_wait: RelayStartupWait {
            relay_expected: false,
            timeout: Some(Duration::from_secs(5)),
        },
        timeline: ConnectionTimeline::new("queue-feedback", 0),
        stopping: Arc::new(AtomicBool::new(false)),
    }
}

fn outbound(bytes: Vec<u8>, at: Instant) -> OutboundPacket {
    OutboundPacket {
        peer_id: PEER.into(),
        room_authorization: None,
        dst_ip: "10.20.0.2".into(),
        packet: bytes,
        trace: Some(DataplaneTxTrace {
            sampled: false,
            tun_read_started: at,
            tun_read_completed: at,
            route_ready: Some(at),
            dataplane_queue_send_started: None,
            transport_queue_dequeued: None,
            transport_queue_send_started: None,
            network_queue_dequeued: None,
        }),
    }
}

// Structurally valid IPv4/TCP and IPv4/UDP original packets with TCP's
// pseudo-header checksum. Each is bulk under the current classifier.
fn original(tcp: bool, at: Instant) -> RawRequestDelivery {
    let size: u16 = if tcp { 300 } else { 1415 };
    let protocol = if tcp { 6 } else { 17 };
    let mut ip = vec![0x61; usize::from(size)];
    ip[..20].fill(0);
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&size.to_be_bytes());
    ip[8] = 64;
    ip[9] = protocol;
    ip[12..20].copy_from_slice(&[10, 20, 0, 1, 10, 20, 0, 2]);
    let ip_checksum = internet_checksum(&ip[..20]);
    ip[10..12].copy_from_slice(&ip_checksum.to_be_bytes());
    if tcp {
        ip[20..40].fill(0);
        ip[32] = 0x50;
        ip[33] = 0x18;
        ip[34..36].copy_from_slice(&4096_u16.to_be_bytes());
    } else {
        ip[20..28].fill(0);
        ip[24..26].copy_from_slice(&(size - 20).to_be_bytes());
    }
    ip[20..24].copy_from_slice(&[0x12, 0x34, 0x56, 0x78]);
    if tcp {
        let mut pseudo = ip[12..20].to_vec();
        pseudo.extend_from_slice(&[0, protocol]);
        pseudo.extend_from_slice(&(size - 20).to_be_bytes());
        pseudo.extend_from_slice(&ip[20..]);
        let tcp_checksum = internet_checksum(&pseudo);
        ip[36..38].copy_from_slice(&tcp_checksum.to_be_bytes());
    }
    RawRequestDelivery::from(outbound(ip, at)).mark_tun_read()
}

fn internal_record(at: Instant) -> RawRequestDelivery {
    // A valid, already-stamped Hello envelope. Check the production decoder
    // rather than bypassing internal-record classification.
    let mut ip = vec![0; 46];
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&46_u16.to_be_bytes());
    ip[8] = 64;
    ip[9] = 253;
    let sum = internet_checksum(&ip[..20]);
    ip[10..12].copy_from_slice(&sum.to_be_bytes());
    ip[20..27].copy_from_slice(b"P2WTUN1");
    crate::transport_tuning::stamp(
        &mut ip,
        crate::transport_tuning::SessionKey {
            generation: 1,
            instance: 1,
        },
    );
    ip[43] = 4;
    ip[45] = 2;
    assert!(matches!(
        crate::transport_tuning::decode(&ip),
        Some(crate::transport_tuning::Message::Hello { .. })
    ));
    RawRequestDelivery::tuning_record(outbound(ip, at), tokio::time::Instant::now())
}

fn assert_no_feedback(rx: &mut tokio::sync::broadcast::Receiver<Vec<u8>>) {
    assert!(matches!(
        rx.try_recv(),
        Err(tokio::sync::broadcast::error::TryRecvError::Empty)
    ));
}

fn assert_ipv4_feedback(feedback: &[u8], original: &[u8], expected_code: u8) {
    assert_eq!(feedback[20..22], [3, expected_code]);
    assert_eq!(feedback[12..16], original[16..20]);
    assert_eq!(feedback[16..20], original[12..16]);
    assert_eq!(&feedback[28..], &original[..28]);
    assert_eq!(internet_checksum(&feedback[..20]), 0);
    assert_eq!(internet_checksum(&feedback[20..]), 0);
}

#[tokio::test]
async fn queue_pressure_never_injects_host_unreachable_for_mixed_originals() {
    let ctx = context(true).await;
    let mut feedback = ctx.peers.subscribe_local_mtu_feedback();
    let (probe_tx, _) = watch::channel(0);
    let mut pending = HashMap::new();
    let mut probe_kick = 0;
    let now = Instant::now();
    for index in 0..(MAX_PENDING_PACKETS_PER_PEER + 2) {
        append_ingress(
            original(index % 2 != 0, now),
            &mut pending,
            &ctx,
            &mut probe_kick,
            &probe_tx,
        );
    }
    let mut completed = pending.remove(PEER).unwrap();
    assert!(completed.delivery_deadline.is_some());
    assert_eq!(completed.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    report_deferred_losses(&mut completed, PEER, &ctx).await;
    assert_eq!(
        ctx.peers.outbound_loss_stats().await.drops[REASON_OUTBOUND_QUEUE_FULL].packets,
        2
    );
    assert_eq!(
        ctx.peers
            .tuning()
            .local_original_queue_drops
            .load(Ordering::Relaxed),
        2
    );
    assert_no_feedback(&mut feedback);

    // True handoff overflow: two new originals arrive behind a full task
    // FIFO, and merging evicts two mixed packets again.
    pending.insert(PEER.into(), completed.timing_shell());
    for tcp in [false, true] {
        append_ingress(
            original(tcp, now),
            &mut pending,
            &ctx,
            &mut probe_kick,
            &probe_tx,
        );
    }
    merge_peer_work(&mut pending, PEER.into(), completed, &ctx);
    let merged = pending.get_mut(PEER).unwrap();
    report_deferred_losses(merged, PEER, &ctx).await;
    assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    assert_eq!(
        ctx.peers.outbound_loss_stats().await.drops[REASON_OUTBOUND_QUEUE_FULL].packets,
        4
    );
    assert_eq!(
        ctx.peers
            .tuning()
            .local_original_queue_drops
            .load(Ordering::Relaxed),
        4
    );
    assert_no_feedback(&mut feedback);

    // Congestion must not consume the real per-peer PMTU feedback budget.
    let udp = original(false, now);
    assert_eq!(
        ctx.peers.emit_local_mtu_feedback(
            PEER,
            udp.payload(),
            LocalMtuFeedbackKind::PacketTooBig { inner_ip_mtu: 1200 },
        ),
        LocalMtuFeedbackOutcome::Published
    );
    let ptb = feedback
        .try_recv()
        .expect("genuine PTB still reaches local TUN");
    assert_ipv4_feedback(&ptb, udp.payload(), 4);
    assert_eq!(u16::from_be_bytes([ptb[26], ptb[27]]), 1200);
    assert_no_feedback(&mut feedback);
}

#[tokio::test(start_paused = true)]
async fn queue_expiry_and_local_backpressure_are_loss_without_hard_error() {
    let ctx = context(true).await;
    let mut feedback = ctx.peers.subscribe_local_mtu_feedback();
    let now = tokio::time::Instant::now().into_std();
    let mut queue = PeerPendingQueue::new();
    queue.queue.enabled = true;
    queue.wait_generation = Some(ctx.peers.current_network_generation_sync());
    queue.delivery_deadline = Some(now + OUTBOUND_DELIVERY_DEADLINE - Duration::from_secs(1));
    queue.enqueue(PendingPacket::plain(original(
        false,
        now - Duration::from_secs(1),
    )));
    // True QoS expiry before transport work despite an authoritative path.
    let (_, mut queue) = flush_one_peer_until_stopped(
        PEER.into(),
        queue,
        ctx.transport.clone(),
        ctx.peers.clone(),
        true,
        ctx.udp_transport.clone(),
        ctx.relay_transport.clone(),
        false,
        ctx.timeline.clone(),
        ctx.stopping.clone(),
    )
    .await;
    report_deferred_losses(&mut queue, PEER, &ctx).await;
    assert_eq!(
        ctx.peers.outbound_loss_stats().await.drops[REASON_OUTBOUND_QOS_EXPIRED].packets,
        1
    );
    assert_eq!(
        ctx.peers
            .tuning()
            .local_original_queue_drops
            .load(Ordering::Relaxed),
        1
    );
    assert_no_feedback(&mut feedback);

    // Exercise the real actor's deadline reason following local backpressure.
    queue.delivery_deadline = Some(now - Duration::from_millis(1));
    let mut packet = PendingPacket::plain(original(true, now));
    let PendingPacket::Plain {
        local_backpressure_retries,
        ..
    } = &mut packet;
    *local_backpressure_retries = 1;
    queue.enqueue(packet);
    let (_, queue) = process_peer_queue(PEER.into(), queue, ctx.clone()).await;
    assert!(!queue.has_work());
    assert_eq!(
        ctx.peers.outbound_loss_stats().await.drops[REASON_DIRECT_LOCAL_BACKPRESSURE_DEADLINE]
            .packets,
        1
    );
    assert_eq!(
        ctx.peers
            .tuning()
            .local_original_queue_drops
            .load(Ordering::Relaxed),
        1
    );
    assert_no_feedback(&mut feedback);
}

#[tokio::test]
async fn genuine_unavailable_path_retains_original_feedback_but_not_tuning_records() {
    for reason in [
        QueueLossReason::Offline,
        QueueLossReason::DirectOnly,
        QueueLossReason::StartupExpired,
    ] {
        let mut ctx = context(false).await;
        let mut feedback = ctx.peers.subscribe_local_mtu_feedback();
        let now = Instant::now();
        let mut queue = PeerPendingQueue::new();
        queue.wait_generation = Some(ctx.peers.current_network_generation_sync());
        let udp = original(false, now);
        let expected = udp.payload().to_vec();
        queue.enqueue(PendingPacket::plain(udp));
        queue.enqueue(PendingPacket::plain(internal_record(now)));
        match reason {
            QueueLossReason::Offline => ctx.peers.remove_peer(PEER).await,
            QueueLossReason::DirectOnly => ctx.startup_wait.timeout = None,
            QueueLossReason::StartupExpired => {
                queue.wait_deadline = Some(now - Duration::from_secs(1));
            }
            _ => unreachable!("fixture only exercises genuine unavailable paths"),
        }
        let (_, queue) = process_peer_queue(PEER.into(), queue, ctx.clone()).await;
        assert!(!queue.has_work());
        assert_eq!(
            ctx.peers.outbound_loss_stats().await.drops[reason.code()].packets,
            2
        );
        let unreachable = feedback.try_recv().expect("original unreachable feedback");
        assert_ipv4_feedback(&unreachable, &expected, 1);
        assert_no_feedback(&mut feedback);
    }
}

fn tcp_fin_ack_packet() -> Vec<u8> {
    let size: u16 = 40;
    let protocol = 6u8;
    let mut ip = vec![0u8; usize::from(size)];
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&size.to_be_bytes());
    ip[6..8].copy_from_slice(&0x4000u16.to_be_bytes());
    ip[8] = 64;
    ip[9] = protocol;
    ip[12..20].copy_from_slice(&[10, 20, 0, 1, 10, 20, 0, 2]);
    let checksum = internet_checksum(&ip[..20]);
    ip[10..12].copy_from_slice(&checksum.to_be_bytes());
    ip[20..24].copy_from_slice(&[0x12, 0x34, 0x56, 0x78]);
    ip[24..28].copy_from_slice(&[0x9a, 0xbc, 0x00, 0x01]);
    ip[28..32].copy_from_slice(&0u32.to_be_bytes());
    ip[32] = 0x50;
    ip[33] = 0x11; // FIN | ACK, no payload
    ip[34..36].copy_from_slice(&4096u16.to_be_bytes());
    let mut pseudo = ip[12..20].to_vec();
    pseudo.extend_from_slice(&[0, protocol]);
    pseudo.extend_from_slice(&(size - 20).to_be_bytes());
    pseudo.extend_from_slice(&ip[20..]);
    let tcp_checksum = internet_checksum(&pseudo);
    ip[36..38].copy_from_slice(&tcp_checksum.to_be_bytes());
    ip
}

#[tokio::test]
async fn net07_generation_change_local_queue_loss_does_not_inject_host_unreachable() {
    let ctx = context(true).await;
    let mut feedback = ctx.peers.subscribe_local_mtu_feedback();
    let now = Instant::now();
    let mut queue = PeerPendingQueue::new();
    queue.queue.enabled = true;
    queue.wait_generation = Some(ctx.peers.current_network_generation_sync());
    let packet = tcp_fin_ack_packet();
    queue.enqueue(PendingPacket::plain(
        RawRequestDelivery::from(outbound(packet.clone(), now)).mark_tun_read(),
    ));
    ctx.peers
        .advance_network_generation("net07-generation-change")
        .await;
    let (_, queue) = process_peer_queue(PEER.into(), queue, ctx.clone()).await;
    assert!(!queue.has_work());
    let losses = ctx.peers.outbound_loss_stats().await;
    assert_eq!(losses.drops[REASON_OUTBOUND_GENERATION_CHANGED].packets, 1);
    assert_no_feedback(&mut feedback);
}

#[tokio::test]
async fn net07_delivery_deadline_local_loss_does_not_inject_host_unreachable() {
    let ctx = context(true).await;
    let mut feedback = ctx.peers.subscribe_local_mtu_feedback();
    let now = Instant::now();
    let mut queue = PeerPendingQueue::new();
    queue.queue.enabled = true;
    queue.wait_generation = Some(ctx.peers.current_network_generation_sync());
    queue.delivery_deadline = Some(now - Duration::from_millis(1));
    let packet = tcp_fin_ack_packet();
    queue.enqueue(PendingPacket::plain(
        RawRequestDelivery::from(outbound(packet.clone(), now)).mark_tun_read(),
    ));
    let (_, queue) = process_peer_queue(PEER.into(), queue, ctx.clone()).await;
    assert!(!queue.has_work());
    let losses = ctx.peers.outbound_loss_stats().await;
    assert_eq!(losses.drops[REASON_OUTBOUND_DELIVERY_DEADLINE].packets, 1);
    assert_no_feedback(&mut feedback);
}
