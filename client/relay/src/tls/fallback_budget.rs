//! Authenticated UDP preference must not starve the TLS transport for the same candidate.
use super::*;
use crate::protocol::{Frame, MSG_AUTH_REGISTER};
use crate::{RelayClient, RelayClientConfig, RelayError};
use std::sync::atomic::{AtomicBool, Ordering};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt};
use tokio::sync::oneshot;

const NODE: &str = "relay-budget-fixture";
const TICKET: &str = "synthetic-loopback-test-ticket";
const SELECTION_LIMIT: Duration = Duration::from_secs(2);

async fn expect_registration<R: AsyncRead + Unpin>(reader: &mut R) {
    let expected = Frame::new(
        MSG_AUTH_REGISTER,
        crate::auth::encode_auth_register(NODE, TICKET).unwrap(),
    )
    .encode();
    let mut actual = vec![0; expected.len()];
    reader.read_exact(&mut actual).await.unwrap();
    assert_eq!(actual, expected);
}

// While the clock is paused, keep a runnable task so Tokio cannot jump past real socket I/O.
async fn until(observed: &AtomicBool, label: &str) {
    let started = std::time::Instant::now();
    while !observed.load(Ordering::Acquire) {
        assert!(
            started.elapsed() < LIMIT,
            "expected {label} was not reached"
        );
        tokio::task::yield_now().await;
    }
}

