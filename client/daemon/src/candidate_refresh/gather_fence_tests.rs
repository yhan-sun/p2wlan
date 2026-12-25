async fn gather_fence_transport() -> (Arc<PeerManager>, UdpTransport) {
    let mut config = Config::generate_default("https://control.example.com", "gather-fence")
        .expect("test configuration");
    config.network.gather_host_candidates = false;
    let peers = Arc::new(PeerManager::new(config));
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    udp.set_inbound_publication_owner(1);
    (peers, udp)
}

#[tokio::test]
async fn completed_old_discovery_cannot_replace_a_newer_same_generation_snapshot() {
    let (peers, udp) = gather_fence_transport().await;
    let snapshots = Arc::new(RwLock::new(None));
    let refresh_lock = Mutex::new(());
    let guard = refresh_lock.lock().await;
    publish_candidate_snapshot_to_store(&snapshots, Vec::new(), HashMap::new(), Vec::new()).await;
    let fence = CandidateGatherFence::capture(&guard, &udp, &peers, &snapshots).await;
    let old_report = p2pnet_nat::candidate_report_from_observations(
        udp.local_addr().unwrap(),
        false,
        Vec::new(),
    );
    drop(guard);

    // The older STUN result is complete, but its concurrent gateway discovery
    // has not returned. A fast maintenance gather commits restored reachability
    // during this unlocked interval without changing the network generation.
    let current_report = p2pnet_nat::candidate_report_from_observations(
        udp.local_addr().unwrap(),
        false,
        vec![p2pnet_nat::StunObservation {
            failure_kind: None,
            server: "192.0.2.1:3478".into(),
            mapped_address: Some("198.51.100.1:40000".into()),
            rtt_ms: Some(10),
            error: None,
        }],
    );
    let guard = refresh_lock.lock().await;
    peers.update_nat_profile(current_report.nat_profile).await;
    let endpoint = "198.51.100.1:40000".to_string();
    publish_candidate_snapshot_to_store(
        &snapshots,
        vec![endpoint.clone()],
        HashMap::from([(endpoint.clone(), "stun_observed".into())]),
        vec!["public-ip:198.51.100.1".into()],
    )
    .await;
    let accepted_version = snapshots.read().await.as_ref().unwrap().version;
    let accepted_profile = peers.current_local_profile_generation_sync();
    drop(guard);

    let guard = refresh_lock.lock().await;
    let rejection = fence.stale_reason(&guard, &udp, &peers, &snapshots).await;
    // This is the production commit gate: rejecting a result must precede its
    // profile update as well as the candidate/scheduling-policy publication.
    if rejection.is_none() {
        peers.update_nat_profile(old_report.nat_profile).await;
        publish_candidate_snapshot_to_store(&snapshots, Vec::new(), HashMap::new(), Vec::new())
            .await;
    }
    assert_eq!(rejection, Some("candidate_snapshot_replaced"));
    assert_eq!(
        peers.current_network_generation_sync(),
        fence.network_generation
    );
    assert_eq!(
        peers.current_local_profile_generation_sync(),
        accepted_profile
    );
    let accepted = snapshots.read().await;
    let accepted = accepted.as_ref().unwrap();
    assert_eq!(accepted.version, accepted_version);
    assert_eq!(accepted.candidates, vec![endpoint]);
}

#[tokio::test]
async fn discovery_rejects_generation_and_publication_changes_without_a_snapshot_change() {
    let (peers, udp) = gather_fence_transport().await;
    let snapshots = Arc::new(RwLock::new(None));
    let refresh_lock = Mutex::new(());
    let guard = refresh_lock.lock().await;
    let fence = CandidateGatherFence::capture(&guard, &udp, &peers, &snapshots).await;
    assert_eq!(
        fence.stale_reason(&guard, &udp, &peers, &snapshots).await,
        None
    );
    drop(guard);
    peers
        .advance_network_generation("test discovery handover")
        .await;
    let guard = refresh_lock.lock().await;
    assert_eq!(
        fence.stale_reason(&guard, &udp, &peers, &snapshots).await,
        Some("network_generation_changed")
    );
    let fence = CandidateGatherFence::capture(&guard, &udp, &peers, &snapshots).await;
    drop(guard);
    assert!(udp.clear_inbound_publication_owner_if_matches(1));
    let guard = refresh_lock.lock().await;
    assert_eq!(
        fence.stale_reason(&guard, &udp, &peers, &snapshots).await,
        Some("udp_transport_replaced")
    );
}

