use crate::peer::RecoveryStage;
use crate::{DirectProbeTargetSet, RecoveryAdmission};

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
    transport
        .detach_all_dynamic_punch_sockets("test_cleanup")
        .await;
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
    transport
        .detach_all_dynamic_punch_sockets("test_cleanup")
        .await;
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
    let mut stable_profile =
        hard_nat_candidate_report(p2pnet_nat::FilteringBehavior::Unknown).nat_profile;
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
    transport
        .detach_all_dynamic_punch_sockets("test_cleanup")
        .await;
}

fn stable_local_scatter_profile_for_udp() -> p2pnet_nat::NatProfile {
    let mut profile = hard_nat_candidate_report(p2pnet_nat::FilteringBehavior::Unknown).nat_profile;
    profile.mapping_behavior = MappingBehavior::EndpointIndependent;
    profile.filtering_behavior = p2pnet_nat::FilteringBehavior::Unknown;
    profile.public_port_stable = Some(true);
    profile.likely_symmetric = Some(false);
    profile.prediction_candidate = false;
    profile.predicted_endpoints.clear();
    profile.birthday_candidate = false;
    profile
}

async fn host_only_downgrade_env(
    stage: RecoveryStage,
    socket_pool_size: usize,
) -> (Arc<PeerManager>, Arc<UdpTransport>, DirectProbeTargetSet) {
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let mut config = config_for_identity(&local_identity, "peer-a");
    config.network.socket_pool_size = socket_pool_size;
    let peers = Arc::new(PeerManager::new(config));
    let remote_ip: IpAddr = "203.0.113.10".parse().unwrap();
    let mut candidates = Vec::new();
    let mut sources = HashMap::new();
    for port in 40_000..=40_191 {
        let endpoint = SocketAddr::new(remote_ip, port);
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "host".to_string());
    }
    let mut peer = peer_with_public_key(
        "peer-b",
        "10.20.0.2",
        hex::encode(peer_identity.public_key()),
        Some(SocketAddr::new(remote_ip, 40_000)),
    );
    peer.app_version = "1.0.5".to_string();
    peer.nat_type =
        "p2v2:m=address_or_port_dependent;a=random;d=?;c=90;f=address_or_port_dependent;h=unknown;g=2"
            .to_string();
    peers.add_peer(&peer).await;
    peers
        .add_candidates_with_sources("peer-b", &candidates, &sources)
        .await;
    peers
        .update_nat_profile(stable_local_scatter_profile_for_udp())
        .await;
    let admission = peers.recovery_epoch_admit("peer-b").await;
    assert!(matches!(admission, RecoveryAdmission::Accepted { .. }));
    let mut current = peers.recovery_stage_for("peer-b").await;
    while current < stage {
        peers
            .advance_recovery_stage_after_no_ack("peer-b", "test downgrade stage")
            .await;
        current = peers.recovery_stage_for("peer-b").await;
    }
    let target_set = peers
        .direct_probe_target_set_for("peer-b")
        .await
        .expect("host-only fallback target set");
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a")
        .with_socket_pool(socket_pool_size)
        .await
        .unwrap();
    transport.set_socket_pool_active(true);
    (peers, Arc::new(transport), target_set)
}

fn loopback_remap(candidates: &[SocketAddr]) -> Vec<SocketAddr> {
    candidates
        .iter()
        .map(|endpoint| SocketAddr::new("127.0.0.1".parse().unwrap(), endpoint.port()))
        .collect()
}

#[tokio::test]
async fn pre_cap_initial_without_stable_plan_falls_back_to_active_pool_budget() {
    let (peers, transport, target_set) = host_only_downgrade_env(RecoveryStage::Initial, 3).await;
    assert!(target_set.birthday_plan.is_none());
    assert!(!target_set.stable_remote_scatter);
    assert!(!target_set.remote_scatter_pool);
    assert_eq!(target_set.candidates.len(), 32);
    let send_targets = loopback_remap(&target_set.candidates);
    let report = transport
        .punch_candidates_until_not_direct_report("peer-b", send_targets.clone(), Duration::ZERO, 1)
        .await
        .unwrap();
    assert_eq!(report.packets_sent, 96);
    assert_eq!(report.unique_target_endpoints, 32);
    assert_eq!(report.per_socket_sent, vec![(0, 32), (1, 32), (2, 32)]);
    assert_eq!(report.sent_target_endpoints.len(), 32);
    assert_eq!(
        report
            .sent_target_endpoints
            .iter()
            .map(SocketAddr::port)
            .collect::<HashSet<_>>()
            .len(),
        32
    );
    assert!(send_targets
        .iter()
        .all(|target| report.sent_target_endpoints.contains(target)));
    let pending = transport.pending_probes.lock().await;
    assert_eq!(pending.len(), 96);
    let mut per_socket = HashMap::new();
    for probe in pending.values() {
        *per_socket.entry(probe.socket_index).or_insert(0usize) += 1;
    }
    assert_eq!(per_socket.get(&0), Some(&32));
    assert_eq!(per_socket.get(&1), Some(&32));
    assert_eq!(per_socket.get(&2), Some(&32));
    drop(pending);
    let diagnostics = peers.diagnostics().await;
    let event = diagnostics
        .iter()
        .flat_map(|peer| peer.direct_events.iter())
        .find(|event| event.stage == "active_pool_scan_completed")
        .expect("ActivePool scan completion event");
    assert_eq!(event.sent_probes, Some(96));
    assert_eq!(event.probe_tx_socket0_count, Some(32));
    assert_eq!(event.probe_tx_alt_socket_count, Some(64));
    assert_eq!(event.probe_tx_unique_target_ports, Some(32));
    assert!(event.detail.contains("scan_socket_policy=active_pool"));
    assert!(event.detail.contains("punch_sockets=3"));
    let next = peers
        .direct_probe_target_set_for("peer-b")
        .await
        .expect("repeat downgraded Initial set");
    assert!(next.birthday_plan.is_none());
    assert!(!next.stable_remote_scatter);
    assert_eq!(next.candidates.len(), 32);
    transport
        .detach_all_dynamic_punch_sockets("test_cleanup")
        .await;
}

