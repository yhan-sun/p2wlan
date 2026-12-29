use super::*;

async fn commit_resolved(manager: &PeerManager, endpoints: &[SocketAddr]) -> bool {
    let ticket = manager.begin_resolved_infrastructure_resolution();
    manager
        .commit_resolved_infrastructure_endpoints(ticket, endpoints)
        .await
}

#[tokio::test]
async fn numeric_stun_observer_and_firewall_probe_endpoints_are_not_learned() {
    let mut config = test_config();
    config.network.stun_servers = vec!["203.0.113.10:3478".to_string()];
    config.network.udp_observers = vec!["198.51.100.20:3478".to_string()];
    config.network.traversal.firewall_probe_addresses = vec!["192.0.2.30:53".parse().unwrap()];
    let manager = PeerManager::new(config);
    manager
        .add_peer(&test_peer("peer1", "127.0.0.1:41000".parse().unwrap()))
        .await;

    for reserved in [
        "203.0.113.10:3478".parse::<SocketAddr>().unwrap(),
        "198.51.100.20:3478".parse::<SocketAddr>().unwrap(),
        "192.0.2.30:53".parse::<SocketAddr>().unwrap(),
    ] {
        assert!(manager.is_reserved_infrastructure_endpoint(reserved));
        assert!(
            !manager
                .learn_authenticated_endpoint("peer1", reserved)
                .await,
            "configured infrastructure endpoint {reserved} must never become a peer candidate"
        );
        assert!(
            !manager
                .learn_correlated_probe_endpoint("peer1", reserved)
                .await
        );
        assert_eq!(manager.learn_endpoint_from_addr(reserved).await, None);
    }
}

#[tokio::test]
async fn hostname_stun_and_observer_resolution_publishes_real_coverage() {
    let mut config = test_config();
    config.network.stun_servers = vec!["localhost:3478".to_string()];
    config.network.udp_observers = vec!["198.51.100.20:3478".to_string()];
    let manager = PeerManager::new(config.clone());
    manager
        .add_peer(&test_peer("peer1", "127.0.0.1:41000".parse().unwrap()))
        .await;

    let (resolved, observers) = crate::resolve_stun_and_observer_sources(
        &config.network.stun_servers,
        &config.network.udp_observers,
        Duration::from_millis(500),
    )
    .await
    .expect("localhost STUN and numeric observer must resolve in the test environment");
    assert!(!resolved.is_empty());
    assert!(!observers.is_empty());
    assert!(
        resolved.contains(&"198.51.100.20:3478".parse().unwrap()),
        "combined resolution must include the UDP observer endpoint"
    );
    assert!(
        resolved.iter().any(|endpoint| endpoint.ip().is_loopback()),
        "combined resolution must include the hostname STUN endpoint"
    );
    assert!(commit_resolved(&manager, &resolved).await);

    for endpoint in resolved {
        assert!(manager.is_reserved_infrastructure_endpoint(endpoint));
        assert!(
            !manager
                .learn_authenticated_endpoint("peer1", endpoint)
                .await,
            "resolved infrastructure endpoint {endpoint} must never become a peer candidate"
        );
        assert_eq!(manager.learn_endpoint_from_addr(endpoint).await, None);
    }
}

#[tokio::test]
async fn resolution_captured_before_await_cannot_be_relabeled_after_generation_switch() {
    let manager = PeerManager::new(test_config());
    let resolved: SocketAddr = "203.0.113.7:3478".parse().unwrap();
    let stale_ticket = manager.begin_resolved_infrastructure_resolution();
    let next_generation = manager.advance_network_generation("test handover").await;
    assert!(
        !manager
            .commit_resolved_infrastructure_endpoints(stale_ticket, &[resolved])
            .await
    );
    assert!(
        !manager.is_reserved_infrastructure_endpoint(resolved),
        "old-generation resolution must not be stamped with the new generation"
    );

    let fresh_ticket = manager.begin_resolved_infrastructure_resolution();
    assert!(
        manager
            .commit_resolved_infrastructure_endpoints(fresh_ticket, &[resolved])
            .await
    );
    assert!(manager.is_reserved_infrastructure_endpoint(resolved));
    assert!(manager.has_current_resolved_infrastructure_endpoints(next_generation));

    // A ticket captured before another generation advance stays stale.
    let older_ticket = manager.begin_resolved_infrastructure_resolution();
    let after = manager
        .advance_network_generation("test second handover")
        .await;
    assert!(
        !manager
            .commit_resolved_infrastructure_endpoints(older_ticket, &[resolved])
            .await
    );
    assert!(!manager.is_reserved_infrastructure_endpoint(resolved));
    assert!(!manager.has_current_resolved_infrastructure_endpoints(after));
}