#[tokio::test]
async fn uncommitted_full_discovery_does_not_disable_an_active_socket_pool() {
    let (_, udp) = gather_fence_transport().await;
    let udp = udp.with_socket_pool(2).await.unwrap();
    udp.set_socket_pool_active(true);
    // No observers and host gathering disabled: this creates an Unknown
    // profile without any network request. Unknown cannot activate the pool,
    // but missing observations are not evidence that UDP is blocked.
    let report = udp
        .gather_candidate_report_live_parallel_full(Vec::new(), Duration::ZERO)
        .await
        .unwrap();
    assert!(report.nat_profile.observations.is_empty());
    assert_eq!(
        report.nat_profile.mapping_behavior,
        p2pnet_nat::MappingBehavior::Unknown
    );
    assert!(!report.nat_profile.udp_blocked);
    assert!(
        udp.socket_pool_active(),
        "uncommitted reports have no pool policy effect"
    );
    udp.apply_candidate_report_socket_pool_policy(&report);
    assert!(
        !udp.socket_pool_active(),
        "accepted reports still apply the policy"
    );
}

#[tokio::test]
async fn candidate_gather_commit_blocks_on_nat_writer_and_rejects_stale_generation() {
    let (peers, udp) = gather_fence_transport().await;
    let snapshots = Arc::new(RwLock::new(None));
    let nat_store = Arc::new(RwLock::new(None));
    let local_candidates = Arc::new(RwLock::new(Vec::new()));
    let local_sources = Arc::new(RwLock::new(HashMap::new()));
    let local_identity = Arc::new(RwLock::new(Vec::new()));
    let refresh_lock = Mutex::new(());
    let refresh_guard = refresh_lock.lock().await;
    let fence = CandidateGatherFence::capture(&refresh_guard, &udp, &peers, &snapshots).await;
    let report = p2pnet_nat::candidate_report_from_observations(
        udp.local_addr().unwrap(),
        false,
        Vec::new(),
    );
    let old_endpoint = "198.51.100.9:40000";
    let old_profile = report.nat_profile;
    let held_nat_writer = nat_store.write().await;
    let mut future = Box::pin(commit_candidate_gather(
        &fence,
        &udp,
        &peers,
        &snapshots,
        &nat_store,
        &local_candidates,
        &local_sources,
        &local_identity,
        old_profile,
        Some((
            vec![old_endpoint.to_string()],
            HashMap::from([(old_endpoint.to_string(), "stun_observed".to_string())]),
            vec!["public-ip:198.51.100.9".to_string()],
        )),
        Some("test stale gather commit"),
    ));
    let waker = std::task::Waker::noop();
    let mut context = std::task::Context::from_waker(waker);
    assert!(
        std::future::Future::poll(future.as_mut(), &mut context).is_pending(),
        "commit must be blocked on the held nat_profile writer"
    );
    let accepted_generation = peers.advance_network_generation("test new handover").await;
    assert!(udp.clear_inbound_publication_owner_if_matches(1));
    drop(held_nat_writer);
    let outcome = future.await;
    assert!(
        matches!(
            outcome,
            Err(CandidateGatherCommitFailure::Stale(
                "network_generation_changed"
            ))
        ),
        "stale gather must be rejected at the commit writer barrier: {outcome:?}"
    );
    assert_eq!(peers.current_network_generation_sync(), accepted_generation);
    assert!(nat_store.read().await.is_none());
    assert!(snapshots.read().await.is_none());
    assert!(local_candidates.read().await.is_empty());
    assert!(local_sources.read().await.is_empty());
    assert!(local_identity.read().await.is_empty());
    assert_eq!(peers.current_local_profile_generation_sync(), 0);
}

