//! Keep catalog-sized copies out of the authenticated packet -> TUN hot path.
use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::net::Ipv4Addr;
use std::sync::Arc;
use std::time::Duration;

use p2pnet_crypto::NodeIdentity;
use p2pnet_daemon::control::PeerInfo;
use p2pnet_daemon::dataplane::DataPlane;
use p2pnet_daemon::peer::PeerManager;
use p2pnet_daemon::transport::WireGuardTransport;
use p2pnet_daemon::Config;
use p2pnet_tun::{Ipv4Packet, MockTunDevice};
use p2pnet_wireguard::handshake::{HandshakeInitiator, HandshakeResponder};
use p2pnet_wireguard::session::TransportSession;

const MARKER_LEN: usize = 263;
const EVENTS: usize = 24;
const PACKETS: usize = 16;

struct Observe;
#[global_allocator]
static ALLOCATOR: Observe = Observe;
thread_local! {
    static COPIES: Cell<Option<usize>> = const { Cell::new(None) };
}

fn observe(layout: Layout) {
    if layout.size() == MARKER_LEN && layout.align() == 1 {
        let _ = COPIES.try_with(|counter| {
            if let Some(n) = counter.get() {
                counter.set(Some(n.saturating_add(1)));
            }
        });
    }
}

// SAFETY: All requests are forwarded unchanged to System. The marker observer
// uses only a current-thread Cell; it never allocates or dereferences raw memory.
unsafe impl GlobalAlloc for Observe {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        observe(layout);
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }
}

fn marker_count() -> usize {
    COPIES.with(|n| n.replace(None).unwrap())
}

#[tokio::test(flavor = "current_thread")]
async fn inbound_tun_delivery_does_not_copy_peer_diagnostic_history() {
    let peers = Arc::new(PeerManager::new(
        Config::generate_default("http://ctrl.test", "default").unwrap(),
    ));
    let remote = Ipv4Addr::new(10, 20, 0, 2);
    let local = Ipv4Addr::new(10, 20, 0, 1);
    let a = NodeIdentity::generate();
    let b = NodeIdentity::generate();
    let mut tx = HandshakeInitiator::new(a, b.public_key(), None);
    let mut rx = HandshakeResponder::new(b, None);
    let (reply, rx_keys) = rx
        .consume_initiation_and_respond(&tx.create_initiation().unwrap())
        .unwrap();
    let mut tx = TransportSession::new(tx.consume_response(&reply).unwrap());
    let (wg, _) = WireGuardTransport::new();
    assert!(
        !wg.add_session("peer-b", TransportSession::new(rx_keys))
            .await
    );
    peers
        .add_peer(&PeerInfo {
            node_id: "peer-b".into(),
            registration_seq: 1,
            public_key: "pk".into(),
            virtual_ip: remote.to_string(),
            online: true,
            ..PeerInfo::default()
        })
        .await;
    for _ in 0..EVENTS {
        peers
            .record_direct_event(
                "peer-b",
                "observed",
                None,
                None,
                None,
                "x".repeat(MARKER_LEN),
            )
            .await;
    }
    // Positive control: a real unrestricted snapshot copies every marker.
    COPIES.with(|n| n.set(Some(0)));
    let snapshot = peers.get_connection("peer-b").await.unwrap();
    assert_eq!(marker_count(), EVENTS);
    assert_eq!(
        snapshot
            .direct_events
            .iter()
            .filter(|e| e.detail.len() == MARKER_LEN)
            .count(),
        EVENTS
    );
    drop(snapshot);

    let (tun, ctrl) = MockTunDevice::new_pair("test0", 1420, &local.to_string());
    let (mut plane, _out, input) = DataPlane::new_bidirectional(tun, peers);
    let worker = tokio::spawn(async move { plane.run().await });
    let mut frames = Vec::new();
    for seq in 0..PACKETS {
        let bytes = Ipv4Packet::build_icmp_echo_request(remote, local, 1, seq as u16, b"fixture");
        let sealed = tx.encrypt_to_bytes(&bytes).unwrap();
        frames.push((wg.decrypt_inbound(&sealed).await.unwrap().unwrap(), bytes));
    }
    COPIES.with(|n| n.set(Some(0)));
    for (inbound, expected) in frames {
        input.send(inbound).await.unwrap();
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(2), ctrl.recv_written())
                .await
                .unwrap()
                .unwrap(),
            expected
        );
    }
    let copies = marker_count();
    worker.abort();
    assert_eq!(
        copies, 0,
        "a live TUN delivery must not clone routing-unrelated event strings"
    );
}