#[tokio::test]
async fn same_generation_out_of_order_resolution_does_not_overwrite_newer_result() {
    let manager = PeerManager::new(test_config());
    let older_endpoint: SocketAddr = "203.0.113.7:3478".parse().unwrap();
    let newer_endpoint: SocketAddr = "203.0.113.8:3478".parse().unwrap();
    let older_ticket = manager.begin_resolved_infrastructure_resolution();
    tokio::task::yield_now().await;
    let newer_ticket = manager.begin_resolved_infrastructure_resolution();
    assert_eq!(newer_ticket.generation, older_ticket.generation);
    assert!(newer_ticket.sequence > older_ticket.sequence);

    assert!(
        manager
            .commit_resolved_infrastructure_endpoints(newer_ticket, &[newer_endpoint])
            .await
    );
    assert!(
        !manager
            .commit_resolved_infrastructure_endpoints(older_ticket, &[older_endpoint])
            .await
    );
    assert!(manager.is_reserved_infrastructure_endpoint(newer_endpoint));
    assert!(
        !manager.is_reserved_infrastructure_endpoint(older_endpoint),
        "slower older resolution must not overwrite a newer committed resolution"
    );
}

#[tokio::test]
async fn resolved_publication_purges_polluted_candidate_and_retires_active_direct_path() {
    let mut config = test_config();
    config.network.stun_servers = vec!["localhost:3478".to_string()];
    let manager = PeerManager::new(config.clone());
    manager
        .add_peer(&test_peer("peer1", "127.0.0.1:41000".parse().unwrap()))
        .await;
    let (resolved, _) = crate::resolve_stun_and_observer_sources(
        &config.network.stun_servers,
        &[],
        Duration::from_millis(500),
    )
    .await
    .expect("localhost STUN must resolve");
    let reserved = resolved[0];
    let legitimate: SocketAddr = "127.0.0.1:42009".parse().unwrap();
    let same_ip_other_port = SocketAddr::new(reserved.ip(), reserved.port().wrapping_add(1).max(1));
    let opaque_candidate = "candidate-without-port".to_string();
    let generation = manager.current_network_generation_sync();
    {
        let mut conns = manager.connections.write().await;
        let conn = conns.get_mut("peer1").unwrap();
        conn.candidates.push(reserved.to_string());
        conn.candidates.push(opaque_candidate.clone());
        conn.candidate_sources
            .insert(reserved.to_string(), CandidatePairSource::Learned);
        conn.endpoint = Some(reserved);
        conn.state = ConnectionState::Direct;
        let mut pair =
            CandidatePair::new_with_source(reserved, generation, CandidatePairSource::Learned);
        pair.state = CandidatePairState::Selected;
        pair.selected_at = Some(std::time::Instant::now());
        conn.candidate_pairs.push(pair);
    }

    assert!(commit_resolved(&manager, &resolved).await);
    {
        let conns = manager.connections.read().await;
        let conn = &conns["peer1"];
        assert_eq!(conn.endpoint, None);
        assert_ne!(
            conn.state,
            ConnectionState::Direct,
            "clearing a reserved active endpoint must retire the Direct path state"
        );
        assert!(!conn.candidates.contains(&reserved.to_string()));
        assert!(conn.candidates.contains(&opaque_candidate));
        assert!(!conn.candidate_sources.contains_key(&reserved.to_string()));
        assert!(!conn
            .candidate_pairs
            .iter()
            .any(|pair| pair.remote_endpoint == reserved));
        assert!(conn
            .selected_direct_endpoint_for_consent(generation)
            .is_none());
        assert!(!conn.has_current_authoritative_direct(generation));
        assert!(conn.reserved_infrastructure_purge_key.is_some());
    }

    assert!(
        manager
            .learn_authenticated_endpoint("peer1", legitimate)
            .await
    );
    {
        let conns = manager.connections.read().await;
        let conn = &conns["peer1"];
        assert_eq!(conn.endpoint, Some(legitimate));
        assert!(conn.candidates.contains(&legitimate.to_string()));
        assert!(conn.candidates.contains(&opaque_candidate));
    }
    assert!(
        manager
            .learn_authenticated_endpoint("peer1", same_ip_other_port)
            .await,
        "only exact infrastructure endpoints are reserved"
    );
}
