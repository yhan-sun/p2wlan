#[tokio::test]
async fn remote_use_candidate_check_stays_background_until_encrypted_confirmation() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "8.8.8.8:12293".parse().unwrap();
    let local: SocketAddr = "192.168.1.10:51820".parse().unwrap();

    manager.add_peer(&test_peer("peer1", remote)).await;
    manager
        .record_direct_probe_success_with_local_endpoint("peer1", remote, Some(local))
        .await;

    let before_nomination = manager.select_path_for_data("peer1", true, true).await;
    assert_eq!(before_nomination.path, Some(NetworkPath::Relay));
    assert_eq!(
        before_nomination.reason_code,
        REASON_PATH_DIRECT_NOT_CONFIRMED
    );

    assert!(
        manager
            .record_direct_nomination_check_with_local_endpoint("peer1", remote, Some(local))
            .await
    );

    let trial = manager.select_path_for_data("peer1", true, true).await;
    assert_eq!(trial.path, Some(NetworkPath::Relay));
    assert_eq!(trial.reason_code, REASON_PATH_DIRECT_NOT_CONFIRMED);
    assert!(!trial.direct_confirmed);
    assert!(!trial.relay_hedged);

    let diagnostics = manager.diagnostics().await;
    let pair = diagnostics[0]
        .candidate_pairs
        .iter()
        .find(|pair| pair.remote_endpoint == remote.to_string())
        .unwrap();
    assert_eq!(pair.pair_state, CandidatePairState::Probing);
    assert!(pair.nominated);
    assert!(!pair.selected);
    assert_eq!(pair.local_endpoint.as_deref(), Some("192.168.1.10:51820"));
}

#[tokio::test]
async fn selected_pair_stays_selected_when_probe_ack_refreshes_it() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "8.8.8.8:12293".parse().unwrap();
    let local: SocketAddr = "192.168.1.10:51820".parse().unwrap();

    manager.add_peer(&test_peer("peer1", remote)).await;
    manager
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer1",
            remote,
            Some(Duration::from_millis(18)),
            Some(local),
        )
        .await;
    manager
        .record_direct_success_with_local_endpoint("peer1", Some(remote), Some(local))
        .await;
    manager
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer1",
            remote,
            Some(Duration::from_millis(16)),
            Some(local),
        )
        .await;

    let conn = manager.get_connection("peer1").await.unwrap();
    let pair = conn
        .candidate_pairs
        .iter()
        .find(|pair| pair.remote_endpoint == remote)
        .unwrap();
    assert_eq!(pair.state, CandidatePairState::Selected);
    assert!(pair.nominated);
    assert!(pair.selected_at.is_some());
    assert_eq!(pair.rtt_ms, Some(16));
}

#[tokio::test]
async fn diagnostics_does_not_report_overlay_endpoint_as_active_direct() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "10.20.0.5:51820".parse().unwrap();
    let local: SocketAddr = "192.168.1.10:51820".parse().unwrap();

    manager.add_peer(&test_peer("peer1", remote)).await;
    manager
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer1",
            remote,
            Some(Duration::from_millis(3)),
            Some(local),
        )
        .await;
    manager
        .record_direct_success_with_local_endpoint("peer1", Some(remote), Some(local))
        .await;

    let diagnostics = manager
        .diagnostics_with_path_selection(true, false, Duration::from_secs(5), Some(local))
        .await;
    let peer = &diagnostics[0];

    assert_eq!(peer.active_path, None);
    assert_eq!(peer.direct_type, DirectPathType::Probing);
    assert!(!peer.is_public_udp_direct);
    assert!(!peer.is_overlay_direct);
    assert!(!peer.is_relay);
    assert_eq!(peer.warning, None);
    assert_eq!(
        peer.selected_pair.as_ref().unwrap().direct_type,
        DirectPathType::Probing
    );
}

#[test]
fn shared_cgn_and_ula_endpoints_are_overlay_direct() {
    for endpoint in ["100.64.0.10:63169", "[fd7a:115c:a1e0::b936:4102]:63167"] {
        let endpoint: SocketAddr = endpoint.parse().unwrap();
        assert!(is_overlay_endpoint(endpoint));
        assert_eq!(
            classify_confirmed_direct_endpoint_with_on_link_host(
                endpoint,
                CandidatePairSource::Host,
                false,
            ),
            DirectPathType::Overlay
        );
    }

    let lan: SocketAddr = "192.168.2.11:56250".parse().unwrap();
    assert!(!is_overlay_endpoint(lan));
    assert_eq!(
        classify_confirmed_direct_endpoint_with_on_link_host(lan, CandidatePairSource::Host, true),
        DirectPathType::Lan
    );
}

