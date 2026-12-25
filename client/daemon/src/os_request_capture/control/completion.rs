//! Interleave bounded completion metadata with the same original control read.
use super::{read_line, CaptureFailure, CaptureSession};
use std::sync::Arc;

pub(super) async fn next_line(
    stream: &mut tokio::net::UnixStream,
    pending: &mut Vec<u8>,
    input_bytes: &mut usize,
    end: tokio::time::Instant,
    session: &Arc<CaptureSession>,
) -> Result<Option<Vec<u8>>, CaptureFailure> {
    let read = read_line(stream, pending, input_bytes, end);
    #[cfg(any(target_os = "linux", all(unix, test)))]
    {
        tokio::pin!(read);
        let mut read_first = false;
        loop {
            let now = tokio::time::Instant::now();
            if now >= end {
                return Err(CaptureFailure::ControlNotReady);
            }
            // The retry due point lives in the completion signal and therefore
            // survives command callbacks and next_line restarts. Continuous
            // notifications or buffered commands cannot move it.
            if let Some(due) = session.contended_retry_due() {
                if now >= due {
                    session.complete_contended_retries();
                    read_first = false;
                    continue;
                }
            }
            let retry_at = session.contended_retry_due();
            let retry_wait_at = retry_at.unwrap_or(end).min(end);
            if read_first {
                tokio::select! {
                    biased;
                    _ = tokio::time::sleep_until(retry_wait_at), if retry_at.is_some() => {
                        if tokio::time::Instant::now() < end {
                            session.complete_contended_retries();
                        }
                        read_first = false;
                    },
                    _ = session.contended_retry_ready() => {},
                    result = &mut read => return result,
                    _ = session.full_completion_ready() => {
                        if session.normal_completion_pending() {
                            session.complete_pending_fulls();
                        }
                    },
                    _ = session.full_metadata_released(), if session.normal_completion_pending() => {
                        if session.normal_completion_pending() {
                            session.complete_pending_fulls();
                        }
                    },
                }
            } else {
                tokio::select! {
                    biased;
                    _ = tokio::time::sleep_until(retry_wait_at), if retry_at.is_some() => {
                        if tokio::time::Instant::now() < end {
                            session.complete_contended_retries();
                        }
                        read_first = false;
                    },
                    _ = session.contended_retry_ready() => {},
                    _ = session.full_completion_ready() => {
                        if session.normal_completion_pending() {
                            session.complete_pending_fulls();
                        }
                        read_first = true;
                    },
                    result = &mut read => return result,
                    _ = session.full_metadata_released(), if session.normal_completion_pending() => {
                        if session.normal_completion_pending() {
                            session.complete_pending_fulls();
                        }
                        read_first = true;
                    },
                }
            }
        }
    }
    #[cfg(not(any(target_os = "linux", all(unix, test))))]
    {
        let _ = session;
        read.await
    }
}

#[cfg(all(unix, test))]
mod tests {
    use super::*;
    use crate::control::PeerInfo;
    use crate::os_request_capture::control::CaptureSetup;
    use crate::os_request_capture::TestCompletionStep;
    use crate::overlay_requests::{
        OverlayCreditOutcome as Outcome, OverlayCreditReceipt, OverlayCreditStale as Stale,
    };
    use crate::peer::PeerManager;
    use crate::transport::{
        OriginalKernelEmitFailure, OriginalKernelTransportCurrent, WireGuardTransport,
    };
    use serde_json::json;
    use std::io::Write;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::Duration;
    use tokio::io::AsyncWriteExt;
    use tokio::sync::RwLock;

    const PEER: &str = "select-retry-peer";

    struct Harness {
        setup: CaptureSetup,
        _parent: std::os::unix::net::UnixStream,
        _peers: Arc<PeerManager>,
        transport: WireGuardTransport,
        _udp: Arc<RwLock<Option<crate::udp::UdpTransport>>>,
        _relay: Arc<RwLock<Option<crate::relay::RelayTransport>>>,
        _room: Arc<crate::rooms::RoomAuthorization>,
    }

    struct State {
        owners: OriginalKernelTransportCurrent,
        attempts: usize,
        commits: usize,
        committed: bool,
        commit_ns: Option<u64>,
        normal: usize,
    }

