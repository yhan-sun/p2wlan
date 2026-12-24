// Control-plane HTTP client construction and explicit proxy policy.
//
// The daemon must be explicit about whether its control-plane HTTP traffic
// reads the process environment's `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY`
// variables.  `ControlProxyMode::Direct` (the default) builds a client with
// `.no_proxy()` so an ambient proxy can never capture control traffic;
// `ControlProxyMode::Environment` opts in to the reqwest default system-proxy
// matcher.
//
// The SAME builder backs both the ordinary control loop and the independent
// critical (handshake) lane, so the two HTTP lanes can never disagree on proxy
// policy.
//
// WebSocket signaling is intentionally NOT covered by this policy: the pinned
// tokio-tungstenite client has no proxy support, so it is always direct-only.
// Diagnostics record only the mode and whether it reads the environment —
// never the proxy URL, tokens, or authentication headers.

// This file is `include!`d into `http.rs`, so `DaemonError`/`Result` and the
// config types come from the enclosing module scope.

/// Short, non-sensitive label for diagnostics/structured events describing the
/// HTTP proxy behavior selected by a mode.
pub fn proxy_http_behavior_label(mode: ControlProxyMode) -> &'static str {
    match mode {
        ControlProxyMode::Direct => "no_proxy",
        ControlProxyMode::Environment => "env_proxy",
    }
}

/// Whether the mode actually consults the process environment proxies for
/// control-plane HTTP traffic.
pub fn proxy_consults_environment(mode: ControlProxyMode) -> bool {
    matches!(mode, ControlProxyMode::Environment)
}

/// Build the single control-plane HTTP client for a proxy mode.
///
/// This is the ONLY place the control plane constructs a `reqwest::Client`;
/// both `run_control_loop` and `run_critical_control_loop` obtain their client
/// from here so the two lanes share one policy.
pub fn control_http_client(mode: ControlProxyMode) -> Result<reqwest::Client> {
    control_http_client_for_server(mode, None)
}

/// Build a control-plane client and, for direct mode, pin public TCP sockets
/// to the physical default interface. `.no_proxy()` alone only bypasses HTTP
/// proxy discovery; it does not bypass routes installed by a TUN client.
pub fn control_http_client_for_server(
    mode: ControlProxyMode,
    server_url: Option<&str>,
) -> Result<reqwest::Client> {
    let binding = control_route_binding(mode, server_url);
    if binding.fail_closed {
        return Err(DaemonError::ControlPlane(
            "refusing unbound control HTTP socket while a foreign TUN captures public routes"
                .into(),
        ));
    }
    build_control_http_client(
        mode,
        server_url,
        binding.outbound_interface.as_deref(),
        false,
    )
}

fn build_control_http_client(
    mode: ControlProxyMode,
    server_url: Option<&str>,
    outbound_interface: Option<&str>,
    restrict_redirects: bool,
) -> Result<reqwest::Client> {
    #[cfg(target_env = "ohos")]
    if mode == ControlProxyMode::Direct
        && server_url.is_some_and(|url| !control_server_is_local(url))
        && outbound_interface.is_some()
    {
        return Err(DaemonError::ControlPlane(
            "binding the control socket to a named interface is unsupported on HarmonyOS".into(),
        ));
    }

    // Control API requests stay on the configured origin. In particular,
    // 307/308 responses must not forward a replayable credential-bearing body
    // or allow an HTTPS endpoint to redirect the request onto plaintext HTTP.
    // Wake payloads also carry private MAC addresses covered by this policy.
    let builder = reqwest::Client::builder().redirect(reqwest::redirect::Policy::none());

    // `reqwest::ClientBuilder::interface` is unavailable on Windows. Keep
    // the binding code behind the same target gate so a Windows build does
    // not report the builder as unnecessarily mutable or the interface as an
    // unused variable.
    #[cfg(any(
        target_os = "android",
        target_os = "fuchsia",
        target_os = "illumos",
        target_os = "ios",
        all(target_os = "linux", not(target_env = "ohos")),
        target_os = "macos",
        target_os = "solaris",
        target_os = "tvos",
        target_os = "visionos",
        target_os = "watchos",
    ))]
    let builder = {
        let mut builder = builder;
        if mode == ControlProxyMode::Direct
            && server_url.is_some_and(|url| !control_server_is_local(url))
        {
            if let Some(interface) = outbound_interface {
                builder = builder.interface(interface);
            }
        }
        builder
    };

    #[cfg(not(any(
        target_os = "android",
        target_os = "fuchsia",
        target_os = "illumos",
        target_os = "ios",
        all(target_os = "linux", not(target_env = "ohos")),
        target_os = "macos",
        target_os = "solaris",
        target_os = "tvos",
        target_os = "visionos",
        target_os = "watchos",
    )))]
    let builder = {
        let _ = outbound_interface;
        let _ = server_url;
        builder
    };

    let client = if mode == ControlProxyMode::Direct
        || (restrict_redirects && server_url.is_some_and(control_server_is_local))
    {
        builder.no_proxy().build()
    } else {
        builder.build()
    };
    client.map_err(|err| {
        DaemonError::ControlPlane(format!(
            "failed to build control-plane HTTP client for proxy mode {}: {err}",
            mode.as_label()
        ))
    })
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ControlRouteBinding {
    signature: Vec<String>,
    outbound_interface: Option<String>,
    fail_closed: bool,
}

