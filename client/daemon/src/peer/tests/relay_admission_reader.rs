//! Scheduling observations use the real connection/epoch locks. These
//! fixtures produce no KernelRead, Full, native credit or send permission.
use super::*;
use std::task::Poll;

const PEER: &str = "relay-admission-reader";

async fn fixture() -> (PeerManager, u64) {
    let mut config = test_config();
    config.relay.path_policy = crate::config::PathPolicy::RelayOnly;
    let peers = PeerManager::new(config);
    peers
        .add_peer(&test_peer(PEER, "198.51.100.4:41000".parse().unwrap()))
        .await;
    let generation = peers.current_network_generation_sync();
    assert!(
        peers
            .confirm_relay_peer(PEER, "relay.test:443", generation)
            .await
    );
    assert!(
        peers
            .is_data_path_admitted_for_generation(PEER, generation, true)
            .await
    );
    (peers, generation)
}

#[tokio::test]
async fn stable_relay_admission_does_not_join_the_epoch_mutex() {
    let (peers, generation) = fixture().await;
    let gate = peers.network_epoch_gate();
    let held = gate.lock().await;
    let future = peers.is_data_path_admitted_for_generation(PEER, generation, true);
    tokio::pin!(future);
    assert_eq!(futures_util::poll!(future.as_mut()), Poll::Ready(true));
    drop(held);
}

#[tokio::test]
async fn stable_relay_admission_shares_the_existing_connection_reader() {
    let (peers, generation) = fixture().await;
    let held = peers.connections.read().await;
    let future = peers.is_data_path_admitted_for_generation(PEER, generation, true);
    tokio::pin!(future);
    assert_eq!(futures_util::poll!(future.as_mut()), Poll::Ready(true));
    // A scheduling observation must not obstruct the real native try.
    assert!(peers.network_epoch_gate().try_lock().is_ok());
    drop(held);
}

#[tokio::test]
async fn missing_gate_initialization_still_requires_the_original_epoch_transaction() {
    let (peers, generation) = fixture().await;
    {
        let mut connections = peers.connections.write().await;
        let relay = &mut connections.get_mut(PEER).unwrap().relay_first;
        relay.gate_generation = None;
        relay.gate_started_at = None;
    }
    let gate = peers.network_epoch_gate();
    let held = gate.lock().await;
    let future = peers.is_data_path_admitted_for_generation(PEER, generation, true);
    tokio::pin!(future);
    assert!(futures_util::poll!(future.as_mut()).is_pending());
    assert!(peers.connections.read().await[PEER]
        .relay_first
        .gate_started_at
        .is_none());
    drop(held);
    assert!(future.await);
    let connections = peers.connections.read().await;
    assert_eq!(
        connections[PEER].relay_first.gate_generation,
        Some(generation)
    );
    assert!(connections[PEER].relay_first.gate_started_at.is_some());
}

#[tokio::test]
async fn unavailable_or_stale_relay_inputs_cannot_take_the_read_only_admission() {
    for variant in 0..8 {
        let (peers, generation) = fixture().await;
        let expected = if variant == 7 {
            generation + 1
        } else {
            generation
        };
        let available = variant != 6;
        {
            let mut connections = peers.connections.write().await;
            let conn = connections.get_mut(PEER).unwrap();
            match variant {
                0 => conn.relay_confirmed_at = None,
                1 => conn.relay_confirmed_generation = Some(generation + 1),
                2 => conn.relay_confirmed_endpoint = None,
                3 => conn.relay_confirmed_endpoint = Some(String::new()),
                4 => conn.online = false,
                5 => conn.state = ConnectionState::Closed,
                _ => {}
            }
        }
        let gate = peers.network_epoch_gate();
        let held = gate.lock().await;
        let future = peers.is_data_path_admitted_for_generation(PEER, expected, available);
        tokio::pin!(future);
        assert!(
            futures_util::poll!(future.as_mut()).is_pending(),
            "variant={variant}"
        );
        drop(held);
        assert!(!future.await, "variant={variant}");
    }
}