#[tokio::test]
async fn pre_cap_wide_without_stable_plan_falls_back_to_socket_scaled_budget() {
    for stage in [
        RecoveryStage::Predicted,
        RecoveryStage::ScatterSmall,
        RecoveryStage::ScatterExtended,
    ] {
        let (peers, transport, target_set) = host_only_downgrade_env(stage, 3).await;
        assert!(target_set.birthday_plan.is_none());
        assert!(!target_set.stable_remote_scatter);
        assert!(target_set.remote_scatter_pool);
        assert_eq!(target_set.candidates.len(), 64);
        let send_targets = loopback_remap(&target_set.candidates);
        let report = transport
            .punch_candidates_remote_scatter_pool_until_not_direct_report(
                "peer-b",
                send_targets.clone(),
                Duration::ZERO,
                1,
            )
            .await
            .unwrap();
        assert_eq!(report.packets_sent, 192);
        assert_eq!(report.unique_target_endpoints, 64);
        assert_eq!(report.per_socket_sent, vec![(0, 64), (1, 64), (2, 64)]);
        assert_eq!(report.sent_target_endpoints.len(), 64);
        assert_eq!(
            report
                .sent_target_endpoints
                .iter()
                .map(SocketAddr::port)
                .collect::<HashSet<_>>()
                .len(),
            64
        );
        assert!(send_targets
            .iter()
            .all(|target| report.sent_target_endpoints.contains(target)));
        let pending = transport.pending_probes.lock().await;
        assert_eq!(pending.len(), 192);
        let mut per_socket = HashMap::new();
        for probe in pending.values() {
            *per_socket.entry(probe.socket_index).or_insert(0usize) += 1;
        }
        assert_eq!(per_socket.get(&0), Some(&64));
        assert_eq!(per_socket.get(&1), Some(&64));
        assert_eq!(per_socket.get(&2), Some(&64));
        drop(pending);
        let diagnostics = peers.diagnostics().await;
        let event = diagnostics
            .iter()
            .flat_map(|peer| peer.direct_events.iter())
            .find(|event| event.stage == "active_pool_scan_completed")
            .expect("RemoteScatterPool scan completion event");
        assert_eq!(event.sent_probes, Some(192));
        assert_eq!(event.probe_tx_socket0_count, Some(64));
        assert_eq!(event.probe_tx_alt_socket_count, Some(128));
        assert_eq!(event.probe_tx_unique_target_ports, Some(64));
        assert_eq!(event.probe_tx_repeated_target_ports, Some(128));
        assert!(event
            .detail
            .contains("scan_socket_policy=remote_scatter_pool"));
        assert!(event.detail.contains("punch_sockets=3"));
        let next = peers
            .direct_probe_target_set_for("peer-b")
            .await
            .expect("repeat downgraded wide set");
        assert!(next.birthday_plan.is_none());
        assert!(!next.stable_remote_scatter);
        assert_eq!(next.candidates.len(), 64);
        transport
            .detach_all_dynamic_punch_sockets("test_cleanup")
            .await;
    }
}

