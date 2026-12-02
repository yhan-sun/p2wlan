/// Gather ICE candidates for the given socket.
///
/// This function:
/// 1. Enumerates local interfaces → host candidates
/// 2. Queries STUN servers → server-reflexive candidates
/// 3. Sorts candidates by priority (highest first)
pub async fn gather_candidates(
    socket: &UdpSocket,
    config: &IceConfig,
) -> Result<Vec<IceCandidate>> {
    Ok(gather_candidate_report(socket, config).await?.candidates)
}

fn build_host_candidates(
    local_addr: SocketAddr,
    outbound_interface: Option<&str>,
    log_debug: bool,
) -> Vec<IceCandidate> {
    let mut candidates = Vec::new();
    for ip in host_addresses_for_bind_on_interface(local_addr, outbound_interface) {
        let candidate = IceCandidate {
            candidate_type: CandidateType::Host,
            endpoint: crate::Endpoint::new(&ip.to_string(), local_addr.port()),
            priority: compute_priority(CandidateType::Host),
            source: crate::CandidateSource::Host,
        };
        if log_debug {
            debug!("Host candidate: {}", candidate.endpoint.to_string());
        }
        candidates.push(candidate);
    }
    candidates
}

/// Gather ICE candidates and a behavioral NAT profile for the given socket.
pub async fn gather_candidate_report(
    socket: &UdpSocket,
    config: &IceConfig,
) -> Result<CandidateGatherReport> {
    gather_candidate_report_on_interface(socket, config, None).await
}

/// Gather ICE candidates and a behavioral NAT profile for a socket pinned to
/// `outbound_interface`, scoping wildcard host candidates to that interface.
pub async fn gather_candidate_report_on_interface(
    socket: &UdpSocket,
    config: &IceConfig,
    outbound_interface: Option<&str>,
) -> Result<CandidateGatherReport> {
    let local_addr = socket.local_addr()?;
    let mut candidates = Vec::new();
    let mut observations = Vec::new();

    // 1. Host candidates
    if config.gather_host {
        candidates.extend(build_host_candidates(local_addr, outbound_interface, true));
    }

    // 2. Server-reflexive candidates
    if config.gather_srflx && !config.stun_servers.is_empty() {
        let stun_client = StunClient::with_timeout(config.stun_timeout);

        let mut queried = std::collections::HashSet::new();
        for &server in &config.stun_servers {
            if !queried.insert(server) {
                continue;
            }
            if server.is_ipv4() != local_addr.is_ipv4() {
                debug!(
                    "Skipping STUN server {} because it does not match local socket family {}",
                    server, local_addr
                );
                continue;
            }
            let started = Instant::now();
            match stun_client.binding_request(socket, server).await {
                Ok(response) => {
                    let rtt_ms = duration_millis(started.elapsed());
                    let reflexive = response
                        .reflexive_address
                        .filter(|address| address.is_ipv4() == local_addr.ip().is_ipv4());
                    observations.push(StunObservation::reply(
                        server,
                        response.reflexive_address,
                        started.elapsed(),
                    ));

                    if let Some(reflexive) = reflexive {
                        let candidate = IceCandidate {
                            candidate_type: CandidateType::ServerReflexive,
                            endpoint: crate::Endpoint::new(
                                &reflexive.ip().to_string(),
                                reflexive.port(),
                            ),
                            priority: compute_priority(CandidateType::ServerReflexive),
                            source: crate::CandidateSource::StunObserved,
                        };
                        debug!(
                            "Server-reflexive candidate: {} (via {}, rtt={}ms)",
                            candidate.endpoint.to_string(),
                            server,
                            rtt_ms
                        );
                        candidates.push(candidate);
                    } else {
                        debug!("STUN query to {} returned no reflexive address", server);
                    }
                }
                Err(e) => {
                    observations.push(StunObservation::failed(server, (&e).into(), e.to_string()));
                    debug!("STUN query to {} failed: {}", server, e);
                }
            }
        }
    }

    let mut nat_profile = build_nat_profile(local_addr, observations);
    add_predicted_reflexive_candidates(&mut candidates, &nat_profile);
    apply_active_behavior_probes(socket, config, &mut nat_profile).await;

    // 3. Sort by priority (highest first)
    candidates.sort_by_key(|candidate| std::cmp::Reverse(candidate.priority));

    // Deduplicate by (type, endpoint) — same address with different types is valid
    let mut seen = std::collections::HashSet::new();
    candidates.retain(|c| seen.insert((c.candidate_type, c.endpoint.to_string())));

    info!(
        "Gathered {} ICE candidates (STUN success {}/{}, mapping={:?}, filtering={:?}, hairpin={:?}, lifetime={:?}, predicted={})",
        candidates.len(),
        nat_profile
            .observations
            .iter()
            .filter(|observation| observation.mapped_address.is_some())
            .count(),
        nat_profile.observations.len(),
        nat_profile.mapping_behavior,
        nat_profile.filtering_behavior,
        nat_profile.hairpin_behavior,
        nat_profile.mapping_lifetime,
        nat_profile.predicted_endpoints.len()
    );
    Ok(CandidateGatherReport {
        candidates,
        nat_profile,
    })
}