fn control_route_binding(mode: ControlProxyMode, server_url: Option<&str>) -> ControlRouteBinding {
    let route_aware = server_url.is_some_and(|url| !control_server_is_local(url));
    if !route_aware {
        return ControlRouteBinding {
            signature: Vec::new(),
            outbound_interface: None,
            fail_closed: false,
        };
    }

    control_route_binding_from_snapshot(mode, crate::netenv::direct_route_snapshot(&[]))
}

fn control_route_binding_from_snapshot(
    mode: ControlProxyMode,
    routes: crate::netenv::DirectRouteSnapshot,
) -> ControlRouteBinding {
    // Both modes observe the physical route signature so a desktop handover
    // can wake Control and rebuild cached HTTP/TCP pools. Only Direct mode
    // owns interface pinning/fail-closed semantics; Environment must retain
    // the user's explicit proxy and NO_PROXY routing.
    let direct = mode == ControlProxyMode::Direct;
    let physical_interface = routes.physical_route_interface;
    ControlRouteBinding {
        signature: routes.signature,
        outbound_interface: direct.then_some(physical_interface.clone()).flatten(),
        fail_closed: direct && routes.tun_capture && physical_interface.is_none(),
    }
}

#[derive(Clone)]
struct ControlHttpPoolState {
    pool_id: u64,
    primary: Option<Arc<reqwest::Client>>,
    candidate: Option<Arc<reqwest::Client>>,
    wake: Option<Arc<reqwest::Client>>,
    unavailable_reason: Option<String>,
}

#[derive(Clone, Copy)]
enum ControlHttpLane {
    Primary,
    Candidate,
}

/// Cheap handle to the current control-plane connection pool. A request takes
/// an `Arc` snapshot, so replacing the pool never holds a lock across network
/// I/O and in-flight requests may finish while all new requests use the new
/// route binding.
#[derive(Clone)]
pub(super) struct RouteAwareControlHttpClient {
    timing: Option<Arc<ServerClockEstimate>>,
    route_aware: bool,
    state_rx: tokio::sync::watch::Receiver<ControlHttpPoolState>,
    lane: ControlHttpLane,
    force_network_change_tx: Option<tokio::sync::mpsc::UnboundedSender<()>>,
}

impl RouteAwareControlHttpClient {
    pub(super) fn current(&self) -> Result<Arc<reqwest::Client>> {
        self.current_with_pool_id().map(|(client, _)| client)
    }

    pub(super) fn current_with_pool_id(&self) -> Result<(Arc<reqwest::Client>, u64)> {
        let state = self.state_rx.borrow();
        let client = match self.lane {
            ControlHttpLane::Primary => state.primary.clone(),
            ControlHttpLane::Candidate => state.candidate.clone(),
        };
        if !self.route_aware {
            if let Some(clock) = &self.timing {
                clock.activate_http_pool(state.pool_id);
            }
        }
        client.map(|client| (client, state.pool_id)).ok_or_else(|| {
            DaemonError::ControlPlane(
                state
                    .unavailable_reason
                    .clone()
                    .unwrap_or_else(|| "control HTTP route is unavailable".to_string()),
            )
        })
    }

    pub(super) fn remote_wake_pool(&self) -> Option<(Arc<reqwest::Client>, u64)> {
        if self.route_aware && self.state_rx.has_changed().is_err() {
            return None;
        }
        let state = self.state_rx.borrow();
        Some((state.wake.clone()?, state.pool_id))
    }

    pub(super) fn remote_wake_pool_is_current(&self, pool_id: u64) -> bool {
        (!self.route_aware || self.state_rx.has_changed().is_ok())
            && self.state_rx.borrow().pool_id == pool_id
    }

    pub(super) async fn remote_wake_pool_changed(&self, pool_id: u64) {
        if !self.route_aware {
            std::future::pending::<()>().await;
        }
        let mut state = self.state_rx.clone();
        let _ = state.wait_for(|current| current.pool_id != pool_id).await;
    }

    pub(super) fn notify_network_changed(&self) {
        if let Some(clock) = &self.timing {
            clock.invalidate_network();
        }
        if let Some(sender) = &self.force_network_change_tx {
            let _ = sender.send(());
        }
    }
}

