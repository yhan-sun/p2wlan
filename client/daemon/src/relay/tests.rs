use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

use p2pnet_relay::RelayServer;
use tokio::sync::mpsc;
use tokio::time::timeout;

use super::*;
use crate::config::Config;
use crate::control::PeerInfo;
use crate::peer::{ConnectionState, PeerManager};

fn peer(node_id: &str, virtual_ip: &str) -> PeerInfo {
    PeerInfo {
        capabilities: crate::control::PeerCapabilities::default(),
        registration_seq: 0,
        node_id: node_id.to_string(),
        device_name: String::new(),
        app_version: String::new(),
        public_key: "pk".to_string(),
        endpoint: String::new(),
        nat_type: "Unknown".to_string(),
        virtual_ip: virtual_ip.to_string(),
        online: true,
        last_seen: 0,
        relay_rtt_ms: None,
    }
}

fn peer_manager() -> Arc<PeerManager> {
    Arc::new(PeerManager::new(
        Config::generate_default("http://ctrl.test", "default").unwrap(),
    ))
}

#[test]
fn relay_pong_updates_runtime_health() {
    let mut diagnostics = RelaySelectionDiagnostics::default();

    record_relay_pong(&mut diagnostics, 1_000, Duration::from_millis(100));
    assert_eq!(diagnostics.selected_last_pong_at_unix_ms, Some(1_000));
    assert_eq!(diagnostics.selected_last_pong_age_ms, Some(0));
    assert_eq!(diagnostics.selected_last_pong_rtt_ms, Some(100));
    assert_eq!(diagnostics.selected_rtt_ewma_ms, Some(100));
    assert_eq!(diagnostics.selected_jitter_ms, Some(0));
    assert_eq!(diagnostics.selected_pong_count, 1);

    record_relay_pong(&mut diagnostics, 1_120, Duration::from_millis(120));
    assert_eq!(diagnostics.selected_last_pong_rtt_ms, Some(120));
    assert_eq!(diagnostics.selected_rtt_ewma_ms, Some(103));
    assert_eq!(diagnostics.selected_jitter_ms, Some(5));
    assert_eq!(diagnostics.selected_pong_count, 2);

    diagnostics.refresh_runtime_ages();
    assert!(diagnostics.selected_last_pong_age_ms.unwrap() > 0);
}

#[test]
fn relay_runtime_error_helpers_extract_peer_context() {
    assert_eq!(relay_error_code_name(404), "peer_not_found");
    assert_eq!(relay_error_code_name(4999), "error_4999");
    assert_eq!(
        relay_error_peer_id("peer not found: node-b"),
        Some("node-b")
    );
    assert_eq!(
        relay_error_peer_id("peer disconnected: node-b "),
        Some("node-b")
    );
    assert_eq!(
        relay_error_peer_id("peer backpressure: node-b"),
        Some("node-b")
    );
    assert_eq!(relay_error_peer_id("target peer not connected"), None);
}

