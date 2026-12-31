use super::*;

impl RelaySupervisor {
    pub(crate) async fn run(self) {
        let mut retry_delay = Duration::from_millis(100);
        let max_retry_delay = Duration::from_secs(30);
        let mut standby: Option<(u64, RelayReadSelectionOutcome<OriginalRelayDelivery>)> = None;
        let mut cooldowns: HashMap<String, Instant> = HashMap::new();
        // Desktop route confirmation state is preserved across short retry
        // waits so sub-confirm-window retries can still wake on a real route
        // change instead of re-baselining on every sleep.
        let mut retry_routes = RetryRouteState::default();
        loop {
            let now = Instant::now();
            cooldowns.retain(|_, until| *until > now);
            let selection_generation = self.peers.current_network_generation_sync();

            self.timeline.emit(
                "relay_selection_started",
                None,
                None,
                Some(format!("candidates={}", self.relay_candidates.len())),
            );

            let prepared = standby.take().filter(|(generation, prepared)| {
                if relay_selection_generation_current(*generation, &self.peers) {
                    true
                } else {
                    if let Some(relay) = prepared.transport.as_ref() {
                        relay.abort_writer();
                    }
                    info!(
                        event = "relay_standby_generation_superseded",
                        selection_generation = *generation,
                        current_generation = self.peers.current_network_generation_sync(),
                        "discarded prepared relay standby after network generation changed"
                    );
                    false
                }
            });
            let RelayReadSelectionOutcome {
                transport,
                relay_rx,
                diagnostics,
            } = if let Some((_generation, prepared)) = prepared {
                prepared
            } else {
                select_relay_with_cooldowns_for_read::<OriginalRelayDelivery>(
                    &self.relay_candidates,
                    &self.preferred_regions,
                    self.selection_timeout,
                    &self.node_id,
                    self.peers.clone(),
                    self.ticket_cache.clone(),
                    self.relay_ticket.clone(),
                    self.allow_insecure_plaintext,
                    self.ca_cert_path.clone(),
                    &cooldowns,
                )
                .await
            };
            if transport.is_some()
                && !relay_selection_generation_current(selection_generation, &self.peers)
            {
                if let Some(relay) = transport.as_ref() {
                    relay.abort_writer();
                }
                drop(relay_rx);
                drop(transport);
                retry_delay = Duration::from_millis(100);
                retry_routes.reset();
                let current_generation = self.peers.current_network_generation_sync();
                info!(
                    event = "relay_selection_generation_superseded",
                    selection_generation,
                    current_generation,
                    "discarded relay selection completed after network generation changed"
                );
                self.timeline.emit(
                    "relay_selection_generation_superseded",
                    Some("relay"),
                    None,
                    Some(format!(
                        "selection_generation={selection_generation} current_generation={current_generation}"
                    )),
                );
                continue;
            }
            let permanent_auth = relay_selection_requires_permanent_auth_backoff(&diagnostics);
            let failure_kind = relay_selection_failure_kind(&diagnostics);
            let failure_summary = relay_failure_summary(&diagnostics);
            *self.relay_selection.write().await = diagnostics;

            if let (Some(relay), Some(relay_rx)) = (transport, relay_rx) {
                info!(
                    "Selected relay region {} at {} ({} ms connect latency)",
                    relay.region(),
                    relay.endpoint(),
                    relay.connect_latency_ms()
                );
                *self.relay_transport.write().await = Some(relay.clone());
                // Flip the availability watch BEFORE the first packet waiter
                // polls, so the outbound path wakes event-driven.
                let _ = self.relay_available_tx.send(true);
                self.timeline.emit(
                    "relay_transport_connected",
                    Some("relay"),
                    None,
                    Some(format!(
                        "region={} endpoint={} connect_latency_ms={}",
                        relay.region(),
                        relay.endpoint(),
                        relay.connect_latency_ms()
                    )),
                );
                retry_delay = Duration::from_millis(100);
                retry_routes.reset();

                let endpoint = relay.endpoint().to_string();
                // The proactive ticket renewal runs make-before-break: a
                // replacement connection with a fresh ticket is established
                // BEFORE the old ticket expires, and the swap is atomic
                // (relay_transport is replaced, the hub's newest-wins register
                // closes the old connection).  The inbound drain runs in a
                // background task so a renewal swap never interrupts it: the
                // OLD connection keeps draining until the hub closes it, so
                // there is no data-path gap.  A renewal failure leaves the
                // current connection untouched and the supervisor falls back
                // to the existing reconnect path.
                //
                // The whole lifecycle is generation-tagged so the old EOF
                // that the hub sends after a successful renewal can never be
                // misclassified as a connection failure.
                let renewal_ticket_cache = self.ticket_cache.clone();
                let renewal_node_id = self.node_id.clone();
                let renewal_peers = self.peers.clone();
                let renewal_allow_insecure = self.allow_insecure_plaintext;
                let renewal_ca_cert_path = self.ca_cert_path.clone();
                let connection_generation = Arc::new(std::sync::atomic::AtomicU64::new(0));
                let ended = self
                    .supervise_relay_connection(
                        &endpoint,
                        relay,
                        relay_rx,
                        connection_generation.clone(),
                        move |expected_generation, transport| {
                            // Re-arm the next renewal from the (possibly
                            // swapped) connection's own ticket deadline,
                            // bound to the current generation so a stale
                            // renewal can never register over a newer link.
                            Box::pin(spawn_relay_renewal_task_for_read::<OriginalRelayDelivery>(
                                renewal_ticket_cache.clone(),
                                renewal_node_id.clone(),
                                renewal_peers.clone(),
                                renewal_allow_insecure,
                                renewal_ca_cert_path.clone(),
                                connection_generation.clone(),
                                expected_generation,
                                transport,
                            ))
                        },
                    )
                    .await;
                let closed = self.relay_transport.write().await.take();
                let _ = self.relay_available_tx.send(false);
                let (peer_failure_code, peer_failure_reason) = match &ended {
                    Ok(()) => (
                        "relay_transport_closed",
                        format!("relay {endpoint} transport closed"),
                    ),
                    Err(error) => (
                        "relay_transport_failed",
                        format!("relay {endpoint} transport failed: {error}"),
                    ),
                };
                self.timeline.emit(
                    if ended.is_ok() {
                        "relay_transport_closed"
                    } else {
                        "relay_transport_failed"
                    },
                    Some("relay"),
                    if ended.is_ok() {
                        Some("relay_transport_closed")
                    } else {
                        Some("relay_transport_failed")
                    },
                    Some(peer_failure_reason.clone()),
                );
                self.peers
                    .invalidate_relay_transport(&endpoint, peer_failure_code, peer_failure_reason)
                    .await;

                let route_changed = matches!(&ended, Err(DaemonError::RelayRouteChanged { .. }));
                if route_changed {
                    // Old-network failures must not keep candidates cooled
                    // down or preserve a backed-off retry delay after a
                    // confirmed network handover.
                    cooldowns.clear();
                    retry_delay = Duration::from_millis(100);
                    retry_routes.reset();
                }
                let should_cooldown = self.relay_candidates.len() > 1 && !route_changed;
                let cooldown_ms = duration_millis(RELAY_RUNTIME_FAILURE_COOLDOWN);
                if should_cooldown {
                    cooldowns.insert(
                        endpoint.clone(),
                        Instant::now() + RELAY_RUNTIME_FAILURE_COOLDOWN,
                    );
                }

                let (reason, fallback_code) = match (ended, should_cooldown) {
                    (Err(DaemonError::RelayRouteChanged { .. }), _) => (
                        format!("local network route changed; reconnecting relay {endpoint}"),
                        "network_route_changed",
                    ),
                    (Ok(()), true) => (
                        format!(
                            "relay {endpoint} disconnected; cooling down for {cooldown_ms} ms before reselection"
                        ),
                        "runtime_disconnected",
                    ),
                    (Ok(()), false) => (
                        format!("relay {endpoint} disconnected; reconnecting"),
                        "runtime_disconnected",
                    ),
                    (Err(error), true) => (
                        format!(
                            "relay {endpoint} failed: {error}; cooling down for {cooldown_ms} ms before reselection"
                        ),
                        "runtime_failed",
                    ),
                    (Err(error), false) => (
                        format!("relay {endpoint} failed: {error}; reconnecting"),
                        "runtime_failed",
                    ),
                };

                let mut diagnostics = self.relay_selection.write().await;
                diagnostics.last_error = Some(reason.clone());
                if diagnostics.last_error_code.is_none() {
                    diagnostics.last_error_code = Some(fallback_code.to_string());
                }
                if let Some(candidate) = diagnostics
                    .candidates
                    .iter_mut()
                    .find(|candidate| candidate.endpoint == endpoint)
                {
                    if should_cooldown {
                        candidate.cooldown_remaining_ms = Some(cooldown_ms);
                        candidate.error = Some(format!(
                            "relay runtime failure; cooling down for {cooldown_ms} ms"
                        ));
                    } else {
                        candidate.error = Some("relay runtime failure; reconnecting".to_string());
                    }
                    candidate.error_code = Some(fallback_code.to_string());
                }
                drop(diagnostics);
                warn!("{reason}");
                if !route_changed {
                    if let Some(closed) = closed {
                        if let Some((transport, rx)) = closed.take_registered_standby().await {
                            let diagnostics = RelaySelectionDiagnostics {
                                selected_region: Some(transport.region().to_owned()),
                                selected_endpoint: Some(transport.endpoint().to_owned()),
                                selected_connect_latency_ms: Some(transport.connect_latency_ms()),
                                ..Default::default()
                            };
                            self.timeline.emit(
                                "relay_standby_registered",
                                Some("relay"),
                                None,
                                Some(transport.endpoint().to_owned()),
                            );
                            standby = Some((
                                self.peers.current_network_generation_sync(),
                                RelayReadSelectionOutcome {
                                    transport: Some(transport),
                                    relay_rx: Some(rx),
                                    diagnostics,
                                },
                            ));
                            continue;
                        }
                    }
                }
            } else {
                *self.relay_transport.write().await = None;
                let _ = self.relay_available_tx.send(false);
                if permanent_auth {
                    retry_delay = max_retry_delay;
                }
                match failure_kind {
                    RelaySelectionFailureKind::AuthenticationRejected => warn!(
                        "Relay authentication was rejected ({failure_summary}); retrying in {:?}",
                        retry_delay
                    ),
                    RelaySelectionFailureKind::TlsConnectionFailed => warn!(
                        "Relay TLS connection failed ({failure_summary}); retrying in {:?}",
                        retry_delay
                    ),
                    RelaySelectionFailureKind::TicketAcquisitionFailed => warn!(
                        "Relay ticket acquisition failed ({failure_summary}); retrying in {:?}",
                        retry_delay
                    ),
                    RelaySelectionFailureKind::Unreachable => warn!(
                        "No configured relay candidate was reachable ({failure_summary}); retrying in {:?}",
                        retry_delay
                    ),
                    RelaySelectionFailureKind::Mixed => warn!(
                        "Relay candidates failed with mixed errors ({failure_summary}); retrying in {:?}",
                        retry_delay
                    ),
                }
            }

            // Bounded exponential backoff with full-range jitter: every retry
            // sleeps base + U(0, base) so multiple nodes that fail together
            // (e.g. a relay-side close of many connections) do not reconnect
            // synchronously in lockstep.
            let jittered = relay_retry_delay_with_jitter(retry_delay);
            debug!(
                "Relay supervisor sleeping {jittered:?} before the next selection attempt (base={retry_delay:?})"
            );
            let interrupted = wait_backoff_or_network_change(
                jittered,
                self.android_network_change_rx.clone(),
                !permanent_auth,
                &mut retry_routes,
            )
            .await;
            if interrupted {
                info!(
                    "Relay supervisor observed network change during backoff; resetting retry delay and candidate cooldowns"
                );
                retry_delay = Duration::from_millis(100);
                cooldowns.clear();
            } else {
                retry_delay = retry_delay.saturating_mul(2).min(max_retry_delay);
            }
        }
    }
}