#[tokio::test]
async fn on_link_host_can_use_project_overlay_range_without_being_misclassified() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "10.20.0.13:56251".parse().unwrap();
    manager.add_peer(&test_peer("peer1", remote)).await;
    manager
        .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
            "10.20.0.2".parse().unwrap(),
            24,
        )])
        .await;
    manager
        .add_candidates_with_sources(
            "peer1",
            &[remote.to_string()],
            &HashMap::from([(remote.to_string(), "host".to_string())]),
        )
        .await;
    manager.record_direct_success("peer1", Some(remote)).await;

    assert_eq!(
        manager.direct_endpoint_for_send("peer1").await,
        Some(remote)
    );
    let peer = manager.diagnostics().await.pop().unwrap();
    assert_eq!(peer.active_path, Some(NetworkPath::Direct));
    assert_eq!(peer.direct_type, DirectPathType::Lan);
    assert!(!peer.is_overlay_direct);
}

#[tokio::test]
async fn validated_on_link_overlay_host_replaces_slow_public_direct() {
    let manager = PeerManager::new(test_config());
    let public: SocketAddr = "8.8.8.8:51857".parse().unwrap();
    let host: SocketAddr = "10.20.0.13:56252".parse().unwrap();
    manager.add_peer(&test_peer("peer1", public)).await;
    manager
        .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
            "10.20.0.2".parse().unwrap(),
            24,
        )])
        .await;
    manager
        .add_candidates_with_sources(
            "peer1",
            &[public.to_string(), host.to_string()],
            &HashMap::from([
                (public.to_string(), "stun_observed".to_string()),
                (host.to_string(), "host".to_string()),
            ]),
        )
        .await;
    let epoch_gate = manager.network_epoch_gate();
    let epoch_guard = epoch_gate.lock().await;
    let generation = manager.current_network_generation_sync();
    assert!(
        manager
            .record_direct_success_for_generation_with_local_endpoint_and_latency_in_epoch(
                &epoch_guard,
                "peer1",
                Some(public),
                generation,
                None,
                Some(Duration::from_millis(100)),
            )
            .await
    );
    assert!(
        manager
            .record_direct_success_for_generation_with_local_endpoint_and_latency_in_epoch(
                &epoch_guard,
                "peer1",
                Some(host),
                generation,
                None,
                Some(Duration::from_millis(2)),
            )
            .await
    );
    drop(epoch_guard);

    assert_eq!(manager.direct_endpoint_for_send("peer1").await, Some(host));
    let peer = manager.diagnostics().await.pop().unwrap();
    assert_eq!(peer.direct_type, DirectPathType::Lan);
    assert_eq!(
        peer.current_direct_pair.unwrap().remote_endpoint,
        host.to_string()
    );
}

#[tokio::test]
async fn diagnostics_classifies_lan_direct_for_private_remote_endpoint() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "192.168.2.11:56250".parse().unwrap();
    let local: SocketAddr = "192.168.2.14:59435".parse().unwrap();

    manager.add_peer(&test_peer("peer1", remote)).await;
    manager
        .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
            "192.168.2.14".parse().unwrap(),
            24,
        )])
        .await;
    manager
        .add_candidates_with_sources(
            "peer1",
            &[remote.to_string()],
            &HashMap::from([(remote.to_string(), "host".to_string())]),
        )
        .await;
    manager
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer1",
            remote,
            Some(Duration::from_millis(7)),
            Some(local),
        )
        .await;
    manager
        .record_direct_success_with_local_endpoint("peer1", Some(remote), Some(local))
        .await;

    let diagnostics = manager
        .diagnostics_with_path_selection(true, false, Duration::from_secs(5), Some(local))
        .await;
    let peer = &diagnostics[0];

    assert_eq!(peer.active_path, Some(NetworkPath::Direct));
    assert_eq!(peer.direct_type, DirectPathType::Lan);
    assert!(!peer.is_public_udp_direct);
    assert!(!peer.is_overlay_direct);
    assert!(!peer.is_relay);
    assert_eq!(
        peer.selected_pair.as_ref().unwrap().direct_type,
        DirectPathType::Lan
    );
}