static NEXT_CONTROL_HTTP_POOL_ID: AtomicU64 = AtomicU64::new(1);

fn build_control_http_pools(
    mode: ControlProxyMode,
    server_url: &str,
    binding: ControlRouteBinding,
    remote_wake_enabled: bool,
) -> ControlHttpPoolState {
    if binding.fail_closed {
        return ControlHttpPoolState {
            pool_id: 0,
            primary: None,
            candidate: None,
            wake: None,
            unavailable_reason: Some(
                "control HTTP blocked: foreign TUN capture detected but no physical route interface is available"
                    .to_string(),
            ),
        };
    }

    let primary = build_control_http_client(
        mode,
        Some(server_url),
        binding.outbound_interface.as_deref(),
        false,
    );
    let candidate = build_control_http_client(
        mode,
        Some(server_url),
        binding.outbound_interface.as_deref(),
        false,
    );
    match (primary, candidate) {
        (Ok(primary), Ok(candidate)) => ControlHttpPoolState {
            pool_id: NEXT_CONTROL_HTTP_POOL_ID
                .try_update(Ordering::AcqRel, Ordering::Acquire, |id| id.checked_add(1))
                .unwrap_or(0),
            primary: Some(Arc::new(primary)),
            candidate: Some(Arc::new(candidate)),
            wake: remote_wake_enabled
                .then(|| {
                    build_control_http_client(
                        mode,
                        Some(server_url),
                        binding.outbound_interface.as_deref(),
                        true,
                    )
                    .ok()
                    .map(Arc::new)
                })
                .flatten(),
            unavailable_reason: None,
        },
        (primary, candidate) => {
            let error = primary
                .err()
                .or_else(|| candidate.err())
                .map(|error| error.to_string())
                .unwrap_or_else(|| "unknown client construction error".to_string());
            ControlHttpPoolState {
                pool_id: 0,
                primary: None,
                candidate: None,
                wake: None,
                unavailable_reason: Some(format!(
                    "control HTTP client construction failed: {error}"
                )),
            }
        }
    }
}

const CONTROL_ROUTE_POLL_INTERVAL: Duration = Duration::from_secs(1);
const CONTROL_ROUTE_STABILITY_SAMPLES: u8 = 2;

fn observe_stable_route_change(
    active: &ControlRouteBinding,
    pending: &mut Option<(ControlRouteBinding, u8)>,
    observed: ControlRouteBinding,
) -> Option<ControlRouteBinding> {
    if &observed == active {
        *pending = None;
        return None;
    }
    match pending {
        Some((candidate, samples)) if *candidate == observed => {
            *samples = samples.saturating_add(1);
            if *samples >= CONTROL_ROUTE_STABILITY_SAMPLES {
                *pending = None;
                Some(observed)
            } else {
                None
            }
        }
        _ => {
            *pending = Some((observed, 1));
            None
        }
    }
}

/// Create two independently pooled clients whose binding is replaced after a
/// route/interface/gateway signature change is observed twice consecutively.
/// Direct mode fails closed under foreign TUN capture when no physical bypass
/// interface can be selected. Environment-proxy mode preserves the user's
/// explicit proxy choice and is intentionally not pinned.
#[cfg(test)]
pub(super) fn route_aware_control_http_clients(
    mode: ControlProxyMode,
    server_url: &str,
    timing: Option<Arc<ServerClockEstimate>>,
) -> (RouteAwareControlHttpClient, RouteAwareControlHttpClient) {
    route_aware_control_http_clients_with_wake(mode, server_url, timing, false)
}

#[cfg(test)]
pub(super) fn route_aware_control_http_clients_with_wake(
    mode: ControlProxyMode,
    server_url: &str,
    timing: Option<Arc<ServerClockEstimate>>,
    remote_wake_enabled: bool,
) -> (RouteAwareControlHttpClient, RouteAwareControlHttpClient) {
    route_aware_control_http_clients_with_wake_and_route_notifier(
        mode,
        server_url,
        timing,
        remote_wake_enabled,
        None,
    )
}

pub(super) fn route_aware_control_http_clients_with_wake_and_route_notifier(
    mode: ControlProxyMode,
    server_url: &str,
    timing: Option<Arc<ServerClockEstimate>>,
    remote_wake_enabled: bool,
    route_changes: Option<super::network_change::ControlRouteChangeNotifier>,
) -> (RouteAwareControlHttpClient, RouteAwareControlHttpClient) {
    let initial_binding = control_route_binding(mode, Some(server_url));
    let inspection_url = server_url.to_string();
    route_aware_control_http_clients_with_inspector(
        mode,
        server_url,
        timing,
        remote_wake_enabled,
        route_changes,
        initial_binding,
        move || -> RouteInspectionFuture {
            let inspection_url = inspection_url.clone();
            Box::pin(async move {
                tokio::task::spawn_blocking(move || {
                    control_route_binding(mode, Some(&inspection_url))
                })
                .await
            })
        },
    )
}