#[tokio::test]
async fn direct_first_pending_keeps_the_original_epoch_transaction() {
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    config.relay.path_policy = crate::config::PathPolicy::DirectFirst;
    let peers = PeerManager::new(config);
    peers
        .add_peer(&test_peer(PEER, "198.51.100.4:41000".parse().unwrap()))
        .await;
    let generation = peers.current_network_generation_sync();
    assert!(
        peers
            .confirm_relay_peer(PEER, "relay.test:443", generation)
            .await
    );
    assert!(peers.connections.read().await[PEER].direct_first_pending());
    let gate = peers.network_epoch_gate();
    let held = gate.lock().await;
    let future = peers.is_data_path_admitted_for_generation(PEER, generation, true);
    tokio::pin!(future);
    assert!(futures_util::poll!(future.as_mut()).is_pending());
    drop(held);
    assert!(!future.await);
    assert!(peers.connections.read().await[PEER].direct_first_pending());
}

#[tokio::test]
async fn real_connection_writer_still_excludes_the_admission_reader() {
    let (peers, generation) = fixture().await;
    let held = peers.connections.write().await;
    let future = peers.is_data_path_admitted_for_generation(PEER, generation, true);
    tokio::pin!(future);
    assert!(futures_util::poll!(future.as_mut()).is_pending());
    assert!(peers.network_epoch_gate().try_lock().is_ok());
    drop(held);
    assert!(future.await);
}

async fn settled_direct_fixture() -> (PeerManager, u64) {
    let peers = PeerManager::new(test_config());
    let remote = "127.0.0.2:41000".parse().unwrap();
    let local = "127.0.0.1:42000".parse().unwrap();
    let mut peer = test_peer(PEER, remote);
    peer.public_key = hex::encode(NodeIdentity::generate().public_key());
    peers.add_peer(&peer).await;
    peers
        .set_local_interface_networks(vec![LocalNetwork::new("127.0.0.1".parse().unwrap(), 8)])
        .await;
    let candidate = remote.to_string();
    assert_eq!(
        peers
            .add_candidates_with_metadata(
                PEER,
                std::slice::from_ref(&candidate),
                &HashMap::from([(candidate.clone(), "host".to_string())]),
                1,
                None,
            )
            .await,
        CandidateSetApplyResult::Applied
    );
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
    let generation = peers.current_network_generation_sync();
    assert!(
        peers
            .is_data_path_admitted_for_generation(PEER, generation, true)
            .await
    );
    assert!(peers.connections.read().await[PEER].has_current_authoritative_direct(generation));
    (peers, generation)
}

#[tokio::test]
async fn settled_direct_scheduling_shares_reader_without_taking_epoch() {
    let (peers, generation) = settled_direct_fixture().await;
    let gate = peers.network_epoch_gate();
    let epoch = gate.lock().await;
    let reader = peers.connections.read().await;
    let before = format!("{:?}", reader[PEER]);
    let future = peers.is_data_path_admitted_for_generation(PEER, generation, true);
    tokio::pin!(future);
    assert_eq!(futures_util::poll!(future.as_mut()), Poll::Ready(true));
    assert_eq!(format!("{:?}", reader[PEER]), before);
    drop(reader);
    drop(epoch);
}

#[tokio::test]
async fn unsettled_or_stale_direct_scheduling_keeps_original_writer_fallback() {
    for variant in 0..5 {
        let (peers, generation) = settled_direct_fixture().await;
        let expected = if variant == 4 {
            generation + 1
        } else {
            generation
        };
        {
            let mut connections = peers.connections.write().await;
            let conn = connections.get_mut(PEER).unwrap();
            match variant {
                0 => conn.online = false,
                1 => conn.state = ConnectionState::Closed,
                2 => conn.direct_generation = generation + 1,
                3 => conn.relay_first.gate_generation = None,
                _ => {}
            }
        }
        let gate = peers.network_epoch_gate();
        let epoch = gate.lock().await;
        let future = peers.is_data_path_admitted_for_generation(PEER, expected, true);
        tokio::pin!(future);
        assert!(
            futures_util::poll!(future.as_mut()).is_pending(),
            "variant={variant}"
        );
        drop(epoch);
        let admitted = future.await;
        assert_eq!(admitted, variant == 3, "variant={variant}");
    }
}