#[tokio::test]
async fn off_link_private_host_is_not_reported_as_lan_or_fast_lane() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "192.168.50.20:56250".parse().unwrap();
    manager.add_peer(&test_peer("peer1", remote)).await;
    manager
        .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
            "192.168.2.14".parse().unwrap(),
            24,
        )])
        .await;
    manager
        .add_candidates_with_sources(
            "peer1",
            &[remote.to_string()],
            &HashMap::from([(remote.to_string(), "host".to_string())]),
        )
        .await;
    manager
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer1",
            remote,
            Some(Duration::from_millis(7)),
            Some("192.168.2.14:59435".parse().unwrap()),
        )
        .await;
    manager
        .record_direct_success_with_local_endpoint(
            "peer1",
            Some(remote),
            Some("192.168.2.14:59435".parse().unwrap()),
        )
        .await;

    let peer = manager.diagnostics().await.pop().unwrap();
    assert_eq!(peer.direct_type, DirectPathType::Unknown);
    assert!(!peer.is_overlay_direct);

    let conn = manager.get_connection("peer1").await.unwrap();
    assert!(!conn.preferred_fast_candidates(&[remote]).contains(&remote));
}

#[tokio::test]
async fn off_link_private_candidate_does_not_suppress_public_udp_candidate() {
    let manager = PeerManager::new(test_config());
    let private_endpoint: SocketAddr = "192.168.50.20:56250".parse().unwrap();
    let public_endpoint: SocketAddr = "198.51.100.20:56250".parse().unwrap();

    manager
        .add_peer(&test_peer("peer1", private_endpoint))
        .await;
    manager
        .set_local_interface_networks(vec![p2pnet_nat::LocalNetwork::new(
            "192.168.1.10".parse().unwrap(),
            24,
        )])
        .await;
    let candidates = [private_endpoint.to_string(), public_endpoint.to_string()];
    let sources = HashMap::from([
        (private_endpoint.to_string(), "host".to_string()),
        (public_endpoint.to_string(), "peer_reflexive".to_string()),
    ]);
    manager
        .add_candidates_with_sources("peer1", &candidates, &sources)
        .await;

    assert!(
        manager
            .should_replace_direct_validation_target("peer1", private_endpoint, public_endpoint)
            .await
    );
    assert!(
        !manager
            .should_replace_direct_validation_target("peer1", public_endpoint, private_endpoint)
            .await
    );

    // A usable public peer-reflexive endpoint remains eligible for and able
    // to win Direct validation; the off-link RFC1918 address is not allowed
    // to monopolize the candidate window merely because it is private.
    manager
        .record_direct_probe_success_with_latency(
            "peer1",
            public_endpoint,
            Some(Duration::from_millis(32)),
        )
        .await;
    manager
        .record_direct_success("peer1", Some(public_endpoint))
        .await;

    assert!(manager.is_direct("peer1").await);
    assert_eq!(
        manager.direct_endpoint_for_send("peer1").await,
        Some(public_endpoint)
    );
}

#[tokio::test]
async fn diagnostics_classifies_relay_without_reporting_direct() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "8.8.4.4:40000".parse().unwrap();
    manager.add_peer(&test_peer("peer1", remote)).await;
    manager.set_relay("peer1", "relay.test:443").await;
    let generation = manager.current_network_generation().await;
    assert!(
        manager
            .confirm_relay_peer("peer1", "relay.test:443", generation)
            .await
    );

    let diagnostics = manager
        .diagnostics_with_path_selection(true, true, Duration::from_secs(5), None)
        .await;
    let peer = &diagnostics[0];

    assert_eq!(peer.active_path, Some(NetworkPath::Relay));
    assert_eq!(peer.direct_type, DirectPathType::Relay);
    assert!(peer.is_relay);
    assert!(!peer.is_public_udp_direct);
    assert!(!peer.is_overlay_direct);
}

