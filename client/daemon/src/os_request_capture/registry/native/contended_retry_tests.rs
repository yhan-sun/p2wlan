//! Pure outcome disposition and negative metadata scheduling only.
//! No KernelRead, Full, SystemTun write, current owner or positive credit is minted.
use super::completion::{completion_action, CompletionAction};
use super::*;
use crate::os_request_capture::plan::RegistrationPlan;
use crate::overlay_requests::{
    OverlayCreditLockSite as LockSite, OverlayCreditReceipt, OverlayCreditStale,
    OverlayCreditUnknown,
};
use serde_json::json;
use std::time::Duration;

const PRODUCER: [u8; 16] = [0x33; 16];

fn scope_document(protocol: &str) -> serde_json::Value {
    json!({"schema_version":1,"capture_id":"11".repeat(16),
        "producer_scope":"33".repeat(16),"flows":[{
            "protocol":protocol,"kind":"request","peer_id":"contended-retry-peer",
            "run_nonce":"44".repeat(16),"round_nonce":"55".repeat(16),
            "bind_ip":"10.21.1.2","bind_port":32123,"target_ip":"10.21.1.3","target_port":43210,
            "payload_bytes":128,"request_nonces":(1..=8).map(|i|format!("{i:032x}")).collect::<Vec<_>>()}]})
}

async fn scope(
    protocol: &str,
) -> (
    crate::os_request_capture::control::CaptureSetup,
    std::os::unix::net::UnixStream,
) {
    let (setup, parent) = super::super::full::tests::descriptor_scope().await;
    setup
        .session
        .register(
            RegistrationPlan::decode(&serde_json::to_vec(&scope_document(protocol)).unwrap())
                .unwrap(),
        )
        .unwrap();
    (setup, parent)
}

#[test]
fn normal_fresh_credit_is_terminal() {
    let outcome = Outcome::Fresh(OverlayCreditReceipt {
        generation: 0,
        path: crate::peer::NetworkPath::Relay,
        attempt_id: 1,
        committed_at: std::time::Instant::now(),
        first_usable_new: false,
        fallback_reason: None,
    });
    assert_eq!(completion_action(&outcome), CompletionAction::Terminal);
}

#[test]
fn contended_credit_defers_for_every_peer_lock_site() {
    for site in [
        LockSite::RoomAuthority,
        LockSite::Emit,
        LockSite::Epoch,
        LockSite::Sessions,
        LockSite::Connections,
        LockSite::Membership,
        LockSite::Quarantine,
        LockSite::UdpSlot,
        LockSite::DirectPolicy,
        LockSite::DirectSocket,
        LockSite::DirectPublication,
        LockSite::RelaySlot,
        LockSite::RelayRoutes,
        LockSite::RelayLive,
        LockSite::RelayClose,
    ] {
        assert_eq!(
            completion_action(&Outcome::Contended(site)),
            CompletionAction::RetryContended
        );
    }
}

#[test]
fn missing_credit_remains_terminal() {
    for reason in [
        OverlayCreditUnknown::OriginalSource,
        OverlayCreditUnknown::OriginalPublication,
        OverlayCreditUnknown::OriginalAuthorization,
        OverlayCreditUnknown::MixedPath,
        OverlayCreditUnknown::RoomAuthority,
        OverlayCreditUnknown::CrossRelayClient,
    ] {
        assert_eq!(
            completion_action(&Outcome::Unknown(reason)),
            CompletionAction::Terminal
        );
    }
}

#[test]
fn late_original_window_remains_terminal() {
    assert_eq!(
        completion_action(&Outcome::Stale(OverlayCreditStale::OriginalWindow)),
        CompletionAction::Terminal
    );
}

#[test]
fn cross_generation_remains_terminal() {
    assert_eq!(
        completion_action(&Outcome::Stale(OverlayCreditStale::Generation)),
        CompletionAction::Terminal
    );
}

#[test]
fn duplicate_once_remains_terminal() {
    assert_eq!(
        completion_action(&Outcome::AlreadyCommitted),
        CompletionAction::Terminal
    );
}

#[tokio::test]
async fn contended_retry_keeps_slot_open_and_clears_only_after_retry_window() {
    let (setup, _parent) = scope("udp").await;
    setup.session.pending_full.request_retry();
    assert!(setup.session.contended_retry_pending());
    assert!(setup.session.metadata_completion_pending());
    assert!(!setup.session.full_completion_pending());
    let before = serde_json::to_value(setup.session.snapshot().unwrap()).unwrap();
    assert!(before["requests"]
        .as_array()
        .unwrap()
        .iter()
        .all(|row| row["native_credit"].is_null()));
    setup.session.complete_pending_fulls();
    assert!(!setup.session.contended_retry_pending());
    assert!(!setup.session.metadata_completion_pending());
    let after = serde_json::to_value(setup.session.snapshot().unwrap()).unwrap();
    assert!(after["requests"]
        .as_array()
        .unwrap()
        .iter()
        .all(|row| row["native_credit"].is_null()));
}

#[tokio::test]
async fn contended_retry_wait_is_bounded_by_original_deadline_without_new_credit() {
    let (setup, _parent) = scope("tcp").await;
    setup.session.pending_full.request_retry();
    let started = tokio::time::Instant::now();
    let end = started + Duration::from_millis(25);
    let result = setup.session.wait_original_outcomes(PRODUCER, end).await;
    assert!(matches!(result, Err(CaptureFailure::ControlNotReady)));
    assert!(started.elapsed() >= Duration::from_millis(20));
    let value = serde_json::to_value(setup.session.snapshot().unwrap()).unwrap();
    assert!(value["requests"]
        .as_array()
        .unwrap()
        .iter()
        .all(|row| row["native_credit"].is_null()));
}