#[tokio::test]
async fn settled_direct_scheduling_respects_writer_and_generation_change() {
    let (peers, generation) = settled_direct_fixture().await;
    let writer = peers.connections.write().await;
    let future = peers.is_data_path_admitted_for_generation(PEER, generation, true);
    tokio::pin!(future);
    assert!(futures_util::poll!(future.as_mut()).is_pending());
    assert!(peers.network_epoch_gate().try_lock().is_ok());
    drop(writer);
    assert!(future.await);
    assert_ne!(
        peers
            .advance_network_generation("direct scheduling snapshot expired")
            .await,
        generation
    );
    assert!(
        !peers
            .is_data_path_admitted_for_generation(PEER, generation, true)
            .await
    );
}

#[tokio::test]
async fn steady_relay_handoff_without_epoch_skips_epoch_gate_and_guards_changes() {
    let (peers, generation) = fixture().await;
    let initial = peers.select_path_for_data(PEER, true, true).await;
    assert_eq!(initial.path, Some(NetworkPath::Relay));

    let epoch_gate = peers.network_epoch_gate();
    let held_epoch = epoch_gate.lock().await;
    let steady =
        peers.select_steady_relay_handoff_without_epoch(PEER, generation, true, true, false);
    tokio::pin!(steady);
    let Poll::Ready(Some((selected_gen, confirmed, selection))) =
        futures_util::poll!(steady.as_mut())
    else {
        panic!("settled Relay handoff should resolve without waiting for network_epoch_gate");
    };
    assert_eq!(selected_gen, generation);
    assert!(confirmed);
    assert_eq!(selection.path, Some(NetworkPath::Relay));
    drop(held_epoch);

    let stale = peers
        .select_steady_relay_handoff_without_epoch(PEER, generation + 1, true, true, false)
        .await;
    assert!(stale.is_none());

    {
        let mut connections = peers.connections.write().await;
        connections.get_mut(PEER).unwrap().last_path_selection = None;
    }
    let changed = peers
        .select_steady_relay_handoff_without_epoch(PEER, generation, true, true, false)
        .await;
    assert!(
        changed.is_none(),
        "selection change must fall back to the epoch-guarded logger/selector"
    );

    let writer = peers.connections.write().await;
    let waiting =
        peers.select_steady_relay_handoff_without_epoch(PEER, generation, true, true, false);
    tokio::pin!(waiting);
    assert!(futures_util::poll!(waiting.as_mut()).is_pending());
    drop(writer);
    assert!(waiting.await.is_none());
}

