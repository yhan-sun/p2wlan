use super::*;
use crate::config::PathPolicy;
use crate::peer::path_state_machine::{
    DirectValidationIdentity, PathEvent, PathTransitionDecision,
};

fn commit(machine: &mut PathStateMachine, event: PathEvent) -> PathTransitionOutcome {
    machine.commit(machine.reduce(event))
}

#[tokio::test]
async fn first_packet_and_direct_upgrade_matrix_for_direct_first_sticky_adaptive() {
    let endpoint: SocketAddr = "198.51.100.21:41000".parse().unwrap();

    // DirectSticky: confirmed Relay carries the first packet immediately, and
    // a delayed encrypted Direct commit upgrades without another wait.
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    config.relay.path_policy = PathPolicy::DirectSticky;
    let manager = PeerManager::new(config);
    manager.add_peer(&test_peer("sticky", endpoint)).await;
    let generation = manager.current_network_generation().await;
    assert!(
        manager
            .confirm_relay_peer("sticky", "relay.test:443", generation)
            .await
    );
    assert!(
        manager
            .is_data_path_admitted_for_generation("sticky", generation, true)
            .await
    );
    assert_eq!(
        manager
            .select_path_for_data("sticky", true, true)
            .await
            .path,
        Some(NetworkPath::Relay)
    );
    manager
        .record_direct_success("sticky", Some(endpoint))
        .await;
    assert_eq!(
        manager
            .select_path_for_data("sticky", true, true)
            .await
            .path,
        Some(NetworkPath::Direct)
    );
    manager
        .record_direct_failure("sticky", "established Direct lost")
        .await;
    assert!(
        manager
            .is_data_path_admitted_for_generation("sticky", generation, true)
            .await
    );
    assert_eq!(
        manager
            .select_path_for_data("sticky", true, true)
            .await
            .path,
        Some(NetworkPath::Relay)
    );

    // DirectFirst: confirmed Relay stays standby for the exact original
    // window, takes the first packet at expiry, then upgrades to a delayed
    // Direct commit and falls back without a new cold window.
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    config.relay.path_policy = PathPolicy::DirectFirst;
    let manager = PeerManager::new(config);
    manager.add_peer(&test_peer("first", endpoint)).await;
    let generation = manager.current_network_generation().await;
    assert!(
        manager
            .confirm_relay_peer("first", "relay.test:443", generation)
            .await
    );
    assert!(
        !manager
            .is_data_path_admitted_for_generation("first", generation, true)
            .await
    );
    let selection = manager.select_path_for_data("first", true, true).await;
    assert_eq!(selection.path, None);
    assert_eq!(selection.reason_code, REASON_PATH_DIRECT_FIRST_WAIT);
    let deadline = manager
        .try_next_direct_first_deadline()
        .expect("deadline inventory must succeed")
        .expect("DirectFirst must publish its deadline");
    assert_eq!(
        manager.try_advance_direct_first_deadlines_at(deadline),
        Ok(1)
    );
    assert!(
        manager
            .is_data_path_admitted_for_generation("first", generation, true)
            .await
    );
    assert_eq!(
        manager.select_path_for_data("first", true, true).await.path,
        Some(NetworkPath::Relay)
    );
    manager.record_direct_success("first", Some(endpoint)).await;
    assert_eq!(
        manager.select_path_for_data("first", true, true).await.path,
        Some(NetworkPath::Direct)
    );
    manager
        .record_direct_failure("first", "established Direct lost")
        .await;
    assert!(
        manager
            .is_data_path_admitted_for_generation("first", generation, true)
            .await
    );
    assert_eq!(
        manager.select_path_for_data("first", true, true).await.path,
        Some(NetworkPath::Relay)
    );

    // Adaptive: confirmed Relay may carry the queued first packet after the
    // 750 ms quiet grace instead of waiting the full DirectFirst window.
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    config.relay.path_policy = PathPolicy::Adaptive;
    let manager = PeerManager::new(config);
    manager.add_peer(&test_peer("adaptive", endpoint)).await;
    let generation = manager.current_network_generation().await;
    assert!(
        manager
            .confirm_relay_peer("adaptive", "relay.test:443", generation)
            .await
    );
    assert!(
        !manager
            .is_data_path_admitted_for_generation("adaptive", generation, true)
            .await
    );
    tokio::time::sleep(Duration::from_millis(800)).await;
    assert!(
        manager
            .queued_data_path_admitted("adaptive", generation, true, true)
            .await
    );
    assert_eq!(
        manager
            .select_path_for_data("adaptive", true, true)
            .await
            .path,
        Some(NetworkPath::Relay)
    );
    manager
        .record_direct_success("adaptive", Some(endpoint))
        .await;
    assert_eq!(
        manager
            .select_path_for_data("adaptive", true, true)
            .await
            .path,
        Some(NetworkPath::Direct)
    );
    manager
        .record_direct_failure("adaptive", "established Direct lost")
        .await;
    assert!(
        manager
            .is_data_path_admitted_for_generation("adaptive", generation, true)
            .await
    );
    assert_eq!(
        manager
            .select_path_for_data("adaptive", true, true)
            .await
            .path,
        Some(NetworkPath::Relay)
    );

    // Adaptive delayed Direct success inside the grace window uses Direct
    // immediately without waiting for Relay.
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    config.relay.path_policy = PathPolicy::Adaptive;
    let manager = PeerManager::new(config);
    manager
        .add_peer(&test_peer("adaptive-direct", endpoint))
        .await;
    let generation = manager.current_network_generation().await;
    assert!(
        manager
            .confirm_relay_peer("adaptive-direct", "relay.test:443", generation)
            .await
    );
    manager
        .record_direct_success("adaptive-direct", Some(endpoint))
        .await;
    assert!(
        manager
            .queued_data_path_admitted("adaptive-direct", generation, true, true)
            .await
    );
    assert_eq!(
        manager
            .select_path_for_data("adaptive-direct", true, true)
            .await
            .path,
        Some(NetworkPath::Direct)
    );
}

