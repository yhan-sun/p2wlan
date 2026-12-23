fn stable_side_scatter_profile() -> NatProfile {
    let mut profile = birthday_nat_profile();
    profile.mapping_behavior = MappingBehavior::EndpointIndependent;
    profile.filtering_behavior = p2pnet_nat::FilteringBehavior::Unknown;
    profile.public_port_stable = Some(true);
    profile.likely_symmetric = Some(false);
    profile.prediction_candidate = false;
    profile.predicted_endpoints.clear();
    profile.birthday_candidate = false;
    profile
}

fn random_allocation_hint() -> &'static str {
    "p2v2:m=address_or_port_dependent;a=random;d=?;c=90;f=address_or_port_dependent;h=unknown;g=2"
}

fn predicted_signal(
    public_ip: IpAddr,
    observed_port: u16,
    count: u16,
    include_observed: bool,
    include_public_ipv6_host: bool,
) -> (Vec<String>, HashMap<String, String>, SocketAddr, SocketAddr) {
    let observed = SocketAddr::new(public_ip, observed_port);
    let predicted = (1..=count)
        .map(|offset| SocketAddr::new(public_ip, observed_port + offset))
        .collect::<Vec<_>>();
    let public_ipv6: SocketAddr = "[2606:4700:4700::1111]:42000".parse().unwrap();
    let mut candidates = Vec::new();
    let mut sources = HashMap::new();
    if include_observed {
        candidates.push(observed.to_string());
        sources.insert(observed.to_string(), "stun_observed".to_string());
    }
    for endpoint in &predicted {
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    if include_public_ipv6_host {
        candidates.push(public_ipv6.to_string());
        sources.insert(public_ipv6.to_string(), "host".to_string());
    }
    (candidates, sources, observed, public_ipv6)
}

async fn add_remote(
    manager: &PeerManager,
    peer_id: &str,
    nat_type: &str,
    candidates: &[String],
    sources: &HashMap<String, String>,
) {
    let mut peer = test_peer(peer_id, "203.0.113.10:40000".parse().unwrap());
    peer.nat_type = nat_type.to_string();
    manager.add_peer(&peer).await;
    manager
        .add_candidates_with_sources(peer_id, candidates, sources)
        .await;
}

async fn admit_initial(manager: &PeerManager, peer_id: &str) {
    let admission = manager.recovery_epoch_admit(peer_id).await;
    assert!(matches!(admission, RecoveryAdmission::Accepted { .. }));
    assert_eq!(
        manager.recovery_stage_for(peer_id).await,
        RecoveryStage::Initial
    );
}

async fn advance_to_stage(manager: &PeerManager, peer_id: &str, target: RecoveryStage) {
    while manager.recovery_stage_for(peer_id).await < target {
        manager
            .advance_recovery_stage_after_no_ack(peer_id, "test stage expansion")
            .await;
    }
    assert_eq!(manager.recovery_stage_for(peer_id).await, target);
}

fn stage_budget(stage: RecoveryStage) -> usize {
    if stage == RecoveryStage::Initial {
        RECOVERY_STAGE_INITIAL_MAX_PROBES as usize
    } else {
        RECOVERY_STAGE_SCATTER_EXTENDED_MAX_PROBES as usize
    }
}

#[tokio::test]
async fn stable_random_remote_full_windows_for_one_and_three_sockets_across_stages() {
    let stages = [
        RecoveryStage::Initial,
        RecoveryStage::Predicted,
        RecoveryStage::ScatterSmall,
        RecoveryStage::ScatterExtended,
    ];
    for pool_size in [1usize, 3] {
        for stage in stages {
            let peer_id = format!("peer-stable-random-{pool_size}-{stage:?}");
            let mut config = test_config();
            config.network.socket_pool_size = pool_size;
            let manager = PeerManager::new(config);
            let (candidates, sources, observed, _ipv6) =
                predicted_signal("203.0.113.10".parse().unwrap(), 41_000, 96, true, false);
            add_remote(
                &manager,
                &peer_id,
                random_allocation_hint(),
                &candidates,
                &sources,
            )
            .await;
            manager
                .update_nat_profile(stable_side_scatter_profile())
                .await;
            admit_initial(&manager, &peer_id).await;
            advance_to_stage(&manager, &peer_id, stage).await;

            let set = manager
                .direct_probe_target_set_for(&peer_id)
                .await
                .expect("stable side must produce a target set");
            let expected = stage_budget(stage);
            assert_eq!(
                set.candidates.len(),
                expected,
                "pool={pool_size} stage={stage:?}: stable-side single-socket scatter must fill the stage window"
            );
            assert!(set.remote_scatter_pool, "pool={pool_size} stage={stage:?}");
            assert!(
                set.stable_remote_scatter,
                "pool={pool_size} stage={stage:?}"
            );
            let plan = set
                .birthday_plan
                .as_ref()
                .expect("stable random-remote window must carry a birthday plan");
            assert!(plan.stable_side_unique_scatter);
            assert_eq!(plan.selected_candidates, set.candidates.len());
            assert_eq!(plan.selected_birthday_candidates + 1, set.candidates.len());
            assert_eq!(plan.unique_target_ports, expected);
            assert!(plan.generated_candidates > 0);
            let unique_ports = set
                .candidates
                .iter()
                .map(SocketAddr::port)
                .collect::<HashSet<_>>();
            assert_eq!(
                unique_ports.len(),
                expected,
                "the stable window must contain distinct remote ports, not repeated socket fan-out"
            );
            assert!(set.candidates.contains(&observed));
            let connection = manager
                .get_connection(&peer_id)
                .await
                .expect("peer connection");
            assert!(
                set.candidates.iter().all(|endpoint| connection
                    .candidate_source_for_endpoint(*endpoint)
                    != CandidatePairSource::Predicted),
                "a=random predicted speculation must not crowd out the birthday window"
            );
        }
    }
}

#[tokio::test]
async fn stable_random_initial_keeps_ipv6_and_seed_without_public_base() {
    let peer_id = "peer-stable-random-ipv6";
    let manager = PeerManager::new(test_config());
    let (candidates, sources, observed, public_ipv6) =
        predicted_signal("203.0.113.10".parse().unwrap(), 41_000, 24, true, true);
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("stable random-remote IPv6 set");
    assert!(set.candidates.contains(&observed));
    assert!(
        set.candidates.contains(&public_ipv6),
        "public IPv6 host must survive random-remote predicted-window cleanup"
    );
    assert!(set.stable_remote_scatter);
    assert!(set.birthday_plan.is_some());
    assert_eq!(set.candidates.len(), 96);
    let connection = manager.get_connection(peer_id).await.unwrap();
    assert!(set.candidates.iter().all(|endpoint| connection
        .candidate_source_for_endpoint(*endpoint)
        != CandidatePairSource::Predicted));

    // With no valid public base at all, retain one real public predicted seed
    // so the candidate set is not empty; do not keep the whole speculative window.
    let seed_peer = "peer-stable-random-seed";
    let seed_manager = PeerManager::new(test_config());
    let private_host: SocketAddr = "192.168.1.10:41000".parse().unwrap();
    let predicted = (1..=24)
        .map(|offset| SocketAddr::new("203.0.113.10".parse().unwrap(), 41_000 + offset))
        .collect::<Vec<_>>();
    let mut seed_candidates = vec![private_host.to_string()];
    let mut seed_sources = HashMap::from([(private_host.to_string(), "host".to_string())]);
    for endpoint in &predicted {
        seed_candidates.push(endpoint.to_string());
        seed_sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    add_remote(
        &seed_manager,
        seed_peer,
        random_allocation_hint(),
        &seed_candidates,
        &seed_sources,
    )
    .await;
    seed_manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&seed_manager, seed_peer).await;
    let seed_set = seed_manager
        .direct_probe_target_set_for(seed_peer)
        .await
        .expect("seed-only set remains non-empty");
    assert!(seed_set.candidates.contains(&private_host));
    let connection = seed_manager.get_connection(seed_peer).await.unwrap();
    let predicted_count = seed_set
        .candidates
        .iter()
        .filter(|endpoint| {
            connection.candidate_source_for_endpoint(**endpoint) == CandidatePairSource::Predicted
        })
        .count();
    assert_eq!(predicted_count, 1, "retain exactly one public seed");
    assert_eq!(seed_set.candidates.len(), 2);
    assert!(seed_set.birthday_plan.is_none());
    assert!(!seed_set.stable_remote_scatter);
}

#[tokio::test]
async fn dual_symmetric_and_unstructured_models_keep_socket_scaled_budget() {
    let stages = [
        RecoveryStage::Initial,
        RecoveryStage::Predicted,
        RecoveryStage::ScatterSmall,
        RecoveryStage::ScatterExtended,
    ];
    for pool_size in [1usize, 3] {
        for stage in stages {
            // Dual symmetric: local hard + remote hard random. Neither side is
            // the single-socket stable scanner, so every planned candidate is
            // still multiplied by the socket pool.
            let peer_id = format!("peer-dual-hard-{pool_size}-{stage:?}");
            let mut config = test_config();
            config.network.socket_pool_size = pool_size;
            let manager = PeerManager::new(config);
            let (candidates, sources, _observed, _ipv6) =
                predicted_signal("203.0.113.10".parse().unwrap(), 41_000, 96, true, false);
            add_remote(
                &manager,
                &peer_id,
                random_allocation_hint(),
                &candidates,
                &sources,
            )
            .await;
            manager.update_nat_profile(birthday_nat_profile()).await;
            admit_initial(&manager, &peer_id).await;
            advance_to_stage(&manager, &peer_id, stage).await;
            let set = manager
                .direct_probe_target_set_for(&peer_id)
                .await
                .expect("dual symmetric set");
            assert!(
                !set.stable_remote_scatter,
                "dual symmetric cannot use the stable single-socket scan"
            );
            assert!(set
                .birthday_plan
                .as_ref()
                .is_none_or(|plan| !plan.stable_side_unique_scatter));
            assert!(
                set.candidates.len() * pool_size <= stage_budget(stage),
                "pool={pool_size} stage={stage:?}: {} candidates * {pool_size} sockets exceeds physical budget {}",
                set.candidates.len(),
                stage_budget(stage)
            );
            if stage == RecoveryStage::Initial {
                assert!(set.birthday_plan.is_none());
                assert!(!set.remote_scatter_pool);
            }

            // Normal NAT and unknown model: never take the structured-random
            // immediate birthday path and keep socket-scaled budgets.
            for (label, nat_type) in [
                (
                    "normal",
                    "p2v2:m=endpoint_independent;a=stable;d=0;c=70;f=unknown;h=unknown",
                ),
                (
                    "unknown",
                    "p2v2:m=unknown;a=unknown;d=?;c=0;f=unknown;h=unknown",
                ),
            ] {
                let peer_id = format!("peer-{label}-{pool_size}-{stage:?}");
                let mut config = test_config();
                config.network.socket_pool_size = pool_size;
                let manager = PeerManager::new(config);
                let (candidates, sources, _observed, _ipv6) =
                    predicted_signal("203.0.113.10".parse().unwrap(), 41_000, 24, true, false);
                add_remote(&manager, &peer_id, nat_type, &candidates, &sources).await;
                manager
                    .update_nat_profile(stable_side_scatter_profile())
                    .await;
                admit_initial(&manager, &peer_id).await;
                advance_to_stage(&manager, &peer_id, stage).await;
                let set = manager
                    .direct_probe_target_set_for(&peer_id)
                    .await
                    .expect("normal/unknown set");
                assert!(!set.stable_remote_scatter, "{label} stage={stage:?}");
                assert!(
                    set.birthday_plan.as_ref().is_none_or(|plan| {
                        !plan.stable_side_unique_scatter || stage == RecoveryStage::ScatterExtended
                    }),
                    "{label} stage={stage:?}: no immediate random birthday before wide stage"
                );
                assert!(
                    set.candidates.len() * pool_size <= stage_budget(stage),
                    "{label} pool={pool_size} stage={stage:?}: {} candidates * {pool_size} exceeds budget {}",
                    set.candidates.len(),
                    stage_budget(stage)
                );
                if stage == RecoveryStage::Initial {
                    assert!(
                        set.birthday_plan.is_none(),
                        "{label} Initial gained birthday"
                    );
                }
            }
        }
    }
}

#[tokio::test]
async fn stable_scatter_cursor_commit_is_generation_fenced() {
    let peer_id = "peer-stable-random-fence";
    let manager = PeerManager::new(test_config());
    let (candidates, sources, _observed, _ipv6) =
        predicted_signal("203.0.113.10".parse().unwrap(), 41_000, 96, true, false);
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("initial stable scatter set");
    let plan = set
        .birthday_plan
        .as_ref()
        .expect("stable random initial plan");
    manager
        .advance_network_generation("stable scatter generation fence")
        .await;
    assert!(
        !manager
            .commit_birthday_probe_cursor(peer_id, plan, true)
            .await,
        "a superseded network generation must not advance the birthday cursor"
    );
}

#[tokio::test]
async fn stable_random_dual_stack_keeps_ipv4_seed_and_usable_ipv4_scatter() {
    let public_ipv6: SocketAddr = "[2606:4700:4700::1111]:42000".parse().unwrap();
    let public_ipv4: IpAddr = "203.0.113.10".parse().unwrap();

    // Only IPv4 Predicted + a global IPv6 Host: the IPv6 endpoint is not a
    // usable stable birthday base, so it must not suppress the IPv4 seed.
    let peer_id = "peer-dual-stack-ipv4-predicted";
    let manager = PeerManager::new(test_config());
    let mut candidates = vec![public_ipv6.to_string()];
    let mut sources = HashMap::from([(public_ipv6.to_string(), "host".to_string())]);
    for port in 41_001..=41_016 {
        let endpoint = SocketAddr::new(public_ipv4, port);
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("dual-stack IPv4 seed set");
    assert!(set.candidates.contains(&public_ipv6));
    let connection = manager.get_connection(peer_id).await.unwrap();
    let ipv4_seeds = set
        .candidates
        .iter()
        .filter(|endpoint| {
            endpoint.is_ipv4()
                && connection.candidate_source_for_endpoint(**endpoint)
                    == CandidatePairSource::Predicted
        })
        .count();
    assert_eq!(
        ipv4_seeds, 1,
        "IPv6 Host must not suppress the IPv4 fallback seed"
    );
    assert_eq!(set.candidates.len(), 2);
    assert!(set.birthday_plan.is_none());
    assert!(!set.stable_remote_scatter);

    // Multiple public IPv4 Predicted addresses mixed with IPv6: still keep an
    // IPv4 seed instead of losing all IPv4 candidates because IPv6 exists.
    let peer_id = "peer-dual-stack-multi-ipv4";
    let manager = PeerManager::new(test_config());
    let mut candidates = vec![public_ipv6.to_string()];
    let mut sources = HashMap::from([(public_ipv6.to_string(), "host".to_string())]);
    for ip in ["203.0.113.10", "198.51.100.20"] {
        for port in 41_001..=41_016 {
            let endpoint: SocketAddr = format!("{ip}:{port}").parse().unwrap();
            candidates.push(endpoint.to_string());
            sources.insert(endpoint.to_string(), "predicted".to_string());
        }
    }
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("multi-IPv4 dual-stack seed set");
    assert!(set.candidates.contains(&public_ipv6));
    let connection = manager.get_connection(peer_id).await.unwrap();
    let ipv4_seeds = set
        .candidates
        .iter()
        .filter(|endpoint| {
            endpoint.is_ipv4()
                && connection.candidate_source_for_endpoint(**endpoint)
                    == CandidatePairSource::Predicted
        })
        .count();
    assert_eq!(ipv4_seeds, 1);
    assert_eq!(set.candidates.len(), 2);

    // Multiple public IPv4 observed bases plus IPv6 mixed: IPv4 scatter plans
    // both IPv4 bases, predicted speculation is removed, IPv6 stays retained.
    let peer_id = "peer-dual-stack-multi-observed";
    let manager = PeerManager::new(test_config());
    let observed_v4_a: SocketAddr = "203.0.113.10:41000".parse().unwrap();
    let observed_v4_b: SocketAddr = "198.51.100.20:43000".parse().unwrap();
    let mut candidates = vec![
        observed_v4_a.to_string(),
        observed_v4_b.to_string(),
        public_ipv6.to_string(),
    ];
    let mut sources = HashMap::from([
        (observed_v4_a.to_string(), "stun_observed".to_string()),
        (observed_v4_b.to_string(), "stun_observed".to_string()),
        (public_ipv6.to_string(), "host".to_string()),
    ]);
    for port in 41_001..=41_016 {
        let endpoint = SocketAddr::new(public_ipv4, port);
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("multi-observed dual-stack scatter set");
    assert!(set.candidates.contains(&observed_v4_a));
    assert!(set.candidates.contains(&observed_v4_b));
    assert!(set.candidates.contains(&public_ipv6));
    assert!(set.stable_remote_scatter);
    let plan = set
        .birthday_plan
        .as_ref()
        .expect("dual-stack usable IPv4 bases must keep a stable scatter plan");
    assert!(plan.stable_side_unique_scatter);
    assert_eq!(
        plan.public_ips,
        vec![
            "198.51.100.20".parse::<IpAddr>().unwrap(),
            "203.0.113.10".parse::<IpAddr>().unwrap()
        ]
    );
    let connection = manager.get_connection(peer_id).await.unwrap();
    assert!(set.candidates.iter().all(|endpoint| connection
        .candidate_source_for_endpoint(*endpoint)
        != CandidatePairSource::Predicted));

    // IPv6 present-but-unreachable: IPv4 observed base still produces the
    // full IPv4 birthday scatter window; IPv6 Host is retained as a candidate
    // but is not treated as a scatter base.
    let peer_id = "peer-dual-stack-ipv6-unreachable";
    let mut config = test_config();
    config.network.socket_pool_size = 3;
    let manager = PeerManager::new(config);
    let observed: SocketAddr = "203.0.113.10:41000".parse().unwrap();
    let mut candidates = vec![observed.to_string(), public_ipv6.to_string()];
    let mut sources = HashMap::from([
        (observed.to_string(), "stun_observed".to_string()),
        (public_ipv6.to_string(), "host".to_string()),
    ]);
    for port in 41_001..=41_096 {
        let endpoint = SocketAddr::new(public_ipv4, port);
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("unreachable IPv6 dual-stack scatter set");
    assert!(set.candidates.contains(&observed));
    assert!(set.candidates.contains(&public_ipv6));
    assert!(set.stable_remote_scatter);
    let plan = set
        .birthday_plan
        .as_ref()
        .expect("IPv4 base must keep birthday scatter despite IPv6 Host");
    assert!(plan.stable_side_unique_scatter);
    assert_eq!(plan.public_ips, vec![public_ipv4]);
    assert_eq!(set.candidates.len(), 96);
    let connection = manager.get_connection(peer_id).await.unwrap();
    assert!(set.candidates.iter().all(|endpoint| connection
        .candidate_source_for_endpoint(*endpoint)
        != CandidatePairSource::Predicted));
}

#[tokio::test]
async fn stable_random_predicted_filter_bounds_ipv6_seed_and_requires_public_seed() {
    let public_ipv4: IpAddr = "203.0.113.10".parse().unwrap();
    let public_ipv6: SocketAddr = "[2606:4700:4700::1111]:42000".parse().unwrap();

    // Multiple public IPv6 Predicted endpoints must not survive as a whole
    // speculative window: keep only one public IPv6 seed (plus the retained
    // real IPv6 Host), never the full predicted flood.
    let peer_id = "peer-ipv6-predicted-window";
    let mut config = test_config();
    config.network.socket_pool_size = 3;
    let manager = PeerManager::new(config);
    let mut candidates = vec![public_ipv6.to_string()];
    let mut sources = HashMap::from([(public_ipv6.to_string(), "host".to_string())]);
    let ipv6_base: IpAddr = "2606:4700:4700::2222".parse().unwrap();
    for port in 41_001..=41_064 {
        let endpoint = SocketAddr::new(ipv6_base, port);
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("IPv6 predicted window set");
    assert!(set.candidates.contains(&public_ipv6));
    let connection = manager.get_connection(peer_id).await.unwrap();
    let predicted_v6 = set
        .candidates
        .iter()
        .filter(|endpoint| {
            endpoint.is_ipv6()
                && connection.candidate_source_for_endpoint(**endpoint)
                    == CandidatePairSource::Predicted
        })
        .count();
    assert_eq!(
        predicted_v6, 1,
        "multiple IPv6 Predicted endpoints must collapse to one public seed"
    );
    assert_eq!(set.candidates.len(), 2);

    // Private and unspecified Predicted endpoints must never outrank a valid
    // public seed candidate.
    let peer_id = "peer-invalid-predicted-first";
    let manager = PeerManager::new(test_config());
    let private_predicted: SocketAddr = "192.168.1.10:41001".parse().unwrap();
    let unspecified_predicted: SocketAddr = "0.0.0.0:41002".parse().unwrap();
    let public_predicted: SocketAddr = "203.0.113.10:41003".parse().unwrap();
    let candidates = vec![
        private_predicted.to_string(),
        unspecified_predicted.to_string(),
        public_predicted.to_string(),
        public_ipv6.to_string(),
    ];
    let sources = HashMap::from([
        (public_ipv6.to_string(), "host".to_string()),
        (private_predicted.to_string(), "predicted".to_string()),
        (unspecified_predicted.to_string(), "predicted".to_string()),
        (public_predicted.to_string(), "predicted".to_string()),
    ]);
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("invalid predicted boundary set");
    assert!(set.candidates.contains(&public_ipv6));
    assert!(set.candidates.contains(&public_predicted));
    assert!(!set.candidates.contains(&private_predicted));
    assert!(!set.candidates.contains(&unspecified_predicted));
    assert_eq!(set.candidates.len(), 2);

    // Real IPv6 STUN/Signaled candidates remain intact and act as usable
    // scatter bases; they are not discarded by the predicted filter.
    let peer_id = "peer-ipv6-real-base";
    let mut config = test_config();
    config.network.socket_pool_size = 3;
    let manager = PeerManager::new(config);
    let public_ipv6_base: SocketAddr = "[2606:4700:4700::3333]:42001".parse().unwrap();
    let public_ipv4_base: SocketAddr = "203.0.113.10:41000".parse().unwrap();
    let mut candidates = vec![
        public_ipv6.to_string(),
        public_ipv6_base.to_string(),
        public_ipv4_base.to_string(),
    ];
    let mut sources = HashMap::from([
        (public_ipv6.to_string(), "host".to_string()),
        (public_ipv6_base.to_string(), "stun_observed".to_string()),
        (public_ipv4_base.to_string(), "signaled".to_string()),
    ]);
    for port in 41_001..=41_032 {
        let endpoint = SocketAddr::new(public_ipv4, port);
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    add_remote(
        &manager,
        peer_id,
        random_allocation_hint(),
        &candidates,
        &sources,
    )
    .await;
    manager
        .update_nat_profile(stable_side_scatter_profile())
        .await;
    admit_initial(&manager, peer_id).await;
    let set = manager
        .direct_probe_target_set_for(peer_id)
        .await
        .expect("IPv6 real base set");
    assert!(set.candidates.contains(&public_ipv6));
    assert!(set.candidates.contains(&public_ipv6_base));
    assert!(set.candidates.contains(&public_ipv4_base));
    let plan = set
        .birthday_plan
        .as_ref()
        .expect("real IPv6/IPv4 bases must keep stable scatter plan");
    assert!(plan.stable_side_unique_scatter);
    assert!(plan
        .public_ips
        .contains(&"2606:4700:4700::3333".parse().unwrap()));
    assert!(plan.public_ips.contains(&public_ipv4));
    let connection = manager.get_connection(peer_id).await.unwrap();
    assert!(set.candidates.iter().all(|endpoint| connection
        .candidate_source_for_endpoint(*endpoint)
        != CandidatePairSource::Predicted));
}

#[tokio::test]
async fn pre_cap_full_window_without_stable_plan_downgrades_socket_scaled_budget() {
    let stages = [
        RecoveryStage::Initial,
        RecoveryStage::Predicted,
        RecoveryStage::ScatterSmall,
        RecoveryStage::ScatterExtended,
    ];
    for pool_size in [1usize, 3] {
        for stage in stages {
            let peer_id = format!("peer-downgrade-{pool_size}-{stage:?}");
            let mut config = test_config();
            config.network.socket_pool_size = pool_size;
            let manager = PeerManager::new(config);
            let public_ip: IpAddr = "203.0.113.10".parse().unwrap();
            let mut candidates = Vec::new();
            let mut sources = HashMap::new();
            for port in 40_000..=40_191 {
                let endpoint = SocketAddr::new(public_ip, port);
                candidates.push(endpoint.to_string());
                sources.insert(endpoint.to_string(), "host".to_string());
            }
            add_remote(
                &manager,
                &peer_id,
                random_allocation_hint(),
                &candidates,
                &sources,
            )
            .await;
            manager
                .update_nat_profile(stable_side_scatter_profile())
                .await;
            admit_initial(&manager, &peer_id).await;
            advance_to_stage(&manager, &peer_id, stage).await;

            let shape = RecoveryProbeShape {
                socket_count: pool_size,
                remote_port_dependent: true,
                stable_side_unique_scatter: true,
                remote_allocation_random: true,
            };
            assert_eq!(
                recovery_target_cap_for_shape(Some(stage), false, shape),
                Some(stage_budget(stage)),
                "pre-cap must allow the full stage window when a stable sweep is possible"
            );
            let set = manager
                .direct_probe_target_set_for(&peer_id)
                .await
                .expect("host-only downgrade set");
            assert!(
                set.birthday_plan.is_none(),
                "Host-only targets have no usable birthday base and must not fabricate a stable plan"
            );
            assert!(!set.stable_remote_scatter);
            assert_eq!(
                set.candidates.len(),
                stage_budget(stage) / pool_size,
                "post-cap must fall back to the real socket-scaled suite despite pre-cap full window"
            );
            assert!(set.candidates.len() * pool_size <= stage_budget(stage));
            assert_eq!(set.remote_scatter_pool, stage != RecoveryStage::Initial);
            let next = manager
                .direct_probe_target_set_for(&peer_id)
                .await
                .expect("repeat downgraded set");
            assert!(
                next.birthday_plan.is_none(),
                "no birthday plan means there is no cursor window to advance"
            );
            assert_eq!(next.candidates.len(), set.candidates.len());
            assert!(!next.stable_remote_scatter);
        }
    }
}
