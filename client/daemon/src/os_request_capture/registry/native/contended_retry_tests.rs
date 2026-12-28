//! Outcome disposition plus deterministic production completion scheduling.
//! The retry fixture uses the real PeerManager/WireGuardTransport Emit gate and
//! the real OriginalKernelOnce consume. It does not mint a KernelRead, Full,
//! SystemTun write or current-owner permit.
use super::completion::{completion_action, CompletionAction};
use super::*;
use crate::control::PeerInfo;
use crate::os_request_capture::plan::RegistrationPlan;
use crate::os_request_capture::{TestCompletionCallback, TestCompletionStep};
use crate::overlay_requests::{
    OverlayCreditLockSite as LockSite, OverlayCreditReceipt, OverlayCreditStale,
    OverlayCreditUnknown,
};
use crate::transport::{OriginalKernelEmitFailure, OriginalKernelTransportCurrent};
use serde_json::json;
use std::io::Write;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tokio::sync::RwLock;

const PRODUCER: [u8; 16] = [0x33; 16];
const EMIT_PEER: &str = "emit-retry-peer";
const EMIT_TARGET: &str = "10.21.1.3";

fn scope_document(protocol: &str, peer: &str) -> serde_json::Value {
    json!({"schema_version":1,"capture_id":"11".repeat(16),
        "producer_scope":"33".repeat(16),"flows":[{
            "protocol":protocol,"kind":"request","peer_id":peer,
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
            RegistrationPlan::decode(
                &serde_json::to_vec(&scope_document(protocol, "contended-retry-peer")).unwrap(),
            )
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

struct EmitFixture {
    setup: crate::os_request_capture::control::CaptureSetup,
    _parent: std::os::unix::net::UnixStream,
    _peers: Arc<PeerManager>,
    transport: crate::transport::WireGuardTransport,
    _udp: Arc<RwLock<Option<crate::udp::UdpTransport>>>,
    _relay: Arc<RwLock<Option<crate::relay::RelayTransport>>>,
    _room: Arc<crate::rooms::RoomAuthorization>,
}

async fn emit_scope() -> EmitFixture {
    let peers = Arc::new(PeerManager::new(
        crate::Config::generate_default("http://ctrl.test", "default").unwrap(),
    ));
    peers
        .add_peer(&PeerInfo {
            node_id: EMIT_PEER.into(),
            public_key: "test-emit-member".into(),
            endpoint: "127.0.0.1:44321".into(),
            virtual_ip: EMIT_TARGET.into(),
            online: true,
            ..Default::default()
        })
        .await;
    let (mut parent, child) = std::os::unix::net::UnixStream::pair().unwrap();
    child.set_nonblocking(true).unwrap();
    let mut encoded = serde_json::to_vec(&scope_document("udp", EMIT_PEER)).unwrap();
    encoded.push(b'\n');
    parent.write_all(&encoded).unwrap();
    let setup = crate::os_request_capture::control::CaptureSetup::from_owned_descriptor(
        child.into(),
        &peers,
    )
    .await
    .unwrap();
    let (transport, _outbound) = crate::transport::WireGuardTransport::new();
    let udp = Arc::new(RwLock::new(None));
    let relay = Arc::new(RwLock::new(None));
    let room = Arc::new(crate::rooms::RoomAuthorization::new("default"));
    setup
        .session
        .bind_original_current_owners(&transport, &udp, &relay, &room);
    EmitFixture {
        setup,
        _parent: parent,
        _peers: peers,
        transport,
        _udp: udp,
        _relay: relay,
        _room: room,
    }
}

struct EmitState {
    owners: OriginalKernelTransportCurrent,
    attempts: usize,
    commits: usize,
    committed: bool,
    commit_ns: Option<u64>,
}

fn install_emit_hook(
    fixture: &EmitFixture,
    deadline: Instant,
    stale_generation: Arc<std::sync::atomic::AtomicBool>,
    normal_done: Arc<std::sync::atomic::AtomicUsize>,
) -> Arc<Mutex<EmitState>> {
    let state = Arc::new(Mutex::new(EmitState {
        owners: fixture
            .transport
            .original_kernel_transport_owners()
            .upgrade()
            .unwrap(),
        attempts: 0,
        commits: 0,
        committed: false,
        commit_ns: None,
    }));
    let hook_state = state.clone();
    let callback: TestCompletionCallback = Box::new(move |_flow, slot| {
        if slot != 0 {
            normal_done.fetch_add(1, Ordering::SeqCst);
            return Some(TestCompletionStep::Ready {
                outcome: Outcome::Stale(Stale::Generation),
                owner_check: "test_unrelated_terminal",
                committed: false,
                commit_ns: None,
            });
        }
        let mut state = hook_state.lock().unwrap();
        state.attempts += 1;
        if stale_generation.load(Ordering::Acquire) {
            return Some(TestCompletionStep::Ready {
                outcome: Outcome::Stale(Stale::Generation),
                owner_check: "test_generation_replaced",
                committed: false,
                commit_ns: None,
            });
        }
        if Instant::now() >= deadline {
            return Some(TestCompletionStep::Ready {
                outcome: Outcome::Stale(Stale::OriginalWindow),
                owner_check: "test_window_expired",
                committed: false,
                commit_ns: None,
            });
        }
        match state.owners.try_emit_guard(EMIT_PEER, None) {
            Err(OriginalKernelEmitFailure::Emit | OriginalKernelEmitFailure::Registry) => {
                Some(TestCompletionStep::Contended)
            }
            Ok(_guard) => {
                let consumed = {
                    let EmitState {
                        committed,
                        commit_ns,
                        ..
                    } = &mut *state;
                    let mut once = OriginalKernelOnce {
                        committed,
                        commit_ns,
                    };
                    once.consume_for_test(1)
                };
                assert!(consumed, "original once must consume once");
                state.commits += 1;
                Some(TestCompletionStep::Ready {
                    outcome: Outcome::Fresh(OverlayCreditReceipt {
                        generation: 0,
                        path: crate::peer::NetworkPath::Relay,
                        attempt_id: 1,
                        committed_at: Instant::now(),
                        first_usable_new: true,
                        fallback_reason: None,
                    }),
                    owner_check: "test_emit_commit",
                    committed: state.committed,
                    commit_ns: state.commit_ns,
                })
            }
        }
    });
    fixture.setup.session.install_test_completion(callback);
    state
}

fn prepare_first(fixture: &EmitFixture) {
    let mut batch = completion::NativeCompletionBatch::new();
    fixture
        .setup
        .session
        .prepare_original_frames(0, &[0], &mut batch);
    batch.finish(&fixture.setup.session);
}

fn assert_terminal(fixture: &EmitFixture, expected: &str, committed: bool) -> (bool, Option<u64>) {
    let state = fixture.setup.session.state.lock().unwrap();
    let outcome = state.flows[0].requests[0]
        .native_credit
        .as_ref()
        .expect("terminal outcome");
    assert!(
        format!("{:?}", outcome.outcome).starts_with(expected),
        "unexpected outcome: {:?}",
        outcome.outcome
    );
    assert_eq!(outcome.committed, committed);
    assert!(!state.flows[0].requests[0].native_credit.retry_pending());
    (outcome.committed, outcome.commit_ns)
}

#[tokio::test]
async fn contended_retry_keeps_signal_open_until_retry_state_is_terminal() {
    let (setup, _parent) = scope("udp").await;
    setup.session.pending_full.request_retry();
    assert!(setup.session.contended_retry_pending());
    assert!(setup.session.metadata_completion_pending());
    assert!(!setup.session.normal_completion_pending());
    assert!(setup.session.contended_retry_due().is_some());
    let before = serde_json::to_value(setup.session.snapshot().unwrap()).unwrap();
    assert!(before["requests"]
        .as_array()
        .unwrap()
        .iter()
        .all(|row| row["native_credit"].is_null()));
    setup.session.complete_contended_retries();
    assert!(!setup.session.contended_retry_pending());
    assert_eq!(setup.session.contended_retry_due(), None);
    assert!(!setup.session.metadata_completion_pending());
    let after = serde_json::to_value(setup.session.snapshot().unwrap()).unwrap();
    assert!(after["requests"]
        .as_array()
        .unwrap()
        .iter()
        .all(|row| row["native_credit"].is_null()));
}

#[tokio::test]
async fn retry_request_between_scan_and_clear_is_not_overwritten() {
    let (setup, _parent) = scope("udp").await;
    let session = setup.session.clone();
    setup.session.pending_full.request_retry();
    super::super::full_completion::on_next_retry_scan_for_test(move || {
        let producer = session.clone();
        std::thread::spawn(move || producer.pending_full.request_retry())
            .join()
            .unwrap();
    });
    // The scan observed no slot, then a concurrent producer requested retry
    // before the consumer could clear. The request must survive unchanged.
    setup.session.complete_contended_retries();
    assert!(setup.session.contended_retry_pending());
    assert!(setup.session.contended_retry_due().is_some());
    // No slot is pending now; the next attempt may clear only its own generation.
    setup.session.complete_contended_retries();
    assert!(!setup.session.contended_retry_pending());
    assert_eq!(setup.session.contended_retry_due(), None);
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

#[tokio::test]
async fn actual_emit_contention_release_commits_once_within_original_window() {
    let fixture = emit_scope().await;
    let emit_guard = fixture
        .transport
        .try_acquire_outbound_emit_guard(EMIT_PEER)
        .expect("real peer emit guard");
    let deadline = Instant::now() + Duration::from_secs(1);
    let state = install_emit_hook(
        &fixture,
        deadline,
        Arc::new(std::sync::atomic::AtomicBool::new(false)),
        Arc::new(std::sync::atomic::AtomicUsize::new(0)),
    );
    prepare_first(&fixture);
    assert!(fixture.setup.session.contended_retry_pending());
    assert!(fixture.setup.session.test_native_terminal(0, 0).is_none());
    assert_eq!(state.lock().unwrap().attempts, 1);
    assert_eq!(state.lock().unwrap().commits, 0);
    // A second retry while the real emit guard is still held remains provisional.
    fixture.setup.session.complete_contended_retries();
    assert!(fixture.setup.session.test_native_terminal(0, 0).is_none());
    assert_eq!(state.lock().unwrap().attempts, 2);
    assert_eq!(state.lock().unwrap().commits, 0);
    drop(emit_guard);
    assert!(Instant::now() < deadline);
    fixture.setup.session.complete_contended_retries();
    let (committed, commit_ns) = assert_terminal(&fixture, "Fresh(", true);
    assert!(committed && commit_ns == Some(1));
    {
        let guard = state.lock().unwrap();
        assert_eq!(guard.commits, 1);
        assert_eq!(guard.attempts, 3);
    }
    assert!(!fixture.setup.session.contended_retry_pending());
    // A terminal slot is never committed again, even if retry is requested.
    fixture.setup.session.pending_full.request_retry();
    fixture.setup.session.complete_contended_retries();
    assert_eq!(state.lock().unwrap().commits, 1);
    assert_eq!(state.lock().unwrap().attempts, 3);
}

#[tokio::test]
async fn actual_emit_held_past_original_deadline_cannot_backfill_after_release() {
    let fixture = emit_scope().await;
    let emit_guard = fixture
        .transport
        .try_acquire_outbound_emit_guard(EMIT_PEER)
        .expect("real peer emit guard");
    let deadline = Instant::now() + Duration::from_millis(25);
    let state = install_emit_hook(
        &fixture,
        deadline,
        Arc::new(std::sync::atomic::AtomicBool::new(false)),
        Arc::new(std::sync::atomic::AtomicUsize::new(0)),
    );
    prepare_first(&fixture);
    assert!(fixture.setup.session.contended_retry_pending());
    while Instant::now() < deadline + Duration::from_millis(5) {
        tokio::time::sleep(Duration::from_millis(2)).await;
    }
    // The real Emit guard is still held when the original window expires.
    fixture.setup.session.complete_contended_retries();
    let (committed, commit_ns) = assert_terminal(&fixture, "Stale(OriginalWindow)", false);
    assert!(!committed && commit_ns.is_none());
    assert_eq!(state.lock().unwrap().commits, 0);
    let expired_attempts = state.lock().unwrap().attempts;
    assert!(expired_attempts >= 1);
    drop(emit_guard);
    fixture.setup.session.pending_full.request_retry();
    fixture.setup.session.complete_contended_retries();
    assert_eq!(state.lock().unwrap().attempts, expired_attempts);
    assert_eq!(state.lock().unwrap().commits, 0);
    let _ = assert_terminal(&fixture, "Stale(OriginalWindow)", false);
}

#[tokio::test]
async fn generation_replacement_keeps_stale_generation_terminal_without_backfill() {
    let fixture = emit_scope().await;
    let emit_guard = fixture
        .transport
        .try_acquire_outbound_emit_guard(EMIT_PEER)
        .expect("real peer emit guard");
    let stale_generation = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let state = install_emit_hook(
        &fixture,
        Instant::now() + Duration::from_secs(1),
        stale_generation.clone(),
        Arc::new(std::sync::atomic::AtomicUsize::new(0)),
    );
    prepare_first(&fixture);
    assert!(fixture.setup.session.contended_retry_pending());
    stale_generation.store(true, Ordering::Release);
    drop(emit_guard);
    fixture.setup.session.complete_contended_retries();
    let (committed, commit_ns) = assert_terminal(&fixture, "Stale(Generation)", false);
    assert!(!committed && commit_ns.is_none());
    assert_eq!(state.lock().unwrap().commits, 0);
    let attempts = state.lock().unwrap().attempts;
    assert_eq!(attempts, 2);
    fixture.setup.session.pending_full.request_retry();
    fixture.setup.session.complete_contended_retries();
    assert_eq!(state.lock().unwrap().attempts, attempts);
    assert_eq!(state.lock().unwrap().commits, 0);
    let _ = assert_terminal(&fixture, "Stale(Generation)", false);
}