#[tokio::test]
async fn relay_first_normal_receipt_publishes_after_ack_already_recorded_usable() {
    let (peers, generation) = fixture().await;
    let timeline = crate::connection_timeline::ConnectionTimeline::new("local-node", 0);
    peers.set_timeline(timeline.clone());
    let session_gen = peers.peer_session_generation_sync(PEER).unwrap();
    let relay_endpoint = "relay.test:443";
    let relay_conn_id = Some(77);
    assert_eq!(
        peers.try_mark_relay_transport_ready_with_transport(
            PEER,
            relay_endpoint,
            generation,
            relay_conn_id
        ),
        RelayReadyCommitOutcome::Committed,
    );
    assert!(
        peers
            .confirm_relay_peer_with_transport(PEER, relay_endpoint, generation, relay_conn_id)
            .await
    );
    {
        let mut conns = peers.connections.write().await;
        let conn = conns.get_mut(PEER).unwrap();
        assert!(conn.record_first_usable(crate::peer::NetworkPath::Relay, generation));
    }
    assert!(timeline.snapshot().first_usable_summaries.is_empty());
    assert_eq!(
        peers.try_commit_relay_business_evidence(
            PEER,
            generation,
            session_gen,
            1,
            relay_endpoint,
            relay_conn_id,
            std::time::Instant::now(),
        ),
        RelayBusinessEvidenceCommitOutcome::Committed
    );

    let snapshot = timeline.snapshot();
    assert_eq!(snapshot.first_usable_summaries.len(), 1);

    let summary = &snapshot.first_usable_summaries[0];
    assert_eq!(summary.relay_connection_id, relay_conn_id);
    assert!(summary.business_received);
    assert!(summary.relay_ready_at_ms.is_some());
}

#[tokio::test]
async fn pending_relay_receipt_publishes_on_exact_confirmation_after_ack_recorded_usable() {
    let (peers, generation) = fixture().await;
    let timeline = crate::connection_timeline::ConnectionTimeline::new("local-node", 0);
    peers.set_timeline(timeline.clone());
    let session_gen = peers.peer_session_generation_sync(PEER).unwrap();
    let relay_endpoint = "relay.test:443";
    let relay_conn_id = Some(77);
    assert_eq!(
        peers.try_mark_relay_transport_ready_with_transport(
            PEER,
            relay_endpoint,
            generation,
            relay_conn_id
        ),
        RelayReadyCommitOutcome::Committed,
    );
    {
        let mut conns = peers.connections.write().await;
        let conn = conns.get_mut(PEER).unwrap();
        assert!(conn.record_first_usable(crate::peer::NetworkPath::Relay, generation));
    }
    assert_eq!(
        peers.try_commit_relay_business_evidence(
            PEER,
            generation,
            session_gen,
            1,
            relay_endpoint,
            relay_conn_id,
            std::time::Instant::now(),
        ),
        RelayBusinessEvidenceCommitOutcome::PendingConfirmation,
    );
    assert!(timeline.snapshot().first_usable_summaries.is_empty());
    assert!(peers.confirm_relay_peer_from_business_ingress_for_session(
        PEER,
        relay_endpoint,
        generation,
        relay_conn_id,
        session_gen,
        1,
    ));
    let snapshot = timeline.snapshot();
    assert_eq!(snapshot.first_usable_summaries.len(), 1);
    let summary = &snapshot.first_usable_summaries[0];
    assert_eq!(summary.relay_connection_id, relay_conn_id);
    assert!(summary.business_received);
    assert!(summary.relay_ready_at_ms.is_some());
    assert!(summary.first_usable_delta_ms.is_some());
}

#[tokio::test]
async fn relay_normal_receipt_does_not_relabel_direct_first_path() {
    let (peers, generation) = fixture().await;
    let timeline = crate::connection_timeline::ConnectionTimeline::new("local-node", 0);
    peers.set_timeline(timeline.clone());
    let session_gen = peers.peer_session_generation_sync(PEER).unwrap();
    let relay_endpoint = "relay.test:443";
    let relay_conn_id = Some(77);
    assert_eq!(
        peers.try_mark_relay_transport_ready_with_transport(
            PEER,
            relay_endpoint,
            generation,
            relay_conn_id
        ),
        RelayReadyCommitOutcome::Committed,
    );
    assert!(
        peers
            .confirm_relay_peer_with_transport(PEER, relay_endpoint, generation, relay_conn_id)
            .await
    );
    {
        let mut conns = peers.connections.write().await;
        let conn = conns.get_mut(PEER).unwrap();
        assert!(conn.record_first_usable(crate::peer::NetworkPath::Direct, generation));
    }
    assert!(timeline.snapshot().first_usable_summaries.is_empty());
    assert_eq!(
        peers.try_commit_relay_business_evidence(
            PEER,
            generation,
            session_gen,
            1,
            relay_endpoint,
            relay_conn_id,
            std::time::Instant::now(),
        ),
        RelayBusinessEvidenceCommitOutcome::Committed
    );

    let snapshot = timeline.snapshot();
    assert_eq!(snapshot.first_usable_summaries.len(), 0);
}

