use super::super::test_support::*;
use super::*;
use crate::config::Config;

#[tokio::test(start_paused = true)]
async fn expired_managed_pending_delivery_deadline_drops_remaining_flush_batch() {
    let manager = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net1").unwrap(),
    ));
    manager
        .add_peer(&test_peer("peer-a", "127.0.0.1:41000".parse().unwrap()))
        .await;
    let peer_session_generation = manager
        .peer_session_generation_sync("peer-a")
        .expect("managed pending peer session");
    manager.mark_dplpmtud_capable_sync("peer-a", peer_session_generation);
    let (transport, _outbound_rx) = WireGuardTransport::new();
    let timeline = ConnectionTimeline::new("node-a", 0);
    let mut queue = PeerPendingQueue::new();
    queue.wait_generation = Some(0);
    queue.delivery_deadline = Some(Instant::now() - Duration::from_millis(1));
    queue.enqueue(PendingPacket::plain(OutboundPacket {
        room_authorization: None,
        peer_id: "peer-a".to_string(),
        dst_ip: "10.20.0.2".to_string(),
        packet: vec![0x45, 0, 0, 20],
        trace: None,
    }));

    let (_peer_id, remaining) = flush_one_peer(
        "peer-a".to_string(),
        queue,
        transport,
        manager.clone(),
        true,
        Arc::new(RwLock::new(None)),
        Arc::new(RwLock::new(None)),
        true,
        timeline,
    )
    .await;

    assert!(remaining.queue.is_empty());
    let stats = manager.outbound_loss_stats().await;
    assert_eq!(
        stats
            .drops
            .get(REASON_OUTBOUND_DELIVERY_DEADLINE)
            .map(|counter| counter.packets),
        Some(1)
    );
}

#[tokio::test(start_paused = true)]
async fn peer_left_clears_managed_pending_fifo_without_flush_task_leak() {
    let manager = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net1").unwrap(),
    ));
    manager
        .add_peer(&test_peer("peer-a", "127.0.0.1:41001".parse().unwrap()))
        .await;
    let peer_session_generation = manager
        .peer_session_generation_sync("peer-a")
        .expect("managed pending peer session");
    manager.mark_dplpmtud_capable_sync("peer-a", peer_session_generation);

    let generation = manager.current_network_generation_sync();
    let mut queue = PeerPendingQueue::new();
    queue.wait_generation = Some(generation);
    queue.delivery_deadline = Some(Instant::now() + OUTBOUND_DELIVERY_DEADLINE);
    queue.enqueue(PendingPacket::plain(OutboundPacket {
        room_authorization: None,
        peer_id: "peer-a".to_string(),
        dst_ip: "10.20.0.2".to_string(),
        packet: Ipv4Packet::build_icmp_echo_request(
            "10.20.0.1".parse().unwrap(),
            "10.20.0.2".parse().unwrap(),
            1,
            1,
            b"managed-pending",
        ),
        trace: None,
    }));
    let mut pending = HashMap::from([("peer-a".to_string(), queue)]);
    let (transport, _outbound_rx) = WireGuardTransport::new();
    let udp_transport = Arc::new(RwLock::new(None));
    let relay_transport = Arc::new(RwLock::new(None));
    let timeline = ConnectionTimeline::new("node-a", 0);
    let mut flush_tasks = JoinSet::new();
    let mut flushing_peers = HashSet::new();

    manager.remove_peer("peer-a").await;
    maintenance(
        &transport,
        &manager,
        &mut pending,
        true,
        &udp_transport,
        &relay_transport,
        true,
        &timeline,
        &mut flush_tasks,
        &mut flushing_peers,
    )
    .await;

    assert!(pending.is_empty());
    assert!(flush_tasks.is_empty());
    assert!(flushing_peers.is_empty());
    let stats = manager.outbound_loss_stats().await;
    assert_eq!(
        stats
            .drops
            .get(REASON_OUTBOUND_PEER_OFFLINE)
            .map(|counter| counter.packets),
        Some(1)
    );
}

#[test]
fn managed_pending_fifo_obeys_packet_and_byte_caps() {
    let mut queue = PeerPendingQueue::new();
    let mut dropped = 0usize;
    for sequence in 0..300u16 {
        let (evicted, _) = queue.enqueue(PendingPacket::plain(OutboundPacket {
            room_authorization: None,
            peer_id: "peer-a".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            packet: vec![sequence as u8; 65_535],
            trace: None,
        }));
        dropped = dropped.saturating_add(evicted.len());
    }
    assert!(dropped > 0);
    assert!(queue.queue.len() <= MAX_PENDING_PACKETS_PER_PEER);
    assert!(queue.bytes <= MAX_PENDING_BYTES_PER_PEER);
    let retained: Vec<u8> = queue
        .queue
        .iter()
        .map(|entry| entry.raw_packet()[0])
        .collect();
    assert!(retained
        .windows(2)
        .all(|window| { window[1] == window[0].wrapping_add(1) }));
}

#[tokio::test]
async fn completed_peer_flush_stays_ahead_of_live_fifo_arrivals() {
    fn packet(sequence: u8) -> OutboundPacket {
        OutboundPacket {
            room_authorization: None,
            peer_id: "peer-a".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            packet: vec![sequence],
            trace: None,
        }
    }

    let mut completed = PeerPendingQueue::new();
    completed.enqueue(PendingPacket::plain(packet(0)));
    completed.enqueue(PendingPacket::plain(packet(1)));

    let mut pending = HashMap::new();
    let mut live = PeerPendingQueue::new();
    live.enqueue(PendingPacket::plain(packet(2)));
    live.enqueue(PendingPacket::plain(packet(3)));
    pending.insert("peer-a".to_string(), live);

    let (peers, timeline) = merge_context();
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;

    let merged = pending.remove("peer-a").expect("merged queue");
    let sequences: Vec<u8> = merged
        .queue
        .iter()
        .map(|entry| match entry {
            PendingPacket::Plain { packet, .. } => packet.packet[0],
        })
        .collect();
    assert_eq!(sequences, vec![0, 1, 2, 3]);
}

#[test]
fn oversized_packet_cannot_exceed_the_queue_byte_bound_or_evict_valid_packets() {
    let mut queue = PeerPendingQueue::new();
    let normal = PendingPacket::plain(OutboundPacket {
        room_authorization: None,
        dst_ip: "10.20.0.2".to_string(),
        peer_id: "peer".to_string(),
        packet: vec![1; 128],
        trace: None,
    });
    assert_eq!(queue.enqueue(normal).1, 0);
    let oversized_len = MAX_PENDING_BYTES_PER_PEER + 1;
    let oversized = PendingPacket::plain(OutboundPacket {
        room_authorization: None,
        dst_ip: "10.20.0.2".to_string(),
        peer_id: "peer".to_string(),
        packet: vec![2; oversized_len],
        trace: None,
    });
    let (dropped, dropped_bytes) = queue.enqueue(oversized);
    assert_eq!(dropped.len(), 1);
    assert_eq!(dropped_bytes, oversized_len);
    assert_eq!(queue.bytes, 128);
    assert_eq!(queue.queue.len(), 1);
    assert_eq!(queue.pop_front().unwrap().raw_packet(), &[1; 128]);
    assert_eq!(queue.bytes, 0);
}
#[test]
fn empty_queue_rejects_a_single_oversized_packet() {
    let mut queue = PeerPendingQueue::new();
    let len = MAX_PENDING_BYTES_PER_PEER + 1;
    let (dropped, bytes) = queue.enqueue(PendingPacket::plain(OutboundPacket {
        room_authorization: None,
        dst_ip: "10.20.0.2".to_string(),
        peer_id: "peer".to_string(),
        packet: vec![0; len],
        trace: None,
    }));
    assert_eq!(bytes, len);
    assert_eq!(dropped.len(), 1);
    assert!(queue.queue.is_empty());
    assert_eq!(queue.bytes, 0);
}

fn merge_context() -> (Arc<PeerManager>, Arc<ConnectionTimeline>) {
    (
        Arc::new(PeerManager::new(
            Config::generate_default("https://ctrl.test", "net1").unwrap(),
        )),
        ConnectionTimeline::new("queue-merge", 0),
    )
}

