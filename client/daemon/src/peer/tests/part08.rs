fn predicted_sources(candidates: &[&str]) -> HashMap<String, CandidatePairSource> {
    candidates
        .iter()
        .map(|candidate| (candidate.to_string(), CandidatePairSource::Predicted))
        .collect()
}

fn install_predicted_candidates(conn: &mut PeerConnection, candidates: &[&str], generation: u64) {
    conn.candidate_sources = predicted_sources(candidates);
    conn.candidates = candidates.iter().map(|c| c.to_string()).collect();
    for (rank, candidate) in candidates.iter().enumerate() {
        let endpoint: SocketAddr = candidate.parse().unwrap();
        let pair = conn.ensure_candidate_pair_with_source(
            endpoint,
            generation,
            CandidatePairSource::Predicted,
        );
        pair.signal_rank = Some(rank as u32);
    }
}

#[test]
fn predicted_candidates_probe_in_signal_rank_order_not_port_order() {
    // The stable side must probe the sender's predicted window in signal
    // order: top-1 (45394) before the successor (45393), even though 45393
    // sorts first numerically.
    let mut conn = PeerConnection::new("peer-b", "10.20.0.2");
    let generation = 0;
    install_predicted_candidates(
        &mut conn,
        &[
            "220.163.6.190:45394",
            "220.163.6.190:45393",
            "220.163.6.190:45395",
        ],
        generation,
    );

    let history = TraversalHistory::default();
    let (endpoints, _plan) = conn.candidate_probe_endpoints(
        generation,
        &history,
        None,
        ProbeTargetMode::Synchronized,
        None,
    );
    assert_eq!(endpoints.len(), 3);
    assert_eq!(
        endpoints[0].port(),
        45394,
        "top-1 must be probed first; got {:?}",
        endpoints
    );
    assert_eq!(endpoints[1].port(), 45393);
    assert_eq!(endpoints[2].port(), 45395);
}

#[test]
fn explicit_predicted_window_defers_birthday_fallback() {
    // With an explicit predicted window that has not failed yet, the stable
    // side must NOT generate a birthday sweep: model + small window first.
    let mut conn = PeerConnection::new("peer-b", "10.20.0.2");
    let generation = 0;
    install_predicted_candidates(
        &mut conn,
        &[
            "220.163.6.190:45393",
            "220.163.6.190:45394",
            "220.163.6.190:45395",
        ],
        generation,
    );
    // The peer also advertised a STUN-observed base, which anchors the
    // birthday sweep once the predicted window fails.
    conn.candidates.push("220.163.6.190:27676".to_string());
    conn.candidate_sources.insert(
        "220.163.6.190:27676".to_string(),
        CandidatePairSource::StunObserved,
    );
    let base: SocketAddr = "220.163.6.190:27676".parse().unwrap();
    conn.ensure_candidate_pair_with_source(base, generation, CandidatePairSource::StunObserved);
    let mut birthday_profile = NatProfile {
        local_addr: "0.0.0.0:0".to_string(),
        observations: Vec::new(),
        udp_blocked: false,
        public_endpoint: Some("203.0.113.10:40000".to_string()),
        public_ip_stable: Some(true),
        public_port_stable: Some(true),
        port_preserved: Some(false),
        port_delta: None,
        likely_symmetric: Some(false),
        mapping_behavior: MappingBehavior::EndpointIndependent,
        filtering_behavior: p2pnet_nat::FilteringBehavior::Unknown,
        hairpin_behavior: p2pnet_nat::HairpinBehavior::Unknown,
        mapping_lifetime: p2pnet_nat::MappingLifetime::Unknown,
        prediction_candidate: false,
        predicted_endpoints: Vec::new(),
        birthday_candidate: true,
        confidence: 90,
    };
    let _ = &mut birthday_profile;

    let history = TraversalHistory::default();
    let (endpoints, plan) = conn.candidate_probe_endpoints(
        generation,
        &history,
        Some(&birthday_profile),
        ProbeTargetMode::Synchronized,
        None,
    );
    assert!(
        plan.is_none(),
        "birthday must be deferred while the predicted window is live"
    );
    // 3 predicted candidates + the STUN-observed base.
    assert_eq!(endpoints.len(), 4);

    // After every predicted candidate has failed, the birthday fallback may
    // engage (local NAT is not hard).
    conn.mark_current_candidate_pairs_failed(
        generation,
        "predicted_window_missed",
        "predicted window missed",
        None,
    );
    let (endpoints, plan) = conn.candidate_probe_endpoints(
        generation,
        &history,
        Some(&birthday_profile),
        ProbeTargetMode::Synchronized,
        None,
    );
    assert!(!endpoints.is_empty());
    assert!(
        plan.is_some(),
        "birthday fallback after predicted window failed"
    );
}

