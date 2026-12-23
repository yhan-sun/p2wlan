use super::*;

const PRIMARY_IP: &str = "203.0.113.10";
const POOL_IP: &str = "203.0.113.20";

/// Simulate four observers, not four sockets. The first pass is concurrent;
/// the second measures three observers on the same primary socket. The other
/// local socket has a different mapping and only observes two destinations.
async fn gather_with_two_primary_samples(ordered_ports: [Option<u16>; 3]) -> CandidateGatherReport {
    gather_reports([30000, 30001, 30002, 30003], ordered_ports, 1).await
}
async fn gather_reports(
    initial_ports: [u16; 4],
    ordered_ports: [Option<u16>; 3],
    pool_step: u16,
) -> CandidateGatherReport {
    let mut config = Config::generate_default("http://ctrl.test", "default").unwrap();
    config.network.predicted_candidates_enabled = true;
    let transport = UdpTransport::bind_with_interfaces(
        "127.0.0.1:0".parse().unwrap(),
        Arc::new(PeerManager::new(config)),
        None,
        crate::netenv::Ipv6SocketBindPlan::Disabled,
    )
    .await
    .unwrap()
    .with_socket_pool(2)
    .await
    .unwrap();
    let primary = transport.local_addr().unwrap();
    let (tx, _rx) = mpsc::channel(4);
    let reader = tokio::spawn(transport.clone().run_inbound(tx));
    let mut servers = Vec::new();
    let mut workers = Vec::new();
    for (i, initial_port) in initial_ports.into_iter().enumerate() {
        let server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        servers.push(server.local_addr().unwrap());
        workers.push(tokio::spawn(async move {
            let mut buf = [0; 1024];
            let mut primary_count = 0;
            loop {
                let (n, src) = server.recv_from(&mut buf).await.unwrap();
                let request = StunMessage::decode(&buf[..n]).unwrap();
                let (ip, port) = if src == primary {
                    primary_count += 1;
                    if primary_count == 1 {
                        (PRIMARY_IP, initial_port)
                    } else if let Some(port) = ordered_ports.get(i).copied().flatten() {
                        (PRIMARY_IP, port)
                    } else {
                        continue;
                    }
                } else {
                    (POOL_IP, 41000 + pool_step * i as u16)
                };
                let mut response =
                    StunMessage::with_transaction_id(BINDING_RESPONSE, request.transaction_id);
                response.add_attribute(StunAttribute::XorMappedAddress(
                    format!("{ip}:{port}").parse().unwrap(),
                ));
                server.send_to(&response.encode(), src).await.unwrap();
            }
        }));
    }
    let report = transport
        .gather_candidate_report_live_parallel_full(servers, Duration::from_secs(1))
        .await
        .unwrap();
    reader.abort();
    for worker in workers {
        worker.abort();
    }
    report
}

fn source_at(
    report: &CandidateGatherReport,
    ip: &str,
    port: u16,
) -> Option<p2pnet_nat::CandidateSource> {
    let address = format!("{ip}:{port}");
    report
        .candidates
        .iter()
        .find(|c| c.endpoint.to_string() == address)
        .map(|c| c.source)
}

fn primary_predictions(report: &CandidateGatherReport) -> Vec<String> {
    report
        .candidates
        .iter()
        .filter(|c| {
            c.source == p2pnet_nat::CandidateSource::Predicted && c.endpoint.ip == PRIMARY_IP
        })
        .map(|c| c.endpoint.to_string())
        .collect()
}

#[tokio::test]
async fn ordered_gather_retracts_refuted_primary_guesses_but_not_another_sockets() {
    use p2pnet_nat::CandidateSource::*;
    let report = gather_with_two_primary_samples([Some(30004), Some(30700), Some(30200)]).await;
    assert_eq!(report.nat_profile.observations.len(), 3);
    assert!(!report.nat_profile.prediction_candidate);
    let stale = primary_predictions(&report);
    assert_eq!(
        (stale.len(), source_at(&report, PRIMARY_IP, 30004)),
        (0, Some(StunObserved)),
        "ordered measurements supersede mistaken guesses, including overlapping real observations"
    );
    assert_eq!(
        source_at(&report, PRIMARY_IP, 30003),
        Some(StunObserved),
        "fourth real observer wasn't re-queried"
    );
    assert_eq!(source_at(&report, POOL_IP, 41000), Some(StunObserved));
    assert_eq!(source_at(&report, POOL_IP, 41002), Some(Predicted));
}

#[tokio::test]
async fn ordered_gather_publishes_only_current_primary_model_after_a_changed_step() {
    use p2pnet_nat::CandidateSource::*;
    let report = gather_with_two_primary_samples([Some(31000), Some(31002), Some(31004)]).await;
    assert!(report.nat_profile.prediction_candidate);
    let mut expected = report.nat_profile.predicted_endpoints.clone();
    expected.sort();
    let mut actual = primary_predictions(&report);
    actual.sort();
    assert_eq!(actual, expected);
    assert_eq!(source_at(&report, PRIMARY_IP, 31006), Some(Predicted));
    assert_eq!(source_at(&report, PRIMARY_IP, 30004), None);
    assert_eq!(source_at(&report, POOL_IP, 41002), Some(Predicted));
}

#[tokio::test]
async fn ordered_gather_keeps_bounded_coarse_hint_when_ordered_refresh_is_incomplete() {
    use p2pnet_nat::CandidateSource::*;
    let report = gather_with_two_primary_samples([Some(31000), None, Some(31004)]).await;
    assert_eq!(report.nat_profile.observations.len(), 4);
    assert_eq!(source_at(&report, PRIMARY_IP, 30004), Some(Predicted));
    assert_eq!(source_at(&report, POOL_IP, 41002), Some(Predicted));
}

#[tokio::test]
async fn ordered_gather_wire_can_vary_with_independent_pool_while_primary_stays_unpredictable() {
    let samples = [30000, 30003, 29999, 30001];
    let mut wire_counts = Vec::new();
    for step in [2, 19, 2] {
        let report = gather_reports(samples, [Some(30200), Some(30199), Some(30201)], step).await;
        assert!(!report.nat_profile.prediction_candidate);
        assert!(primary_predictions(&report).is_empty());
        let (mut candidates, mut sources) = crate::candidate_endpoints_from_report(&report);
        crate::prepare_signal_candidates_and_network_identity(
            &[],
            &HashMap::new(),
            &mut candidates,
            &mut sources,
        );
        wire_counts.push(candidates.len());
    }
    assert_eq!(wire_counts[0], crate::MAX_SIGNAL_CANDIDATES);
    assert!(wire_counts[1] < 16);
    assert_eq!(wire_counts[2], wire_counts[0]);
}