fn merge_packet(sequence: u8, bytes: usize) -> PendingPacket {
    PendingPacket::plain(OutboundPacket {
        room_authorization: None,
        peer_id: "peer-a".to_string(),
        dst_ip: "10.20.0.2".to_string(),
        packet: vec![sequence; bytes],
        trace: None,
    })
}

fn merge_queue(generation: u64, sequence: u8, bytes: usize) -> PeerPendingQueue {
    let mut queue = PeerPendingQueue::new();
    queue.wait_generation = Some(generation);
    queue.enqueue(merge_packet(sequence, bytes));
    queue
}

#[tokio::test]
async fn completed_flush_merge_obeys_packet_limit() {
    let (peers, timeline) = merge_context();
    let mut completed = PeerPendingQueue::new();
    let mut newer = PeerPendingQueue::new();
    for _ in 0..MAX_PENDING_PACKETS_PER_PEER {
        completed.enqueue(merge_packet(1, 1));
        newer.enqueue(merge_packet(2, 1));
    }
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    assert_eq!(merged.bytes, MAX_PENDING_PACKETS_PER_PEER);
    assert!(merged.queue.iter().all(|packet| packet.raw_packet() == [1]));
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!(overflow.packets, MAX_PENDING_PACKETS_PER_PEER as u64);
    assert_eq!(overflow.bytes, MAX_PENDING_PACKETS_PER_PEER as u64);
}

#[tokio::test(start_paused = true)]
async fn completed_flush_merge_obeys_byte_limit_without_extending_deadlines() {
    let (peers, timeline) = merge_context();
    let len = MAX_PENDING_BYTES_PER_PEER / 2;
    let mut completed = merge_queue(0, 1, len);
    completed.enqueue(merge_packet(2, len));
    let deadline = Instant::now() + Duration::from_secs(1);
    completed.delivery_deadline = Some(deadline);
    completed.wait_deadline = Some(deadline);
    let mut newer = merge_queue(0, 3, len);
    newer.delivery_deadline = Some(deadline + Duration::from_secs(10));
    newer.wait_deadline = newer.delivery_deadline;
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.bytes, MAX_PENDING_BYTES_PER_PEER);
    assert_eq!(merged.queue.len(), 2);
    assert_eq!(merged.queue.front().unwrap().raw_packet()[0], 1);
    assert_eq!(merged.queue.iter().nth(1).unwrap().raw_packet()[0], 2);
    assert_eq!(merged.delivery_deadline, Some(deadline));
    assert_eq!(merged.wait_deadline, Some(deadline));
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!((overflow.packets, overflow.bytes), (1, len as u64));
}

#[tokio::test]
async fn stale_completed_flush_cannot_poison_current_generation_queue() {
    let (peers, timeline) = merge_context();
    let current = peers.current_network_generation_sync();
    let mut completed = merge_queue(current + 1, 1, 7);
    completed.fec_capacity_pressure_at = Some(Instant::now());
    let newer = merge_queue(current, 2, 11);
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.wait_generation, Some(current));
    assert_eq!(merged.queue.len(), 1);
    assert_eq!(merged.bytes, 11);
    assert_eq!(merged.queue.front().unwrap().raw_packet(), [2; 11]);
    assert_eq!(merged.fec_capacity_pressure_at, None);
    let losses = peers.outbound_loss_stats().await;
    let stale = &losses.drops[REASON_OUTBOUND_GENERATION_CHANGED];
    assert_eq!((stale.packets, stale.bytes), (1, 7));
    assert!(!losses.drops.contains_key(REASON_OUTBOUND_QUEUE_FULL));
}

#[tokio::test]
async fn stale_pending_queue_cannot_contaminate_current_completed_flush() {
    let (peers, timeline) = merge_context();
    let current = peers.current_network_generation_sync();
    let completed = merge_queue(current, 1, 7);
    let mut newer = merge_queue(current + 1, 2, 11);
    newer.fec_capacity_pressure_at = Some(Instant::now());
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.wait_generation, Some(current));
    assert_eq!(merged.bytes, 7);
    assert_eq!(merged.queue.len(), 1);
    assert_eq!(merged.queue.front().unwrap().raw_packet(), [1; 7]);
    assert_eq!(merged.fec_capacity_pressure_at, None);
    let losses = peers.outbound_loss_stats().await;
    let stale = &losses.drops[REASON_OUTBOUND_GENERATION_CHANGED];
    assert_eq!((stale.packets, stale.bytes), (1, 11));
}

#[tokio::test]
async fn stale_flush_without_live_arrivals_is_counted_and_not_reparked() {
    let (peers, timeline) = merge_context();
    let completed = merge_queue(peers.current_network_generation_sync() + 1, 1, 7);
    let mut pending = HashMap::new();
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    assert!(pending.is_empty());
    let losses = peers.outbound_loss_stats().await;
    let stale = &losses.drops[REASON_OUTBOUND_GENERATION_CHANGED];
    assert_eq!((stale.packets, stale.bytes), (1, 7));
}

#[tokio::test]
async fn empty_completed_flush_preserves_current_ingress_metadata() {
    let (peers, timeline) = merge_context();
    let mut newer = merge_queue(peers.current_network_generation_sync(), 2, 11);
    let deadline = Instant::now() + Duration::from_secs(3);
    newer.delivery_deadline = Some(deadline);
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        PeerPendingQueue::new(),
        &peers,
        &timeline,
    )
    .await;
    assert_eq!(pending["peer-a"].bytes, 11);
    assert_eq!(pending["peer-a"].delivery_deadline, Some(deadline));
    assert!(peers.outbound_loss_stats().await.drops.is_empty());
}