#[tokio::test]
async fn steady_inbound_readiness_confirmation_and_business_evidence_skip_epoch_and_writer_locks() {
    let (peers, generation) = fixture().await;
    let timeline = crate::connection_timeline::ConnectionTimeline::new("local-node", 0);
    peers.set_timeline(timeline.clone());
    let session_gen = peers.peer_session_generation_sync(PEER).unwrap();
    let relay_endpoint = "relay.test:443";
    let relay_conn_id = Some(77);

    assert_eq!(
        peers.try_mark_relay_transport_ready_with_transport(
            PEER,
            relay_endpoint,
            generation,
            relay_conn_id,
        ),
        RelayReadyCommitOutcome::Committed
    );
    assert!(
        peers
            .confirm_relay_peer_with_transport(PEER, relay_endpoint, generation, relay_conn_id)
            .await
    );
    assert_eq!(
        peers.try_commit_relay_business_evidence(
            PEER,
            generation,
            session_gen,
            1,
            relay_endpoint,
            relay_conn_id,
            std::time::Instant::now(),
        ),
        RelayBusinessEvidenceCommitOutcome::Committed
    );

    let epoch_gate = peers.network_epoch_gate();
    let _held_epoch = epoch_gate.lock().await;
    let _held_reader = peers.connections.read().await;
    assert!(peers.connections.try_write().is_err());

    assert_eq!(
        peers.try_mark_relay_transport_ready_with_transport(
            PEER,
            relay_endpoint,
            generation,
            relay_conn_id,
        ),
        RelayReadyCommitOutcome::AlreadyCurrent
    );
    assert!(!peers.confirm_relay_peer_from_business_ingress_for_session(
        PEER,
        relay_endpoint,
        generation,
        relay_conn_id,
        session_gen,
        1,
    ));
    assert_eq!(
        peers.try_commit_relay_business_evidence(
            PEER,
            generation,
            session_gen,
            1,
            relay_endpoint,
            relay_conn_id,
            std::time::Instant::now(),
        ),
        RelayBusinessEvidenceCommitOutcome::AlreadyCurrent
    );

    let events: Vec<String> = timeline
        .snapshot()
        .events
        .into_iter()
        .map(|event| event.event)
        .collect();
    assert!(!events.iter().any(|e| e == "relay_ready_epoch_contended"));
    assert!(!events
        .iter()
        .any(|e| e == "relay_confirmation_epoch_contended"));
    assert!(!events
        .iter()
        .any(|e| e == "relay_business_evidence_commit_contended"));
}

#[tokio::test]
async fn steady_direct_first_usable_skips_epoch_and_writer_locks() {
    let (peers, generation) = settled_direct_fixture().await;
    let timeline = crate::connection_timeline::ConnectionTimeline::new("local-node", 0);
    peers.set_timeline(timeline.clone());
    let session_gen = peers.peer_session_generation_sync(PEER).unwrap();
    assert!(peers.try_record_verified_direct_first_usable_for_lifecycle(
        PEER,
        generation,
        session_gen,
    ));

    let epoch_gate = peers.network_epoch_gate();
    let _held_epoch = epoch_gate.lock().await;
    let _held_reader = peers.connections.read().await;
    assert!(peers.connections.try_write().is_err());

    assert!(
        !peers
            .try_record_verified_direct_first_usable_for_lifecycle(PEER, generation, session_gen,)
    );

    let events: Vec<String> = timeline
        .snapshot()
        .events
        .into_iter()
        .map(|event| event.event)
        .collect();
    assert!(!events
        .iter()
        .any(|e| e == "direct_first_usable_epoch_contended"));
    assert!(!events
        .iter()
        .any(|e| e == "direct_first_usable_connections_contended"));
}