async fn exercise_registration(
    reply: Option<Frame>,
    delay: Duration,
    remaining: Duration,
    expect_tls: bool,
    expect_denial: bool,
) {
    let held_tls = remaining < SELECTION_LIMIT;
    if held_tls {
        tokio::time::pause();
    }
    let (ca, mut config) = identity("relay.example.invalid", 2020, 2050);
    let tcp = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = tcp.local_addr().unwrap();
    let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(config.clone()));
    config.alpn_protocols = vec![b"p2wlan-relay-dgram/1".to_vec()];
    let crypto = quinn::crypto::rustls::QuicServerConfig::try_from(config).unwrap();
    let endpoint =
        quinn::Endpoint::server(quinn::ServerConfig::with_crypto(Arc::new(crypto)), addr).unwrap();
    let registered = Arc::new(AtomicBool::new(false));
    let mark_registration = registered.clone();
    let quic = tokio::spawn(async move {
        let conn = endpoint.accept().await.unwrap().await.unwrap();
        let (mut writer, mut reader) = conn.accept_bi().await.unwrap();
        expect_registration(&mut reader).await;
        mark_registration.store(true, Ordering::Release);
        if let Some(frame) = reply {
            tokio::time::sleep(delay).await;
            writer.write_all(&frame.encode()).await.unwrap();
        }
        // In the stalled case, hold the authenticated stream open, with no reply.
        conn.closed().await;
    });
    let accepted = Arc::new(AtomicBool::new(false));
    let mark_tcp = accepted.clone();
    let (accepted_tx, accepted_rx) = oneshot::channel();
    let (tls_tx, tls_rx) = oneshot::channel();
    let tcp = tokio::spawn(async move {
        let (mut sock, _) = tcp.accept().await.unwrap();
        accepted_tx.send(()).unwrap();
        if held_tls {
            let mut header = [0; 6];
            sock.read_exact(&mut header).await.unwrap();
            assert_eq!((header[0], header[5]), (22, 1), "expected TLS ClientHello");
            mark_tcp.store(true, Ordering::Release);
            std::future::pending::<()>().await;
        }
        let mut stream = acceptor.accept(sock).await.unwrap();
        expect_registration(&mut stream).await;
        stream
            .write_all(&Frame::registered(NODE).encode())
            .await
            .unwrap();
        tls_tx.send(()).unwrap();
        let mut b = [0; 1];
        let _ = stream.read(&mut b).await;
    });
    let deadline = tokio::time::Instant::now() + remaining;
    let config = RelayClientConfig {
        prefer_datagrams: true,
        tls_server_name: Some("relay.example.invalid".into()),
        tls_ca_cert_path: Some(ca.path.clone()),
        relay_ticket: Some(TICKET.into()),
        ..Default::default()
    };
    let candidate = tokio::spawn(async move {
        tokio::time::timeout_at(
            deadline,
            RelayClient::connect_with_endpoint_and_read_origin_in_selection(
                &format!("tls://{addr}"),
                NODE,
                config,
                Some(deadline),
            ),
        )
        .await
    });
    if held_tls {
        // No wall-clock SLA: observe a real QUIC registration and real TLS ClientHello.
        // The fixture holds TLS open, so even after fallback begins the enclosing
        // deadline must still cancel at its original limit (allow one timer-wheel tick).
        until(&registered, "UDP registration").await;
        tokio::time::advance(Duration::from_millis(324)).await;
        tokio::task::yield_now().await;
        assert!(!accepted.load(Ordering::Acquire));
        tokio::time::advance(Duration::from_millis(2)).await;
        until(&accepted, "TLS fallback").await;
        assert_eq!(
            deadline - tokio::time::Instant::now(),
            Duration::from_millis(324)
        );
        assert!(!candidate.is_finished());
        tokio::time::advance(Duration::from_millis(325)).await;
        assert!(candidate.await.unwrap().is_err());
        tokio::time::resume();
        quic.abort();
        tcp.abort();
        let _ = tokio::join!(quic, tcp);
        return;
    }
    let result = candidate.await.unwrap();
    assert!(
        registered.load(Ordering::Acquire),
        "QUIC did not receive authenticated registration"
    );
    let connection = result.expect("stalled UDP registration consumed the whole default candidate deadline; a healthy TLS relay was never selected");
    if expect_denial {
        assert!(matches!(connection, Err(RelayError::ServerError(403, _))));
    } else {
        let (client, _rx) = connection.unwrap();
        assert_eq!(client.is_udp(), !expect_tls);
        drop(client);
    }
    if expect_tls {
        tokio::time::timeout(LIMIT, tls_rx).await.unwrap().unwrap();
        tokio::time::timeout(LIMIT, quic)
            .await
            .expect("retired QUIC connection leaked after TLS selection")
            .unwrap();
    } else {
        assert!(
            tokio::time::timeout(Duration::from_millis(50), accepted_rx)
                .await
                .is_err(),
            "TLS must not be attempted when QUIC succeeded or returned a definite denial"
        );
        quic.abort();
        let _ = quic.await;
    }
    tcp.abort();
    let _ = tcp.await;
}

#[tokio::test]
async fn stalled_quic_registration_leaves_time_for_authenticated_tls() {
    exercise_registration(None, Duration::ZERO, SELECTION_LIMIT, true, false).await;
}

#[tokio::test]
async fn responsive_quic_registration_remains_preferred() {
    exercise_registration(
        Some(Frame::registered(NODE)),
        Duration::ZERO,
        SELECTION_LIMIT,
        false,
        false,
    )
    .await;
}

#[tokio::test]
async fn explicit_quic_registration_denial_does_not_fall_back() {
    exercise_registration(
        Some(Frame::error(403, "denied")),
        Duration::ZERO,
        SELECTION_LIMIT,
        false,
        true,
    )
    .await;
}

#[tokio::test]
async fn slow_healthy_quic_register_outlives_the_dial_budget() {
    exercise_registration(
        Some(Frame::registered(NODE)),
        Duration::from_millis(850),
        SELECTION_LIMIT,
        false,
        false,
    )
    .await;
}

#[tokio::test]
async fn short_remaining_candidate_budget_still_reaches_tls() {
    // The outer selector has already spent the other 1.35s getting the ticket.
    exercise_registration(
        None,
        Duration::ZERO,
        Duration::from_millis(650),
        true,
        false,
    )
    .await;
}