#[tokio::test]
async fn repeated_completed_flushes_stay_bounded_and_count_each_eviction_once() {
    let (peers, timeline) = merge_context();
    let mut completed = PeerPendingQueue::new();
    for _ in 0..MAX_PENDING_PACKETS_PER_PEER {
        completed.enqueue(merge_packet(0, 1));
    }
    let mut pending = HashMap::new();
    for sequence in 1..=8 {
        let mut newer = PeerPendingQueue::new();
        for _ in 0..MAX_PENDING_PACKETS_PER_PEER {
            newer.enqueue(merge_packet(sequence, 1));
        }
        pending.insert("peer-a".to_string(), newer);
        merge_completed_flush(
            &mut pending,
            "peer-a".to_string(),
            completed,
            &peers,
            &timeline,
        )
        .await;
        completed = pending.remove("peer-a").unwrap();
        assert_eq!(completed.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
        assert_eq!(completed.bytes, MAX_PENDING_PACKETS_PER_PEER);
        assert!(completed
            .queue
            .iter()
            .all(|packet| packet.raw_packet() == [0]));
    }
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!(overflow.packets, 8 * MAX_PENDING_PACKETS_PER_PEER as u64);
    assert_eq!(overflow.bytes, 8 * MAX_PENDING_PACKETS_PER_PEER as u64);
}

#[tokio::test]
async fn generation_advance_during_flush_preserves_new_network_ingress() {
    let (peers, timeline) = merge_context();
    let old_generation = peers.current_network_generation_sync();
    let completed = merge_queue(old_generation, 1, 7);
    let generation = peers.advance_network_generation("queue-merge-test").await;
    assert!(generation > old_generation);
    let newer = merge_queue(generation, 2, 11);
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    assert_eq!(pending["peer-a"].wait_generation, Some(generation));
    assert_eq!(pending["peer-a"].bytes, 11);
    assert_eq!(pending["peer-a"].queue.len(), 1);
    assert_eq!(
        pending["peer-a"].queue.front().unwrap().raw_packet(),
        [2; 11]
    );
    let losses = peers.outbound_loss_stats().await;
    let stale = &losses.drops[REASON_OUTBOUND_GENERATION_CHANGED];
    assert_eq!((stale.packets, stale.bytes), (1, 7));
}

#[tokio::test]
async fn both_stale_queues_are_discarded_and_counted_once() {
    let (peers, timeline) = merge_context();
    let generation = peers.current_network_generation_sync();
    let completed = merge_queue(generation, 1, 7);
    let newer = merge_queue(generation, 2, 11);
    peers.advance_network_generation("queue-merge-test").await;
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    assert!(pending.is_empty());
    let losses = peers.outbound_loss_stats().await;
    let stale = &losses.drops[REASON_OUTBOUND_GENERATION_CHANGED];
    assert_eq!((stale.packets, stale.bytes), (2, 18));
    assert!(!losses.drops.contains_key(REASON_OUTBOUND_QUEUE_FULL));
}

fn merge_tagged_packet(marker: u8, index: u16) -> PendingPacket {
    let mut packet = vec![marker; 4];
    packet[1..3].copy_from_slice(&index.to_be_bytes());
    PendingPacket::plain(OutboundPacket {
        room_authorization: None,
        peer_id: "peer-a".to_string(),
        dst_ip: "10.20.0.2".to_string(),
        packet,
        trace: None,
    })
}

fn retained_tags(queue: &PeerPendingQueue) -> Vec<(u8, u16)> {
    queue
        .queue
        .iter()
        .map(|entry| {
            let raw = entry.raw_packet();
            (raw[0], u16::from_be_bytes([raw[1], raw[2]]))
        })
        .collect()
}

#[tokio::test]
async fn merge_overflow_preserves_older_completed_fifo_and_drops_new_tail() {
    const OLDER: u16 = 400;
    const NEWER: u16 = 400;
    const DROPPED: usize = OLDER as usize + NEWER as usize - MAX_PENDING_PACKETS_PER_PEER;
    let (peers, timeline) = merge_context();
    let mut completed = PeerPendingQueue::new();
    for index in 0..OLDER {
        assert!(completed
            .enqueue(merge_tagged_packet(1, index))
            .0
            .is_empty());
    }
    let mut newer = PeerPendingQueue::new();
    for index in 0..NEWER {
        assert!(newer.enqueue(merge_tagged_packet(2, index)).0.is_empty());
    }
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    let retained = retained_tags(merged);
    assert_eq!(retained.len(), MAX_PENDING_PACKETS_PER_PEER);
    let expected: Vec<(u8, u16)> = (0..OLDER)
        .map(|index| (1, index))
        .chain((0..(MAX_PENDING_PACKETS_PER_PEER as u16 - OLDER)).map(|index| (2, index)))
        .collect();
    assert_eq!(
        retained, expected,
        "older completed FIFO must stay ahead; overflow must drop newer tail"
    );
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!(overflow.packets, DROPPED as u64);
    assert_eq!(overflow.bytes, (DROPPED * 4) as u64);
}

fn merge_class_packet(class: usize, marker: u16, bytes: usize) -> PendingPacket {
    let size = bytes.max(64);
    let mut ip = vec![0; size];
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&(size as u16).to_be_bytes());
    ip[8] = 64;
    ip[9] = if class == 0 { 1 } else { 17 };
    ip[12..20].copy_from_slice(&[10, 80, 0, 1, 10, 80, 0, 2]);
    ip[20..24].copy_from_slice(&[48, 1, 48, 2]);
    if class != 0 {
        ip[24..26].copy_from_slice(&((size - 20) as u16).to_be_bytes());
    }
    ip[30] = (marker >> 8) as u8;
    ip[31] = (marker & 0xff) as u8;
    PendingPacket::plain(
        crate::request_carriage::RawRequestDelivery::from(OutboundPacket {
            room_authorization: None,
            peer_id: "peer-a".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            packet: ip,
            trace: None,
        })
        .mark_tun_read(),
    )
}

fn merge_class_packet_at(class: usize, marker: u16, bytes: usize, at: Instant) -> PendingPacket {
    let size = bytes.max(64);
    let mut ip = vec![0; size];
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&(size as u16).to_be_bytes());
    ip[8] = 64;
    ip[9] = if class == 0 { 1 } else { 17 };
    ip[12..20].copy_from_slice(&[10, 80, 0, 1, 10, 80, 0, 2]);
    ip[20..24].copy_from_slice(&[48, 1, 48, 2]);
    if class != 0 {
        ip[24..26].copy_from_slice(&((size - 20) as u16).to_be_bytes());
    }
    ip[30] = (marker >> 8) as u8;
    ip[31] = (marker & 0xff) as u8;
    PendingPacket::plain(
        crate::request_carriage::RawRequestDelivery::from(OutboundPacket {
            room_authorization: None,
            peer_id: "peer-a".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            packet: ip,
            trace: Some(crate::dataplane::DataplaneTxTrace {
                sampled: false,
                tun_read_started: at,
                tun_read_completed: at,
                route_ready: Some(at),
                dataplane_queue_send_started: None,
                transport_queue_dequeued: None,
                transport_queue_send_started: None,
                network_queue_dequeued: None,
            }),
        })
        .mark_tun_read(),
    )
}

fn merge_marker(record: &PendingPacket) -> u16 {
    let raw = record.raw_packet();
    u16::from_be_bytes([raw[30], raw[31]])
}

fn merge_parity_records() -> Vec<PendingPacket> {
    use crate::{
        config::{FecMode, TransportConfig},
        transport_tuning::{self, IngressKey, Message, SessionKey, Tuning},
    };
    let tuning = Tuning::default();
    let key = SessionKey {
        generation: 1,
        instance: 1,
    };
    let config = TransportConfig {
        fec_mode: FecMode::Strong,
        ..TransportConfig::default()
    };
    tuning.input(
        "peer-a",
        key,
        IngressKey {
            relay: None,
            socket_owner: None,
            socket_index: None,
            address: None,
        },
        Some(Message::Hello {
            acknowledgement: true,
            fixed_fec: true,
            accept_fec: true,
        }),
        0,
        None,
        &config,
    );
    (0..6)
        .flat_map(|counter| {
            tuning.sent(
                "peer-a", key, None, None, counter, &[0; 1432], &config, false,
            )
        })
        .map(|mut record| {
            assert!(matches!(
                transport_tuning::decode(&record),
                Some(Message::Parity(_))
            ));
            transport_tuning::stamp(&mut record, key);
            PendingPacket::plain(crate::request_carriage::RawRequestDelivery::tuning_record(
                OutboundPacket {
                    room_authorization: None,
                    peer_id: "peer-a".into(),
                    dst_ip: "10.20.0.2".into(),
                    packet: record,
                    trace: None,
                },
                tokio::time::Instant::now() + Duration::from_millis(40),
            ))
        })
        .collect()
}

fn merge_is_parity(record: &PendingPacket) -> bool {
    matches!(
        crate::transport_tuning::decode(record.raw_packet()),
        Some(crate::transport_tuning::Message::Parity(_))
    )
}

#[tokio::test]
async fn merge_protects_completed_same_class_and_only_displaces_lower_priority() {
    for enabled in [false, true] {
        let (peers, timeline) = merge_context();
        let generation = peers.current_network_generation_sync();
        let mut completed = PeerPendingQueue::new();
        completed.wait_generation = Some(generation);
        completed.queue.enabled = enabled;
        for index in 0..MAX_PENDING_PACKETS_PER_PEER {
            assert!(completed
                .enqueue(merge_class_packet(2, index as u16, 1400))
                .0
                .is_empty());
        }
        let mut newer = PeerPendingQueue::new();
        newer.wait_generation = Some(generation);
        newer.queue.enabled = enabled;
        assert!(newer
            .enqueue(merge_class_packet(2, 0xfff0, 1400))
            .0
            .is_empty());
        assert!(newer
            .enqueue(merge_class_packet(1, 0xfff1, 128))
            .0
            .is_empty());
        let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
        merge_completed_flush(
            &mut pending,
            "peer-a".to_string(),
            completed,
            &peers,
            &timeline,
        )
        .await;
        let merged = &pending["peer-a"];
        let markers: Vec<u16> = merged.queue.iter().map(merge_marker).collect();
        assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
        assert!(!markers.contains(&0xfff0));
        if enabled {
            assert!(
                markers.contains(&0xfff1),
                "interactive may displace older bulk during merge"
            );
            assert!(
                !markers.contains(&0),
                "oldest bulk was evicted for interactive"
            );
            assert_eq!(
                markers.iter().filter(|marker| **marker < 512).count(),
                MAX_PENDING_PACKETS_PER_PEER - 1
            );
        } else {
            assert!(
                !markers.contains(&0xfff1),
                "QoS off puts interactive and bulk in the same protected lane"
            );
            assert!(markers
                .iter()
                .copied()
                .eq(0..MAX_PENDING_PACKETS_PER_PEER as u16));
        }
        let losses = peers.outbound_loss_stats().await;
        let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
        // Enabled: one rejected same-class tail plus the bulk displaced by
        // interactive. Disabled: both newer packets stay in the same lane.
        assert_eq!(overflow.packets, 2);
    }
}