fn heartbeat_peer_info(last_seen: u64) -> PeerInfo {
    let mut info = test_peer("heartbeat-peer", "198.51.100.10:41000".parse().unwrap());
    info.last_seen = last_seen;
    info.relay_rtt_ms = Some(12);
    info.nat_type =
        "p2v2:m=address_or_port_dependent;a=linear;d=4;c=90;f=address_dependent;h=unknown;g=1"
            .to_string();
    info
}

async fn heartbeat_fixture(last_seen: u64) -> (Arc<PeerManager>, PeerInfo) {
    let peers = Arc::new(PeerManager::new(test_config()));
    let info = heartbeat_peer_info(last_seen);
    peers.add_peer(&info).await;
    peers
        .connections
        .write()
        .await
        .get_mut("heartbeat-peer")
        .unwrap()
        .bind_remote_nat_profile_to_candidate_epoch(0);
    let _ = peers.telemetry_hub().drain_dirty(32);
    (peers, info)
}

#[tokio::test]
async fn heartbeat_skips_sync_path_telemetry_when_network_epoch_gate_is_held() {
    let (peers, mut info) = heartbeat_fixture(100).await;
    let before = peers.telemetry_hub().metrics().enqueued_events;

    info.last_seen = 101;
    let epoch_gate = peers.network_epoch_gate();
    let _held = epoch_gate.lock().await;
    let update = peers
        .try_refresh_peer_last_seen(&info)
        .expect("heartbeat should still advance last_seen");
    assert!(update.last_seen_only);
    assert_eq!(peers.telemetry_hub().metrics().enqueued_events, before);
    assert_eq!(
        peers.connections.read().await["heartbeat-peer"]
            .last_seen
            .get(),
        101
    );
}

#[tokio::test]
async fn heartbeat_releases_membership_identity_and_epoch_before_sync_path_telemetry() {
    let (peers, mut info) = heartbeat_fixture(200).await;
    let before = peers.telemetry_hub().metrics().enqueued_events;
    info.last_seen = 201;

    let (entered_tx, entered_rx) = std::sync::mpsc::sync_channel(1);
    let (release_tx, release_rx) = std::sync::mpsc::sync_channel(1);
    let peers_for_worker = Arc::clone(&peers);
    let worker = std::thread::spawn(move || {
        super::HEARTBEAT_TELEMETRY_GATE.with(|cell| {
            *cell.borrow_mut() = Some(super::HeartbeatTelemetryGate {
                entered: entered_tx,
                release: release_rx,
            });
        });
        peers_for_worker.try_refresh_peer_last_seen(&info)
    });

    entered_rx
        .recv()
        .expect("heartbeat should reach sync_path_telemetry");
    assert!(
        peers.network_epoch_gate().try_lock().is_ok(),
        "network_epoch_gate must be released before sync_path_telemetry()"
    );
    assert!(
        peers.peer_membership.try_write().is_ok(),
        "peer_membership lock must be released before sync_path_telemetry()"
    );
    assert!(
        peers.remote_identity_ledger.try_lock().is_ok(),
        "remote_identity_ledger lock must be released before sync_path_telemetry()"
    );
    assert!(
        peers.connections.try_write().is_err(),
        "connections reader must still serialize against advance_network_generation during sync_path_telemetry()"
    );

    release_tx.send(()).expect("release worker");
    let update = worker
        .join()
        .expect("worker panicked")
        .expect("heartbeat should return last_seen_only update");
    assert!(update.last_seen_only);
    assert!(peers.telemetry_hub().metrics().enqueued_events > before);
}