type RouteInspectionFuture = std::pin::Pin<
    Box<
        dyn std::future::Future<
                Output = std::result::Result<ControlRouteBinding, tokio::task::JoinError>,
            > + Send,
    >,
>;

fn route_aware_control_http_clients_with_inspector<F>(
    mode: ControlProxyMode,
    server_url: &str,
    timing: Option<Arc<ServerClockEstimate>>,
    remote_wake_enabled: bool,
    route_changes: Option<super::network_change::ControlRouteChangeNotifier>,
    initial_binding: ControlRouteBinding,
    mut inspect: F,
) -> (RouteAwareControlHttpClient, RouteAwareControlHttpClient)
where
    F: FnMut() -> RouteInspectionFuture + Send + 'static,
{
    let route_aware = !control_server_is_local(server_url);
    let initial_state = build_control_http_pools(
        mode,
        server_url,
        initial_binding.clone(),
        remote_wake_enabled,
    );
    if let Some(clock) = &timing {
        clock.activate_http_pool(initial_state.pool_id);
    }
    if let Some(reason) = &initial_state.unavailable_reason {
        warn!("{reason}");
    }
    let (state_tx, state_rx) = tokio::sync::watch::channel(initial_state);
    let (force_network_change_tx, mut force_network_change_rx) =
        tokio::sync::mpsc::unbounded_channel::<()>();
    let primary = RouteAwareControlHttpClient {
        timing: timing.clone(),
        route_aware,
        state_rx: state_rx.clone(),
        lane: ControlHttpLane::Primary,
        force_network_change_tx: route_aware.then_some(force_network_change_tx.clone()),
    };
    let candidate = RouteAwareControlHttpClient {
        timing: timing.clone(),
        route_aware,
        state_rx,
        lane: ControlHttpLane::Candidate,
        force_network_change_tx: route_aware.then_some(force_network_change_tx.clone()),
    };

    if route_aware {
        let server_url = server_url.to_string();
        tokio::spawn(async move {
            let mut active_binding = initial_binding;
            let mut pending = None;
            let mut route_epoch: u64 = 0;
            let mut pending_forced = false;
            let mut ticker = tokio::time::interval(CONTROL_ROUTE_POLL_INTERVAL);
            ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            loop {
                if state_tx.is_closed() {
                    return;
                }
                let forced = if pending_forced {
                    pending_forced = false;
                    true
                } else {
                    tokio::select! {
                        _ = ticker.tick() => false,
                        forced = force_network_change_rx.recv() => {
                            if forced.is_none() {
                                return;
                            }
                            true
                        }
                    }
                };
                if state_tx.is_closed() {
                    return;
                }
                if forced {
                    route_epoch = route_epoch.wrapping_add(1);
                }
                let inspection_epoch = route_epoch;
                let mut inspection = std::pin::pin!(inspect());
                let inspection_result = tokio::select! {
                    result = &mut inspection => Some(result),
                    forced = force_network_change_rx.recv() => {
                        if forced.is_none() {
                            return;
                        }
                        // Drop the old inspection future and discard any
                        // late-blocking result with a fresh epoch. The next
                        // iteration performs the forced rebuild immediately.
                        route_epoch = route_epoch.wrapping_add(1);
                        pending_forced = true;
                        None
                    }
                };
                let Some(inspection_result) = inspection_result else {
                    continue;
                };
                if state_tx.is_closed() || route_epoch != inspection_epoch {
                    continue;
                }
                let observed = match inspection_result {
                    Ok(binding) if forced || !binding.signature.is_empty() => binding,
                    Ok(_) => {
                        pending = None;
                        continue;
                    }
                    Err(error) => {
                        pending = None;
                        warn!("Control-plane route inspection task failed: {error}");
                        continue;
                    }
                };
                // Invalidate on the first observed change, before the route
                // stability debounce or pool construction can await again.
                if forced || observed != active_binding {
                    if let Some(clock) = &timing {
                        clock.invalidate_network();
                    }
                } else if let Some(clock) = &timing {
                    clock.activate_http_pool(state_tx.borrow().pool_id);
                }
                if forced {
                    let replacement = build_control_http_pools(
                        mode,
                        &server_url,
                        observed.clone(),
                        remote_wake_enabled,
                    );
                    if let Some(reason) = &replacement.unavailable_reason {
                        warn!("Control-plane HTTP pools forced to rebuild after Android network change; {reason}");
                    } else {
                        info!(
                            "Rebuilt control-plane HTTP pools after Android physical network change; outbound_interface={:?}",
                            observed.outbound_interface
                        );
                    }
                    active_binding = observed;
                    pending = None;
                    if let Some(clock) = &timing {
                        clock.activate_http_pool(replacement.pool_id);
                    }
                    state_tx.send_replace(replacement);
                    continue;
                }
                let replacement =
                    observe_stable_route_change(&active_binding, &mut pending, observed.clone());
                if let Some(binding) = replacement {
                    let replacement = build_control_http_pools(
                        mode,
                        &server_url,
                        binding.clone(),
                        remote_wake_enabled,
                    );
                    if let Some(reason) = &replacement.unavailable_reason {
                        warn!("Control-plane route changed; {reason}");
                    } else {
                        info!(
                            "Rebuilt control-plane HTTP pools after network route change; outbound_interface={:?}",
                            binding.outbound_interface
                        );
                    }
                    active_binding = binding.clone();
                    pending = None;
                    if let Some(clock) = &timing {
                        clock.activate_http_pool(replacement.pool_id);
                    }
                    // Publish the new pool BEFORE notifying the control loop.
                    // ConfirmedRoute edges do not request another forced
                    // rebuild, so the observer cannot self-trigger.
                    state_tx.send_replace(replacement);
                    if let Some(notifier) = route_changes.as_ref() {
                        let _ = notifier.notify(binding.signature.clone());
                    }
                    continue;
                }

                // A transient client-builder failure should heal without
                // requiring another network change. TUN fail-closed states do
                // not retry construction until route inspection says a bypass
                // is available.
                if observed == active_binding
                    && !active_binding.fail_closed
                    && state_tx.borrow().primary.is_none()
                {
                    let retry = build_control_http_pools(
                        mode,
                        &server_url,
                        active_binding.clone(),
                        remote_wake_enabled,
                    );
                    if retry.primary.is_some() {
                        info!("Recovered control-plane HTTP client construction");
                        if let Some(clock) = &timing {
                            clock.activate_http_pool(retry.pool_id);
                        }
                        state_tx.send_replace(retry);
                    }
                }
            }
        });
    }

    (primary, candidate)
}

