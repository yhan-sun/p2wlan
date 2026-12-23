use super::super::super::test_support::test_peer;
use super::*;
use crate::config::Config;

async fn context() -> PeerWorkContext {
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://ctrl.test", "net1").unwrap(),
    ));
    peers
        .add_peer(&test_peer("peer-a", "127.0.0.1:41000".parse().unwrap()))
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
        timeline: ConnectionTimeline::new("admission-owner", 0),
        stopping: Arc::new(AtomicBool::new(false)),
    }
}

fn packet(sequence: u8) -> OutboundPacket {
    OutboundPacket {
        peer_id: "peer-a".into(),
        room_authorization: None,
        dst_ip: "10.20.0.2".into(),
        packet: vec![sequence; 4],
        trace: None,
    }
}

fn stream_packet(sequence: u16) -> RawRequestDelivery {
    // A near-MTU IPv4 UDP original, like the observed video-burst drops.
    let size = 1415u16;
    let mut ip = vec![0; usize::from(size)];
    ip[0] = 0x45;
    ip[2..4].copy_from_slice(&size.to_be_bytes());
    ip[4..6].copy_from_slice(&sequence.to_be_bytes());
    ip[8] = 64;
    ip[9] = 17;
    ip[12..20].copy_from_slice(&[10, 20, 0, 1, 10, 20, 0, 2]);
    ip[20..24].copy_from_slice(&[48, 1, 48, 2]);
    ip[24..26].copy_from_slice(&(size - 20).to_be_bytes());
    RawRequestDelivery::from(OutboundPacket {
        peer_id: "peer-a".into(),
        room_authorization: None,
        dst_ip: "10.20.0.2".into(),
        packet: ip,
        trace: None,
    })
    .mark_tun_read()
}

#[tokio::test]
async fn full_healthy_stream_batch_reschedules_immediately_at_the_actor_boundary() {
    use super::super::super::test_support::establish_sessions;
    use crate::config::{CompressionMode, FecMode};
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    config.transport.fec_mode = FecMode::Off;
    config.transport.compression = CompressionMode::Off;
    config.network.mtu = 1500;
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
    assert!(!udp.peer_requires_direct_business_budget("peer-a"));
    let (session, mut remote) = establish_sessions();
    let (transport, _outbound_rx) = WireGuardTransport::new();
    transport.add_session("peer-a", session).await;
    let ctx = PeerWorkContext {
        transport,
        peers,
        prefer_direct: true,
        udp_transport: Arc::new(RwLock::new(Some(udp))),
        relay_transport: Arc::new(RwLock::new(None)),
        startup_wait: RelayStartupWait {
            relay_expected: false,
            timeout: None,
        },
        timeline: ConnectionTimeline::new("stream-fairness", 0),
        stopping: Arc::new(AtomicBool::new(false)),
    };
    let generation = ctx.peers.current_network_generation_sync();
    let mut queue = PeerPendingQueue::new();
    queue.queue.enabled = true;
    queue.wait_generation = Some(generation);
    let deadline = Instant::now() + OUTBOUND_DELIVERY_DEADLINE;
    queue.delivery_deadline = Some(deadline);
    let initial = MAX_PENDING_PACKETS_PER_PEER;
    let batch = MAX_FLUSH_PER_PEER_PER_TICK;
    for sequence in 0..initial {
        assert!(queue
            .enqueue(PendingPacket::plain(stream_packet(sequence as u16)))
            .0
            .is_empty());
    }
    let mut pending = HashMap::from([("peer-a".to_string(), queue)]);
    let mut tasks = JoinSet::new();
    let mut active = HashMap::new();
    // Start the real worker, then fill its actor-owned timing shell before
    // the joined result can be merged. Current-thread runtime fixes ordering.
    schedule_peer_work(&mut pending, &mut tasks, &mut active, &ctx);
    assert_eq!(active.len(), 1);
    let (probe_tx, _) = watch::channel(0);
    for sequence in initial..initial + batch {
        append_ingress(
            stream_packet(sequence as u16),
            &mut pending,
            &ctx,
            &mut 0,
            &probe_tx,
        );
    }
    let (peer_id, remaining) = timeout(Duration::from_secs(2), tasks.join_next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(remaining.queue.len(), initial - batch);
    assert_eq!(remaining.delivery_deadline, Some(deadline));
    // This exact assertion fails in the old actor: a successful fair batch
    // received OUTBOUND_RETRY_DELAY although no send was blocked.
    assert!(
        remaining.retry_after.is_none(),
        "successful quota exhaustion is not backpressure"
    );
    active.remove(&peer_id);
    merge_peer_work(&mut pending, peer_id, remaining, &ctx);
    assert_eq!(pending["peer-a"].queue.len(), initial);
    assert_eq!(pending["peer-a"].delivery_deadline, Some(deadline));
    let mut wire = [0u8; 2048];
    for sequence in 0..batch {
        let (size, _) = timeout(Duration::from_secs(2), receiver.recv_from(&mut wire))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            remote.decrypt_from_bytes(&wire[..size]).unwrap(),
            stream_packet(sequence as u16).payload()
        );
    }

    // No maintenance timer, new ingress, or path wake is necessary to
    // schedule another independent bounded batch after the first join.
    schedule_peer_work(&mut pending, &mut tasks, &mut active, &ctx);
    assert_eq!(active.len(), 1);
    let (peer_id, remaining) = timeout(Duration::from_secs(2), tasks.join_next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(remaining.queue.len(), initial - batch);
    assert_eq!(remaining.delivery_deadline, Some(deadline));
    assert!(remaining.retry_after.is_none());
    for sequence in batch..batch * 2 {
        let (size, _) = timeout(Duration::from_secs(2), receiver.recv_from(&mut wire))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            remote.decrypt_from_bytes(&wire[..size]).unwrap(),
            stream_packet(sequence as u16).payload()
        );
    }
    active.remove(&peer_id);
    let drops = ctx.peers.outbound_loss_stats().await.drops;
    assert!(!drops.contains_key(REASON_OUTBOUND_QUEUE_FULL));
    assert!(active.is_empty());
    assert!(tasks.is_empty());
}