#[tokio::test]
async fn deferred_direct_uses_real_ingress_time_even_after_ack_already_won() {
    let (peers, generation) = settled_direct_fixture().await;
    let peers = Arc::new(peers);
    let udp = crate::udp::UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    udp.set_inbound_publication_owner(77);
    let timeline = crate::connection_timeline::ConnectionTimeline::new("local", 0);
    let remote: SocketAddr = "127.0.0.2:41000".parse().unwrap();
    let received = Instant::now();
    let received_ms = timeline.uptime_ms();
    let path = peers
        .capture_deferred_direct_path(PEER, generation, remote)
        .unwrap();
    let original = udp.original_udp_read_for_deferred_evidence_test(generation, received);
    {
        let mut connections = peers.connections.write().await;
        assert!(connections
            .get_mut(PEER)
            .unwrap()
            .record_first_usable(NetworkPath::Direct, generation));
    }
    assert!(timeline.snapshot().first_usable_summaries.is_empty());
    tokio::time::sleep(Duration::from_millis(4)).await;
    let deadline = Instant::now() + Duration::from_millis(100);
    assert!(peers
        .commit_deferred_direct_ingress(
            PEER,
            &path,
            &udp,
            &original,
            deadline,
            received,
            &timeline,
            "unit=actual_receipt",
        )
        .is_some());
    assert!(peers
        .commit_deferred_direct_ingress(
            PEER,
            &path,
            &udp,
            &original,
            deadline,
            received,
            &timeline,
            "unit=duplicate",
        )
        .is_some());
    let snapshot = timeline.snapshot();
    assert_eq!(snapshot.first_usable_summaries.len(), 1);
    let first = &snapshot.first_usable_summaries[0];
    assert!(first.business_received);
    assert!(first.first_usable_at_ms >= received_ms + 4);
    let event = snapshot
        .events
        .iter()
        .find(|e| e.event == "first_real_business_ingress")
        .unwrap();
    let detail = event.detail.as_deref().unwrap();
    assert!(detail.contains("original_received_t_ms="));
    assert!(detail.contains("deferred_lag_ms="));
    assert!(snapshot
        .events
        .windows(2)
        .all(|pair| pair[0].at_ms <= pair[1].at_ms));
    assert_eq!(
        snapshot
            .events
            .iter()
            .filter(|e| e.event == "first_real_business_ingress")
            .count(),
        1
    );
}

#[tokio::test]
async fn deferred_direct_rejects_expired_replaced_udp_and_selected_path() {
    let (peers, generation) = settled_direct_fixture().await;
    let peers = Arc::new(peers);
    let udp = crate::udp::UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    udp.set_inbound_publication_owner(77);
    let timeline = crate::connection_timeline::ConnectionTimeline::new("local", 0);
    let remote: SocketAddr = "127.0.0.2:41000".parse().unwrap();
    let received = Instant::now();
    let path = peers
        .capture_deferred_direct_path(PEER, generation, remote)
        .unwrap();
    let original = udp.original_udp_read_for_deferred_evidence_test(generation, received);
    assert!(peers
        .commit_deferred_direct_ingress(
            PEER, &path, &udp, &original, received, received, &timeline, "expired",
        )
        .is_none());
    let deadline = Instant::now() + Duration::from_millis(100);
    udp.set_inbound_publication_owner(78);
    assert!(peers
        .commit_deferred_direct_ingress(
            PEER,
            &path,
            &udp,
            &original,
            deadline,
            received,
            &timeline,
            "replacement",
        )
        .is_none());
    let live = udp.original_udp_read_for_deferred_evidence_test(generation, received);
    {
        let mut connections = peers.connections.write().await;
        connections.get_mut(PEER).unwrap().direct_commit_seq += 1;
    }
    assert!(peers
        .commit_deferred_direct_ingress(
            PEER,
            &path,
            &udp,
            &live,
            deadline,
            received,
            &timeline,
            "different_path",
        )
        .is_none());
    assert!(timeline.snapshot().first_usable_summaries.is_empty());
}
