//! Isolated loopback two-end replay for one-way Direct path liveness.
//!
//! Two real UDP sockets and production authenticated punch framing/ingest are
//! used. Side A has a confirmed Direct path to side B; B's authenticated punch
//! requests still reach A, while A's outbound keepalive probes are never
//! answered (representing the Air->Mini direction loss from ACCPAIR). An
//! inbound one-way punch must remain observation/candidate evidence only and
//! must not clear A's confirmed Direct keepalive failures.

use super::*;

#[tokio::test]
async fn one_way_direct_path_deactivates_despite_authenticated_inbound_punch() {
    let a_identity = NodeIdentity::generate();
    let b_identity = NodeIdentity::generate();
    let a_peers = Arc::new(PeerManager::new(config_for_identity(&a_identity, "peer-a")));
    let b_peers = Arc::new(PeerManager::new(config_for_identity(&b_identity, "peer-b")));
    let (tx_a, _rx_a) = mpsc::channel(64);
    let a_udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), a_peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-a")
        .with_inbound_channel(tx_a.clone());
    let (tx_b, _rx_b) = mpsc::channel(64);
    let b_udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), b_peers.clone())
        .await
        .unwrap()
        .with_local_node_id("peer-b")
        .with_inbound_channel(tx_b.clone());
    let endpoint_a = a_udp.local_addr().unwrap();
    let endpoint_b = b_udp.local_addr().unwrap();
    a_peers
        .add_peer(&peer_with_public_key(
            "peer-b",
            "10.20.0.2",
            hex::encode(b_identity.public_key()),
            Some(endpoint_b),
        ))
        .await;
    b_peers
        .add_peer(&peer_with_public_key(
            "peer-a",
            "10.20.0.1",
            hex::encode(a_identity.public_key()),
            Some(endpoint_a),
        ))
        .await;

    // Seed the confirmed Direct path on A exactly as an encrypted validation
    // ACK/commit would leave it before the one-way outage starts.
    a_peers
        .record_direct_probe_success_with_latency(
            "peer-b",
            endpoint_b,
            Some(Duration::from_millis(5)),
        )
        .await;
    a_peers
        .record_direct_success("peer-b", Some(endpoint_b))
        .await;
    assert!(a_peers.is_direct("peer-b").await);
    let initial = a_peers.get_connection("peer-b").await.unwrap();
    let initial_successes = initial.direct_health.success_count;
    let initial_observations = initial.direct_health.observation_count;

    // Production receive path on A only. B's socket is intentionally not
    // answered: A's keepalive probes reach B and time out, while B's explicit
    // authenticated punch requests are processed by A's real inbound handler.
    let reader_a = tokio::spawn(a_udp.clone().run_inbound(tx_a));
    let mut history = Vec::new();
    for miss in 1..=3 {
        let any_timeout = a_udp.run_keepalive_round(Duration::from_millis(10)).await;
        assert!(any_timeout, "keepalive round {miss} must time out");
        let before_punch = a_peers.get_connection("peer-b").await.unwrap();
        history.push((
            miss,
            "after_timeout",
            before_punch.state,
            before_punch.direct_health.consecutive_failures,
            before_punch.direct_health.success_count,
        ));
        if miss == 3 {
            break;
        }

        // B -> A authenticated punch request (the direction that still works).
        b_udp
            .send_probe_from_socket(0, Some("peer-a"), endpoint_a)
            .await
            .unwrap();
        // `miss` is also the number of authenticated inbound punches expected
        // after B's request on this iteration (1 after miss 1, 2 after miss 2).
        timeout(Duration::from_secs(2), async {
            loop {
                let conn = a_peers.get_connection("peer-b").await.unwrap();
                let punches = conn
                    .direct_events
                    .iter()
                    .filter(|event| event.stage == "inbound_probe_received")
                    .count();
                if punches >= miss {
                    break;
                }
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("A must process B's authenticated inbound punch");
        let after_punch = a_peers.get_connection("peer-b").await.unwrap();
        history.push((
            miss,
            "after_inbound_punch",
            after_punch.state,
            after_punch.direct_health.consecutive_failures,
            after_punch.direct_health.success_count,
        ));
    }

    let conn = a_peers.get_connection("peer-b").await.unwrap();
    assert_ne!(
        conn.state,
        ConnectionState::Direct,
        "one-way Direct path must deactivate after the existing keepalive threshold; history={history:?}"
    );
    assert_eq!(
        conn.direct_health.consecutive_failures, 3,
        "existing three-sample threshold must be preserved; history={history:?}"
    );
    assert_eq!(
        conn.direct_health.success_count, initial_successes,
        "one-way inbound punch must not count as timed Direct health success: {history:?}"
    );
    assert!(
        conn.direct_health.observation_count > initial_observations,
        "inbound punch remains observable evidence; history={history:?}"
    );
    let selection = a_peers.select_path_for_data("peer-b", true, false).await;
    assert!(
        selection.path.is_none(),
        "deactivated one-way Direct path must not stay selectable; history={history:?}, selection={selection:?}"
    );
    reader_a.abort();
}