    async fn harness() -> Harness {
        let peers = Arc::new(PeerManager::new(
            crate::Config::generate_default("http://ctrl.test", "default").unwrap(),
        ));
        peers
            .add_peer(&PeerInfo {
                node_id: PEER.into(),
                public_key: "test-select-member".into(),
                endpoint: "127.0.0.1:44322".into(),
                virtual_ip: "10.21.1.3".into(),
                online: true,
                ..Default::default()
            })
            .await;
        let flow = json!({
            "schema_version":1,"capture_id":"11".repeat(16),
            "producer_scope":"33".repeat(16),"flows":[{
                "protocol":"udp","kind":"request","peer_id":PEER,
                "run_nonce":"44".repeat(16),"round_nonce":"55".repeat(16),
                "bind_ip":"10.21.1.2","bind_port":32123,"target_ip":"10.21.1.3","target_port":43210,
                "payload_bytes":128,"request_nonces":(1..=8).map(|i|format!("{i:032x}")).collect::<Vec<_>>()
            }]
        });
        let (mut parent, child) = std::os::unix::net::UnixStream::pair().unwrap();
        child.set_nonblocking(true).unwrap();
        let mut raw = serde_json::to_vec(&flow).unwrap();
        raw.push(b'\n');
        parent.write_all(&raw).unwrap();
        let setup = CaptureSetup::from_owned_descriptor(child.into(), &peers)
            .await
            .unwrap();
        let (transport, _outbound) = WireGuardTransport::new();
        let udp = Arc::new(RwLock::new(None));
        let relay = Arc::new(RwLock::new(None));
        let room = Arc::new(crate::rooms::RoomAuthorization::new("default"));
        setup
            .session
            .bind_original_current_owners(&transport, &udp, &relay, &room);
        Harness {
            setup,
            _parent: parent,
            _peers: peers,
            transport,
            _udp: udp,
            _relay: relay,
            _room: room,
        }
    }

    fn install_hook(harness: &Harness) -> Arc<Mutex<State>> {
        let state = Arc::new(Mutex::new(State {
            owners: harness
                .transport
                .original_kernel_transport_owners()
                .upgrade()
                .unwrap(),
            attempts: 0,
            commits: 0,
            committed: false,
            commit_ns: None,
            normal: 0,
        }));
        let hook = state.clone();
        harness
            .setup
            .session
            .install_test_completion(Box::new(move |_flow, slot| {
                if slot == 1 {
                    hook.lock().unwrap().normal += 1;
                    return Some(TestCompletionStep::Ready {
                        outcome: Outcome::Stale(Stale::Generation),
                        owner_check: "test_unrelated_terminal",
                        committed: false,
                        commit_ns: None,
                    });
                }
                if slot != 0 {
                    return None;
                }
                let mut state = hook.lock().unwrap();
                state.attempts += 1;
                match state.owners.try_emit_guard(PEER, None) {
                    Err(OriginalKernelEmitFailure::Emit | OriginalKernelEmitFailure::Registry) => {
                        Some(TestCompletionStep::Contended)
                    }
                    Ok(_guard) => {
                        assert!(!state.committed, "terminal commit must be once");
                        state.committed = true;
                        state.commit_ns = Some(1);
                        state.commits += 1;
                        Some(TestCompletionStep::Ready {
                            outcome: Outcome::Fresh(OverlayCreditReceipt {
                                generation: 0,
                                path: crate::peer::NetworkPath::Relay,
                                attempt_id: 1,
                                committed_at: std::time::Instant::now(),
                                first_usable_new: true,
                                fallback_reason: None,
                            }),
                            owner_check: "test_emit_commit",
                            committed: state.committed,
                            commit_ns: state.commit_ns,
                        })
                    }
                }
            }));
        state
    }

    fn assert_slot(harness: &Harness, slot: usize, expected: &str, committed: bool) {
        let (outcome, once, _, retrying) = harness
            .setup
            .session
            .test_native_terminal(0, slot)
            .expect("terminal outcome");
        assert!(
            outcome.starts_with(expected),
            "unexpected outcome: {outcome:?}"
        );
        assert_eq!(once, committed);
        assert!(!retrying);
    }