#[tokio::test]
async fn unusable_peer_renews_consumed_retry_backoff() {
    let ctx = context().await;
    let deadline = Instant::now() + Duration::from_secs(3);
    let old_retry = Instant::now() - Duration::from_millis(10);
    let mut queue = PeerPendingQueue::new();
    queue.wait_generation = Some(ctx.peers.current_network_generation_sync());
    queue.wait_deadline = Some(deadline);
    queue.retry_after = Some(old_retry);
    assert!(queue
        .enqueue(PendingPacket::plain(stream_packet(1)))
        .0
        .is_empty());
    let (_, remaining) = process_peer_queue("peer-a".into(), queue, ctx).await;
    assert_eq!(remaining.queue.len(), 1);
    assert_eq!(remaining.wait_deadline, Some(deadline));
    assert!(remaining.retry_after.is_some_and(|at| at > Instant::now()));
}

#[tokio::test]
async fn original_capacity_drop_records_only_the_evicted_udp_bulk_cell() {
    let ctx = context().await;
    let mut pending = HashMap::new();
    let (probe_tx, _) = watch::channel(0);
    // Real actor ingress hits its existing 512 plaintext-record capacity.
    for sequence in 0..=MAX_PENDING_PACKETS_PER_PEER {
        append_ingress(
            stream_packet(sequence as u16),
            &mut pending,
            &ctx,
            &mut 0,
            &probe_tx,
        );
    }
    let queue = &pending["peer-a"];
    assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    let counts = ctx.peers.tuning().local_original_queue_drop_breakdown();
    assert_eq!(counts[0][1][2], 1);
    assert_eq!(counts.iter().flatten().flatten().sum::<u64>(), 1);
    assert_eq!(
        ctx.peers
            .tuning()
            .local_original_queue_drops
            .load(Ordering::Relaxed),
        1
    );
    assert_eq!(
        ctx.peers
            .tuning()
            .local_parity_queue_drops
            .load(Ordering::Relaxed),
        0
    );
}

#[tokio::test]
async fn canonical_connection_writers_complete_after_contention_release() {
    let ctx = context().await;
    let held = ctx.peers.hold_connections_writer_for_test().await;
    let mut first = Box::pin(async {
        let (_epoch, _connections) = ctx.peers.lock_epoch_and_connections_write().await;
    });
    let mut second = Box::pin(async {
        let (_epoch, _connections) = ctx.peers.lock_epoch_and_connections_write().await;
    });
    // Both real owner helpers must reach the fair connection-lock queue
    // before releasing the writer. A sleep would not establish that order.
    assert!(matches!(
        futures_util::poll!(first.as_mut()),
        std::task::Poll::Pending
    ));
    assert!(matches!(
        futures_util::poll!(second.as_mut()),
        std::task::Poll::Pending
    ));
    drop(held);
    timeout(Duration::from_millis(100), async {
        tokio::join!(first, second);
    })
    .await
    .expect(
        "queued writers must retain an acquired connection permit long enough to make progress",
    );
}