#[tokio::test]
async fn merge_byte_limit_rejects_newer_without_evicting_insufficient_parity() {
    let (peers, timeline) = merge_context();
    let generation = peers.current_network_generation_sync();
    let mut completed = PeerPendingQueue::new();
    completed.wait_generation = Some(generation);
    completed.queue.enabled = true;
    let parity = merge_parity_records().remove(0);
    let parity_len = parity.stored_bytes();
    let arrival = merge_class_packet(2, 0xfff0, 4096);
    let arrival_len = arrival.stored_bytes();
    assert!(arrival_len > parity_len + 1);
    let mut remaining = MAX_PENDING_BYTES_PER_PEER - 1 - parity_len;
    let mut marker = 0u16;
    while remaining > 0 {
        let size = remaining.min(65_000);
        assert!(completed
            .enqueue(merge_class_packet(2, marker, size))
            .0
            .is_empty());
        marker += 1;
        remaining -= size;
    }
    assert!(completed.enqueue(parity).0.is_empty());
    assert_eq!(completed.bytes, MAX_PENDING_BYTES_PER_PEER - 1);
    let len_before = completed.queue.len();

    let mut newer = PeerPendingQueue::new();
    newer.wait_generation = Some(generation);
    newer.queue.enabled = true;
    for marker in [0xfff0u16, 0xfff1, 0xfff2] {
        assert!(newer
            .enqueue(merge_class_packet(2, marker, 4096))
            .0
            .is_empty());
    }
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.bytes, MAX_PENDING_BYTES_PER_PEER - 1);
    assert_eq!(merged.queue.len(), len_before);
    assert!(merged.queue.iter().any(merge_is_parity));
    assert!(merged
        .queue
        .iter()
        .all(|record| merge_marker(record) != 0xfff0
            && merge_marker(record) != 0xfff1
            && merge_marker(record) != 0xfff2));
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!(
        (overflow.packets, overflow.bytes),
        (3, (3 * arrival_len) as u64)
    );
}

#[tokio::test]
async fn merge_control_displaces_parity_and_bulk_but_not_completed_control() {
    let (peers, timeline) = merge_context();
    let generation = peers.current_network_generation_sync();
    let mut completed = PeerPendingQueue::new();
    completed.wait_generation = Some(generation);
    completed.queue.enabled = true;
    for index in 0..(MAX_PENDING_PACKETS_PER_PEER - 3) {
        assert!(completed
            .enqueue(merge_class_packet(2, index as u16, 1400))
            .0
            .is_empty());
    }
    assert!(completed
        .enqueue(merge_class_packet(1, 2000, 128))
        .0
        .is_empty());
    assert!(completed
        .enqueue(merge_class_packet(0, 2001, 64))
        .0
        .is_empty());
    assert!(completed
        .enqueue(merge_parity_records().remove(0))
        .0
        .is_empty());
    let mut newer = PeerPendingQueue::new();
    newer.wait_generation = Some(generation);
    newer.queue.enabled = true;
    for marker in [0xfff0u16, 0xfff1] {
        assert!(newer
            .enqueue(merge_class_packet(0, marker, 64))
            .0
            .is_empty());
    }
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    let markers: Vec<u16> = merged.queue.iter().map(merge_marker).collect();
    assert!(
        markers.contains(&2000),
        "control displaces bulk before interactive after parity"
    );
    assert!(markers.contains(&2001), "already-admitted control stays");
    assert!(markers.contains(&0xfff0) && markers.contains(&0xfff1));
    assert!(!merged.queue.iter().any(merge_is_parity));
    assert_eq!(
        markers.iter().filter(|marker| **marker < 512).count(),
        MAX_PENDING_PACKETS_PER_PEER - 4
    );
    assert!(
        !markers.contains(&0),
        "oldest bulk was displaced by the second control"
    );
}

#[tokio::test(start_paused = true)]
async fn merge_keeps_completed_shorter_lifetime_and_drops_fresher_tail() {
    let (peers, timeline) = merge_context();
    let generation = peers.current_network_generation_sync();
    let start = tokio::time::Instant::now();
    let old_at = start.into_std();
    let deadline = old_at + OUTBOUND_DELIVERY_DEADLINE;
    let mut completed = PeerPendingQueue::new();
    completed.wait_generation = Some(generation);
    completed.queue.enabled = true;
    completed.delivery_deadline = Some(deadline);
    for index in 0..MAX_PENDING_PACKETS_PER_PEER {
        assert!(completed
            .enqueue(merge_class_packet_at(2, index as u16, 128, old_at))
            .0
            .is_empty());
    }
    tokio::time::advance(Duration::from_millis(221)).await;
    let fresh_at = tokio::time::Instant::now().into_std();
    let mut newer = PeerPendingQueue::new();
    newer.wait_generation = Some(generation);
    newer.queue.enabled = true;
    assert!(newer
        .enqueue(merge_class_packet_at(2, 0xfff0, 128, fresh_at))
        .0
        .is_empty());
    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    assert!(merged.queue.iter().all(|record| merge_marker(record) < 512));
    assert!(merged
        .queue
        .is_expired(merged.queue.front().unwrap(), Some(deadline)));
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!(overflow.packets, 1);
}

fn merge_class_packet_for(peer_id: &str, class: usize, marker: u16, bytes: usize) -> PendingPacket {
    let size = bytes.max(64);
    let mut ip = vec![0; size];
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&(size as u16).to_be_bytes());
    ip[8] = 64;
    ip[9] = if class == 0 { 1 } else { 17 };
    ip[12..20].copy_from_slice(&[10, 80, 0, 1, 10, 80, 0, 2]);
    ip[20..24].copy_from_slice(&[48, 1, 48, 2]);
    if class != 0 {
        ip[24..26].copy_from_slice(&((size - 20) as u16).to_be_bytes());
    }
    ip[30] = (marker >> 8) as u8;
    ip[31] = (marker & 0xff) as u8;
    PendingPacket::plain(
        crate::request_carriage::RawRequestDelivery::from(OutboundPacket {
            room_authorization: None,
            peer_id: peer_id.to_string(),
            dst_ip: "10.20.0.2".to_string(),
            packet: ip,
            trace: None,
        })
        .mark_tun_read(),
    )
}