#[tokio::test]
async fn explicit_random_rejection_keeps_birthday_and_peer_reflexive_paths_executable() {
    let local_identity = NodeIdentity::generate();
    let peer_identity = NodeIdentity::generate();
    let peers = Arc::new(PeerManager::new(config_for_identity(
        &local_identity,
        "peer-a",
    )));
    peers
        .update_nat_profile(explicit_random_local_profile())
        .await;
    let remote_ip: IpAddr = "203.0.113.10".parse().unwrap();
    let mut peer = peer_with_public_key(
        "peer-b",
        "10.20.0.2",
        hex::encode(peer_identity.public_key()),
        Some(SocketAddr::new(remote_ip, 40_000)),
    );
    peer.app_version = "1.0.5".to_string();
    peer.nat_type =
        "p2v2:m=address_or_port_dependent;a=random;d=?;c=90;f=address_or_port_dependent;h=unknown;g=2"
            .to_string();
    peers.add_peer(&peer).await;
    let observation_ingress = PeerReflexiveIngress::new();
    let transport = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a")
        .with_peer_reflexive_observer(observation_ingress.clone());

    let outcome = transport
        .run_fresh_mapping_generation(
            "peer-b",
            &[],
            Duration::from_millis(50),
            &[],
            Duration::ZERO,
            1,
            None,
        )
        .await;
    match outcome {
        FreshMappingOutcome::Rejected(FreshMappingRejection::UnpredictableLocalNatProfile) => {}
        _ => panic!("explicit random local profile must reject fresh-mapping prediction"),
    }
    assert_eq!(transport.dynamic_socket_count().await, 0);

    // Birthday path still builds and physically sends its generated window.
    let observed: SocketAddr = "203.0.113.10:41000".parse().unwrap();
    let candidates = vec![observed.to_string()];
    let sources = HashMap::from([(observed.to_string(), "stun_observed".to_string())]);
    peers
        .add_candidates_with_sources("peer-b", &candidates, &sources)
        .await;
    let target_set = peers
        .direct_probe_target_set_for("peer-b")
        .await
        .expect("birthday target set after predictor rejection");
    let plan = target_set
        .birthday_plan
        .as_ref()
        .expect("birthday plan must remain available after predictor rejection");
    assert!(!plan.stable_side_unique_scatter);
    assert!(plan.generated_candidates > 0);
    assert!(plan.selected_birthday_candidates > 0);
    let birthday_targets = target_set
        .candidates
        .iter()
        .copied()
        .filter(|endpoint| *endpoint != observed)
        .collect::<Vec<_>>();
    assert!(
        !birthday_targets.is_empty(),
        "birthday path must still generate targets"
    );
    let send_targets = loopback_remap(&target_set.candidates);
    let report = if target_set.stable_remote_scatter {
        transport
            .punch_candidates_stable_unique_scatter_until_not_direct(
                "peer-b",
                send_targets.clone(),
                Duration::ZERO,
                1,
            )
            .await
            .unwrap()
    } else if target_set.remote_scatter_pool {
        transport
            .punch_candidates_remote_scatter_pool_until_not_direct_report(
                "peer-b",
                send_targets.clone(),
                Duration::ZERO,
                1,
            )
            .await
            .unwrap()
    } else {
        transport
            .punch_candidates_until_not_direct_report(
                "peer-b",
                send_targets.clone(),
                Duration::ZERO,
                1,
            )
            .await
            .unwrap()
    };
    assert_eq!(report.unique_target_endpoints as usize, send_targets.len());
    assert!(send_targets
        .iter()
        .all(|target| report.sent_target_endpoints.contains(target)));
    for birthday in &birthday_targets {
        let mapped = SocketAddr::new("127.0.0.1".parse().unwrap(), birthday.port());
        assert!(
            report.sent_target_endpoints.contains(&mapped),
            "birthday target {birthday} was not physically sent"
        );
    }

    // Peer-reflexive ingress still acknowledges and learns the observed source.
    let (tx, mut rx) = mpsc::channel(4);
    let worker = tokio::spawn(transport.clone().run_inbound(tx));
    let key = peers.probe_key_for_peer("peer-b").await.unwrap();
    let local_addr = transport.local_addr().unwrap();
    let sender = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let sender_addr = sender.local_addr().unwrap();
    let (probe, nonce) = build_authenticated_punch_packet("peer-b", "peer-a", 7, &key);
    sender.send_to(&probe, local_addr).await.unwrap();
    let mut buf = [0u8; 512];
    let (n, _from) = timeout(Duration::from_secs(1), sender.recv_from(&mut buf))
        .await
        .unwrap()
        .unwrap();
    let ack = decode_authenticated_punch_packet(&buf[..n], &key).unwrap();
    assert_eq!(ack.kind, PunchPacketKind::Ack);
    assert_eq!(ack.nonce, nonce);
    assert!(timeout(Duration::from_millis(100), rx.recv())
        .await
        .is_err());
    let observation = timeout(Duration::from_secs(1), observation_ingress.next())
        .await
        .unwrap();
    assert_eq!(observation.peer_id, "peer-b");
    assert_eq!(observation.observed_endpoint, sender_addr);
    let connection = peers.get_connection("peer-b").await.unwrap();
    assert_eq!(connection.endpoint, Some(sender_addr));
    assert!(connection.candidates.contains(&sender_addr.to_string()));
    worker.abort();
}
