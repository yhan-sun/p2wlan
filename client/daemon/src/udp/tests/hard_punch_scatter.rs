use crate::RecoveryAdmission;

fn nat_observations(ports: &[u16]) -> Vec<p2pnet_nat::StunObservation> {
    ports
        .iter()
        .enumerate()
        .map(|(index, port)| p2pnet_nat::StunObservation {
            failure_kind: None,
            server: format!("198.51.100.{}:3478", index + 1),
            mapped_address: Some(format!("203.0.113.10:{port}")),
            rtt_ms: Some(1),
            error: None,
        })
        .collect()
}

fn explicit_random_local_profile() -> p2pnet_nat::NatProfile {
    let mut profile = hard_nat_candidate_report(p2pnet_nat::FilteringBehavior::Unknown).nat_profile;
    profile.observations = nat_observations(&[40_000, 1_000, 50_000, 2_000, 45_000]);
    profile.port_delta = None;
    profile.prediction_candidate = false;
    profile.predicted_endpoints.clear();
    profile.birthday_candidate = true;
    profile.confidence = 90;
    profile
}

#[tokio::test]
async fn fresh_mapping_explicit_random_local_profile_rejected_before_socket_allocation() {
    let (peers, transport, nat) = generation_env().await;
    let profile = explicit_random_local_profile();
    let capabilities = p2pnet_nat::NatCapabilities::from_profile(&profile);
    assert!(
        capabilities.hard_allocation_is_unpredictable(),
        "fixture must be an explicit measured random/high-entropy local NAT"
    );
    peers.update_nat_profile(profile).await;

    let outcome = transport
        .run_fresh_mapping_generation(
            "peer-b",
            &nat.observers,
            Duration::from_millis(500),
            &[nat.peer_public],
            Duration::from_millis(10),
            2,
            None,
        )
        .await;

    match outcome {
        FreshMappingOutcome::Rejected(rejection) => {
            assert_eq!(
                rejection,
                FreshMappingRejection::UnpredictableLocalNatProfile
            );
            assert_eq!(rejection.label(), "unpredictable_local_nat_profile");
        }
        _ => panic!("explicit random local allocation must not accept a predicted fresh mapping"),
    }
    assert_eq!(
        transport.dynamic_socket_count().await,
        0,
        "explicit random local allocation must be rejected before binding a fresh socket"
    );
    assert!(peers.fresh_mapping_for_peer("peer-b").await.is_none());
}

#[tokio::test]
async fn fresh_mapping_low_confidence_predictable_local_profile_keeps_predictor() {
    let (peers, transport, nat) = generation_env().await;
    let mut profile = hard_nat_candidate_report(p2pnet_nat::FilteringBehavior::Unknown).nat_profile;
    // Deltas +10,+15,+12 are same-direction with width <= 8: a real
    // MonotonicWindow, then low confidence (45) keeps it below the planned
    // attempt threshold without being an explicit random allocation.
    profile.observations = nat_observations(&[40_000, 40_010, 40_025, 40_037]);
    profile.port_delta = Some(12);
    profile.prediction_candidate = true;
    profile.predicted_endpoints = vec!["203.0.113.10:40049".to_string()];
    profile.confidence = 45;
    let capabilities = p2pnet_nat::NatCapabilities::from_profile(&profile);
    assert_eq!(
        capabilities
            .allocation_model
            .as_ref()
            .map(|model| model.clone().label()),
        Some("monotonic_window"),
        "fixture must exercise a confidence-45 MonotonicWindow"
    );
    assert!(
        !capabilities.hard_allocation_is_predictable(),
        "confidence 45 is below the planned-attempt threshold"
    );
    assert!(
        !capabilities.hard_allocation_is_unpredictable(),
        "low-confidence monotonic model is not an explicit random allocation"
    );
    peers.update_nat_profile(profile).await;

    let outcome = transport
        .run_fresh_mapping_generation(
            "peer-b",
            &nat.observers,
            Duration::from_millis(500),
            &[nat.peer_public],
            Duration::from_millis(10),
            2,
            None,
        )
        .await;

    assert!(
        matches!(outcome, FreshMappingOutcome::Accepted(..)),
        "low-confidence predictable models must retain the bounded predictor path"
    );
    transport.detach_all_dynamic_punch_sockets("test_cleanup").await;
}

#[tokio::test]
async fn fresh_mapping_unknown_local_profile_keeps_predictor() {
    let (peers, transport, nat) = generation_env().await;
    let mut profile = hard_nat_candidate_report(p2pnet_nat::FilteringBehavior::Unknown).nat_profile;
    profile.observations.clear();
    profile.port_delta = None;
    profile.prediction_candidate = false;
    profile.predicted_endpoints.clear();
    profile.birthday_candidate = true;
    profile.confidence = 90;
    let capabilities = p2pnet_nat::NatCapabilities::from_profile(&profile);
    assert!(capabilities.allocation_model.is_none());
    assert!(!capabilities.hard_allocation_is_predictable());
    assert!(!capabilities.hard_allocation_is_unpredictable());
    peers.update_nat_profile(profile).await;

    let outcome = transport
        .run_fresh_mapping_generation(
            "peer-b",
            &nat.observers,
            Duration::from_millis(500),
            &[nat.peer_public],
            Duration::from_millis(10),
            2,
            None,
        )
        .await;

    assert!(
        matches!(outcome, FreshMappingOutcome::Accepted(..)),
        "unknown local allocation model must keep the existing measurement path"
    );
    transport.detach_all_dynamic_punch_sockets("test_cleanup").await;
}