#[test]
fn merge_exact_packet_and_byte_caps_accept_boundary_and_reject_only_excess_same_class() {
    // Packet-count boundary: the 512th packet still fits; the 513th is
    // rejected as the arriving tail instead of evicting an admitted packet.
    let mut queue = PeerPendingQueue::new();
    queue.wait_generation = Some(0);
    queue.queue.enabled = true;
    const PACKET_SIZE: usize = 512;
    for index in 0..(MAX_PENDING_PACKETS_PER_PEER - 1) {
        assert!(queue
            .enqueue_merge(merge_class_packet(2, index as u16, PACKET_SIZE))
            .0
            .is_empty());
    }
    let (dropped, dropped_bytes) = queue.enqueue_merge(merge_class_packet(2, 5000, PACKET_SIZE));
    assert!(dropped.is_empty());
    assert_eq!(dropped_bytes, 0);
    assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    assert_eq!(queue.bytes, MAX_PENDING_PACKETS_PER_PEER * PACKET_SIZE);
    let before_markers: Vec<u16> = queue.queue.iter().map(merge_marker).collect();
    let (dropped, dropped_bytes) = queue.enqueue_merge(merge_class_packet(2, 5001, PACKET_SIZE));
    assert_eq!(dropped.len(), 1);
    assert_eq!(merge_marker(&dropped[0]), 5001);
    assert_eq!(dropped_bytes, PACKET_SIZE);
    assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    assert_eq!(queue.bytes, MAX_PENDING_PACKETS_PER_PEER * PACKET_SIZE);
    assert_eq!(
        queue.queue.iter().map(merge_marker).collect::<Vec<_>>(),
        before_markers
    );
    assert!(!before_markers.contains(&5001));

    // Byte boundary: use >256-byte Bulk packets so the boundary arrival is
    // the same lane. Fill to exactly MAX-512 bytes, accept a 512-byte packet
    // at the cap, then reject a further 512-byte same-class arrival.
    const BOUNDARY_SIZE: usize = 512;
    let mut bytes_queue = PeerPendingQueue::new();
    bytes_queue.wait_generation = Some(0);
    bytes_queue.queue.enabled = true;
    let chunk = MAX_PENDING_BYTES_PER_PEER / 64;
    for index in 0..63u16 {
        assert!(bytes_queue
            .enqueue_merge(merge_class_packet_for("peer-b", 2, index, chunk))
            .0
            .is_empty());
    }
    let remainder = MAX_PENDING_BYTES_PER_PEER - BOUNDARY_SIZE - 63 * chunk;
    assert!(remainder > 256);
    assert!(bytes_queue
        .enqueue_merge(merge_class_packet_for("peer-b", 2, 63, remainder))
        .0
        .is_empty());
    assert_eq!(
        bytes_queue.bytes,
        MAX_PENDING_BYTES_PER_PEER - BOUNDARY_SIZE
    );
    assert!(bytes_queue
        .enqueue_merge(merge_class_packet_for("peer-b", 2, 6000, BOUNDARY_SIZE))
        .0
        .is_empty());
    assert_eq!(bytes_queue.bytes, MAX_PENDING_BYTES_PER_PEER);
    assert_eq!(bytes_queue.queue.len(), 65);
    let (dropped, dropped_bytes) =
        bytes_queue.enqueue_merge(merge_class_packet_for("peer-b", 2, 6001, BOUNDARY_SIZE));
    assert_eq!(dropped.len(), 1);
    assert_eq!(merge_marker(&dropped[0]), 6001);
    assert_eq!(dropped_bytes, BOUNDARY_SIZE);
    assert_eq!(bytes_queue.bytes, MAX_PENDING_BYTES_PER_PEER);
    assert_eq!(bytes_queue.queue.len(), 65);
    assert!(bytes_queue
        .queue
        .iter()
        .any(|record| merge_marker(record) == 6000));
    assert!(!bytes_queue
        .queue
        .iter()
        .any(|record| merge_marker(record) == 6001));
}

#[tokio::test]
async fn cross_peer_merge_overflow_is_isolated_and_conserves_packets_bytes_and_events() {
    let (peers, timeline) = merge_context();
    let generation = peers.current_network_generation_sync();
    let peers_to_merge = ["peer-a", "peer-b"];
    let mut completed = HashMap::new();
    let mut pending = HashMap::new();
    for peer_id in peers_to_merge {
        let mut old = PeerPendingQueue::new();
        old.wait_generation = Some(generation);
        old.queue.enabled = true;
        for index in 0..MAX_PENDING_PACKETS_PER_PEER {
            assert!(old
                .enqueue(merge_class_packet_for(peer_id, 2, index as u16, 64))
                .0
                .is_empty());
        }
        let mut newer = PeerPendingQueue::new();
        newer.wait_generation = Some(generation);
        newer.queue.enabled = true;
        for index in 0..300u16 {
            assert!(newer
                .enqueue(merge_class_packet_for(peer_id, 2, 0x8000 + index, 64))
                .0
                .is_empty());
        }
        completed.insert(peer_id, old);
        pending.insert(peer_id.to_string(), newer);
    }
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed.remove("peer-a").unwrap(),
        &peers,
        &timeline,
    )
    .await;
    assert_eq!(
        pending["peer-b"].queue.len(),
        300,
        "peer-a overflow must never displace or merge peer-b queue"
    );
    assert!(pending["peer-b"]
        .queue
        .iter()
        .all(|record| merge_marker(record) >= 0x8000));
    merge_completed_flush(
        &mut pending,
        "peer-b".to_string(),
        completed.remove("peer-b").unwrap(),
        &peers,
        &timeline,
    )
    .await;
    for peer_id in peers_to_merge {
        let merged = &pending[peer_id];
        assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
        assert_eq!(merged.bytes, MAX_PENDING_PACKETS_PER_PEER * 64);
        let markers: Vec<u16> = merged.queue.iter().map(merge_marker).collect();
        assert!(markers
            .iter()
            .copied()
            .eq(0..MAX_PENDING_PACKETS_PER_PEER as u16));
        let old_packets = MAX_PENDING_PACKETS_PER_PEER as u64;
        let new_packets = 300u64;
        let retained_packets = merged.queue.len() as u64;
        let retained_bytes = merged.bytes as u64;
        assert_eq!(retained_packets + new_packets, old_packets + new_packets);
        assert_eq!(
            retained_bytes + new_packets * 64,
            (old_packets + new_packets) * 64
        );
    }
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!(overflow.packets, 600);
    assert_eq!(overflow.bytes, 600 * 64);
    let event_totals: HashMap<&str, (u64, u64)> = losses
        .events
        .iter()
        .filter(|event| event.reason_code == REASON_OUTBOUND_QUEUE_FULL)
        .fold(HashMap::new(), |mut totals, event| {
            let entry = totals.entry(event.peer_id.as_str()).or_insert((0, 0));
            entry.0 += event.packets;
            entry.1 += event.bytes;
            totals
        });
    assert_eq!(event_totals.get("peer-a"), Some(&(300, 300 * 64)));
    assert_eq!(event_totals.get("peer-b"), Some(&(300, 300 * 64)));
}