/// Bounded exponential backoff with full jitter.
///
/// Returns a delay in `[base, 2*base)` (bounded by the caller's cap applied
/// to `base` before the jitter is added).  The jitter range equals the base,
/// so two nodes that fail at the same instant spread their retries over one
/// full backoff interval instead of reconnecting in lockstep.
pub(super) fn relay_retry_delay_with_jitter(base: Duration) -> Duration {
    if base.is_zero() {
        return Duration::ZERO;
    }
    let base_ms = base.as_millis().min(u64::MAX as u128) as u64;
    if base_ms == 0 {
        return Duration::from_millis(1);
    }
    use rand::Rng;
    // The jitter is drawn from [0, base_ms) so the delay stays strictly
    // below 2*base (the `..=` variant could yield exactly base_ms and the
    // caller's bounds would be violated).
    let jitter_ms = rand::thread_rng().gen_range(0..base_ms);
    Duration::from_millis(base_ms.saturating_add(jitter_ms))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RelaySelectionFailureKind {
    AuthenticationRejected,
    TlsConnectionFailed,
    TicketAcquisitionFailed,
    Unreachable,
    Mixed,
}

fn relay_candidate_failure_kind(code: Option<&str>) -> RelaySelectionFailureKind {
    match code {
        Some(code) if crate::relay::is_relay_auth_rejection_error_code(code) => {
            RelaySelectionFailureKind::AuthenticationRejected
        }
        Some("tls_error") => RelaySelectionFailureKind::TlsConnectionFailed,
        Some("ticket_fetch_failed") => RelaySelectionFailureKind::TicketAcquisitionFailed,
        _ => RelaySelectionFailureKind::Unreachable,
    }
}

fn relay_selection_failure_kind(
    diagnostics: &RelaySelectionDiagnostics,
) -> RelaySelectionFailureKind {
    let mut kinds = diagnostics
        .candidates
        .iter()
        .map(|candidate| relay_candidate_failure_kind(candidate.error_code.as_deref()));
    let Some(first) = kinds.next() else {
        return RelaySelectionFailureKind::Unreachable;
    };
    if kinds.all(|kind| kind == first) {
        first
    } else {
        RelaySelectionFailureKind::Mixed
    }
}

/// Slow retries and suppress network-edge wakeups only when every configured
/// candidate is permanently rejected on authentication. One permanent-auth
/// candidate must not park other candidates (refreshable tickets, temporary
/// auth limits, or merely unreachable endpoints) for 30 seconds.
fn relay_selection_requires_permanent_auth_backoff(
    diagnostics: &RelaySelectionDiagnostics,
) -> bool {
    !diagnostics.candidates.is_empty()
        && diagnostics.candidates.iter().all(|candidate| {
            candidate
                .error_code
                .as_deref()
                .is_some_and(crate::relay::is_permanent_relay_auth_error_code)
        })
}

pub(super) fn relay_failure_summary(diagnostics: &RelaySelectionDiagnostics) -> String {
    if diagnostics.candidates.is_empty() {
        return diagnostics
            .last_error
            .clone()
            .unwrap_or_else(|| "no relay candidates configured".to_string());
    }

    const MAX_FAILURE_SUMMARY_CANDIDATES: usize = 4;
    let failures: Vec<_> = diagnostics
        .candidates
        .iter()
        .filter(|candidate| candidate.error.is_some() || candidate.error_code.is_some())
        .collect();
    if !failures.is_empty() {
        let mut summary = failures
            .iter()
            .take(MAX_FAILURE_SUMMARY_CANDIDATES)
            .map(|candidate| {
                let code = candidate.error_code.as_deref().unwrap_or("unknown_error");
                let error = candidate.error.as_deref().unwrap_or("no detail");
                format!("{}: {code}: {error}", candidate.endpoint)
            })
            .collect::<Vec<_>>()
            .join("; ");
        if failures.len() > MAX_FAILURE_SUMMARY_CANDIDATES {
            summary.push_str("; …");
        }
        summary
    } else {
        diagnostics
            .last_error
            .clone()
            .unwrap_or_else(|| "no candidate failure detail".to_string())
    }
}

pub(super) fn duration_millis(duration: Duration) -> u64 {
    duration.as_millis().min(u64::MAX as u128) as u64
}

/// Relay connection/standby results are asynchronous and may only be
/// installed into the current network epoch. Generation advance while a
/// selection is awaiting must discard the old result instead of publishing it.
fn relay_selection_generation_current(expected_generation: u64, peers: &PeerManager) -> bool {
    peers.current_network_generation_sync() == expected_generation
}

fn route_backoff_should_wake(
    baseline: &[String],
    pending: &mut Option<Vec<String>>,
    observed: Vec<String>,
) -> bool {
    if observed.is_empty() || observed.as_slice() == baseline {
        *pending = None;
        return false;
    }
    if pending.as_deref() == Some(observed.as_slice()) {
        *pending = None;
        return true;
    }
    *pending = Some(observed);
    false
}

/// Persistent desktop route-confirmation state for retry backoff waits.
/// Baseline/pending survive individual short waits so two matching samples
/// spanning a retry boundary still confirm a network handover.
#[derive(Default)]
struct RetryRouteState {
    baseline: Option<Vec<String>>,
    pending: Option<Vec<String>>,
}

impl RetryRouteState {
    fn reset(&mut self) {
        self.baseline = None;
        self.pending = None;
    }

    fn pending_confirm(&self) -> bool {
        self.pending.is_some()
    }

    fn observe(&mut self, observed: Vec<String>) -> bool {
        let Some(baseline) = self.baseline.clone() else {
            // First observation establishes the baseline without waking.
            self.baseline = Some(observed);
            self.pending = None;
            return false;
        };
        let wake = route_backoff_should_wake(&baseline, &mut self.pending, observed.clone());
        if wake {
            self.baseline = Some(observed);
        }
        wake
    }
}

async fn wait_backoff_or_network_change(
    backoff: Duration,
    android_network_change_rx: Option<crate::AndroidNetworkChangeReceiver>,
    allow_network_wake: bool,
    retry_routes: &mut RetryRouteState,
) -> bool {
    if backoff.is_zero() {
        return false;
    }
    if !allow_network_wake {
        // Permanent-auth failures keep their full cooldown; a network edge
        // must not shorten the auth backoff or consume the pending hint.
        sleep(backoff).await;
        return false;
    }
    if let Some(rx) = android_network_change_rx {
        let deadline = sleep(backoff);
        tokio::pin!(deadline);
        let wake = super::connection::wait_for_android_network_change(Some(rx));
        tokio::pin!(wake);
        return tokio::select! {
            _ = &mut deadline => false,
            hint = &mut wake => match hint {
                Some(_) => true,
                // A closed JNI channel must not turn the retry sleep into a
                // zero-delay loop; finish the remaining backoff instead.
                None => {
                    deadline.await;
                    false
                }
            },
        };
    }

    let observed = tokio::task::spawn_blocking(|| crate::netenv::network_route_signature(&[]))
        .await
        .unwrap_or_default();
    if retry_routes.observe(observed) {
        return true;
    }
    let mut watcher = crate::netenv::route_watch::RouteEdgeWatcher::new(
        Duration::from_secs(2),
        Duration::from_secs(15),
    );
    let deadline = sleep(backoff);
    tokio::pin!(deadline);
    loop {
        tokio::select! {
            _ = &mut deadline => return false,
            _ = watcher.wait_for_trigger(retry_routes.pending_confirm()) => {
                let observed = tokio::task::spawn_blocking(|| crate::netenv::network_route_signature(&[]))
                    .await
                    .unwrap_or_default();
                if retry_routes.observe(observed) {
                    return true;
                }
            }
        }
    }
}

#[cfg(test)]
mod backoff_route_tests {
    use super::route_backoff_should_wake;
    use crate::PeerManager;
    use std::sync::Arc;
    use std::time::Duration;

    #[test]
    fn route_backoff_wakes_on_confirmed_offline_to_online_or_route_switch() {
        let offline: Vec<String> = Vec::new();
        let wifi = vec!["default:en0:192.168.1.10".to_string()];
        let hotspot = vec!["default:en5:172.20.10.2".to_string()];
        let mut pending = None;

        assert!(!route_backoff_should_wake(
            &offline,
            &mut pending,
            Vec::new()
        ));
        assert!(!route_backoff_should_wake(
            &offline,
            &mut pending,
            wifi.clone()
        ));
        assert!(route_backoff_should_wake(
            &offline,
            &mut pending,
            wifi.clone()
        ));

        assert!(!route_backoff_should_wake(
            &wifi,
            &mut pending,
            wifi.clone()
        ));
        assert!(!route_backoff_should_wake(
            &wifi,
            &mut pending,
            hotspot.clone()
        ));
        assert!(route_backoff_should_wake(&wifi, &mut pending, hotspot));
    }

    #[tokio::test(start_paused = true)]
    async fn closed_android_channel_does_not_spin_backoff() {
        let (tx, rx) = tokio::sync::broadcast::channel(8);
        drop(tx);
        let rx = std::sync::Arc::new(tokio::sync::Mutex::new(rx));
        let start = tokio::time::Instant::now();
        let mut routes = super::RetryRouteState::default();
        let woke = super::wait_backoff_or_network_change(
            Duration::from_millis(100),
            Some(rx),
            true,
            &mut routes,
        )
        .await;
        assert!(!woke);
        assert!(start.elapsed() >= Duration::from_millis(100));
    }

    #[tokio::test]
    async fn android_backoff_wakes_on_latest_queued_edge_once() {
        let (tx, rx) = tokio::sync::broadcast::channel(16);
        let rx = std::sync::Arc::new(tokio::sync::Mutex::new(rx));
        for (generation, hash) in [(40, "old-service"), (1, "new-service")] {
            tx.send(crate::AndroidNetworkChangeHint {
                kotlin_network_generation: generation,
                network_identity_hash: hash.into(),
            })
            .unwrap();
        }
        let mut routes = super::RetryRouteState::default();
        let woke = super::wait_backoff_or_network_change(
            Duration::from_secs(30),
            Some(rx.clone()),
            true,
            &mut routes,
        )
        .await;
        assert!(woke);
        assert!(crate::android_network_change::take_latest(&rx)
            .await
            .is_none());
    }

    #[tokio::test(start_paused = true)]
    async fn permanent_auth_backoff_ignores_network_edge_and_preserves_hint() {
        let (tx, rx) = tokio::sync::broadcast::channel(8);
        tx.send(crate::AndroidNetworkChangeHint {
            kotlin_network_generation: 7,
            network_identity_hash: "auth-wait".into(),
        })
        .unwrap();
        let rx = std::sync::Arc::new(tokio::sync::Mutex::new(rx));
        let start = tokio::time::Instant::now();
        let mut routes = super::RetryRouteState::default();
        let woke = super::wait_backoff_or_network_change(
            Duration::from_millis(500),
            Some(rx.clone()),
            false,
            &mut routes,
        )
        .await;
        assert!(!woke);
        assert!(start.elapsed() >= Duration::from_millis(500));
        let hint = crate::android_network_change::take_latest(&rx)
            .await
            .expect("permanent-auth wait must not consume the pending edge");
        assert_eq!(hint.kotlin_network_generation, 7);
    }

    #[test]
    fn retry_route_state_confirms_handover_across_short_waits_once() {
        let wifi = vec!["default:en0:192.168.1.10".to_string()];
        let hotspot = vec!["default:en5:172.20.10.2".to_string()];
        let mut routes = super::RetryRouteState::default();
        assert!(!routes.observe(wifi.clone()));
        assert!(!routes.observe(hotspot.clone()));
        assert!(routes.pending_confirm());
        // A timeout ends the first short wait; the next wait consumes the
        // pending sample and confirms the handover.
        assert!(routes.observe(hotspot.clone()));
        assert!(!routes.pending_confirm());
        assert!(!routes.observe(hotspot.clone()));
        assert!(!routes.observe(wifi.clone()));
        assert!(routes.observe(wifi.clone()));
    }

    #[test]
    fn retry_route_state_empty_sample_clears_pending_without_losing_baseline() {
        let wifi = vec!["default:en0:192.168.1.10".to_string()];
        let hotspot = vec!["default:en5:172.20.10.2".to_string()];
        let mut routes = super::RetryRouteState::default();
        assert!(!routes.observe(wifi.clone()));
        assert!(!routes.observe(hotspot.clone()));
        assert!(routes.pending_confirm());
        assert!(!routes.observe(Vec::new()));
        assert!(!routes.pending_confirm());
        assert!(!routes.observe(hotspot.clone()));
        assert!(routes.observe(hotspot));
    }

    #[test]
    fn retry_route_state_reset_rebaselines_without_immediate_wake() {
        let wifi = vec!["default:en0:192.168.1.10".to_string()];
        let hotspot = vec!["default:en5:172.20.10.2".to_string()];
        let mut routes = super::RetryRouteState::default();
        assert!(!routes.observe(wifi));
        assert!(!routes.observe(hotspot.clone()));
        routes.reset();
        assert!(!routes.observe(hotspot.clone()));
        assert!(!routes.pending_confirm());
        assert!(!routes.observe(hotspot));
    }

    #[tokio::test]
    async fn relay_selection_generation_fence_rejects_result_after_generation_advance() {
        let peers = Arc::new(PeerManager::new(
            crate::Config::generate_default("https://ctrl.test", "net1").expect("test config"),
        ));
        let selected = peers.current_network_generation_sync();
        assert!(super::relay_selection_generation_current(selected, &peers));
        let advanced = peers
            .advance_network_generation("relay selection generation fence test")
            .await;
        assert!(advanced > selected);
        assert!(
            !super::relay_selection_generation_current(selected, &peers),
            "an async relay selection started before network generation advance must not commit"
        );
        assert!(super::relay_selection_generation_current(advanced, &peers));
    }

    #[tokio::test(start_paused = true)]
    async fn sleep_wake_between_short_retries_preserves_pending_route_handover() {
        let wifi = vec!["default:en0:192.168.1.10".to_string()];
        let hotspot = vec!["default:en5:172.20.10.2".to_string()];
        let mut routes = super::RetryRouteState::default();
        assert!(!routes.observe(wifi.clone()));
        assert!(!routes.observe(hotspot.clone()));
        assert!(routes.pending_confirm());
        // A host sleep/wake gap between retries must not discard the first
        // observation; the next wait confirms the handover once.
        tokio::time::advance(Duration::from_secs(3600)).await;
        assert!(routes.observe(hotspot));
        assert!(!routes.pending_confirm());
        assert!(!routes.observe(wifi.clone()));
        assert!(routes.observe(wifi));
    }
}

#[cfg(test)]
mod failure_visibility_tests {
    use crate::relay::{RelayCandidateDiagnostics, RelaySelectionDiagnostics};

    fn diagnostics_with_codes(codes: &[&str]) -> RelaySelectionDiagnostics {
        let mut diagnostics = RelaySelectionDiagnostics::default();
        for (index, code) in codes.iter().enumerate() {
            diagnostics.candidates.push(RelayCandidateDiagnostics {
                region: "local".to_string(),
                endpoint: format!("tls://127.0.0.1:{}", index + 1),
                connect_latency_ms: None,
                cooldown_remaining_ms: None,
                error: Some(format!("detail-{index}")),
                error_code: Some((*code).to_string()),
                outcome: Some("failed".to_string()),
            });
        }
        diagnostics
    }

    fn diagnostics_with_code(code: Option<&str>) -> RelaySelectionDiagnostics {
        match code {
            Some(code) => diagnostics_with_codes(&[code]),
            None => diagnostics_with_codes(&[]),
        }
    }

    #[test]
    fn failure_kinds_distinguish_auth_tls_ticket_unreachable_mixed_and_cancelled() {
        for code in [
            "invalid_ticket",
            "ticket_expired",
            "ticket_not_yet_valid",
            "auth_required",
            "audience_mismatch",
            "identity_mismatch",
            "network_mismatch",
            "unknown_ticket_key",
            "permanent_auth",
            "auth_rate_limited",
        ] {
            assert_eq!(
                super::relay_selection_failure_kind(&diagnostics_with_code(Some(code))),
                super::RelaySelectionFailureKind::AuthenticationRejected,
                "code={code}"
            );
        }
        assert_eq!(
            super::relay_selection_failure_kind(&diagnostics_with_code(Some("tls_error"))),
            super::RelaySelectionFailureKind::TlsConnectionFailed
        );
        assert_eq!(
            super::relay_selection_failure_kind(&diagnostics_with_code(Some(
                "ticket_fetch_failed"
            ))),
            super::RelaySelectionFailureKind::TicketAcquisitionFailed
        );
        for code in [
            "connect_failed",
            "timeout",
            "cancelled",
            "no_candidates",
            "tls_error",
        ] {
            assert_ne!(
                super::relay_selection_failure_kind(&diagnostics_with_code(Some(code))),
                super::RelaySelectionFailureKind::AuthenticationRejected,
                "code={code} must not be classified as an authentication rejection"
            );
        }
        for code in ["connect_failed", "timeout", "cancelled", "no_candidates"] {
            assert_eq!(
                super::relay_selection_failure_kind(&diagnostics_with_code(Some(code))),
                super::RelaySelectionFailureKind::Unreachable,
                "code={code}"
            );
        }
        assert_eq!(
            super::relay_selection_failure_kind(&diagnostics_with_code(None)),
            super::RelaySelectionFailureKind::Unreachable
        );
        for codes in [
            ["invalid_ticket", "timeout"],
            ["tls_error", "connect_failed"],
            ["ticket_fetch_failed", "timeout"],
        ] {
            assert_eq!(
                super::relay_selection_failure_kind(&diagnostics_with_codes(&codes)),
                super::RelaySelectionFailureKind::Mixed,
                "codes={codes:?}"
            );
        }
        for codes in [
            ["ticket_expired", "ticket_not_yet_valid"],
            ["invalid_ticket", "ticket_expired"],
        ] {
            assert_eq!(
                super::relay_selection_failure_kind(&diagnostics_with_codes(&codes)),
                super::RelaySelectionFailureKind::AuthenticationRejected,
                "codes={codes:?} remain auth-rejected for display even when retry pacing differs"
            );
        }
    }

    #[test]
    fn permanent_auth_pacing_matches_relay_rejection_codes() {
        for code in [
            "permanent_auth",
            "auth_required",
            "invalid_ticket",
            "audience_mismatch",
            "identity_mismatch",
            "network_mismatch",
            "unknown_ticket_key",
        ] {
            assert!(
                crate::relay::is_permanent_relay_auth_error_code(code),
                "code={code} must slow retries as a permanent auth rejection"
            );
        }
        for code in [
            "ticket_expired",
            "ticket_not_yet_valid",
            "auth_rate_limited",
            "connect_failed",
            "timeout",
            "cancelled",
            "ticket_fetch_failed",
        ] {
            assert!(
                !crate::relay::is_permanent_relay_auth_error_code(code),
                "code={code} must not use permanent-auth retry pacing"
            );
        }
        for code in ["ticket_expired", "ticket_not_yet_valid"] {
            assert!(
                crate::relay::is_refreshable_relay_ticket_error_code(code),
                "code={code} must refresh the cached ticket"
            );
            assert!(crate::relay::is_relay_auth_rejection_error_code(code));
        }
        for code in [
            "invalid_ticket",
            "unknown_ticket_key",
            "auth_rate_limited",
            "timeout",
        ] {
            assert!(
                !crate::relay::is_refreshable_relay_ticket_error_code(code),
                "code={code} must not discard a reusable cached ticket"
            );
        }
    }

    #[test]
    fn global_permanent_auth_backoff_requires_every_candidate_permanently_rejected() {
        assert!(super::relay_selection_requires_permanent_auth_backoff(
            &diagnostics_with_code(Some("invalid_ticket"))
        ));
        assert!(super::relay_selection_requires_permanent_auth_backoff(
            &diagnostics_with_codes(&["invalid_ticket", "audience_mismatch"])
        ));
        for codes in [
            ["invalid_ticket", "ticket_expired"],
            ["invalid_ticket", "timeout"],
            ["invalid_ticket", "auth_rate_limited"],
        ] {
            assert!(
                !super::relay_selection_requires_permanent_auth_backoff(&diagnostics_with_codes(
                    &codes
                )),
                "one permanent-auth candidate must not park other candidates: {codes:?}"
            );
        }
        for code in [
            "ticket_expired",
            "ticket_not_yet_valid",
            "auth_rate_limited",
        ] {
            assert!(!super::relay_selection_requires_permanent_auth_backoff(
                &diagnostics_with_code(Some(code))
            ));
        }
        assert!(!super::relay_selection_requires_permanent_auth_backoff(
            &diagnostics_with_code(None)
        ));
    }

    #[test]
    fn failure_summary_includes_mixed_candidate_errors_with_a_bound() {
        let summary =
            super::relay_failure_summary(&diagnostics_with_codes(&["invalid_ticket", "timeout"]));
        assert!(summary.contains("tls://127.0.0.1:1"), "{summary}");
        assert!(summary.contains("invalid_ticket"), "{summary}");
        assert!(summary.contains("tls://127.0.0.1:2"), "{summary}");
        assert!(summary.contains("timeout"), "{summary}");

        let bounded = super::relay_failure_summary(&diagnostics_with_codes(&[
            "timeout", "timeout", "timeout", "timeout", "timeout",
        ]));
        assert!(bounded.contains("tls://127.0.0.1:4"), "{bounded}");
        assert!(!bounded.contains("tls://127.0.0.1:5"), "{bounded}");
        assert!(bounded.contains('…'), "{bounded}");
    }
}
