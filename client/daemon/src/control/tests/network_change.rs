use super::*;

fn hint(generation: u64, identity: &str) -> AndroidNetworkChangeHint {
    AndroidNetworkChangeHint {
        kotlin_network_generation: generation,
        network_identity_hash: identity.into(),
    }
}

#[test]
fn burst_has_one_wakeup_and_registration_absorbs_the_latest_edge() {
    let changes = ControlNetworkChanges::default();
    assert!(changes.observe(hint(40, "old-service")));
    assert!(!changes.observe(hint(1, "new-service")));
    let (edge, changed) = changes.begin_registration();
    assert!(changed);
    assert_eq!(edge.as_ref().unwrap().network_identity_hash, "new-service");
    let published = std::cell::Cell::new(false);
    assert!(changes.commit_if_current(&edge, || published.set(true)));
    assert!(published.get());
    assert!(
        changes.take_pending(true).is_none(),
        "the queued wakeup must not revoke the just-completed registration"
    );
    assert!(
        changes.observe(hint(2, "next-network")),
        "a subsequent genuine handover must wake the owner"
    );
}

#[tokio::test]
async fn superseding_edge_cancels_registration_and_fences_its_late_result() {
    let changes = ControlNetworkChanges::default();
    changes.observe(hint(9, "previous"));
    let (edge, _) = changes.begin_registration();
    let mut cancelled = std::pin::pin!(changes.changed_since(&edge));
    assert!(futures_util::poll!(cancelled.as_mut()).is_pending());
    // Same generation/hash is still a different accepted publication; JNI
    // owns deduplication and a different service may restart these values.
    changes.observe(hint(9, "previous"));
    assert!(futures_util::poll!(cancelled.as_mut()).is_ready());
    assert!(!changes.commit_if_current(&edge, || panic!("stale auth published")));
    let (current, changed) = changes.begin_registration();
    assert!(changed);
    assert!(changes.commit_if_current(&current, || {}));
}

#[tokio::test]
async fn edge_before_notification_registration_is_not_a_lost_wakeup() {
    let changes = ControlNetworkChanges::default();
    let initial = changes.snapshot();
    changes.observe(hint(1, "new"));
    assert!(futures_util::poll!(Box::pin(changes.changed_since(&initial))).is_ready());
}

fn current_auth() -> CriticalControlAuth {
    CriticalControlAuth {
        wake_device_credential: false,
        wake_proxy_v1: false,
        accepted_peer_capabilities: PeerCapabilities::current(),
        base_url: "http://control.invalid".into(),
        token: "synthetic-credential".into(),
        self_node_id: "synthetic-node".into(),
        registration_seq: Some(7),
        signal_signing_identity: None,
    }
}

#[tokio::test]
async fn post_registration_state_writer_is_cancelled_and_cannot_republish_auth() {
    let changes = ControlNetworkChanges::default();
    changes.observe(hint(1, "old-network"));
    let (edge, _) = changes.begin_registration();
    let (auth, _auth_rx) = watch::channel(Some(current_auth()));
    let clock = ServerClockEstimate::default();
    let state = tokio::sync::RwLock::new(false);
    let reader = state.read().await;
    let mut work = std::pin::pin!(changes.during_registration(&edge, &auth, &clock, state.write()));
    assert!(futures_util::poll!(work.as_mut()).is_pending());
    assert!(
        state.try_read().is_err(),
        "the real writer must already be queued"
    );
    changes.observe(hint(2, "new-network"));
    assert!(futures_util::poll!(work.as_mut()).is_ready());
    assert!(auth.borrow().is_none());
    assert!(state.try_read().is_ok());
    assert!(
        !changes.commit_registration_if_current(&edge, &auth, &clock, || {
            auth.send_replace(Some(current_auth()));
        })
    );
    assert!(auth.borrow().is_none());
    drop(reader);
}