#[tokio::test]
async fn host_stall_dual_owner_transient_conserves_live_and_merge_losses() {
    const LIVE_ARRIVALS: u16 = 600;
    let (peers, timeline) = merge_context();
    let generation = peers.current_network_generation_sync();
    let mut completed = PeerPendingQueue::new();
    completed.wait_generation = Some(generation);
    completed.queue.enabled = true;
    for index in 0..MAX_PENDING_PACKETS_PER_PEER {
        assert!(completed
            .enqueue(merge_class_packet_for("peer-a", 2, index as u16, 64))
            .0
            .is_empty());
    }
    // The old flush task owns its 512-packet batch while the paused actor's
    // live shell independently accepts new arrivals (another at-most-512
    // owner). This is the transient two-owner pressure seen under host stalls;
    // it is not caused by a budget value.
    let mut newer = PeerPendingQueue::new();
    newer.wait_generation = Some(generation);
    newer.queue.enabled = true;
    let mut live_drops = 0usize;
    let mut live_drop_bytes = 0usize;
    for index in 0..LIVE_ARRIVALS {
        let (dropped, dropped_bytes) =
            newer.enqueue(merge_class_packet_for("peer-a", 2, 0x1000 + index, 64));
        assert_eq!(
            dropped_bytes,
            dropped
                .iter()
                .map(|record| record.stored_bytes())
                .sum::<usize>()
        );
        for record in dropped {
            assert_eq!(merge_marker(&record), 0x1000 + live_drops as u16);
            live_drops += 1;
            live_drop_bytes += record.stored_bytes();
        }
    }
    assert_eq!(
        live_drops,
        (LIVE_ARRIVALS as usize) - MAX_PENDING_PACKETS_PER_PEER
    );
    assert_eq!(live_drop_bytes, live_drops * 64);
    assert_eq!(newer.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    assert_eq!(newer.bytes, MAX_PENDING_PACKETS_PER_PEER * 64);
    let transient_owner_packets = completed.queue.len() + newer.queue.len();
    assert_eq!(transient_owner_packets, 2 * MAX_PENDING_PACKETS_PER_PEER);
    assert!(completed.queue.len() <= MAX_PENDING_PACKETS_PER_PEER);
    assert!(newer.queue.len() <= MAX_PENDING_PACKETS_PER_PEER);

    let mut pending = HashMap::from([("peer-a".to_string(), newer)]);
    merge_completed_flush(
        &mut pending,
        "peer-a".to_string(),
        completed,
        &peers,
        &timeline,
    )
    .await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    let markers: Vec<u16> = merged.queue.iter().map(merge_marker).collect();
    assert!(markers
        .iter()
        .copied()
        .eq(0..MAX_PENDING_PACKETS_PER_PEER as u16));
    let losses = peers.outbound_loss_stats().await;
    let overflow = &losses.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!(overflow.packets, MAX_PENDING_PACKETS_PER_PEER as u64);
    assert_eq!(overflow.bytes, (MAX_PENDING_PACKETS_PER_PEER * 64) as u64);
    let merge_drops = overflow.packets as usize;
    let total_arrivals = MAX_PENDING_PACKETS_PER_PEER + LIVE_ARRIVALS as usize;
    let retained = merged.queue.len();
    assert_eq!(retained + live_drops + merge_drops, total_arrivals);
    assert_eq!(
        retained * 64 + live_drop_bytes + overflow.bytes as usize,
        total_arrivals * 64
    );
}

#[tokio::test]
async fn generation_cancel_at_capacity_discards_stale_once_and_preserves_current_fifo() {
    let (peers, timeline) = merge_context();
    let current = peers.current_network_generation_sync();
    let mut stale = PeerPendingQueue::new();
    stale.wait_generation = Some(current + 1);
    stale.queue.enabled = true;
    for index in 0..MAX_PENDING_PACKETS_PER_PEER {
        assert!(stale
            .enqueue(merge_class_packet_for("peer-a", 2, index as u16, 64))
            .0
            .is_empty());
    }
    let mut current_live = PeerPendingQueue::new();
    current_live.wait_generation = Some(current);
    current_live.queue.enabled = true;
    for index in 0..MAX_PENDING_PACKETS_PER_PEER {
        assert!(current_live
            .enqueue(merge_class_packet_for("peer-a", 2, 1000 + index as u16, 64))
            .0
            .is_empty());
    }
    let current_markers: Vec<u16> = current_live.queue.iter().map(merge_marker).collect();
    let current_bytes = current_live.bytes;
    let mut pending = HashMap::from([("peer-a".to_string(), current_live)]);
    merge_completed_flush(&mut pending, "peer-a".to_string(), stale, &peers, &timeline).await;
    let merged = &pending["peer-a"];
    assert_eq!(merged.wait_generation, Some(current));
    assert_eq!(merged.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    assert_eq!(merged.bytes, current_bytes);
    assert_eq!(
        merged.queue.iter().map(merge_marker).collect::<Vec<_>>(),
        current_markers
    );
    let losses = peers.outbound_loss_stats().await;
    let stale_loss = &losses.drops[REASON_OUTBOUND_GENERATION_CHANGED];
    assert_eq!(
        (stale_loss.packets, stale_loss.bytes),
        (
            MAX_PENDING_PACKETS_PER_PEER as u64,
            (MAX_PENDING_PACKETS_PER_PEER * 64) as u64
        )
    );
    assert!(!losses.drops.contains_key(REASON_OUTBOUND_QUEUE_FULL));
    let total_arrivals = 2 * MAX_PENDING_PACKETS_PER_PEER as u64;
    let retained = merged.queue.len() as u64;
    assert_eq!(retained + stale_loss.packets, total_arrivals);
}

async fn managed_pending_context(
    policy: crate::config::PathPolicy,
    timeout: Option<Duration>,
) -> (
    Arc<PeerManager>,
    PeerWorkContext,
    SocketAddr,
    u64,
    watch::Sender<u64>,
    watch::Receiver<u64>,
) {
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    config.relay.path_policy = policy;
    let manager = Arc::new(PeerManager::new(config));
    let endpoint = "127.0.0.1:41003".parse().unwrap();
    manager.add_peer(&test_peer("peer-a", endpoint)).await;
    let generation = manager.current_network_generation_sync();
    assert!(
        manager
            .confirm_relay_peer("peer-a", "relay.test:443", generation)
            .await
    );
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), manager.clone())
        .await
        .unwrap();
    let peer_session_generation = manager
        .peer_session_generation_sync("peer-a")
        .expect("managed pending peer session");
    manager.mark_dplpmtud_capable_sync("peer-a", peer_session_generation);
    let (transport, _) = WireGuardTransport::new();
    let (probe_tx, probe_rx) = watch::channel(0u64);
    let ctx = PeerWorkContext {
        transport,
        peers: manager.clone(),
        prefer_direct: true,
        udp_transport: Arc::new(RwLock::new(Some(udp))),
        // Keep the peer confirmed but without a published writer so the
        // managed budget gate is observed as pending.
        relay_transport: Arc::new(RwLock::new(None)),
        startup_wait: RelayStartupWait {
            relay_expected: true,
            timeout,
        },
        timeline: ConnectionTimeline::new("node-a", 0),
        stopping: Arc::new(AtomicBool::new(false)),
    };
    (manager, ctx, endpoint, generation, probe_tx, probe_rx)
}

fn managed_pending_packet(sequence: u16) -> OutboundPacket {
    OutboundPacket {
        room_authorization: None,
        peer_id: "peer-a".to_string(),
        dst_ip: "10.20.0.2".to_string(),
        packet: Ipv4Packet::build_icmp_echo_request(
            "10.20.0.1".parse().unwrap(),
            "10.20.0.2".parse().unwrap(),
            1,
            sequence,
            b"managed-pending",
        ),
        trace: None,
    }
}

#[tokio::test]
async fn direct_first_and_adaptive_managed_budget_pending_keep_the_startup_window() {
    use crate::config::PathPolicy;

    for policy in [PathPolicy::DirectFirst, PathPolicy::Adaptive] {
        let (manager, ctx, endpoint, _generation, probe_tx, _probe_rx) =
            managed_pending_context(policy, Some(Duration::from_secs(8))).await;
        for arrive_before_direct in [false, true] {
            let mut pending = HashMap::new();
            let mut probe_kick = 0u64;
            if !arrive_before_direct {
                append_ingress(
                    managed_pending_packet(1),
                    &mut pending,
                    &ctx,
                    &mut probe_kick,
                    &probe_tx,
                );
                assert!(pending["peer-a"].wait_deadline.is_some());
                assert!(pending["peer-a"].delivery_deadline.is_none());
            }
            manager
                .record_direct_success("peer-a", Some(endpoint))
                .await;
            if arrive_before_direct {
                append_ingress(
                    managed_pending_packet(2),
                    &mut pending,
                    &ctx,
                    &mut probe_kick,
                    &probe_tx,
                );
                assert!(
                    pending["peer-a"].wait_deadline.is_some(),
                    "a Direct ACK before the first packet must not replace the {policy:?} window with a short delivery deadline"
                );
                assert!(
                    pending["peer-a"].delivery_deadline.is_none(),
                    "a Direct ACK before the first packet must not start delivery expiry while the {policy:?} window is pending"
                );
            }
            let queue = pending.remove("peer-a").unwrap();
            let (_, remaining) = process_peer_queue("peer-a".to_string(), queue, ctx.clone()).await;
            assert_eq!(
                remaining.queue.len(),
                1,
                "the first packet must remain queued while the managed Direct budget is pending: {policy:?}"
            );
            assert!(
                remaining.delivery_deadline.is_none(),
                "waiting for the managed Direct budget must not start a short delivery-expiry clock before the {policy:?} window resolves"
            );
            let losses = manager.outbound_loss_stats().await;
            assert!(
                !losses.drops.contains_key(REASON_OUTBOUND_DELIVERY_DEADLINE),
                "no delivery-expiry drop may occur while the {policy:?} startup window is pending"
            );
        }
    }
}