#[tokio::test]
async fn canonical_connection_reader_and_writer_complete_after_contention_release() {
    let ctx = context().await;
    let held = ctx.peers.hold_connections_writer_for_test().await;
    let mut reader = Box::pin(async {
        let (_epoch, _connections) = ctx.peers.lock_epoch_and_connections_read().await;
    });
    let mut writer = Box::pin(async {
        let (_epoch, _connections) = ctx.peers.lock_epoch_and_connections_write().await;
    });
    assert!(matches!(
        futures_util::poll!(reader.as_mut()),
        std::task::Poll::Pending
    ));
    assert!(matches!(
        futures_util::poll!(writer.as_mut()),
        std::task::Poll::Pending
    ));
    drop(held);
    timeout(Duration::from_millis(100), async {
        tokio::join!(reader, writer);
    })
    .await
    .expect("queued reader/writer must not repeatedly surrender their granted connection permits");
}

#[tokio::test]
async fn live_ingress_and_empty_task_completion_keep_the_original_earliest_deadline() {
    let ctx = context().await;
    let generation = ctx.peers.current_network_generation_sync();
    let original = Instant::now() + Duration::from_millis(500);
    let started = Instant::now();
    let mut old = PeerPendingQueue::new();
    old.wait_generation = Some(generation);
    old.wait_started = Some(started);
    old.wait_deadline = Some(original);
    old.delivery_deadline = Some(original);
    let mut pending = HashMap::from([("peer-a".to_string(), old.timing_shell())]);
    let (probe_tx, _) = watch::channel(0);
    append_ingress(packet(2), &mut pending, &ctx, &mut 0, &probe_tx);
    assert_eq!(pending["peer-a"].delivery_deadline, Some(original));
    // Even an emptied task must carry timing until all arrivals queued behind
    // it have completed. A later local timestamp cannot renew that batch.
    pending.get_mut("peer-a").unwrap().delivery_deadline = Some(original + Duration::from_secs(1));
    merge_peer_work(&mut pending, "peer-a".into(), old, &ctx);
    let merged = &pending["peer-a"];
    assert_eq!(merged.delivery_deadline, Some(original));
    assert_eq!(merged.wait_deadline, Some(original));
    assert_eq!(merged.wait_started, Some(started));
    assert_eq!(merged.queue.front().unwrap().raw_packet(), packet(2).packet);
}

#[tokio::test]
async fn stale_task_completion_cannot_inherit_new_generation_or_its_deadline() {
    let ctx = context().await;
    let old_generation = ctx.peers.current_network_generation_sync();
    let mut completed = PeerPendingQueue::new();
    completed.wait_generation = Some(old_generation);
    completed.delivery_deadline = Some(Instant::now() - Duration::from_secs(1));
    completed.enqueue(PendingPacket::plain(packet(1)));
    let generation = ctx
        .peers
        .advance_network_generation("admission-owner-test")
        .await;
    let mut pending = HashMap::new();
    let (probe_tx, _) = watch::channel(0);
    append_ingress(packet(2), &mut pending, &ctx, &mut 0, &probe_tx);
    let deadline = pending["peer-a"].wait_deadline;
    merge_peer_work(&mut pending, "peer-a".into(), completed, &ctx);
    let merged = pending.get_mut("peer-a").unwrap();
    assert_eq!(merged.wait_generation, Some(generation));
    assert_eq!(merged.wait_deadline, deadline);
    assert!(merged.delivery_deadline.is_none());
    assert_eq!(merged.queue.len(), 1);
    assert_eq!(merged.queue.front().unwrap().raw_packet(), packet(2).packet);
    report_deferred_losses(merged, "peer-a", &ctx).await;
    assert_eq!(
        ctx.peers.outbound_loss_stats().await.drops[REASON_OUTBOUND_GENERATION_CHANGED].packets,
        1
    );
}

#[tokio::test]
async fn admission_contention_cannot_renew_an_expired_startup_window() {
    let ctx = context().await;
    let mut queue = PeerPendingQueue::new();
    queue.wait_generation = Some(ctx.peers.current_network_generation_sync());
    queue.wait_started = Some(Instant::now() - Duration::from_secs(6));
    queue.wait_deadline = Some(Instant::now() - Duration::from_secs(1));
    queue.enqueue(PendingPacket::plain(packet(1)));
    let held = ctx.peers.hold_connections_writer_for_test().await;
    let (_, remaining) = process_peer_queue("peer-a".into(), queue, ctx.clone()).await;
    assert!(!remaining.has_work());
    assert_eq!(
        ctx.peers.outbound_loss_stats().await.drops[REASON_RELAY_STARTUP_WAIT_EXPIRED].packets,
        1
    );
    drop(held);
}

