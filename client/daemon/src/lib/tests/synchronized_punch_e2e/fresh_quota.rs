// A cold roster can arrive before an authoritative public candidate. An ordinary
// probe to a prediction is allowed, but it is not a fresh mapping measurement.
use super::*;

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn late_stable_candidate_can_use_the_unspent_ordinary_fresh_quota() {
    let _serial = HARD_HARD_E2E_SERIAL.acquire().await.unwrap();
    let harness = build_two_peer_harness(false, false, false).await;
    let peers = &harness.peers_a;
    let peer = HARD_HARD_B;
    let udp = &harness.udp_a;
    let attempts = &harness.punch_attempts_a;
    let signal = &harness.hard_hard_signal_a;
    let RecoveryAdmission::Accepted { epoch } = peers.recovery_epoch_admit(peer).await else {
        panic!("fixture requires an active recovery epoch");
    };
    assert!(peers.local_nat_requires_fresh_mapping_punch().await);
    assert!(peers.probe_key_for_peer(peer).await.is_some());
    assert!(peers.stable_remote_punch_targets_for(peer).await.is_empty());
    let observer_requests = || -> u32 {
        harness
            .stun_observers
            .iter()
            .filter(|o| signal.stun_servers.contains(&o.endpoint))
            .map(|o| u32::from(o.requests.load(Ordering::Relaxed)))
            .sum()
    };
    let before = observer_requests();
    let rejection = udp.witness_ordinary_rejection_for_test(peer);
    let (stop, first_rx) = watch::channel(false);
    spawn_hole_punch_task_with_lifecycle(
        udp.clone(),
        peers.clone(),
        attempts.clone(),
        peer.into(),
        Duration::from_millis(1),
        1,
        None,
        Some(signal.clone()),
        None,
        None,
        Some(first_rx),
        None,
    )
    .await;
    let rejection = timeout(HARD_HARD_E2E_TIMEOUT, rejection)
        .await
        .expect("the ordinary worker must actually run its missing-target preflight")
        .expect("original worker dropped its rejection witness");
    assert_eq!(rejection, FreshMappingRejection::NoStablePeerEndpoint);
    // The witness held a reader for the original non-queuing ring write. The
    // rejection is positive execution evidence even though telemetry is absent.
    assert!(!peers
        .diagnostics()
        .await
        .into_iter()
        .filter(|p| p.node_id == peer)
        .flat_map(|p| p.direct_events)
        .any(|e| e.stage == "fresh_mapping_skipped"));
    assert_eq!(observer_requests(), before, "no fresh STUN work ran");
    stop.send_replace(true);
    timeout(Duration::from_secs(2), async {
        while attempts.active_session_count() > 0 {
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    let report = peers.recovery_epoch_work_budget_report(peer).await.unwrap();
    assert_eq!(report.epoch, epoch);
    assert_eq!(
        report.fresh_generations_remaining, 1,
        "missing target cannot spend the only fresh-mapping measurement in the epoch"
    );

    let late = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let endpoint = late.local_addr().unwrap();
    peers
        .add_candidates_with_sources(
            peer,
            &[endpoint.to_string()],
            &HashMap::from([(endpoint.to_string(), "stun_observed".to_string())]),
        )
        .await;
    assert!(peers
        .stable_remote_punch_targets_for(peer)
        .await
        .contains(&endpoint));
    let (stop2, next_rx) = watch::channel(false);
    spawn_hole_punch_task_with_lifecycle(
        udp.clone(),
        peers.clone(),
        attempts.clone(),
        peer.into(),
        Duration::from_millis(1),
        1,
        None,
        Some(signal.clone()),
        None,
        None,
        Some(next_rx),
        None,
    )
    .await;
    timeout(Duration::from_secs(3), async {
        while observer_requests() == before {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .expect("same-epoch promoted evidence must reach a real local STUN observer");
    let after = peers.recovery_epoch_work_budget_report(peer).await.unwrap();
    assert_eq!(after.epoch, epoch);
    assert_eq!(
        after.fresh_generations_remaining, 0,
        "real mapping work must still spend its nonrefundable budget"
    );
    stop2.send_replace(true);
    harness.shutdown().await;
}