fn control_server_is_local(server_url: &str) -> bool {
    let Ok(url) = reqwest::Url::parse(server_url) else {
        return false;
    };
    let Some(host) = url.host_str() else {
        return false;
    };
    let unbracketed = host
        .strip_prefix('[')
        .and_then(|host| host.strip_suffix(']'))
        .unwrap_or(host);
    unbracketed.eq_ignore_ascii_case("localhost")
        || unbracketed
            .parse::<std::net::IpAddr>()
            .is_ok_and(|address| address.is_loopback())
}

#[cfg(test)]
mod proxy_tests {
    use super::*;

    /// Serializes the two ambient-proxy tests: reqwest resolves the system
    /// proxy at REQUEST time from the process environment, so both tests must
    /// never mutate HTTP_PROXY concurrently (their requests would observe each
    /// other's proxy address).
    static PROXY_ENV_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    #[test]
    fn behavior_labels_are_stable() {
        assert_eq!(
            proxy_http_behavior_label(ControlProxyMode::Direct),
            "no_proxy"
        );
        assert_eq!(
            proxy_http_behavior_label(ControlProxyMode::Environment),
            "env_proxy"
        );
        assert!(!proxy_consults_environment(ControlProxyMode::Direct));
        assert!(proxy_consults_environment(ControlProxyMode::Environment));
    }

    #[test]
    fn local_control_urls_are_not_forced_onto_a_physical_interface() {
        assert!(control_server_is_local("http://127.0.0.1:8080"));
        assert!(control_server_is_local("https://[::1]:8443"));
        assert!(control_server_is_local("http://localhost:8080"));
        assert!(!control_server_is_local("https://control.example.com"));
    }

    fn test_binding(signature: &str, interface: Option<&str>) -> ControlRouteBinding {
        ControlRouteBinding {
            signature: vec![signature.to_string()],
            outbound_interface: interface.map(str::to_string),
            fail_closed: false,
        }
    }

    #[test]
    fn environment_route_binding_observes_route_without_interface_pinning() {
        let environment = control_route_binding(
            ControlProxyMode::Environment,
            Some("https://control.example.com"),
        );
        let direct = control_route_binding(
            ControlProxyMode::Direct,
            Some("https://control.example.com"),
        );
        assert_eq!(
            environment.signature, direct.signature,
            "Environment mode must observe the same physical route signature as Direct"
        );
        assert!(
            !environment.signature.is_empty(),
            "a non-local control server needs a real route observation baseline"
        );
        assert!(environment.outbound_interface.is_none());
        assert!(!environment.fail_closed);
    }

