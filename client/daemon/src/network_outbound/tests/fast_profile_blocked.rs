//! Actual sampled LAN sender and histogram lock, not a mock sender or epoch.
use super::*;
use crate::dataplane::{fast_profile_test_gate, DataplaneTxTrace};

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn sampled_lan_sender_completes_udp_and_unlocks_before_contended_histogram() {
    let fixture = LanWorkerFixture::new().await;
    let (peers, transport, udp) = (fixture.peers, fixture.transport, fixture.udp_transport);
    let receiver = fixture.receiver_a.into_std().unwrap();
    receiver.set_nonblocking(false).unwrap();
    receiver
        .set_read_timeout(Some(Duration::from_secs(1)))
        .unwrap();
    let mut remote = fixture.remote_a;
    let endpoint = receiver.local_addr().unwrap();
    let (_, socket) = udp
        .read()
        .await
        .as_ref()
        .unwrap()
        .socket_for_peer_endpoint(Some("peer-a"), Some(endpoint))
        .await
        .unwrap();
    socket.writable().await.unwrap();

    let mut packet = isolated_packet("peer-a", 20);
    let payload = packet.packet.clone();
    let now = Instant::now();
    let sampled = (0..1024).any(|_| global_dataplane_profiler().sample_next_packet());
    assert!(sampled);
    packet.trace = Some(DataplaneTxTrace {
        sampled,
        tun_read_started: now,
        tun_read_completed: now,
        route_ready: Some(now),
        dataplane_queue_send_started: None,
        transport_queue_dequeued: None,
        transport_queue_send_started: None,
        network_queue_dequeued: None,
    });

    let (entered, observed) = std::sync::mpsc::sync_channel(0);
    let (resume, suspended) = std::sync::mpsc::sync_channel(0);
    let (completed, completion) = std::sync::mpsc::channel();
    let rt = tokio::runtime::Handle::current();
    let worker = std::thread::spawn({
        let peers = peers.clone();
        let transport = transport.clone();
        move || {
            let _runtime = rt.enter();
            fast_profile_test_gate::at_next_publication("tx_epoch_gate_wait_us", move || {
                entered.send(()).unwrap();
                suspended.recv_timeout(Duration::from_secs(5)).unwrap();
            });
            let sent = matches!(
                try_lan_direct_fast_path(
                    packet,
                    &transport,
                    &peers,
                    true,
                    &udp,
                    &mut HashMap::new(),
                    &mut HashMap::new()
                ),
                FastPathAttempt::Sent
            );
            completed.send(sent).unwrap();
        }
    });
    observed
        .recv_timeout(Duration::from_secs(5))
        .expect("sampled real sender reached histogram");
    let epoch = peers.network_epoch_gate();
    let (epoch_free, emit_free, result, waiting) =
        fast_profile_test_gate::while_histogram_locked(|| {
            resume.send(()).unwrap();
            let epoch_free = epoch.try_lock().is_ok();
            let emit_free = transport
                .try_acquire_outbound_emit_guard("peer-a")
                .is_some();
            let mut wire = [0u8; 2048];
            let result = receiver
                .recv_from(&mut wire)
                .map(|(length, _)| wire[..length].to_vec());
            let waiting = matches!(
                completion.try_recv(),
                Err(std::sync::mpsc::TryRecvError::Empty)
            );
            (epoch_free, emit_free, result, waiting)
        });
    worker.join().unwrap();
    assert!(completion.recv_timeout(Duration::from_secs(1)).unwrap());
    assert!(
        epoch_free,
        "sampled LAN sender retained network epoch at histogram publication"
    );
    assert!(
        emit_free,
        "sampled LAN sender retained emit at histogram publication"
    );
    assert!(waiting, "histogram contention must not be skipped");
    assert_eq!(
        remote
            .decrypt_from_bytes(
                &result.expect("real UDP handoff must precede histogram publication")
            )
            .unwrap(),
        payload
    );
}