    #[tokio::test(flavor = "current_thread")]
    async fn retry_timer_progresses_under_buffered_commands_and_continuous_notifications() {
        let harness = harness().await;
        let emit_guard = harness
            .transport
            .try_acquire_outbound_emit_guard(PEER)
            .expect("real peer emit guard");
        let state = install_hook(&harness);
        harness.setup.session.test_trigger_full_loss();
        let (mut client, mut server) = tokio::net::UnixStream::pair().unwrap();
        let commands = 20usize;
        let mut buffered = Vec::new();
        for _ in 0..5 {
            buffered.extend_from_slice(b"{\"op\":\"snapshot\"}\n");
        }
        client.write_all(&buffered).await.unwrap();
        let writer = tokio::spawn(async move {
            for _ in 5..commands {
                client.write_all(b"{\"op\":\"snapshot\"}\n").await.unwrap();
                tokio::time::sleep(Duration::from_millis(2)).await;
            }
        });
        let stop = Arc::new(AtomicBool::new(false));
        let notifier = {
            let session = harness.setup.session.clone();
            let stop = stop.clone();
            tokio::spawn(async move {
                while !stop.load(Ordering::Acquire) {
                    session.test_request_normal_window();
                    session.test_notify_full_ready();
                    tokio::time::sleep(Duration::from_micros(100)).await;
                }
            })
        };
        let release = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(25)).await;
            drop(emit_guard);
        });
        let end = tokio::time::Instant::now() + Duration::from_secs(2);
        let mut pending = Vec::new();
        let mut input_bytes = 0usize;
        for returned in 0..commands {
            let line = tokio::time::timeout(
                Duration::from_secs(2),
                next_line(
                    &mut server,
                    &mut pending,
                    &mut input_bytes,
                    end,
                    &harness.setup.session,
                ),
            )
            .await
            .unwrap_or_else(|_| panic!("buffered command {returned} starved"))
            .unwrap()
            .expect("buffered command");
            assert_eq!(line.as_slice(), br#"{"op":"snapshot"}"#);
        }
        writer.await.unwrap();
        release.await.unwrap();
        // Drive the existing actor until the released retry commits; the fixed
        // command/control end remains unchanged.
        let _ = next_line(
            &mut server,
            &mut pending,
            &mut input_bytes,
            tokio::time::Instant::now() + Duration::from_millis(80),
            &harness.setup.session,
        )
        .await;
        stop.store(true, Ordering::Release);
        notifier.await.unwrap();
        let guard = state.lock().unwrap();
        assert_eq!(guard.commits, 1);
        assert_eq!(guard.normal, 1);
        assert!(
            guard.attempts >= 3,
            "retry attempts were starved: {}",
            guard.attempts
        );
        assert!(guard.attempts <= 200, "retry busy-spun: {}", guard.attempts);
        drop(guard);
        assert_slot(&harness, 0, "Fresh(", true);
        assert_slot(&harness, 1, "Stale(Generation)", false);
        assert!(!harness.setup.session.contended_retry_pending());
    }

    #[tokio::test(flavor = "current_thread")]
    async fn fixed_control_end_is_not_reset_by_continuous_notifications_or_retries() {
        let harness = harness().await;
        let _emit_guard = harness
            .transport
            .try_acquire_outbound_emit_guard(PEER)
            .expect("real peer emit guard");
        let state = install_hook(&harness);
        harness.setup.session.test_trigger_full_loss();
        let stop = Arc::new(AtomicBool::new(false));
        let notifier = {
            let session = harness.setup.session.clone();
            let stop = stop.clone();
            tokio::spawn(async move {
                while !stop.load(Ordering::Acquire) {
                    session.test_request_normal_window();
                    session.test_notify_full_ready();
                    tokio::time::sleep(Duration::from_micros(100)).await;
                }
            })
        };
        let (_client, mut server) = tokio::net::UnixStream::pair().unwrap();
        let end = tokio::time::Instant::now() + Duration::from_millis(60);
        let started = tokio::time::Instant::now();
        let mut pending = Vec::new();
        let mut input_bytes = 0usize;
        let result = next_line(
            &mut server,
            &mut pending,
            &mut input_bytes,
            end,
            &harness.setup.session,
        )
        .await;
        let elapsed = started.elapsed();
        stop.store(true, Ordering::Release);
        notifier.await.unwrap();
        assert!(matches!(result, Err(CaptureFailure::ControlNotReady)));
        assert!(elapsed >= Duration::from_millis(50));
        assert!(elapsed < Duration::from_millis(500));
        let guard = state.lock().unwrap();
        assert_eq!(guard.commits, 0);
        assert!(
            guard.attempts >= 2,
            "retry did not progress: {}",
            guard.attempts
        );
        assert!(guard.attempts <= 200, "retry busy-spun: {}", guard.attempts);
    }
}