#[test]
fn slow_relay_candidate_is_quarantined_until_a_new_observation() {
    let mut conn = PeerConnection::new("peer-b", "10.20.0.2");
    let generation = 0;
    let slow: SocketAddr = "203.0.113.10:41000".parse().unwrap();
    let fresh: SocketAddr = "203.0.113.10:41001".parse().unwrap();
    conn.candidates = vec![slow.to_string(), fresh.to_string()];
    conn.candidate_sources
        .insert(slow.to_string(), CandidatePairSource::PeerReflexive);
    conn.candidate_sources
        .insert(fresh.to_string(), CandidatePairSource::PeerReflexive);

    conn.ensure_candidate_pair_with_source(slow, generation, CandidatePairSource::PeerReflexive)
        .record_slow_validation(
            Duration::from_millis(700),
            None,
            REASON_DIRECT_SLOW_RELAY_RETAINED,
            "slow but bidirectionally reachable",
        );
    conn.ensure_candidate_pair_with_source(fresh, generation, CandidatePairSource::PeerReflexive);

    assert!(conn.direct_probe_endpoint_quarantined(slow, generation, Instant::now()));
    assert!(!conn.direct_probe_endpoint_quarantined(fresh, generation, Instant::now()));

    let history = TraversalHistory::default();
    let (targets, _plan) = conn.candidate_probe_endpoints(
        generation,
        &history,
        None,
        ProbeTargetMode::Synchronized,
        None,
    );
    assert!(targets.contains(&fresh));
    assert!(
        !targets.contains(&slow),
        "a synchronized window must not retry a recently slow relay candidate"
    );

    let slow_pair = conn
        .candidate_pairs
        .iter_mut()
        .find(|pair| pair.remote_endpoint == slow)
        .unwrap();
    slow_pair.source_observed_at = Some(Instant::now());
    let (targets, _plan) = conn.candidate_probe_endpoints(
        generation,
        &history,
        None,
        ProbeTargetMode::Synchronized,
        None,
    );
    assert!(
        targets.contains(&slow),
        "a refreshed source observation must reopen the candidate immediately"
    );
}

#[test]
fn failure_marking_preserves_advertised_host_source_when_pair_was_pruned() {
    let mut conn = PeerConnection::new("peer-b", "10.20.0.2");
    let generation = 0;
    let host_v6: SocketAddr = "[2001:db8::10]:51820".parse().unwrap();
    conn.candidates = vec![host_v6.to_string()];
    conn.candidate_sources
        .insert(host_v6.to_string(), CandidatePairSource::Host);

    // Simulate a previously pruned Host pair: the signaled candidate and its
    // authoritative source remain registered, but the pair table entry is gone.
    assert!(conn.candidate_pairs.is_empty());
    conn.mark_current_candidate_pairs_failed(
        generation,
        "direct_probe_failed",
        "probe window timed out",
        None,
    );

    let pair = conn
        .candidate_pairs
        .iter()
        .find(|pair| {
            pair.remote_endpoint == host_v6
                && pair.local_generation == generation
                && pair.remote_candidate_epoch == conn.remote_candidate_epoch
        })
        .expect("failure marking must recreate the missing candidate pair");
    assert_eq!(
        pair.source,
        CandidatePairSource::Host,
        "recreating a pruned pair must keep its advertised Host provenance"
    );
}
