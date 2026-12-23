// Included inside `udp_direct_tests`: route-change confirmation and sampler
// regressions live here to keep `udp_direct.rs` within the module-size budget.

#[test]
fn empty_route_baseline_detects_route_recovery_after_confirmation() {
    let route = vec!["default:en0:192.168.1.1".to_string()];
    let mut confirmation = RouteChangeConfirmation::new(Vec::new());

    // Offline startup observes no routes; the first non-empty sample only
    // becomes pending rather than being absorbed forever as a baseline.
    assert_eq!(confirmation.observe(Vec::new()), None);
    assert_eq!(confirmation.observe(route.clone()), None);
    // A transient empty sample clears pending but keeps the empty baseline.
    assert_eq!(confirmation.observe(Vec::new()), None);
    assert_eq!(confirmation.observe(route.clone()), None);
    assert_eq!(confirmation.observe(route.clone()), Some(route.clone()));
    // The confirmation updates the baseline; repeated samples of the same
    // recovered route cannot request a second recovery/generation switch.
    assert_eq!(confirmation.observe(route.clone()), None);
    assert_eq!(confirmation.observe(route), None);
}

#[test]
fn route_change_requires_two_matching_nonempty_observations() {
    let baseline = vec!["default:en0:192.168.1.1".to_string()];
    let changed = vec!["default:en5:192.168.0.1".to_string()];
    let mut confirmation = RouteChangeConfirmation::new(baseline.clone());

    assert_eq!(confirmation.observe(Vec::new()), None);
    assert_eq!(confirmation.observe(changed.clone()), None);
    assert_eq!(confirmation.observe(baseline), None);
    assert_eq!(confirmation.observe(changed.clone()), None);
    assert_eq!(confirmation.observe(changed.clone()), Some(changed));
}

#[test]
fn startup_stable_or_empty_route_never_requests_generation_switch() {
    let route = vec!["default:en0:192.168.1.1".to_string()];
    let mut populated = RouteChangeConfirmation::new(route.clone());
    for _ in 0..4 {
        assert_eq!(populated.observe(route.clone()), None);
    }
    let mut offline = RouteChangeConfirmation::new(Vec::new());
    for _ in 0..4 {
        assert_eq!(offline.observe(Vec::new()), None);
    }
    // Empty observations interleaved after a stable bind do not turn the
    // current route into a change when the same route returns.
    assert_eq!(populated.observe(Vec::new()), None);
    assert_eq!(populated.observe(route), None);
}

#[test]
fn transient_first_nonempty_route_then_disappearance_does_not_recover() {
    let route = vec!["default:en0:192.168.1.1".to_string()];
    let mut confirmation = RouteChangeConfirmation::new(Vec::new());
    assert_eq!(confirmation.observe(Vec::new()), None);
    assert_eq!(confirmation.observe(route.clone()), None);
    assert_eq!(confirmation.observe(Vec::new()), None);
    // The first non-empty reading was transient: recovery still requires
    // two fresh matching non-empty samples.
    assert_eq!(confirmation.observe(route.clone()), None);
    assert_eq!(confirmation.observe(route.clone()), Some(route));
}

#[test]
fn continuous_route_changes_and_revert_to_original_are_debounced() {
    let original = vec!["default:en0:192.168.1.1".to_string()];
    let route_b = vec!["default:en5:192.168.0.1".to_string()];
    let route_c = vec!["default:en7:10.0.0.1".to_string()];
    let mut confirmation = RouteChangeConfirmation::new(original.clone());

    assert_eq!(confirmation.observe(route_b.clone()), None);
    assert_eq!(confirmation.observe(route_c.clone()), None);
    assert_eq!(confirmation.observe(original.clone()), None);
    assert_eq!(confirmation.observe(route_b), None);
    assert_eq!(confirmation.observe(route_c.clone()), None);
    assert_eq!(confirmation.observe(route_c.clone()), Some(route_c.clone()));
    // A confirmed baseline is one-shot; further identical samples are not
    // another recovery request.
    assert_eq!(confirmation.observe(route_c.clone()), None);
    // A new stable change after recovery is confirmed once more.
    assert_eq!(confirmation.observe(original.clone()), None);
    assert_eq!(confirmation.observe(original.clone()), Some(original));
}

#[tokio::test(start_paused = true)]
async fn offline_startup_sampler_recovers_after_two_stable_nonempty_samples() {
    let route = vec!["default:en0:192.168.1.1".to_string()];
    let samples = std::cell::RefCell::new(std::collections::VecDeque::from([
        Vec::new(),
        Vec::new(),
        route.clone(),
        route.clone(),
    ]));
    let count = AtomicUsize::new(0);
    let changed = timeout(
        Duration::from_secs(8),
        wait_for_network_route_change_with_sampler(Vec::new(), || {
            count.fetch_add(1, Ordering::SeqCst);
            std::future::ready(samples.borrow_mut().pop_front().unwrap_or_default())
        }),
    )
    .await
    .expect("offline startup must eventually report the recovered route");
    assert_eq!(changed, route);
    assert_eq!(count.load(Ordering::SeqCst), 4);
}

#[tokio::test(start_paused = true)]
async fn transient_first_route_sampler_does_not_request_recovery() {
    let route = vec!["default:en0:192.168.1.1".to_string()];
    let samples = std::cell::RefCell::new(std::collections::VecDeque::from([
        Vec::new(),
        route.clone(),
        Vec::new(),
        Vec::new(),
    ]));
    let count = AtomicUsize::new(0);
    let result = timeout(
        Duration::from_millis(3500),
        wait_for_network_route_change_with_sampler(Vec::new(), || {
            count.fetch_add(1, Ordering::SeqCst);
            std::future::ready(samples.borrow_mut().pop_front().unwrap_or_default())
        }),
    )
    .await;
    assert!(
        result.is_err(),
        "a one-sample route blip must not trigger recovery"
    );
    assert!(count.load(Ordering::SeqCst) >= 3);
}

#[tokio::test(start_paused = true)]
async fn continuous_route_sampler_reports_only_one_confirmed_change() {
    let original = vec!["default:en0:192.168.1.1".to_string()];
    let route_b = vec!["default:en5:192.168.0.1".to_string()];
    let route_c = vec!["default:en7:10.0.0.1".to_string()];
    let samples = std::cell::RefCell::new(std::collections::VecDeque::from([
        route_b.clone(),
        route_c.clone(),
        original.clone(),
        route_b,
        route_c.clone(),
        route_c.clone(),
    ]));
    let count = AtomicUsize::new(0);
    let changed = timeout(
        Duration::from_secs(10),
        wait_for_network_route_change_with_sampler(original.clone(), || {
            count.fetch_add(1, Ordering::SeqCst);
            std::future::ready(samples.borrow_mut().pop_front().unwrap_or_default())
        }),
    )
    .await
    .expect("stable non-original route must be confirmed once");
    assert_eq!(changed, route_c);
    assert_eq!(count.load(Ordering::SeqCst), 6);
}

#[tokio::test(start_paused = true)]
async fn repeated_route_samples_after_recovery_do_not_retrigger_sampler() {
    let route = vec!["default:en0:192.168.1.1".to_string()];
    let count = AtomicUsize::new(0);
    let result = timeout(
        Duration::from_millis(3200),
        wait_for_network_route_change_with_sampler(route.clone(), || {
            count.fetch_add(1, Ordering::SeqCst);
            std::future::ready(route.clone())
        }),
    )
    .await;
    assert!(
        result.is_err(),
        "stable baseline must not request another recovery"
    );
    assert!(count.load(Ordering::SeqCst) >= 2);
}