#[tokio::test]
async fn network_change_revokes_auth_but_preserves_successful_credential_response() {
    let changes = ControlNetworkChanges::default();
    changes.observe(hint(1, "old-network"));
    let (edge, _) = changes.begin_registration();
    let (auth, _auth_rx) = watch::channel(Some(current_auth()));
    let clock = ServerClockEstimate::default();
    let (issued, result) = tokio::sync::oneshot::channel();
    let mut credential =
        Box::pin(changes.finish_registration_side_effect(&edge, &auth, &clock, result));
    assert!(futures_util::poll!(credential.as_mut()).is_pending());
    changes.observe(hint(2, "new-network"));
    assert!(futures_util::poll!(credential.as_mut()).is_pending());
    assert!(
        auth.borrow().is_none(),
        "old auth is revoked before the credential response completes"
    );
    issued.send("issued-once").unwrap();
    assert_eq!(credential.await.unwrap(), "issued-once");
    assert!(!changes
        .commit_registration_if_current(&edge, &auth, &clock, || panic!("old auth revived")));
    let (current, _) = changes.begin_registration();
    assert!(
        changes.commit_registration_if_current(&current, &auth, &clock, || {
            let mut registration = current_auth();
            registration.token = "issued-once".into();
            auth.send_replace(Some(registration));
        })
    );
    assert_eq!(auth.borrow().as_ref().unwrap().token, "issued-once");
}

#[test]
fn confirmed_route_edges_dedupe_disconnect_recovery_and_never_force_rebuild() {
    let changes = ControlNetworkChanges::default();
    let route_a = vec!["route:a".to_string()];
    assert!(changes.observe_confirmed_route(route_a.clone()));
    assert!(
        !changes.observe_confirmed_route(route_a.clone()),
        "duplicate confirmed route must not queue another wakeup"
    );
    let edge = changes.take_pending(true).expect("route edge");
    assert!(edge.is_confirmed_route());
    assert!(!edge.requires_http_rebuild());
    assert!(changes.take_pending(true).is_none());

    // Disconnect (empty signature) and recovery each produce one edge.
    assert!(changes.observe_confirmed_route(Vec::new()));
    assert!(!changes.observe_confirmed_route(Vec::new()));
    let disconnect = changes.take_pending(true).expect("disconnect edge");
    assert!(disconnect.is_confirmed_route());
    assert!(!disconnect.requires_http_rebuild());
    assert!(changes.observe_confirmed_route(route_a.clone()));
    assert!(!changes.observe_confirmed_route(route_a.clone()));
    assert!(changes.take_pending(true).is_some());
    assert!(changes.take_pending(true).is_none());

    // A real Android edge still requires the explicit forced pool rebuild.
    assert!(changes.observe(hint(7, "android-network")));
    let android = changes.take_pending(true).expect("android edge");
    assert!(android.requires_http_rebuild());
}

#[tokio::test(start_paused = true)]
async fn route_notifier_sends_one_command_per_effective_change_and_timeout_wakes() {
    let changes = Arc::new(ControlNetworkChanges::default());
    let (commands, mut command_rx) = mpsc::unbounded_channel();
    let notifier = ControlRouteChangeNotifier::new(changes.clone(), commands);
    assert!(notifier.notify(vec!["route:a".to_string()]));
    assert!(!notifier.notify(vec!["route:a".to_string()]));
    assert!(matches!(
        command_rx.try_recv(),
        Ok(ControlCommand::NetworkChanged(_))
    ));
    assert!(command_rx.try_recv().is_err());
    let edge = changes.take_pending(true);
    assert!(
        edge.is_some(),
        "control loop consumes the queued route edge"
    );

    // A transient jitter/duplicate is suppressed; a real edge wakes a
    // backoff wait immediately without waiting for the deadline.
    let started = tokio::time::Instant::now();
    let wait = async {
        changes
            .changed_since_or_timeout(&edge, Duration::from_secs(300))
            .await
    };
    tokio::pin!(wait);
    assert!(futures_util::poll!(wait.as_mut()).is_pending());
    assert!(notifier.notify(vec!["route:b".to_string()]));
    assert!(wait.await);
    assert_eq!(tokio::time::Instant::now(), started);
}