#[test]
fn selected_candidate_pair_local_endpoint_survives_late_probe_updates() {
    let remote: SocketAddr = "198.51.100.1:17048".parse().unwrap();
    let committed_local: SocketAddr = "0.0.0.0:61830".parse().unwrap();
    let alternate_local: SocketAddr = "0.0.0.0:56719".parse().unwrap();
    let mut pair = CandidatePair::new_with_source(remote, 0, CandidatePairSource::PeerReflexive);

    pair.record_success(Some(Duration::from_millis(5)), true, Some(committed_local));
    assert_eq!(pair.state, CandidatePairState::Selected);
    assert_eq!(pair.local_endpoint, Some(committed_local));

    // A late matched punch ACK from an alternate local socket must not
    // rewrite the committed Selected pair's return identity. Only the
    // authoritative encrypted Direct commit may replace a Selected local.
    pair.record_probing(Some(alternate_local));
    assert_eq!(pair.local_endpoint, Some(committed_local));
    pair.record_success(Some(Duration::from_millis(5)), false, Some(alternate_local));
    assert_eq!(pair.state, CandidatePairState::Selected);
    assert_eq!(pair.local_endpoint, Some(committed_local));
    assert!(!pair.nominate(Some(alternate_local)));
    assert_eq!(pair.local_endpoint, Some(committed_local));
}

#[test]
fn probing_candidate_pair_can_learn_local_endpoint_and_selected_commit_can_replace_it() {
    let remote: SocketAddr = "198.51.100.1:17048".parse().unwrap();
    let first_local: SocketAddr = "0.0.0.0:61830".parse().unwrap();
    let next_local: SocketAddr = "0.0.0.0:56719".parse().unwrap();
    let mut pair = CandidatePair::new_with_source(remote, 0, CandidatePairSource::PeerReflexive);

    pair.record_probing(Some(first_local));
    assert_eq!(pair.local_endpoint, Some(first_local));
    pair.record_success(Some(Duration::from_millis(5)), true, Some(first_local));

    // Authoritative encrypted confirmation is allowed to replace the
    // selected pair's local endpoint together with its Direct commit.
    pair.record_authoritative_success(Duration::from_millis(7), true, Some(next_local));
    assert_eq!(pair.state, CandidatePairState::Selected);
    assert_eq!(pair.local_endpoint, Some(next_local));
}

#[tokio::test]
async fn selected_peer_reflexive_pair_is_reported_first() {
    let manager = PeerManager::new(test_config());
    let signaled: SocketAddr = "8.8.4.4:40000".parse().unwrap();
    let peer_reflexive: SocketAddr = "1.1.1.1:41000".parse().unwrap();
    let local: SocketAddr = "192.168.1.10:51820".parse().unwrap();
    manager.add_peer(&test_peer("peer1", signaled)).await;

    {
        let mut conns = manager.connections.write().await;
        let conn = conns.get_mut("peer1").unwrap();
        conn.ensure_candidate_pair_with_source(signaled, 0, CandidatePairSource::StunObserved)
            .record_success(Some(Duration::from_millis(30)), true, Some(local));
        conn.ensure_candidate_pair_with_source(
            peer_reflexive,
            0,
            CandidatePairSource::PeerReflexive,
        )
        .record_success(Some(Duration::from_millis(24)), true, Some(local));
        conn.endpoint = Some(peer_reflexive);
        conn.direct_generation = 0;
        conn.direct_health
            .record_success_with_latency(Duration::from_millis(24));
        conn.transition(ConnectionState::Direct);
    }

    let diagnostics = manager.diagnostics().await;
    let selected = diagnostics[0].selected_pair.as_ref().unwrap();

    assert_eq!(selected.remote_endpoint, "1.1.1.1:41000");
    assert_eq!(
        selected.remote_candidate_type,
        CandidatePairSource::PeerReflexive
    );
    assert_eq!(selected.pair_state, CandidatePairState::Selected);
}

