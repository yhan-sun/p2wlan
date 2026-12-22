use super::*;

async fn observe(
    harness: &TwoPeerHarness,
    epoch: u64,
    target: SocketAddr,
    observers: &[SocketAddr],
) -> FreshMappingOutcome {
    let peers = &harness.peers_a;
    let udp = &harness.udp_a;
    let reservation = peers
        .try_begin_fresh_generation_for_epoch(HARD_HARD_B, epoch)
        .await
        .expect("same epoch must still admit a real measurement");
    let cost = udp.ordinary_probe_cost(
        1,
        peers.current_network_generation_sync(),
        peers.peer_session_generation_sync(HARD_HARD_B).unwrap(),
        epoch,
    );
    udp.run_fresh_mapping_generation_observed(
        HARD_HARD_B,
        observers,
        harness.hard_hard_signal_a.stun_timeout,
        &[target],
        Duration::ZERO,
        1,
        None,
        (&cost, reservation),
    )
    .await
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn incomplete_or_duplicate_ipv4_observers_never_spend_the_ordinary_fresh_quota() {
    let _serial = HARD_HARD_E2E_SERIAL.acquire().await.unwrap();
    let harness = build_two_peer_harness(false, false, false).await;
    let peer = HARD_HARD_B;
    let peers = &harness.peers_a;
    let RecoveryAdmission::Accepted { epoch } = peers.recovery_epoch_admit(peer).await else {
        panic!("requires a fresh epoch");
    };
    let live = &harness.hard_hard_signal_a.stun_servers;
    let target = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let target = target.local_addr().unwrap();
    let requests = || {
        harness
            .stun_observers
            .iter()
            .filter(|o| live.contains(&o.endpoint))
            .map(|o| u32::from(o.requests.load(Ordering::Relaxed)))
            .sum::<u32>()
    };
    let before = requests();
    let remaining = || peers.recovery_epoch_work_budget_report(peer);
    for observers in [
        [live[0], live[1], "[::1]:3478".parse().unwrap()],
        [live[0], live[0], live[1]],
    ] {
        let outcome = observe(&harness, epoch, target, &observers).await;
        assert!(matches!(
            outcome,
            FreshMappingOutcome::Rejected(crate::udp::FreshMappingRejection::InsufficientSamples)
        ));
        assert_eq!(
            requests(),
            before,
            "invalid observer input must not send STUN"
        );
        assert_eq!(
            remaining().await.unwrap().fresh_generations_remaining,
            1,
            "invalid observer input cannot spend the only ordinary measurement"
        );
    }
    // A repeated endpoint must not crowd a third usable IPv4 address out
    // of the four-observer batch cap.
    let outcome = observe(
        &harness,
        epoch,
        target,
        &[live[0], live[0], live[1], live[1], live[2]],
    )
    .await;
    assert!(
        matches!(outcome, FreshMappingOutcome::Accepted(..)),
        "three real observers should produce a usable prediction, not just queue work"
    );
    assert_eq!(requests(), before + 3);
    let after = remaining().await.unwrap();
    assert_eq!(after.epoch, epoch);
    assert_eq!(after.fresh_generations_remaining, 0);
    drop(outcome);
    harness.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn three_real_ipv4_observer_sends_stay_charged_if_one_does_not_answer() {
    let _serial = HARD_HARD_E2E_SERIAL.acquire().await.unwrap();
    let harness = build_two_peer_harness(false, false, false).await;
    let peers = &harness.peers_a;
    let RecoveryAdmission::Accepted { epoch } = peers.recovery_epoch_admit(HARD_HARD_B).await
    else {
        panic!("requires a fresh epoch");
    };
    let silent = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let target = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let live = &harness.hard_hard_signal_a.stun_servers;
    let outcome = observe(
        &harness,
        epoch,
        target.local_addr().unwrap(),
        &[live[0], live[1], silent.local_addr().unwrap()],
    )
    .await;
    assert!(matches!(outcome, FreshMappingOutcome::Rejected(_)));
    let mut packet = [0u8; 2048];
    let (len, _) = timeout(Duration::from_secs(1), silent.recv_from(&mut packet))
        .await
        .expect("the silent observer must receive a real STUN request")
        .unwrap();
    let request = StunMessage::decode(&packet[..len]).expect("valid STUN frame");
    assert_eq!(request.msg_type, p2pnet_nat::BINDING_REQUEST);
    let after = peers
        .recovery_epoch_work_budget_report(HARD_HARD_B)
        .await
        .unwrap();
    assert_eq!(after.epoch, epoch);
    assert_eq!(
        after.fresh_generations_remaining, 0,
        "dispatched work is not free on timeout"
    );
    harness.shutdown().await;
}