#[tokio::test]
async fn candidate_gather_commit_wait_does_not_hold_candidate_locks() {
    let (peers, udp) = gather_fence_transport().await;
    let snapshots = Arc::new(RwLock::new(None));
    let nat_store = Arc::new(RwLock::new(None));
    let local_candidates = Arc::new(RwLock::new(Vec::new()));
    let local_sources = Arc::new(RwLock::new(HashMap::new()));
    let local_identity = Arc::new(RwLock::new(Vec::new()));
    let refresh_lock = Mutex::new(());
    let refresh_guard = refresh_lock.lock().await;
    let fence = CandidateGatherFence::capture(&refresh_guard, &udp, &peers, &snapshots).await;
    let report = p2pnet_nat::candidate_report_from_observations(
        udp.local_addr().unwrap(),
        false,
        Vec::new(),
    );
    let held_nat_writer = nat_store.write().await;
    let mut future = Box::pin(commit_candidate_gather(
        &fence,
        &udp,
        &peers,
        &snapshots,
        &nat_store,
        &local_candidates,
        &local_sources,
        &local_identity,
        report.nat_profile,
        Some((
            vec!["198.51.100.11:40000".into()],
            HashMap::new(),
            vec!["public-ip:198.51.100.11".into()],
        )),
        None,
    ));
    let waker = std::task::Waker::noop();
    let mut context = std::task::Context::from_waker(waker);
    assert!(
        std::future::Future::poll(future.as_mut(), &mut context).is_pending(),
        "commit must wait for the held nat_profile writer"
    );
    {
        let snapshot_probe = snapshots
            .try_write()
            .expect("candidate snapshot writer must not be held while waiting for another lock");
        drop(snapshot_probe);
        let _sources_probe = local_sources
            .try_write()
            .expect("candidate source mirror must not be held while waiting for another lock");
    }
    drop(held_nat_writer);
    let outcome = future.await;
    assert!(
        outcome.is_ok(),
        "current commit should succeed once the writer is released: {outcome:?}"
    );
}

#[tokio::test(start_paused = true)]
async fn candidate_gather_commit_lock_contention_deadline_is_typed_and_zero_write() {
    let (peers, udp) = gather_fence_transport().await;
    let snapshots = Arc::new(RwLock::new(None));
    let nat_store = Arc::new(RwLock::new(None));
    let local_candidates = Arc::new(RwLock::new(Vec::new()));
    let local_sources = Arc::new(RwLock::new(HashMap::new()));
    let local_identity = Arc::new(RwLock::new(Vec::new()));
    let refresh_lock = Mutex::new(());
    let refresh_guard = refresh_lock.lock().await;
    let fence = CandidateGatherFence::capture(&refresh_guard, &udp, &peers, &snapshots).await;
    drop(refresh_guard);
    let report = p2pnet_nat::candidate_report_from_observations(
        udp.local_addr().unwrap(),
        false,
        Vec::new(),
    );
    let held_nat_writer = nat_store.write().await;
    let started = tokio::time::Instant::now();
    let outcome = commit_candidate_gather(
        &fence,
        &udp,
        &peers,
        &snapshots,
        &nat_store,
        &local_candidates,
        &local_sources,
        &local_identity,
        report.nat_profile,
        Some((
            vec!["198.51.100.12:40000".into()],
            HashMap::new(),
            vec!["public-ip:198.51.100.12".into()],
        )),
        Some("bounded contention test"),
    )
    .await;
    assert!(matches!(
        outcome,
        Err(CandidateGatherCommitFailure::LockContentionDeadline)
    ));
    assert!(started.elapsed() >= Duration::from_millis(250));
    assert!(peers.current_local_profile_generation_sync() == 0);
    assert!(peers.current_network_generation_sync() == 0);
    assert!(snapshots.read().await.is_none());
    assert!(local_candidates.read().await.is_empty());
    assert!(local_sources.read().await.is_empty());
    assert!(local_identity.read().await.is_empty());
    drop(held_nat_writer);
    assert!(nat_store.read().await.is_none());
}

#[tokio::test]
async fn candidate_gather_commit_cancellation_before_locks_leave_no_write_or_held_guard() {
    let (peers, udp) = gather_fence_transport().await;
    let snapshots = Arc::new(RwLock::new(None));
    let nat_store = Arc::new(RwLock::new(None));
    let local_candidates = Arc::new(RwLock::new(Vec::new()));
    let local_sources = Arc::new(RwLock::new(HashMap::new()));
    let local_identity = Arc::new(RwLock::new(Vec::new()));
    let refresh_lock = Mutex::new(());
    let refresh_guard = refresh_lock.lock().await;
    let fence = CandidateGatherFence::capture(&refresh_guard, &udp, &peers, &snapshots).await;
    drop(refresh_guard);
    let report = p2pnet_nat::candidate_report_from_observations(
        udp.local_addr().unwrap(),
        false,
        Vec::new(),
    );
    let held_nat_writer = nat_store.write().await;
    let mut future = Box::pin(commit_candidate_gather(
        &fence,
        &udp,
        &peers,
        &snapshots,
        &nat_store,
        &local_candidates,
        &local_sources,
        &local_identity,
        report.nat_profile,
        Some((
            vec!["198.51.100.13:40000".into()],
            HashMap::new(),
            vec!["public-ip:198.51.100.13".into()],
        )),
        Some("cancel before lock test"),
    ));
    let waker = std::task::Waker::noop();
    let mut context = std::task::Context::from_waker(waker);
    assert!(std::future::Future::poll(future.as_mut(), &mut context).is_pending());
    drop(future);
    assert!(snapshots.try_write().is_ok());
    assert!(local_candidates.try_write().is_ok());
    assert!(peers.current_local_profile_generation_sync() == 0);
    assert!(peers.current_network_generation_sync() == 0);
    drop(held_nat_writer);
    assert!(nat_store.read().await.is_none());
}