#[tokio::test]
async fn relay_transport_sends_encrypted_datagrams() {
    let server = RelayServer::start_random().await.unwrap();
    let relay_endpoint = server.addr.to_string();

    let peers_a = peer_manager();
    let peers_b = peer_manager();
    peers_a.add_peer(&peer("node-b", "10.20.0.2")).await;
    peers_b.add_peer(&peer("node-a", "10.20.0.1")).await;

    let (relay_a, _rx_a) = RelayTransport::connect(&relay_endpoint, "node-a", peers_a.clone())
        .await
        .unwrap();
    let (relay_b, rx_b) = RelayTransport::connect(&relay_endpoint, "node-b", peers_b.clone())
        .await
        .unwrap();

    let (inbound_tx, mut inbound_rx) = mpsc::channel(4);
    let inbound_worker = tokio::spawn(relay_b.run_inbound(rx_b, inbound_tx, None));

    let payload = vec![4, 1, 2, 3, 4, 5];
    relay_a
        .send_packet(&EncryptedPeerPacket {
            room_authorization: None,
            peer_id: "node-b".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            wire_bytes: payload.clone(),
            is_business: false,
        })
        .await
        .unwrap();

    let received = timeout(Duration::from_secs(2), inbound_rx.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(received.source, None);
    assert_eq!(
        received.relay_endpoint.as_deref(),
        Some(relay_endpoint.as_str())
    );
    assert_eq!(received.relay_peer_id.as_deref(), Some("node-a"));
    assert_eq!(received.wire_bytes, payload);

    let conn_a = peers_a.get_connection("node-b").await.unwrap();
    assert_eq!(conn_a.state, ConnectionState::Idle);
    assert_eq!(conn_a.relay_server, Some(relay_endpoint.clone()));
    assert_eq!(conn_a.bytes_sent.get(), 0);

    let conn_b = peers_b.get_connection("node-a").await.unwrap();
    assert_eq!(conn_b.state, ConnectionState::Idle);
    assert_eq!(conn_b.relay_server, None);

    inbound_worker.abort();
    server.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn replacement_retirement_rejects_old_late_writer_boundary() {
    let server = RelayServer::start_random().await.unwrap();
    let relay_endpoint = server.addr.to_string();
    let peers = peer_manager();
    peers.add_peer(&peer("node-b", "10.20.0.2")).await;
    let (relay, _relay_rx) = RelayTransport::connect(&relay_endpoint, "node-a", peers)
        .await
        .unwrap();

    // Hold the send task until the supervisor-equivalent retirement has
    // linearized. This models an old connection clone whose command/hook is
    // resumed after a same-endpoint replacement was already published.
    let (release_tx, release_rx) = tokio::sync::oneshot::channel();
    let callback_called = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let callback_called_in_task = Arc::clone(&callback_called);
    let old_transport = relay.clone();
    let send = tokio::spawn(async move {
        release_rx.await.unwrap();
        old_transport
            .send_packet_with_write_boundary(
                &EncryptedPeerPacket {
                    room_authorization: None,
                    peer_id: "node-b".to_string(),
                    dst_ip: "10.20.0.2".to_string(),
                    wire_bytes: vec![4, 1, 2, 3],
                    is_business: false,
                },
                move |_| {
                    callback_called_in_task.store(true, std::sync::atomic::Ordering::SeqCst);
                    true
                },
            )
            .await
    });

    relay.retire_write_boundaries();
    release_tx.send(()).unwrap();
    let result = timeout(Duration::from_secs(1), send)
        .await
        .expect("retired writer must complete the rejected command")
        .expect("send task must not panic")
        .expect_err("an old transport hook cannot survive replacement retirement");
    assert!(
        matches!(
            result,
            DaemonError::RelaySend {
                error: p2pnet_relay::RelayError::WriteBoundaryRejected,
                ..
            }
        ),
        "unexpected retired-boundary error: {result:?}"
    );
    assert!(
        !callback_called.load(std::sync::atomic::Ordering::SeqCst),
        "the old manager-registration hook must not run after retirement"
    );

    server.shutdown().await;
}

#[tokio::test]
async fn relay_peer_not_found_is_attributed_to_destination() {
    let server = RelayServer::start_random().await.unwrap();
    let relay_endpoint = server.addr.to_string();
    let peers = peer_manager();
    peers.add_peer(&peer("node-b", "10.20.0.2")).await;

    let (relay, relay_rx) = RelayTransport::connect(&relay_endpoint, "node-a", peers.clone())
        .await
        .unwrap();
    let (inbound_tx, _inbound_rx) = mpsc::channel(1);
    let inbound_worker = tokio::spawn(relay.clone().run_inbound(relay_rx, inbound_tx, None));

    relay
        .send_packet(&EncryptedPeerPacket {
            room_authorization: None,
            peer_id: "node-b".to_string(),
            dst_ip: "10.20.0.2".to_string(),
            wire_bytes: vec![4, 1, 2, 3],
            is_business: false,
        })
        .await
        .unwrap();

    timeout(Duration::from_secs(1), async {
        loop {
            let conn = peers.get_connection("node-b").await.unwrap();
            if conn.relay_health.last_error_code.as_deref() == Some("peer_not_found") {
                assert_eq!(
                    conn.relay_health.last_error.as_deref(),
                    Some("peer not found: node-b")
                );
                assert_eq!(conn.state, ConnectionState::Idle);
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("relay 404 was not attributed to node-b");

    let diagnostics = peers
        .diagnostics_with_path_selection(true, true, Duration::from_secs(5), None)
        .await;
    assert_eq!(diagnostics[0].active_path, None);

    inbound_worker.abort();
    server.shutdown().await;
}

#[tokio::test]
async fn repeated_transient_peer_not_found_is_deduplicated_in_relay_diagnostics() {
    let peers = peer_manager();
    peers.add_peer(&peer("node-b", "10.20.0.2")).await;
    let relay = RelayTransport::connect_for_test("default", "tcp://relay.test:18081", peers);
    let diagnostics = Arc::new(tokio::sync::RwLock::new(
        RelaySelectionDiagnostics::default(),
    ));
    let (relay_tx, relay_rx) = mpsc::channel(4);
    let (inbound_tx, _inbound_rx) = mpsc::channel(1);

    for _ in 0..3 {
        relay_tx
            .send(RelayMessage::Error {
                code: 404,
                message: "peer not found: node-b".to_string(),
            })
            .await
            .unwrap();
    }
    drop(relay_tx);
    relay
        .run_inbound(relay_rx, inbound_tx, Some(diagnostics.clone()))
        .await
        .unwrap();

    let diagnostics = diagnostics.read().await;
    assert_eq!(
        diagnostics.selected_error_count, 1,
        "one transient 404 window must not inflate selected relay errors"
    );
    // A per-peer 404 is deduplicated in its own slot and never overwrites
    // the connection-level health label.
    assert_eq!(
        diagnostics.last_error_code.as_deref(),
        None,
        "a per-peer peer_not_found must not set the connection-level last_error_code"
    );
    assert_eq!(
        diagnostics.last_peer_not_found.as_deref(),
        Some("peer not found: node-b"),
        "the per-peer 404 is recorded in its own dedup slot"
    );
}

#[test]
fn relay_candidate_parses_region_and_legacy_endpoint() {
    let preferred = vec!["cn-east".to_string()];
    let regional = parse_candidate(
        0,
        &RelayCandidateConfig::legacy("cn-east@127.0.0.1:8080"),
        &preferred,
    )
    .unwrap();
    assert_eq!(regional.region, "cn-east");
    assert_eq!(regional.endpoint, "127.0.0.1:8080");
    assert_eq!(regional.audience, None);
    assert_eq!(regional.preference_rank, 0);

    let legacy = parse_candidate(
        1,
        &RelayCandidateConfig::legacy("127.0.0.1:8081"),
        &preferred,
    )
    .unwrap();
    assert_eq!(legacy.region, "default");
    assert_eq!(legacy.endpoint, "127.0.0.1:8081");
    assert_eq!(legacy.preference_rank, 1);
}

#[test]
fn relay_candidate_preserves_catalog_audience() {
    let candidate = parse_candidate(
        0,
        &RelayCandidateConfig::catalog("sg", "relay-sg-1", "tls://relay.example.com:18081"),
        &["sg".to_string()],
    )
    .unwrap();

    assert_eq!(candidate.region, "sg");
    assert_eq!(candidate.audience.as_deref(), Some("relay-sg-1"));
    assert_eq!(candidate.endpoint, "tls://relay.example.com:18081");
    assert_eq!(candidate.preference_rank, 0);
}

#[test]
fn relay_ticket_lookup_uses_catalog_audience_for_tcp_too() {
    let candidate = parse_candidate(
        0,
        &RelayCandidateConfig::catalog("dev", "relay-dev-1", "tcp://127.0.0.1:18081"),
        &[],
    )
    .unwrap();

    assert_eq!(
        relay_ticket_lookup_key(&candidate),
        Some(("relay-dev-1", "dev"))
    );
}

#[tokio::test]
async fn relay_selector_prefers_configured_region() {
    let east = RelayServer::start_random().await.unwrap();
    let west = RelayServer::start_random().await.unwrap();
    let specs = vec![
        RelayCandidateConfig::legacy(format!("east@{}", east.addr)),
        RelayCandidateConfig::legacy(format!("west@{}", west.addr)),
    ];

    let outcome = select_relay(
        &specs,
        &["west".to_string()],
        Duration::from_secs(1),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;

    let transport = outcome.transport.as_ref().unwrap();
    assert_eq!(transport.region(), "west");
    assert_eq!(transport.endpoint(), west.addr.to_string());
    assert_eq!(outcome.diagnostics.selected_region.as_deref(), Some("west"));
    assert_eq!(outcome.diagnostics.candidates.len(), 2);
    for candidate in &outcome.diagnostics.candidates {
        match candidate.outcome.as_deref() {
            Some("success") => assert!(candidate.error.is_none()),
            Some("cancelled") => assert_eq!(candidate.error_code.as_deref(), Some("cancelled")),
            other => panic!(
                "healthy local candidate had unexpected outcome {other:?}: {:?}",
                candidate.error
            ),
        }
    }

    drop(outcome);
    east.shutdown().await;
    west.shutdown().await;
}

#[tokio::test]
async fn relay_selector_uses_catalog_order_for_equal_region() {
    // Both peers receive the same catalog.  Equal region preference must
    // have a deterministic catalog-index tie-break; otherwise each peer
    // can choose a different healthy relay purely from connection timing
    // and both sides then see peer_not_found on their isolated relays.
    let primary = RelayServer::start_random().await.unwrap();
    let standby = RelayServer::start_random().await.unwrap();
    let specs = vec![
        RelayCandidateConfig::catalog("local", "relay-primary", primary.addr.to_string()),
        RelayCandidateConfig::catalog("local", "relay-standby", standby.addr.to_string()),
    ];

    let outcome = select_relay(
        &specs,
        &["local".to_string()],
        Duration::from_secs(1),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;

    let transport = outcome.transport.as_ref().unwrap();
    assert_eq!(transport.endpoint(), primary.addr.to_string());
    assert_eq!(
        outcome.diagnostics.selected_endpoint.as_deref(),
        Some(primary.addr.to_string().as_str())
    );

    drop(outcome);
    primary.shutdown().await;
    standby.shutdown().await;
}

#[tokio::test]
async fn relay_selector_skips_cooled_down_candidate() {
    let primary = RelayServer::start_random().await.unwrap();
    let standby = RelayServer::start_random().await.unwrap();
    let specs = vec![
        RelayCandidateConfig::legacy(format!("primary@{}", primary.addr)),
        RelayCandidateConfig::legacy(format!("standby@{}", standby.addr)),
    ];
    let mut cooldowns = HashMap::new();
    cooldowns.insert(
        primary.addr.to_string(),
        Instant::now() + Duration::from_secs(30),
    );

    let outcome = select_relay_with_cooldowns(
        &specs,
        &["primary".to_string()],
        Duration::from_secs(1),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
        &cooldowns,
    )
    .await;

    let transport = outcome.transport.as_ref().unwrap();
    assert_eq!(transport.region(), "standby");
    assert_eq!(transport.endpoint(), standby.addr.to_string());
    assert_eq!(
        outcome.diagnostics.candidates[0].error_code.as_deref(),
        Some("cooling_down")
    );
    assert!(outcome.diagnostics.candidates[0]
        .cooldown_remaining_ms
        .is_some());
    assert!(outcome.diagnostics.candidates[1].error.is_none());

    drop(outcome);
    primary.shutdown().await;
    standby.shutdown().await;
}

#[tokio::test]
async fn relay_selector_falls_back_when_preferred_region_is_unreachable() {
    // Keep the unreachable endpoint reserved. Dropping a listener before
    // starting the fallback lets the OS assign that same port to a live relay.
    let dead_socket = tokio::net::TcpSocket::new_v4().unwrap();
    dead_socket.set_reuseaddr(false).unwrap();
    dead_socket.bind("127.0.0.1:0".parse().unwrap()).unwrap();
    let dead_addr = dead_socket.local_addr().unwrap();
    let fallback = RelayServer::start_random().await.unwrap();
    assert_ne!(dead_addr, fallback.addr);
    assert!(tokio::net::TcpListener::bind(dead_addr).await.is_err());
    let unreachable = tokio::time::timeout(
        Duration::from_secs(1),
        tokio::net::TcpStream::connect(dead_addr),
    )
    .await;
    // Some kernels refuse immediately; others leave a bound, non-listening
    // endpoint pending. Neither may establish a usable TCP connection within
    // the selector's original one-second connection budget.
    assert!(!matches!(unreachable, Ok(Ok(_))));
    let specs = vec![
        RelayCandidateConfig::legacy(format!("preferred@{dead_addr}")),
        RelayCandidateConfig::legacy(format!("fallback@{}", fallback.addr)),
    ];

    let outcome = select_relay(
        &specs,
        &["preferred".to_string()],
        Duration::from_secs(1),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;

    let transport = outcome.transport.as_ref().unwrap();
    assert_eq!(transport.region(), "fallback");
    assert_eq!(transport.endpoint(), fallback.addr.to_string());
    assert!(outcome.diagnostics.candidates[0].error.is_some());
    assert!(outcome.diagnostics.candidates[1].error.is_none());
    assert_eq!(outcome.diagnostics.last_error, None);

    drop(outcome);
    fallback.shutdown().await;
    drop(dead_socket);
}

#[tokio::test]
async fn relay_selector_shared_endpoint_keeps_its_preferred_region_label() {
    let relay = RelayServer::start_random().await.unwrap();
    let specs = vec![
        RelayCandidateConfig::legacy(format!("preferred@{}", relay.addr)),
        RelayCandidateConfig::legacy(format!("fallback@{}", relay.addr)),
    ];
    let outcome = select_relay(
        &specs,
        &["preferred".to_string()],
        Duration::from_secs(1),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    let transport = outcome.transport.as_ref().unwrap();
    assert_eq!(transport.region(), "preferred");
    assert_eq!(transport.endpoint(), relay.addr.to_string());
    drop(outcome);
    relay.shutdown().await;
}

#[tokio::test]
async fn relay_selector_publishes_first_success_without_waiting_for_black_hole_candidate() {
    // One healthy relay plus one "TCP connects but registration never
    // completes" black hole.  First-success must publish the healthy one in
    // about the bounded preference window, NOT wait for the black hole's
    // connect/register timeout.  The still-running black-hole task is
    // cancelled and recorded distinctly from failed/timeout.
    let healthy = RelayServer::start_random().await.unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let blackhole_addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                // Accept and hold the socket open, never sending a
                // Registered frame: the DERP registration never completes.
                let _ = tokio::io::copy(&mut sock, &mut tokio::io::sink()).await;
            });
        }
    });

    let specs = vec![
        RelayCandidateConfig::legacy(format!("healthy@{}", healthy.addr)),
        RelayCandidateConfig::legacy(format!("blackhole@{blackhole_addr}")),
    ];
    let started = Instant::now();
    let outcome = select_relay(
        &specs,
        &[],
        Duration::from_secs(10),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    let elapsed = started.elapsed();
    let transport = outcome.transport.as_ref().unwrap();
    assert_eq!(transport.endpoint(), healthy.addr.to_string());
    assert!(
        elapsed < Duration::from_secs(3),
        "first-success must NOT wait the black hole's 10s timeout; took {elapsed:?}"
    );
    // The healthy candidate is a success; the black hole is CANCELLED (not
    // failed/timeout) because it was still in flight when the selection
    // published and aborted it.
    let healthy_diag = outcome
        .diagnostics
        .candidates
        .iter()
        .find(|c| c.endpoint == healthy.addr.to_string())
        .unwrap();
    assert_eq!(healthy_diag.outcome.as_deref(), Some("success"));
    let bh_diag = outcome
        .diagnostics
        .candidates
        .iter()
        .find(|c| c.endpoint == blackhole_addr.to_string())
        .unwrap();
    assert_eq!(
        bh_diag.outcome.as_deref(),
        Some("cancelled"),
        "the in-flight black-hole candidate must be recorded as cancelled, got {:?}",
        bh_diag.outcome
    );

    drop(outcome);
    server.abort();
    healthy.shutdown().await;
}

#[tokio::test]
async fn audit_different_relay_preferences_must_still_reach_peer() {
    let one = RelayServer::start_random().await.unwrap();
    let two = RelayServer::start_random().await.unwrap();
    let specs = vec![
        RelayCandidateConfig::legacy(format!("one@tcp://{}", one.addr)),
        RelayCandidateConfig::legacy(format!("two@tcp://{}", two.addr)),
    ];
    let a = select_relay(
        &specs,
        &["one".into()],
        Duration::from_secs(2),
        "audit-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    let b = select_relay(
        &specs,
        &["two".into()],
        Duration::from_secs(2),
        "audit-b",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    let ta = a.transport.unwrap();
    let tb = b.transport.unwrap();
    assert_ne!(ta.endpoint(), tb.endpoint());
    let mut ra = a.relay_rx.unwrap();
    let mut rb = b.relay_rx.unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;
    ta.send_packet(&EncryptedPeerPacket {
        room_authorization: None,
        peer_id: "audit-b".into(),
        dst_ip: "10.20.0.2".into(),
        wire_bytes: vec![4, 0, 0, 0, 1],
        is_business: false,
    })
    .await
    .unwrap();
    let result = timeout(Duration::from_millis(500), async {
        loop {
            match rb.recv().await {
                Some(p2pnet_relay::RelayMessage::Data { .. }) => return true,
                None => return false,
                _ => {}
            }
        }
    })
    .await;
    let error = timeout(Duration::from_millis(100), ra.recv()).await;
    ta.abort_writer();
    tb.abort_writer();
    one.shutdown().await;
    two.shutdown().await;
    assert!(
        matches!(result, Ok(true)),
        "both relay connections succeeded but no peer data: sender={error:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn room_authorization_is_checked_at_relay_writer_boundary() {
    let server = RelayServer::start_random().await.unwrap();
    let (sender, _rx) = RelayTransport::connect(&server.addr.to_string(), "room-a", peer_manager())
        .await
        .unwrap();
    let (_receiver, mut rx) =
        RelayTransport::connect(&server.addr.to_string(), "room-b", peer_manager())
            .await
            .unwrap();
    let auth = crate::rooms::RoomAuthorization::new("room-relay");
    assert!(auth.replace(
        "10.21.1.2",
        [("room-b".into(), "10.21.1.3".into())],
        Instant::now(),
        30
    ));
    let packet = EncryptedPeerPacket {
        room_authorization: auth.send_permit("room-b", "10.21.1.3", "10.21.1.2"),
        peer_id: "room-b".into(),
        dst_ip: "10.21.1.3".into(),
        wire_bytes: vec![4, 1, 2, 3],
        is_business: true,
    };
    sender.send_packet(&packet).await.unwrap();
    assert!(matches!(rx.recv().await, Some(RelayMessage::Data { .. })));
    let reached = Arc::new(tokio::sync::Notify::new());
    let notify = reached.clone();
    let (release_tx, release_rx) = std::sync::mpsc::channel();
    let blocking_sender = sender.clone();
    let mut blocking_packet = packet.clone();
    blocking_packet.room_authorization = None;
    let blocking = tokio::spawn(async move {
        blocking_sender
            .send_packet_with_write_boundary(&blocking_packet, move |_| {
                notify.notify_one();
                release_rx.recv_timeout(Duration::from_secs(2)).unwrap();
                true
            })
            .await
    });
    reached.notified().await;
    let mut queued = Box::pin(sender.send_packet(&packet));
    std::future::poll_fn(|cx| {
        assert!(std::future::Future::poll(queued.as_mut(), cx).is_pending());
        std::task::Poll::Ready(())
    })
    .await;
    // The room packet is now behind the parked writer, not merely waiting
    // to call send_packet. Its permit was valid when the command was accepted.
    auth.invalidate();
    release_tx.send(()).unwrap();
    blocking.await.unwrap().unwrap();
    assert!(matches!(
        queued.await,
        Err(DaemonError::RelaySend {
            error: p2pnet_relay::RelayError::WriteBoundaryRejected,
            ..
        })
    ));
    assert!(matches!(rx.recv().await, Some(RelayMessage::Data { .. })));
    assert!(timeout(Duration::from_millis(50), rx.recv()).await.is_err());
    sender.abort_writer();
    server.shutdown().await;
}

include!("tests/rendezvous.rs");

mod original_read_origin {
    include!("tests/original_read_origin.rs");
}

#[path = "tests/original_reader_identity.rs"]
mod original_reader_identity;

#[path = "tests/common_original_origin.rs"]
mod common_original_origin;

#[path = "tests/common_fixture_support.rs"]
mod common_fixture_support;

#[tokio::test]
async fn relay_selector_all_denied_or_closed_candidates_fail_bounded_without_owner() {
    let denied_listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let denied_addr = denied_listener.local_addr().unwrap();
    let denied_server = tokio::spawn(async move {
        if let Ok((mut stream, _)) = denied_listener.accept().await {
            let _ = p2pnet_relay::protocol::read_frame(&mut stream).await;
            use tokio::io::AsyncWriteExt;
            let _ = stream
                .write_all(&p2pnet_relay::protocol::Frame::error(403, "denied").encode())
                .await;
        }
    });
    let closed_listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let closed_addr = closed_listener.local_addr().unwrap();
    let closed_server = tokio::spawn(async move {
        if let Ok((mut stream, _)) = closed_listener.accept().await {
            let _ = p2pnet_relay::protocol::read_frame(&mut stream).await;
            drop(stream);
        }
    });
    let specs = vec![
        RelayCandidateConfig::legacy(format!("denied@{denied_addr}")),
        RelayCandidateConfig::legacy(format!("closed@{closed_addr}")),
    ];
    let started = Instant::now();
    let outcome = select_relay(
        &specs,
        &[],
        Duration::from_secs(1),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    assert!(
        outcome.transport.is_none(),
        "all failed candidates must leave no owner"
    );
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "all-failed selection must stay inside the bounded selection budget"
    );
    assert_eq!(outcome.diagnostics.candidates.len(), 2);
    assert!(outcome.diagnostics.candidates.iter().all(|candidate| {
        candidate.outcome.as_deref() != Some("success") && candidate.error.is_some()
    }));
    assert!(outcome.diagnostics.last_error.is_some());
    denied_server.await.unwrap();
    closed_server.await.unwrap();
}

#[tokio::test]
async fn relay_selector_preserves_authentication_rejection_code() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let rejected_server = tokio::spawn(async move {
        if let Ok((mut stream, _)) = listener.accept().await {
            let _ = p2pnet_relay::protocol::read_frame(&mut stream).await;
            use tokio::io::AsyncWriteExt;
            let _ = stream
                .write_all(&p2pnet_relay::protocol::Frame::error(4012, "invalid ticket").encode())
                .await;
        }
    });
    let specs = vec![RelayCandidateConfig::legacy(format!("rejected@{addr}"))];
    let outcome = select_relay(
        &specs,
        &[],
        Duration::from_secs(1),
        "node-a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    assert!(
        outcome.transport.is_none(),
        "an authentication rejection must not leave an owner"
    );
    let candidate = &outcome.diagnostics.candidates[0];
    assert_eq!(candidate.outcome.as_deref(), Some("failed"));
    assert_eq!(candidate.error_code.as_deref(), Some("invalid_ticket"));
    assert_eq!(
        outcome.diagnostics.last_error_code.as_deref(),
        Some("invalid_ticket")
    );
    assert!(candidate
        .error
        .as_deref()
        .is_some_and(|error| error.contains("4012")));
    assert!(crate::relay::is_permanent_relay_auth_error_code(
        candidate.error_code.as_deref().unwrap()
    ));
    rejected_server.await.unwrap();
}

#[tokio::test]
async fn relay_selector_invalidates_cache_only_for_refreshable_ticket_rejection() {
    for (wire_code, error_code, should_invalidate) in [
        (4013u16, "ticket_expired", true),
        (4017u16, "ticket_not_yet_valid", true),
        (4012u16, "invalid_ticket", false),
    ] {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let rejected_server = tokio::spawn(async move {
            if let Ok((mut stream, _)) = listener.accept().await {
                let _ = p2pnet_relay::protocol::read_frame(&mut stream).await;
                use tokio::io::AsyncWriteExt;
                let _ = stream
                    .write_all(
                        &p2pnet_relay::protocol::Frame::error(wire_code, "ticket rejected")
                            .encode(),
                    )
                    .await;
            }
        });
        let cache = Arc::new(RelayTicketCache::new(
            crate::control::ControlClient::disabled_for_test(),
        ));
        let cache_key = RelayTicketKey::checked("aud-1", "region-1").unwrap();
        let expiry = now_unix() + 3600;
        cache
            .cache_ticket(cache_key.clone(), "fixture-ticket", expiry)
            .await
            .unwrap();
        let specs = vec![RelayCandidateConfig::catalog(
            "region-1",
            "aud-1",
            format!("tcp://{addr}"),
        )];
        let outcome = select_relay(
            &specs,
            &[],
            Duration::from_secs(1),
            "node-a",
            peer_manager(),
            Some(cache.clone()),
            None,
            true,
            None,
        )
        .await;
        assert!(outcome.transport.is_none());
        let candidate = &outcome.diagnostics.candidates[0];
        assert_eq!(candidate.error_code.as_deref(), Some(error_code));
        assert_eq!(candidate.outcome.as_deref(), Some("failed"));
        assert_eq!(
            cache.cached_ticket(&cache_key).await.is_some(),
            !should_invalidate,
            "wire_code={wire_code}"
        );
        rejected_server.await.unwrap();
    }
}