#[tokio::test]
async fn direct_first_and_adaptive_budget_pending_expire_once_at_original_wait_deadline() {
    use crate::config::PathPolicy;

    for policy in [PathPolicy::DirectFirst, PathPolicy::Adaptive] {
        for arrive_before_direct in [false, true] {
            let (manager, ctx, endpoint, _generation, probe_tx, _probe_rx) =
                managed_pending_context(policy, Some(Duration::from_millis(250))).await;
            let mut pending = HashMap::new();
            let mut probe_kick = 0u64;
            if !arrive_before_direct {
                append_ingress(
                    managed_pending_packet(1),
                    &mut pending,
                    &ctx,
                    &mut probe_kick,
                    &probe_tx,
                );
                assert!(pending["peer-a"].wait_deadline.is_some());
                assert!(pending["peer-a"].delivery_deadline.is_none());
            }
            manager
                .record_direct_success("peer-a", Some(endpoint))
                .await;
            if arrive_before_direct {
                append_ingress(
                    managed_pending_packet(2),
                    &mut pending,
                    &ctx,
                    &mut probe_kick,
                    &probe_tx,
                );
            }
            let packet_bytes = pending["peer-a"].bytes as u64;
            let original_wait = pending["peer-a"]
                .wait_deadline
                .expect("startup wait deadline must be retained");
            let original_start = pending["peer-a"].wait_started;
            assert!(original_wait > Instant::now());
            let mut queue = pending.remove("peer-a").unwrap();
            let mut calls = 0u32;
            let empty_queue = loop {
                let (_, remaining) =
                    process_peer_queue("peer-a".to_string(), queue, ctx.clone()).await;
                calls = calls.saturating_add(1);
                if !remaining.has_work() {
                    assert!(remaining.queue.is_empty());
                    break remaining;
                }
                assert_eq!(
                    remaining.wait_deadline,
                    Some(original_wait),
                    "repeated budget-pending processing must not slide the {policy:?} startup deadline"
                );
                assert_eq!(remaining.wait_started, original_start);
                assert!(remaining.delivery_deadline.is_none());
                assert_eq!(remaining.queue.len(), 1);
                assert!(remaining.retry_after.is_some());
                let remaining_time = original_wait.saturating_duration_since(Instant::now());
                if !remaining_time.is_zero() {
                    tokio::time::sleep(remaining_time.min(Duration::from_millis(10))).await;
                }
                queue = remaining;
            };
            assert!(
                calls >= 2,
                "the same queue must stay budget-pending across more than one actor pass for {policy:?}"
            );
            let drops = manager.outbound_loss_stats().await.drops;
            let expired = drops
                .get(REASON_RELAY_STARTUP_WAIT_EXPIRED)
                .expect("startup expiry must use its explicit attribution");
            assert_eq!(expired.packets, 1);
            assert_eq!(expired.bytes, packet_bytes);
            assert!(!drops.contains_key(REASON_OUTBOUND_DELIVERY_DEADLINE));
            assert_eq!(
                ctx.timeline
                    .snapshot()
                    .events
                    .iter()
                    .filter(|event| event.event == "direct_business_budget_pending")
                    .count(),
                1,
                "pending reporting must stay single-shot"
            );
            let (_, again) =
                process_peer_queue("peer-a".to_string(), empty_queue, ctx.clone()).await;
            assert!(!again.has_work());
            let drops = manager.outbound_loss_stats().await.drops;
            let expired = drops
                .get(REASON_RELAY_STARTUP_WAIT_EXPIRED)
                .expect("expired startup loss must remain recorded once");
            assert_eq!(expired.packets, 1);
            assert_eq!(expired.bytes, packet_bytes);
        }
    }
}

#[tokio::test]
async fn budget_pending_packet_drops_on_generation_change_without_old_path_send() {
    use crate::config::PathPolicy;

    for policy in [PathPolicy::DirectFirst, PathPolicy::Adaptive] {
        let (manager, ctx, endpoint, _generation, probe_tx, _probe_rx) =
            managed_pending_context(policy, Some(Duration::from_secs(2))).await;
        manager
            .record_direct_success("peer-a", Some(endpoint))
            .await;
        let mut pending = HashMap::new();
        let mut probe_kick = 0u64;
        append_ingress(
            managed_pending_packet(1),
            &mut pending,
            &ctx,
            &mut probe_kick,
            &probe_tx,
        );
        let packet_bytes = pending["peer-a"].bytes as u64;
        let queue = pending.remove("peer-a").unwrap();
        let (_, pending_queue) = process_peer_queue("peer-a".to_string(), queue, ctx.clone()).await;
        assert_eq!(pending_queue.queue.len(), 1);
        assert!(pending_queue.delivery_deadline.is_none());
        manager
            .advance_network_generation("nexta budget-pending generation switch")
            .await;
        let (_, remaining) =
            process_peer_queue("peer-a".to_string(), pending_queue, ctx.clone()).await;
        assert!(!remaining.has_work());
        let drops = manager.outbound_loss_stats().await.drops;
        let stale = drops
            .get(REASON_OUTBOUND_GENERATION_CHANGED)
            .expect("generation switch must attribute the stale packet");
        assert_eq!(stale.packets, 1);
        assert_eq!(stale.bytes, packet_bytes);
        assert!(!drops.contains_key(REASON_RELAY_STARTUP_WAIT_EXPIRED));
        assert!(!drops.contains_key(REASON_OUTBOUND_DELIVERY_DEADLINE));
        let (_, again) = process_peer_queue("peer-a".to_string(), remaining, ctx.clone()).await;
        assert!(!again.has_work());
        let drops = manager.outbound_loss_stats().await.drops;
        assert_eq!(drops[REASON_OUTBOUND_GENERATION_CHANGED].packets, 1);
    }
}

async fn priority_queue_context() -> PeerWorkContext {
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net1").unwrap(),
    ));
    peers
        .add_peer(&test_peer("peer-a", "127.0.0.1:41004".parse().unwrap()))
        .await;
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
        timeline: ConnectionTimeline::new("priority", 0),
        stopping: Arc::new(AtomicBool::new(false)),
    }
}

#[tokio::test]
async fn delivery_deadline_precedes_wait_deadline_and_does_not_renew() {
    let ctx = priority_queue_context().await;
    let now = Instant::now();

    let mut expired_delivery = PeerPendingQueue::new();
    expired_delivery.wait_generation = Some(ctx.peers.current_network_generation_sync());
    expired_delivery.delivery_deadline = Some(now - Duration::from_millis(1));
    expired_delivery.wait_deadline = Some(now + Duration::from_secs(5));
    expired_delivery.enqueue(PendingPacket::plain(managed_pending_packet(1)));
    let (_, remaining) =
        process_peer_queue("peer-a".to_string(), expired_delivery, ctx.clone()).await;
    assert!(!remaining.has_work());
    let drops = ctx.peers.outbound_loss_stats().await.drops;
    assert_eq!(drops[REASON_OUTBOUND_DELIVERY_DEADLINE].packets, 1);
    assert!(!drops.contains_key(REASON_RELAY_STARTUP_WAIT_EXPIRED));

    let ctx = priority_queue_context().await;
    let mut future_delivery = PeerPendingQueue::new();
    future_delivery.wait_generation = Some(ctx.peers.current_network_generation_sync());
    future_delivery.delivery_deadline = Some(Instant::now() + Duration::from_secs(10));
    future_delivery.wait_deadline = Some(Instant::now() - Duration::from_millis(1));
    future_delivery.enqueue(PendingPacket::plain(managed_pending_packet(1)));
    assert!(
        admission_bound(&future_delivery) > Duration::from_millis(1500),
        "delivery_deadline must bound admission when both deadlines coexist"
    );
    let (_, remaining) =
        process_peer_queue("peer-a".to_string(), future_delivery, ctx.clone()).await;
    assert_eq!(remaining.queue.len(), 1);
    assert!(remaining.has_work());
    assert!(remaining.delivery_deadline.is_some());
    assert!(remaining.wait_deadline.is_some());
    assert!(ctx.peers.outbound_loss_stats().await.drops.is_empty());
}