#[tokio::test]
async fn candidate_commit_cleanup_scopes_old_profile_and_network_generations() {
    let (peers, udp) = gather_fence_transport().await;
    peers
        .hard_hard_test_install_session("old-profile", "old-profile-token", 0, 0)
        .await;
    peers
        .hard_hard_test_install_session("new-profile", "new-profile-token", 1, 0)
        .await;
    peers
        .clear_hard_hard_sessions_before_profile_generation(1)
        .await;
    assert!(!peers.hard_hard_session_is_active("old-profile").await);
    assert!(peers.hard_hard_session_is_active("new-profile").await);

    peers
        .hard_hard_test_install_session("old-network-a", "old-network-token-a", 1, 0)
        .await;
    peers
        .hard_hard_test_install_session("old-network-b", "old-network-token-b", 1, 0)
        .await;
    let advanced = peers
        .advance_network_generation_if_current(0, "scoped network cleanup")
        .await;
    assert_eq!(advanced, Some(1));
    assert!(!peers.hard_hard_session_is_active("old-network-a").await);
    assert!(!peers.hard_hard_session_is_active("old-network-b").await);
    assert!(
        !peers.hard_hard_session_is_active("new-profile").await,
        "the network-generation advance clears sessions bound to the old network generation"
    );
    peers
        .hard_hard_test_install_session("new-network", "new-network-token", 1, 1)
        .await;
    assert_eq!(
        peers
            .advance_network_generation_if_current(0, "stale advance")
            .await,
        None
    );
    assert_eq!(peers.current_network_generation_sync(), 1);
    assert!(peers.hard_hard_session_is_active("new-network").await);
    let _ = udp;
}

#[tokio::test]
async fn candidate_gather_commit_scopes_hard_hard_cleanup_to_old_profile_generation() {
    let (peers, udp) = gather_fence_transport().await;
    let snapshots = Arc::new(RwLock::new(None));
    let nat_store = Arc::new(RwLock::new(None));
    let local_candidates = Arc::new(RwLock::new(Vec::new()));
    let local_sources = Arc::new(RwLock::new(HashMap::new()));
    let local_identity = Arc::new(RwLock::new(Vec::new()));
    let refresh_lock = Mutex::new(());
    let refresh_guard = refresh_lock.lock().await;
    let fence = CandidateGatherFence::capture(&refresh_guard, &udp, &peers, &snapshots).await;
    drop(refresh_guard);
    peers
        .hard_hard_test_install_session("old-profile", "old-profile-token", 0, 0)
        .await;
    peers
        .hard_hard_test_install_session("new-profile", "new-profile-token", 1, 0)
        .await;
    let report = p2pnet_nat::candidate_report_from_observations(
        udp.local_addr().unwrap(),
        false,
        Vec::new(),
    );
    let outcome = commit_candidate_gather(
        &fence,
        &udp,
        &peers,
        &snapshots,
        &nat_store,
        &local_candidates,
        &local_sources,
        &local_identity,
        report.nat_profile,
        Some((
            vec!["198.51.100.14:40000".into()],
            HashMap::new(),
            vec!["public-ip:198.51.100.14".into()],
        )),
        None,
    )
    .await;
    assert!(outcome.is_ok(), "commit should succeed: {outcome:?}");
    assert!(!peers.hard_hard_session_is_active("old-profile").await);
    assert!(
        peers.hard_hard_session_is_active("new-profile").await,
        "session admitted under the committed profile generation must survive cleanup"
    );
}