#[tokio::test]
async fn saturated_loss_metadata_keeps_exact_reason_totals_and_never_recounts_a_committed_phase() {
    let ctx = context().await;
    let mut queue = PeerPendingQueue::new();
    // One aggregate was committed before its detailed event became blocked.
    ctx.peers
        .record_outbound_drop(REASON_OUTBOUND_QUEUE_FULL, 3, 21)
        .await;
    queue.deferred_losses.push_back(DeferredLoss {
        generation: Some(100),
        reason: QueueLossReason::QueueFull,
        packets: 3,
        bytes: 21,
        counter_complete: true,
    });
    for generation in 0..64 {
        defer_loss(
            &mut queue,
            "peer-a",
            Some(generation),
            QueueLossReason::QueueFull,
            1,
            7,
            &ctx,
        );
        assert!(queue.deferred_losses.len() <= MAX_DEFERRED_LOSS_RECORDS);
    }
    assert_eq!(
        queue
            .deferred_losses
            .iter()
            .map(|loss| loss.packets)
            .sum::<usize>(),
        67
    );
    assert!(ctx
        .timeline
        .snapshot()
        .events
        .iter()
        .any(|event| event.event == "outbound_loss_attribution_compacted"));
    report_deferred_losses(&mut queue, "peer-a", &ctx).await;
    assert!(queue.deferred_losses.is_empty());
    let stats = ctx.peers.outbound_loss_stats().await;
    let total = &stats.drops[REASON_OUTBOUND_QUEUE_FULL];
    assert_eq!((total.packets, total.bytes), (67, 469));
    assert!(ctx
        .timeline
        .snapshot()
        .events
        .iter()
        .any(|event| event.event == "outbound_loss_attribution_omitted"));
}

#[tokio::test(start_paused = true)]
async fn permanent_accounting_contention_releases_the_real_actor_report_owner() {
    let ctx = context().await;
    let sink = Arc::new(tokio::sync::Mutex::new(
        crate::peer::OutboundLossCounters::default(),
    ));
    ctx.peers.set_outbound_loss_sink(sink.clone());
    ctx.transport.set_outbound_loss_sink(Some(sink.clone()));
    let held = sink.lock().await;
    let (tx, rx) = mpsc::channel(2);
    let (relay_tx, relay_rx) = watch::channel(false);
    let (probe_tx, _) = watch::channel(0);
    let (hook, mut events) = admission_test_hooks::WorkerHook::new(HashMap::new(), None);
    let mut completions = hook.completion_receiver();
    let worker = tokio::spawn(admission_test_hooks::WORKER.scope(
        hook,
        run_network_outbound(
            rx,
            ctx.transport.clone(),
            ctx.peers.clone(),
            false,
            ctx.udp_transport.clone(),
            ctx.relay_transport.clone(),
            relay_rx,
            ctx.startup_wait,
            probe_tx,
            ctx.timeline.clone(),
        ),
    ));
    assert_eq!(events.recv().await, Some(None));
    for sequence in 1..=2 {
        let mut oversized = packet(sequence);
        oversized
            .packet
            .resize(MAX_PENDING_BYTES_PER_PEER + 1, sequence);
        tx.send(oversized).await.unwrap();
        let permits = timeout(Duration::from_secs(1), tx.reserve_many(2))
            .await
            .unwrap()
            .unwrap();
        drop(permits);
    }
    tokio::time::advance(OUTBOUND_SEND_TIMEOUT).await;
    timeout(Duration::from_millis(100), async {
        loop {
            let completion = completions.recv().await.unwrap();
            if completion.actor_packets == 0
                && completion.loss_records == 0
                && completion.active_tasks == 0
            {
                break;
            }
        }
    })
    .await
    .expect("fixed report deadline must release the owner despite the permanently held sink");
    assert!(
        held.drops.is_empty(),
        "blocked accounting must never be advertised as committed"
    );
    assert!(ctx
        .timeline
        .snapshot()
        .events
        .iter()
        .any(|event| event.event == "outbound_accounting_incomplete"));
    drop(tx);
    timeout(Duration::from_millis(100), worker)
        .await
        .unwrap()
        .unwrap();
    drop(relay_tx);
    drop(held);
}