    #[tokio::test]
    async fn environment_route_observer_is_armed_for_non_local_control_server() {
        let (primary, candidate) = route_aware_control_http_clients(
            ControlProxyMode::Environment,
            "https://control.example.com",
            None,
        );
        assert!(primary.route_aware);
        assert!(candidate.route_aware);
    }

    #[test]
    fn route_stability_absorbs_empty_baseline_jitter_disconnect_and_recovery() {
        let empty = ControlRouteBinding {
            signature: Vec::new(),
            outbound_interface: None,
            fail_closed: false,
        };
        let route_a = test_binding("route-a", None);
        let route_b = test_binding("route-b", None);
        let mut pending = None;
        // First empty baseline: repeated empties are not a route change.
        assert!(observe_stable_route_change(&empty, &mut pending, empty.clone()).is_none());
        assert!(observe_stable_route_change(&empty, &mut pending, empty.clone()).is_none());
        // Transient jitter is cleared by the next baseline sample.
        assert!(observe_stable_route_change(&empty, &mut pending, route_a.clone()).is_none());
        assert!(observe_stable_route_change(&empty, &mut pending, empty.clone()).is_none());
        assert!(pending.is_none());
        // Two consecutive samples of the effective change produce one change.
        assert!(observe_stable_route_change(&empty, &mut pending, route_a.clone()).is_none());
        assert_eq!(
            observe_stable_route_change(&empty, &mut pending, route_a.clone()),
            Some(route_a.clone())
        );
        assert!(observe_stable_route_change(&route_a, &mut pending, route_a.clone()).is_none());
        assert!(pending.is_none());
        // Disconnect and recovery are separate effective changes.
        assert!(observe_stable_route_change(&route_a, &mut pending, empty.clone()).is_none());
        assert_eq!(
            observe_stable_route_change(&route_a, &mut pending, empty.clone()),
            Some(empty.clone())
        );
        assert!(observe_stable_route_change(&empty, &mut pending, route_a.clone()).is_none());
        assert_eq!(
            observe_stable_route_change(&empty, &mut pending, route_a.clone()),
            Some(route_a.clone())
        );
        // A later stable change is still detected exactly once.
        assert!(observe_stable_route_change(&route_a, &mut pending, route_b.clone()).is_none());
        assert_eq!(
            observe_stable_route_change(&route_a, &mut pending, route_b.clone()),
            Some(route_b.clone())
        );
        assert!(observe_stable_route_change(&route_b, &mut pending, route_b.clone()).is_none());
    }

    #[tokio::test(start_paused = true)]
    async fn environment_worker_rebuilds_once_and_discards_delayed_old_inspection() {
        use crate::control::network_change::{ControlNetworkChanges, ControlRouteChangeNotifier};
        use crate::control::ControlCommand;
        use std::sync::atomic::{AtomicUsize, Ordering};

        let changes = Arc::new(ControlNetworkChanges::default());
        let (commands, mut command_rx) = mpsc::unbounded_channel();
        let notifier = ControlRouteChangeNotifier::new(changes.clone(), commands);
        let timing = Arc::new(ServerClockEstimate::default());
        let empty = ControlRouteBinding {
            signature: Vec::new(),
            outbound_interface: None,
            fail_closed: false,
        };
        let route_a = test_binding("route-a", None);
        let route_b = test_binding("route-b", None);
        let (inspected_tx, mut inspected_rx) = mpsc::unbounded_channel();
        let calls = Arc::new(AtomicUsize::new(0));
        let (primary, candidate) = route_aware_control_http_clients_with_inspector(
            ControlProxyMode::Environment,
            "http://192.168.1.4:8080",
            Some(timing.clone()),
            false,
            Some(notifier),
            empty.clone(),
            move || -> RouteInspectionFuture {
                let _ = inspected_tx.send(());
                let index = calls.fetch_add(1, Ordering::SeqCst);
                let route_a = route_a.clone();
                let route_b = route_b.clone();
                match index {
                    0 | 1 => Box::pin(async move { Ok(route_a) }),
                    2 => Box::pin(async move {
                        tokio::time::sleep(Duration::from_millis(50)).await;
                        Ok(route_b)
                    }),
                    _ => Box::pin(async move { Ok(route_b.clone()) }),
                }
            },
        );
        let old_pool = primary.current_with_pool_id().unwrap().1;
        // Initial empty baseline tick: one route sample is not confirmed.
        inspected_rx.recv().await.unwrap();
        assert_eq!(primary.current_with_pool_id().unwrap().1, old_pool);
        assert!(command_rx.is_empty());
        // Advance one poll interval: second identical sample confirms route A.
        tokio::time::advance(CONTROL_ROUTE_POLL_INTERVAL).await;
        inspected_rx.recv().await.unwrap();
        let command = tokio::time::timeout(Duration::from_secs(1), command_rx.recv())
            .await
            .expect("confirmed route must wake control")
            .expect("command channel open");
        assert!(matches!(command, ControlCommand::NetworkChanged(_)));
        let new_pool = primary.current_with_pool_id().unwrap().1;
        assert_ne!(
            new_pool, old_pool,
            "pool must already be replaced when the wake command is observed"
        );
        assert_eq!(candidate.current_with_pool_id().unwrap().1, new_pool);
        assert!(timing.request_identity(Some(1), new_pool).is_some());
        let (edge, changed) = changes.begin_registration();
        assert!(changed);
        assert!(changes.take_pending(true).is_none());

        // Next tick starts a delayed inspection for route B. A forced Android
        // rebuild arrives while it is pending: the old future is dropped and
        // its eventual result is never applied or notified.
        tokio::time::advance(CONTROL_ROUTE_POLL_INTERVAL).await;
        inspected_rx.recv().await.unwrap();
        primary.notify_network_changed();
        inspected_rx.recv().await.unwrap();
        let forced_pool = primary.current_with_pool_id().unwrap().1;
        assert_ne!(forced_pool, new_pool);
        assert_eq!(candidate.current_with_pool_id().unwrap().1, forced_pool);
        assert!(command_rx.try_recv().is_err());
        tokio::time::advance(Duration::from_millis(100)).await;
        assert!(
            command_rx.try_recv().is_err(),
            "delayed old inspection must not create another route edge"
        );
        assert_eq!(primary.current_with_pool_id().unwrap().1, forced_pool);
        assert!(changes.take_pending(true).is_none());
        let _ = edge;

        // Dropping the clients stops the observer without another inspection.
        drop(primary);
        drop(candidate);
        assert!(
            tokio::time::timeout(Duration::from_secs(1), inspected_rx.recv())
                .await
                .unwrap()
                .is_none(),
            "observer must stop when its pools are dropped"
        );
    }