#[tokio::test]
async fn expired_wait_deadline_does_not_bypass_delivery_priority_retry_backoff() {
    let ctx = priority_queue_context().await;
    let generation = ctx.peers.current_network_generation_sync();
    let mut queue = PeerPendingQueue::new();
    queue.wait_generation = Some(generation);
    queue.wait_started = Some(Instant::now() - Duration::from_secs(6));
    queue.wait_deadline = Some(Instant::now() - Duration::from_millis(1));
    queue.delivery_deadline = Some(Instant::now() + Duration::from_secs(5));
    queue.retry_after = Some(Instant::now() + Duration::from_secs(1));
    queue.enqueue(PendingPacket::plain(managed_pending_packet(1)));
    let mut pending = HashMap::from([("peer-a".to_string(), queue)]);
    let mut tasks = JoinSet::new();
    let mut active = HashMap::new();
    schedule_peer_work(&mut pending, &mut tasks, &mut active, &ctx);
    assert!(
        tasks.is_empty() && active.is_empty(),
        "an expired wait_deadline must not bypass the active delivery deadline's retry backoff"
    );
    assert_eq!(pending["peer-a"].queue.len(), 1);

    pending.get_mut("peer-a").unwrap().delivery_deadline =
        Some(Instant::now() - Duration::from_millis(1));
    schedule_peer_work(&mut pending, &mut tasks, &mut active, &ctx);
    assert_eq!(active.len(), 1);
    let (peer_id, remaining) = timeout(Duration::from_secs(2), tasks.join_next())
        .await
        .expect("expired delivery deadline must still schedule promptly")
        .unwrap()
        .unwrap();
    assert_eq!(peer_id, "peer-a");
    assert!(!remaining.has_work());
    let drops = ctx.peers.outbound_loss_stats().await.drops;
    assert_eq!(drops[REASON_OUTBOUND_DELIVERY_DEADLINE].packets, 1);
    assert!(!drops.contains_key(REASON_RELAY_STARTUP_WAIT_EXPIRED));
}

#[tokio::test]
async fn budget_pending_without_startup_timeout_uses_one_delivery_deadline() {
    use crate::config::PathPolicy;

    for policy in [PathPolicy::DirectFirst, PathPolicy::Adaptive] {
        let (manager, ctx, endpoint, _generation, probe_tx, _probe_rx) =
            managed_pending_context(policy, None).await;
        manager
            .record_direct_success("peer-a", Some(endpoint))
            .await;
        let mut pending = HashMap::new();
        let mut probe_kick = 0u64;
        append_ingress(
            managed_pending_packet(1),
            &mut pending,
            &ctx,
            &mut probe_kick,
            &probe_tx,
        );
        assert!(pending["peer-a"].wait_deadline.is_none());
        assert!(pending["peer-a"].delivery_deadline.is_none());
        let packet_bytes = pending["peer-a"].bytes as u64;
        let queue = pending.remove("peer-a").unwrap();
        let (_, mut remaining) = process_peer_queue("peer-a".to_string(), queue, ctx.clone()).await;
        assert_eq!(remaining.queue.len(), 1);
        assert!(remaining.wait_deadline.is_none());
        let delivery = remaining
            .delivery_deadline
            .expect("no-timeout budget pending must receive a bounded delivery deadline");
        let until = delivery.saturating_duration_since(Instant::now());
        assert!(until <= OUTBOUND_DELIVERY_DEADLINE);
        assert!(until > Duration::ZERO);
        assert!(!manager
            .outbound_loss_stats()
            .await
            .drops
            .contains_key(REASON_OUTBOUND_DELIVERY_DEADLINE));
        // Simulate the fixed delivery deadline elapsing without waiting in
        // real time; the attribution and single-drop contract stay exact.
        remaining.delivery_deadline = Some(Instant::now() - Duration::from_millis(1));
        let (_, done) = process_peer_queue("peer-a".to_string(), remaining, ctx.clone()).await;
        assert!(!done.has_work());
        let drops = manager.outbound_loss_stats().await.drops;
        let expired = drops
            .get(REASON_OUTBOUND_DELIVERY_DEADLINE)
            .expect("no-timeout budget pending must expire as delivery deadline");
        assert_eq!(expired.packets, 1);
        assert_eq!(expired.bytes, packet_bytes);
        assert!(!drops.contains_key(REASON_RELAY_STARTUP_WAIT_EXPIRED));
        let (_, again) = process_peer_queue("peer-a".to_string(), done, ctx.clone()).await;
        assert!(!again.has_work());
        assert_eq!(
            manager.outbound_loss_stats().await.drops[REASON_OUTBOUND_DELIVERY_DEADLINE].packets,
            1
        );
    }
}

#[tokio::test]
async fn direct_first_and_adaptive_budget_ready_within_window_flush_same_queue_direct() {
    use crate::config::PathPolicy;

    for policy in [PathPolicy::DirectFirst, PathPolicy::Adaptive] {
        let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
        config.relay.path_policy = policy;
        let peers = Arc::new(PeerManager::new(config));
        let receiver = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let endpoint = receiver.local_addr().unwrap();
        let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
            .await
            .unwrap();
        let local = udp.local_addr().unwrap();
        peers.add_peer(&test_peer("peer-a", endpoint)).await;
        peers
            .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
                "127.0.0.1".parse().unwrap(),
                8,
            )])
            .await;
        peers
            .add_candidates_with_sources(
                "peer-a",
                &[endpoint.to_string()],
                &HashMap::from([(endpoint.to_string(), "host".to_string())]),
            )
            .await;
        peers
            .record_direct_probe_success_with_latency_and_local_endpoint(
                "peer-a",
                endpoint,
                Some(Duration::from_millis(1)),
                Some(local),
            )
            .await;
        peers
            .record_direct_success_with_local_endpoint("peer-a", Some(endpoint), Some(local))
            .await;
        let (session, mut remote) = establish_sessions();
        let (transport, _outbound_rx) = WireGuardTransport::new();
        transport.add_session("peer-a", session).await;
        let (probe_tx, _probe_rx) = watch::channel(0u64);
        let ctx = PeerWorkContext {
            transport,
            peers: peers.clone(),
            prefer_direct: true,
            udp_transport: Arc::new(RwLock::new(None)),
            relay_transport: Arc::new(RwLock::new(None)),
            startup_wait: RelayStartupWait {
                relay_expected: false,
                timeout: Some(Duration::from_secs(5)),
            },
            timeline: ConnectionTimeline::new("node-a", 0),
            stopping: Arc::new(AtomicBool::new(false)),
        };
        let packet = managed_pending_packet(1);
        let expected_packet = packet.packet.clone();
        let mut pending = HashMap::new();
        let mut probe_kick = 0u64;
        append_ingress(packet, &mut pending, &ctx, &mut probe_kick, &probe_tx);
        let original_wait = pending["peer-a"]
            .wait_deadline
            .expect("DirectFirst/Adaptive must retain its startup deadline");
        let queue = pending.remove("peer-a").unwrap();
        let (_, pending_queue) = process_peer_queue("peer-a".to_string(), queue, ctx.clone()).await;
        assert_eq!(pending_queue.queue.len(), 1);
        assert_eq!(pending_queue.wait_deadline, Some(original_wait));
        assert!(pending_queue.delivery_deadline.is_none());
        assert!(
            Instant::now() < original_wait,
            "budget-ready transition must happen inside the original startup window"
        );
        *ctx.udp_transport.write().await = Some(udp);
        let (_, remaining) =
            process_peer_queue("peer-a".to_string(), pending_queue, ctx.clone()).await;
        assert!(!remaining.has_work());
        let mut wire = [0u8; 2048];
        let (sent, _) = timeout(Duration::from_secs(2), receiver.recv_from(&mut wire))
            .await
            .expect("budget_ready inside the window must flush the same queue to Direct")
            .unwrap();
        assert_eq!(
            remote.decrypt_from_bytes(&wire[..sent]).unwrap(),
            expected_packet
        );
        assert!(peers.outbound_loss_stats().await.drops.is_empty());
    }
}