#[tokio::test]
async fn stable_random_initial_plan_sends_one_socket_full_window_and_advances_cursor() {
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let mut config = config_for_identity(&local_identity, "peer-a");
    config.network.socket_pool_size = 3;
    let peers = Arc::new(PeerManager::new(config));
    let remote_ip: IpAddr = "203.0.113.10".parse().unwrap();
    let observed = SocketAddr::new(remote_ip, 41_000);
    let mut candidates = vec![observed.to_string()];
    let mut sources = HashMap::from([(observed.to_string(), "stun_observed".to_string())]);
    for port in 41_001..=41_096 {
        let endpoint = SocketAddr::new(remote_ip, port);
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    let mut peer = peer_with_public_key(
        "peer-b",
        "10.20.0.2",
        hex::encode(peer_identity.public_key()),
        Some(SocketAddr::new(remote_ip, 40_000)),
    );
    peer.app_version = "1.0.5".to_string();
    peer.nat_type = "p2v2:m=address_or_port_dependent;a=random;d=?;c=90;f=address_or_port_dependent;h=unknown;g=2".to_string();
    peers.add_peer(&peer).await;
    peers
        .add_candidates_with_sources("peer-b", &candidates, &sources)
        .await;
    let mut stable_profile = hard_nat_candidate_report(p2pnet_nat::FilteringBehavior::Unknown).nat_profile;
    stable_profile.mapping_behavior = MappingBehavior::EndpointIndependent;
    stable_profile.filtering_behavior = p2pnet_nat::FilteringBehavior::Unknown;
    stable_profile.public_port_stable = Some(true);
    stable_profile.likely_symmetric = Some(false);
    stable_profile.prediction_candidate = false;
    stable_profile.predicted_endpoints.clear();
    stable_profile.birthday_candidate = false;
    peers.update_nat_profile(stable_profile).await;
    let admission = peers.recovery_epoch_admit("peer-b").await;
    assert!(matches!(admission, RecoveryAdmission::Accepted { .. }));

    let target_set = peers
        .direct_probe_target_set_for("peer-b")
        .await
        .expect("stable random initial target set");
    assert_eq!(target_set.candidates.len(), 96);
    assert!(target_set.stable_remote_scatter);
    let plan = target_set
        .birthday_plan
        .clone()
        .expect("stable random initial birthday plan");
    assert!(plan.stable_side_unique_scatter);

    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a")
        .with_socket_pool(3)
        .await
        .unwrap();
    transport.set_socket_pool_active(true);
    // Keep the exact planned target ports/window while sending on loopback so
    // this test does not depend on external routing to documentation IPs.
    let send_targets = target_set
        .candidates
        .iter()
        .map(|endpoint| SocketAddr::new("127.0.0.1".parse().unwrap(), endpoint.port()))
        .collect::<Vec<_>>();
    let expected_ports = send_targets
        .iter()
        .map(SocketAddr::port)
        .collect::<HashSet<_>>()
        .len();
    assert_eq!(expected_ports, 96);

    let report = transport
        .punch_candidates_stable_unique_scatter_until_not_direct(
            "peer-b",
            send_targets.clone(),
            Duration::ZERO,
            1,
        )
        .await
        .unwrap();
    assert_eq!(report.packets_sent, 96, "one physical datagram per target");
    assert_eq!(report.unique_target_endpoints, 96);
    assert_eq!(report.per_socket_sent, vec![(0, 96)]);
    assert_eq!(report.sent_target_endpoints.len(), 96);
    let sent_ports = report
        .sent_target_endpoints
        .iter()
        .map(SocketAddr::port)
        .collect::<HashSet<_>>();
    assert_eq!(sent_ports.len(), 96, "every planned target port was sent");
    let pending = transport.pending_probes.lock().await;
    assert_eq!(pending.len(), 96);
    assert!(pending.values().all(|probe| probe.socket_index == 0));
    drop(pending);
    let member_diagnostics = transport.socket_pool_diagnostics().await;
    assert_eq!(member_diagnostics[0].probes_sent, 96);
    assert_eq!(
        member_diagnostics
            .iter()
            .skip(1)
            .map(|member| member.probes_sent)
            .sum::<u64>(),
        0,
        "stable unique scatter must not fan out onto the extra pool sockets"
    );
    let peer_diagnostics = peers.diagnostics().await;
    let event = peer_diagnostics
        .iter()
        .flat_map(|peer| peer.direct_events.iter())
        .find(|event| event.stage == "stable_unique_scan_completed")
        .expect("stable unique scan completion event");
    assert_eq!(event.sent_probes, Some(96));
    assert_eq!(event.probe_tx_socket0_count, Some(96));
    assert_eq!(event.probe_tx_alt_socket_count, Some(0));
    assert_eq!(event.probe_tx_unique_target_ports, Some(96));
    assert_eq!(event.probe_tx_repeated_target_ports, Some(0));
    assert!(event
        .detail
        .contains("scan_socket_policy=stable_unique_scatter"));
    assert!(event.detail.contains("punch_sockets=1"));

    let covered_all = report.unique_target_endpoints as usize == target_set.candidates.len();
    assert!(covered_all);
    assert!(
        peers
            .commit_birthday_probe_cursor("peer-b", &plan, covered_all)
            .await,
        "a fully sent single-socket window must advance the cursor"
    );
    let next_set = peers
        .direct_probe_target_set_for("peer-b")
        .await
        .expect("next stable random window");
    let next_plan = next_set
        .birthday_plan
        .as_ref()
        .expect("next stable random plan");
    assert_eq!(next_plan.start_rank, plan.end_rank);
    assert_ne!(next_plan.start_rank, plan.start_rank);
    assert!(
        next_set
            .candidates
            .iter()
            .any(|endpoint| !target_set.candidates.contains(endpoint)),
        "committing the cursor must rotate to a new target window"
    );
    transport.detach_all_dynamic_punch_sockets("test_cleanup").await;
}