#[tokio::test]
async fn newer_encrypted_confirmation_is_the_only_selected_pair() {
    let manager = PeerManager::new(test_config());
    let first: SocketAddr = "1.1.1.1:41000".parse().unwrap();
    let second: SocketAddr = "1.1.1.1:41017".parse().unwrap();
    let local: SocketAddr = "192.168.1.10:51820".parse().unwrap();

    manager.add_peer(&test_peer("peer1", first)).await;
    manager
        .add_candidates_with_sources(
            "peer1",
            &[first.to_string(), second.to_string()],
            &HashMap::from([
                (first.to_string(), "peer_reflexive".to_string()),
                (second.to_string(), "peer_reflexive".to_string()),
            ]),
        )
        .await;
    manager
        .record_direct_success_with_local_endpoint("peer1", Some(first), Some(local))
        .await;
    manager
        .record_direct_success_with_local_endpoint("peer1", Some(second), Some(local))
        .await;

    let conn = manager.get_connection("peer1").await.unwrap();
    let first_pair = conn
        .candidate_pairs
        .iter()
        .find(|pair| pair.remote_endpoint == first)
        .unwrap();
    let second_pair = conn
        .candidate_pairs
        .iter()
        .find(|pair| pair.remote_endpoint == second)
        .unwrap();
    assert_eq!(first_pair.state, CandidatePairState::Succeeded);
    assert!(!first_pair.nominated);
    assert!(first_pair.nominated_at.is_none());
    assert!(first_pair.selected_at.is_none());
    assert_eq!(second_pair.state, CandidatePairState::Selected);
    assert!(second_pair.nominated);
    assert!(second_pair.selected_at.is_some());

    let diagnostics = manager
        .diagnostics_with_path_selection(true, true, Duration::from_secs(5), Some(local))
        .await;
    let peer = &diagnostics[0];
    assert_eq!(peer.active_path, Some(NetworkPath::Direct));
    assert_eq!(peer.direct_type, DirectPathType::PeerReflexive);
    assert_eq!(peer.consent_endpoint.as_deref(), Some("1.1.1.1:41017"));
    assert_eq!(
        peer.selected_pair.as_ref().unwrap().remote_endpoint,
        "1.1.1.1:41017"
    );
    assert_eq!(
        peer.selected_pair.as_ref().unwrap().direct_type,
        DirectPathType::PeerReflexive
    );
    assert_eq!(
        peer.candidate_pairs
            .iter()
            .filter(|pair| pair.pair_state == CandidatePairState::Selected)
            .count(),
        1
    );
}

#[tokio::test]
async fn diagnostics_json_contains_direct_candidate_pair_fields() {
    let manager = PeerManager::new(test_config());
    let remote: SocketAddr = "8.8.8.8:12293".parse().unwrap();
    let local: SocketAddr = "192.168.1.10:51820".parse().unwrap();

    manager.add_peer(&test_peer("peer1", remote)).await;
    manager
        .add_candidates_with_sources(
            "peer1",
            &[remote.to_string()],
            &HashMap::from([(remote.to_string(), "peer_reflexive".to_string())]),
        )
        .await;
    manager
        .record_direct_probe_success_with_latency_and_local_endpoint(
            "peer1",
            remote,
            Some(Duration::from_millis(18)),
            Some(local),
        )
        .await;
    manager
        .record_direct_success_with_local_endpoint("peer1", Some(remote), Some(local))
        .await;

    let diagnostics = manager
        .diagnostics_with_path_selection(true, false, Duration::from_secs(5), Some(local))
        .await;
    let json = serde_json::to_value(&diagnostics[0]).unwrap();
    let pair = &json["selected_pair"];

    assert_eq!(json["active_path"], "direct");
    assert_eq!(json["direct_type"], "peer_reflexive");
    assert_eq!(json["consent_endpoint"], "8.8.8.8:12293");
    // A peer-reflexive pair over a real public endpoint is public UDP direct.
    assert_eq!(json["is_public_udp_direct"], true);
    assert_eq!(json["is_peer_reflexive_direct"], true);
    assert_eq!(json["public_mapping_stable"], false);
    assert_eq!(json["is_overlay_direct"], false);
    assert_eq!(json["is_relay"], false);
    assert!(json["warning"].is_null());
    assert_eq!(pair["local_endpoint"], "192.168.1.10:51820");
    assert_eq!(pair["remote_endpoint"], "8.8.8.8:12293");
    assert_eq!(pair["local_candidate_type"], "host");
    assert_eq!(pair["remote_candidate_type"], "peer_reflexive");
    assert_eq!(pair["remote_source"], "peer_reflexive");
    assert_eq!(pair["pair_state"], "selected");
    assert_eq!(pair["direct_type"], "peer_reflexive");
    assert_eq!(pair["is_public_udp_direct"], true);
    assert_eq!(pair["is_peer_reflexive_direct"], true);
    assert_eq!(pair["public_mapping_stable"], false);
    assert!(pair["warning"].is_null());
    assert_eq!(pair["nominated"], true);
    assert_eq!(pair["selected"], true);
    assert_eq!(pair["probe_due"], true);
    assert!(pair["probe_retry_after_ms"].is_null());
    assert!(pair["probe_retry_remaining_ms"].is_null());
    assert_eq!(pair["rtt_ms"], 18);
    assert!(pair.get("last_success_age_ms").is_some());
    assert!(pair.get("last_probe_age_ms").is_some());
    assert!(pair.get("failure_count").is_some());
    assert!(pair.get("last_error").is_some());
}