#[tokio::test(start_paused = true)]
async fn empty_route_baseline_and_duplicate_edges_do_not_create_reconnect_storm() {
    let changes = ControlNetworkChanges::default();
    // Empty initial baseline: repeated empty samples do not create an edge.
    assert!(!changes.observe_confirmed_route(Vec::new()));
    assert!(!changes.observe_confirmed_route(Vec::new()));
    assert!(changes.snapshot().is_none());
    let (empty_edge, changed) = changes.begin_registration();
    assert!(empty_edge.is_none());
    assert!(!changed);
    // One effective route change and one wakeup; duplicate sampling suppresses.
    assert!(changes.observe_confirmed_route(vec!["route:a".to_string()]));
    assert!(!changes.observe_confirmed_route(vec!["route:a".to_string()]));
    let edge = changes.take_pending(true);
    assert!(edge.is_some(), "first route edge");
    let (_registration_edge, changed) = changes.begin_registration();
    assert!(!changed, "consumed edge must not re-arm registration");
    assert!(changes.commit_if_current(&edge, || {}));
    // Later effective change invalidates old edge and queues one new wakeup.
    assert!(changes.observe_confirmed_route(vec!["route:b".to_string()]));
    assert!(!changes.commit_if_current(&edge, || {}));
    assert!(!changes.observe_confirmed_route(vec!["route:b".to_string()]));
    let next = changes.take_pending(true);
    assert!(next.is_some(), "second route edge");
    assert!(changes.take_pending(true).is_none());
    assert!(!changes.observe_confirmed_route(vec!["route:b".to_string()]));
}

#[tokio::test(start_paused = true)]
async fn backoff_wait_times_out_false_without_duplicate_route_edge() {
    let changes = ControlNetworkChanges::default();
    assert!(changes.observe_confirmed_route(vec!["route:a".to_string()]));
    let edge = changes.take_pending(true);
    let started = tokio::time::Instant::now();
    assert!(
        !changes
            .changed_since_or_timeout(&edge, Duration::from_secs(5))
            .await
    );
    assert!(started.elapsed() >= Duration::from_secs(5));
    let _ = changes.take_pending(true);
}

#[tokio::test(start_paused = true)]
async fn simultaneous_android_and_route_edges_keep_one_wake_and_fence_old_registration() {
    // Android edge queues the single wake; a confirmed route edge arriving
    // before consumption must still replace the authoritative latest identity.
    let changes = ControlNetworkChanges::default();
    let android_old = changes.snapshot();
    assert!(changes.observe(AndroidNetworkChangeHint {
        kotlin_network_generation: 7,
        network_identity_hash: "android-a".into(),
    }));
    assert!(
        !changes.observe_confirmed_route(vec!["route:a".to_string()]),
        "a pending Android wake must not be duplicated by a simultaneous route edge"
    );
    let (latest, changed) = changes.begin_registration();
    assert!(changed);
    let latest = latest.expect("latest edge must exist");
    assert!(latest.is_confirmed_route());
    assert!(!latest.requires_http_rebuild());
    assert!(
        !changes.commit_if_current(&android_old, || {}),
        "old Android snapshot must not commit after the simultaneous route edge"
    );
    assert!(changes.commit_if_current(&Some(changes.snapshot().unwrap()), || {}));
    assert!(!changes.observe_confirmed_route(vec!["route:a".to_string()]));

    // Reverse order: confirmed route first, then Android hint; the latest
    // Android edge still requires the pre-rebuild HTTP pool path.
    let changes = ControlNetworkChanges::default();
    assert!(changes.observe_confirmed_route(vec!["route:b".to_string()]));
    let route_old = changes.snapshot();
    assert!(
        changes.observe(AndroidNetworkChangeHint {
            kotlin_network_generation: 8,
            network_identity_hash: "android-b".into(),
        }) == false
    );
    let (latest, changed) = changes.begin_registration();
    assert!(changed);
    let latest = latest.expect("latest edge must exist");
    assert!(latest.is_confirmed_route() == false);
    assert!(latest.requires_http_rebuild());
    assert!(!changes.commit_if_current(&route_old, || {}));
    assert!(changes.commit_if_current(&Some(changes.snapshot().unwrap()), || {}));
    assert!(
        changes.take_pending(true).is_none(),
        "begin_registration already consumed the simultaneous latest edge"
    );
}