    #[test]
    fn route_pool_rebuild_requires_two_consecutive_observations() {
        let active = test_binding("network-a", Some("en0"));
        let replacement = test_binding("network-b", Some("en1"));
        let mut pending = None;

        assert!(observe_stable_route_change(&active, &mut pending, replacement.clone(),).is_none());
        assert!(observe_stable_route_change(&active, &mut pending, active.clone()).is_none());
        assert!(
            pending.is_none(),
            "a transient route sample must be cleared"
        );

        assert!(observe_stable_route_change(&active, &mut pending, replacement.clone(),).is_none());
        assert_eq!(
            observe_stable_route_change(&active, &mut pending, replacement.clone()),
            Some(replacement)
        );
    }

    #[test]
    fn tun_capture_without_physical_interface_fails_closed() {
        let state = build_control_http_pools(
            ControlProxyMode::Direct,
            "https://control.example.com",
            ControlRouteBinding {
                signature: vec!["1.1.1.1:utun23".to_string()],
                outbound_interface: None,
                fail_closed: true,
            },
            false,
        );
        assert!(state.primary.is_none());
        assert!(state.candidate.is_none());
        assert!(state
            .unavailable_reason
            .as_deref()
            .is_some_and(|reason| reason.contains("foreign TUN capture")));
    }