/// Build a candidate report from STUN observations already collected by an
/// external socket dispatcher. This is used when a live UDP data socket has a
/// single receive owner and STUN responses cannot safely call `recv_from`
/// independently.
pub fn candidate_report_from_observations(
    local_addr: SocketAddr,
    gather_host: bool,
    observations: Vec<StunObservation>,
) -> CandidateGatherReport {
    candidate_report_from_observations_for_interface(local_addr, gather_host, None, observations)
}

/// Build a candidate report from STUN observations already collected by an
/// external socket dispatcher, scoping wildcard host candidates to
/// `outbound_interface` when pinned.
pub fn candidate_report_from_observations_for_interface(
    local_addr: SocketAddr,
    gather_host: bool,
    outbound_interface: Option<&str>,
    observations: Vec<StunObservation>,
) -> CandidateGatherReport {
    let socket_is_ipv4 = local_addr.ip().is_ipv4();
    let observations = observations
        .into_iter()
        .map(|mut observation| {
            let wrong_family = observation
                .mapped_address
                .as_deref()
                .and_then(|endpoint| endpoint.parse::<SocketAddr>().ok())
                .is_some_and(|address| address.is_ipv4() != socket_is_ipv4);
            if wrong_family {
                observation.mapped_address = None;
                observation.failure_kind = Some(StunFailureKind::WrongAddressFamily);
                observation.error = Some("STUN mapping address family did not match socket".into());
            }
            observation
        })
        .collect::<Vec<_>>();
    let mut candidates = Vec::new();
    if gather_host {
        candidates.extend(build_host_candidates(local_addr, outbound_interface, false));
    }
    for observation in &observations {
        let Some(reflexive) = observation
            .mapped_address
            .as_deref()
            .and_then(|endpoint| endpoint.parse::<SocketAddr>().ok())
            .filter(|address| address.is_ipv4() == socket_is_ipv4)
        else {
            continue;
        };
        candidates.push(IceCandidate {
            candidate_type: CandidateType::ServerReflexive,
            endpoint: crate::Endpoint::new(&reflexive.ip().to_string(), reflexive.port()),
            priority: compute_priority(CandidateType::ServerReflexive),
            source: crate::CandidateSource::StunObserved,
        });
    }

    let nat_profile = build_nat_profile(local_addr, observations);
    add_predicted_reflexive_candidates(&mut candidates, &nat_profile);
    candidates.sort_by_key(|candidate| std::cmp::Reverse(candidate.priority));
    let mut seen = HashSet::new();
    candidates.retain(|candidate| {
        seen.insert((candidate.candidate_type, candidate.endpoint.to_string()))
    });
    CandidateGatherReport {
        candidates,
        nat_profile,
    }
}

/// Build a coarse discovery hint from concurrently issued STUN requests.
/// The input order is not proof of NAT allocation order, even when every
/// response succeeded. Preserve bounded hypotheses for strategy admission,
/// but do not give them the high confidence of an ordered measurement. The
/// dedicated fresh-socket measurement remains the execution authority.
pub fn candidate_report_from_unordered_observations(
    local_addr: SocketAddr,
    gather_host: bool,
    observations: Vec<StunObservation>,
) -> CandidateGatherReport {
    candidate_report_from_unordered_observations_for_interface(
        local_addr,
        gather_host,
        None,
        observations,
    )
}

/// Variant of [`candidate_report_from_unordered_observations`] that scopes
/// wildcard host candidates to `outbound_interface` when pinned.
pub fn candidate_report_from_unordered_observations_for_interface(
    local_addr: SocketAddr,
    gather_host: bool,
    outbound_interface: Option<&str>,
    observations: Vec<StunObservation>,
) -> CandidateGatherReport {
    let mut report = candidate_report_from_observations_for_interface(
        local_addr,
        gather_host,
        outbound_interface,
        observations,
    );
    if report.nat_profile.mapping_behavior == MappingBehavior::AddressOrPortDependent {
        report.nat_profile.confidence = report.nat_profile.confidence.min(60);
    }
    report
}