#[test]
fn adaptive_queued_relay_waits_for_validating_direct_until_original_deadline() {
    let now = Instant::now();
    let epoch = PathEpoch::new(1, PeerSessionGeneration::for_test(1), 1);
    let mut machine = PathStateMachine::new(ConnectionState::Idle);
    assert!(commit(&mut machine, PathEvent::PeerOnline { epoch }).accepted());
    assert!(commit(&mut machine, PathEvent::DirectFirstStarted { epoch, now }).accepted());
    let relay = RelayConnectionIdentity::new(epoch, "relay.test:443", Some(1));
    assert!(commit(
        &mut machine,
        PathEvent::RelayTransportReady {
            relay: relay.clone()
        }
    )
    .accepted());
    assert!(commit(&mut machine, PathEvent::RelayPeerConfirmed { relay }).accepted());
    let validation = DirectValidationIdentity::owned(
        epoch,
        7,
        Some(3),
        Some("198.51.100.21:41000".parse().unwrap()),
    );
    assert!(commit(
        &mut machine,
        PathEvent::DirectValidationStarted { validation }
    )
    .accepted());
    let ask = |offset: u64, last: Option<Instant>| PathEvent::QueuedRelayRequested {
        epoch,
        now: now + Duration::from_millis(offset),
        last_direct_progress: last,
    };
    assert!(commit(&mut machine, ask(800, None)).accepted());
    assert!(machine.direct_first_pending());
    assert_eq!(machine.active_path(), None);
    assert!(commit(
        &mut machine,
        PathEvent::DirectAttemptCancelled {
            epoch,
            owner_token: Some(7),
        }
    )
    .accepted());
    assert!(commit(&mut machine, ask(1600, None)).accepted());
    assert!(!machine.direct_first_pending());
    assert_eq!(machine.active_path(), Some(NetworkPath::Relay));
}

#[tokio::test]
async fn generation_switch_preserves_first_window_and_rejects_old_paths() {
    let endpoint: SocketAddr = "198.51.100.22:41000".parse().unwrap();
    for policy in [
        PathPolicy::DirectFirst,
        PathPolicy::DirectSticky,
        PathPolicy::Adaptive,
    ] {
        let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
        config.relay.path_policy = policy;
        let manager = PeerManager::new(config);
        let peer_id = format!("generation-{policy:?}");
        manager.add_peer(&test_peer(&peer_id, endpoint)).await;
        let old_generation = manager.current_network_generation().await;
        assert!(
            manager
                .confirm_relay_peer(&peer_id, "relay.test:443", old_generation)
                .await
        );
        manager
            .record_direct_success(&peer_id, Some(endpoint))
            .await;
        let original_deadline = manager
            .try_next_direct_first_deadline()
            .expect("deadline inventory must succeed");
        let new_generation = manager.advance_network_generation("NEXTA test").await;
        assert!(
            !manager
                .record_direct_success_for_generation(&peer_id, Some(endpoint), old_generation)
                .await,
            "old Direct commit must not promote after {policy:?} generation advance"
        );
        assert!(
            !manager
                .confirm_relay_peer(&peer_id, "relay.test:443", old_generation)
                .await,
            "old Relay confirmation must not return after {policy:?} generation advance"
        );
        assert!(
            !manager
                .is_data_path_admitted_for_generation(&peer_id, new_generation, true)
                .await,
            "new generation must need a fresh Relay confirmation for {policy:?}"
        );
        assert_ne!(
            manager
                .select_path_for_data(&peer_id, true, true)
                .await
                .path,
            Some(NetworkPath::Direct),
            "old Direct must not be selected after {policy:?} generation advance"
        );
        assert!(
            manager
                .confirm_relay_peer(&peer_id, "relay.test:443", new_generation)
                .await
        );
        if let Some(deadline) = original_deadline {
            assert_eq!(
                manager.try_advance_direct_first_deadlines_at(deadline),
                Ok(1),
                "{policy:?} must preserve the original first-packet deadline across generation switch"
            );
        }
        assert!(
            manager
                .is_data_path_admitted_for_generation(&peer_id, new_generation, true)
                .await
        );
        assert_eq!(
            manager
                .select_path_for_data(&peer_id, true, true)
                .await
                .path,
            Some(NetworkPath::Relay),
            "{policy:?} must use the new generation Relay without an old path"
        );
    }
}

#[test]
fn path_policy_adaptive_direct_first_epoch_rejection_is_typed() {
    let now = Instant::now();
    let epoch = PathEpoch::new(1, PeerSessionGeneration::for_test(1), 1);
    let mut machine = PathStateMachine::new(ConnectionState::Idle);
    assert!(commit(&mut machine, PathEvent::PeerOnline { epoch }).accepted());
    assert!(commit(&mut machine, PathEvent::DirectFirstStarted { epoch, now }).accepted());
    let stale = PathEpoch {
        remote_candidate_epoch: 2,
        ..epoch
    };
    let outcome = commit(
        &mut machine,
        PathEvent::QueuedRelayRequested {
            epoch: stale,
            now: now + Duration::from_millis(800),
            last_direct_progress: None,
        },
    );
    assert_eq!(
        outcome.decision,
        PathTransitionDecision::RejectedRemoteCandidateEpoch
    );
}