    /// Spin up a fake HTTP proxy that records every request line it sees and
    /// answers everything with 200.  Returns the proxy address and a channel
    /// carrying each observed request line.
    async fn fake_proxy() -> (String, tokio::sync::mpsc::UnboundedReceiver<String>) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap().to_string();
        let (seen_tx, seen_rx) = tokio::sync::mpsc::unbounded_channel();
        tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let seen_tx = seen_tx.clone();
                tokio::spawn(async move {
                    let mut buf = [0u8; 4096];
                    let Ok(n) = socket.read(&mut buf).await else {
                        return;
                    };
                    let head = String::from_utf8_lossy(&buf[..n]).to_string();
                    let first_line = head.lines().next().unwrap_or_default().to_string();
                    let _ = seen_tx.send(first_line);
                    let body = "HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok";
                    let _ = socket.write_all(body.as_bytes()).await;
                });
            }
        });
        (addr, seen_rx)
    }

    #[tokio::test]
    async fn control_redirect_does_not_forward_authenticated_post() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        const BODY: &str = "private-control-request-body";
        async fn read_post(socket: &mut tokio::net::TcpStream) -> String {
            let mut request = Vec::new();
            while !request.ends_with(BODY.as_bytes()) {
                assert!(request.len() < 4096, "fixture request must stay bounded");
                let mut chunk = [0u8; 1024];
                let read = socket.read(&mut chunk).await.unwrap();
                assert!(read > 0, "fixture request must include its complete body");
                request.extend_from_slice(&chunk[..read]);
            }
            String::from_utf8(request).unwrap()
        }

        let origin = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let destination = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin_url = format!("http://{}/control", origin.local_addr().unwrap());
        let location = format!("http://{}/redirected", destination.local_addr().unwrap());
        let (stop_tx, mut stop_rx) = tokio::sync::oneshot::channel::<()>();
        let original_request = async {
            let (mut socket, _) = origin.accept().await.unwrap();
            let request = read_post(&mut socket).await;
            let response = format!(
                "HTTP/1.1 307 Temporary Redirect\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            );
            socket.write_all(response.as_bytes()).await.unwrap();
            request
        };
        let redirected_request = async {
            tokio::select! {
                biased;
                accepted = destination.accept() => {
                    let (mut socket, _) = accepted.unwrap();
                    let request = read_post(&mut socket).await;
                    socket.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
                    Some(request)
                }
                _ = &mut stop_rx => None,
            }
        };
        let request = async {
            let client = control_http_client(ControlProxyMode::Direct).unwrap();
            let response = client
                .post(&origin_url)
                .bearer_auth("fixture-control-token")
                .body(BODY)
                .send()
                .await
                .unwrap();
            let _ = stop_tx.send(());
            response
        };
        let (original, redirected, response) =
            tokio::time::timeout(Duration::from_secs(5), async {
                tokio::join!(original_request, redirected_request, request)
            })
            .await
            .unwrap();

        assert!(original.starts_with("POST /control HTTP/1.1\r\n"));
        assert!(original
            .to_ascii_lowercase()
            .contains("authorization: bearer fixture-control-token\r\n"));
        assert!(original.ends_with(BODY));
        assert_eq!(response.status(), reqwest::StatusCode::TEMPORARY_REDIRECT);
        assert_eq!(response.url().as_str(), origin_url);
        assert!(
            redirected.is_none(),
            "Control POST body must not reach a redirect destination"
        );
    }

    async fn http_get_through(client: &reqwest::Client, url: &str) -> bool {
        match client.get(url).send().await {
            Ok(resp) => resp.status().is_success() || !resp.status().is_server_error(),
            Err(_) => false,
        }
    }

    #[tokio::test]
    #[allow(clippy::await_holding_lock)]
    async fn direct_mode_never_uses_ambient_http_proxy() {
        // The default policy is no_proxy: an ambient HTTP_PROXY must never
        // capture control-plane HTTP traffic.  The fake proxy must see ZERO
        // requests from the Direct-mode client even though the environment
        // points at it.
        let (proxy_addr, mut seen) = fake_proxy().await;
        let _lock = PROXY_ENV_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let old = std::env::var("HTTP_PROXY").ok();
        unsafe {
            std::env::set_var("HTTP_PROXY", proxy_addr.clone());
            std::env::set_var("http_proxy", proxy_addr.clone());
        }
        let direct =
            control_http_client(ControlProxyMode::Direct).expect("Direct-mode client must build");
        // The control endpoint is unreachable here; what matters is that the
        // request goes DIRECT (fails to connect) instead of via the proxy —
        // the fake proxy must never see a request.
        let _ = http_get_through(&direct, "http://127.0.0.1:1/control/health").await;
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
        assert!(
            seen.try_recv().is_err(),
            "the Direct-mode (no_proxy) client must never contact an ambient HTTP proxy, got {:?}",
            seen.try_recv()
        );
        match old {
            Some(old) => unsafe { std::env::set_var("HTTP_PROXY", old) },
            None => unsafe { std::env::remove_var("HTTP_PROXY") },
        }
        std::env::remove_var("http_proxy");
    }

    #[tokio::test]
    #[allow(clippy::await_holding_lock)]
    async fn environment_mode_uses_ambient_http_proxy() {
        // Explicitly opting into the environment must route control HTTP via
        // the ambient proxy (the proxy observes the request).
        let (proxy_addr, mut seen) = fake_proxy().await;
        let _lock = PROXY_ENV_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let old = std::env::var("HTTP_PROXY").ok();
        unsafe {
            std::env::set_var("HTTP_PROXY", proxy_addr.clone());
            std::env::set_var("http_proxy", proxy_addr.clone());
        }
        let env_client = control_http_client(ControlProxyMode::Environment)
            .expect("Environment-mode client must build");
        let _ = http_get_through(&env_client, "http://example.invalid/control/health").await;
        let line = tokio::time::timeout(std::time::Duration::from_secs(2), seen.recv())
            .await
            .expect("the Environment-mode client must reach the ambient proxy")
            .unwrap();
        assert!(
            line.contains("example.invalid") || line.starts_with("CONNECT"),
            "the proxy must observe the proxied control request, got: {line}"
        );
        match old {
            Some(old) => unsafe { std::env::set_var("HTTP_PROXY", old) },
            None => std::env::remove_var("HTTP_PROXY"),
        }
        std::env::remove_var("http_proxy");
    }
}
