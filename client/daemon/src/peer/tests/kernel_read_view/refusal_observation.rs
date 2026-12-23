//! Exercise the real one-shot try with a precise holder handoff, no sleeps/retries.
use super::*;
use crate::peer::epoch_gate::OriginalTryTestPoint as Point;

async fn handoff(point: Point) {
    let (peers, _active) = fixture().await;
    let gate = peers.network_epoch_gate();
    let trace = gate.capture_diagnostics(117, [1; 16], Instant::now() + Duration::from_secs(30));
    let prepared = peers
        .prepare_original_kernel_read_view(PEER, TARGET)
        .unwrap();
    let checkpoint = gate.pause_original_try_for_test(point);
    let context = EpochTryContext {
        capture_owner: 117,
        capture_id: [1; 16],
        run: [2; 16],
        round: [3; 16],
        request_nonce: [4; 16],
        sequence: 0,
        protocol: "tcp",
        kind: "request",
        first_read_ordinal: 0,
        read_peer_input_ordinal: Some(20),
    };
    let original = std::thread::scope(|threads| {
        let mut epoch = gate.try_lock().unwrap();
        let phase = peers
            .publish_original_kernel_read_view(&mut epoch, &prepared)
            .unwrap();
        let reader = threads.spawn(|| {
            peers.try_capture_original_kernel_read_peer(
                PEER,
                TARGET.parse().unwrap(),
                Some(context),
            )
        });
        let resume = checkpoint.recv_timeout(Duration::from_secs(5)).unwrap();
        // A different real owner without the old read view stays locked through
        // the operation and fresh native identity check. Retrying cannot pass.
        drop(phase);
        drop(epoch);
        let _unrelated_owner = gate.try_lock().unwrap();
        resume.send(()).unwrap();
        let first = reader.join().unwrap();
        if point != Point::AfterDiagnostics {
            assert!(matches!(
                first,
                Err(OverlayCreditOutcome::Contended(CreditLock::Epoch))
            ));
            None
        } else {
            let first = first.expect("live through the actual try, retired only after diagnostics");
            assert_eq!(
                first.try_identity_at(&peers, Instant::now()),
                Err(OverlayCreditOutcome::Contended(CreditLock::Epoch))
            );
            // The very gate used by the separate final native transaction is
            // still strict. Metadata is not a permit to construct a receipt.
            let final_context = EpochTryContext {
                first_read_ordinal: 20,
                read_peer_input_ordinal: None,
                ..context
            };
            assert!(gate.try_lock_original(Some(final_context)).is_err());
            let rejected = serde_json::to_value(trace.snapshot().unwrap()).unwrap();
            assert_eq!(
                rejected["scope"],
                "actual_final_kernel_epoch_try_refusal_only"
            );
            assert_eq!(rejected["canonical_current_owner_verified"], false);
            Some(first)
        }
    });
    let refusal = serde_json::to_value(trace.read_peer_snapshot().unwrap()).unwrap();
    assert_eq!(refusal["original_input_read_ordinal"], 20);
    for key in [
        "native_os_write_verified",
        "physical_send_verified",
        "canonical_current_owner_verified",
    ] {
        assert_eq!(refusal[key], false);
    }
    if let Some(first) = original {
        let old = first.lifecycle();
        peers.remove_peer(PEER).await;
        let mut info = test_peer(PEER, "127.0.0.1:41000".parse().unwrap());
        info.virtual_ip = TARGET.into();
        peers.add_peer(&info).await;
        assert_ne!(Some(old), peers.peer_session_generation_sync(PEER));
        assert_eq!(
            first.try_identity_at(&peers, Instant::now()),
            Err(OverlayCreditOutcome::Stale(CreditStale::Lifecycle))
        );
    }
}

#[tokio::test]
async fn release_after_original_refusal_diagnostics_does_not_erase_observed_expectation() {
    handoff(Point::AfterDiagnostics).await;
}

#[tokio::test]
async fn owner_replaced_before_original_try_cannot_authenticate_the_refusal() {
    handoff(Point::BeforeTry).await;
}

#[tokio::test]
async fn view_retired_before_refusal_could_be_sealed_is_not_reconstructed() {
    handoff(Point::AfterTry).await;
}

#[tokio::test]
async fn wrong_peer_target_and_closed_connection_cannot_supply_an_original_expectation() {
    let (peers, _active) = fixture().await;
    let gate = peers.network_epoch_gate();
    let mut epoch = gate.lock().await;
    let prepared = peers
        .prepare_original_kernel_read_view(PEER, TARGET)
        .unwrap();
    let view = peers
        .publish_original_kernel_read_view(&mut epoch, &prepared)
        .unwrap();
    for (id, ip) in [("not-the-bound-peer", TARGET), (PEER, "10.20.0.9")] {
        assert!(matches!(
            peers.try_capture_original_kernel_read_peer(id, ip.parse().unwrap(), None),
            Err(OverlayCreditOutcome::Contended(CreditLock::Epoch))
        ));
    }
    drop(view);
    peers.connections.write().await.get_mut(PEER).unwrap().state = ConnectionState::Closed;
    let closed = peers
        .prepare_original_kernel_read_view(PEER, TARGET)
        .unwrap();
    assert!(peers
        .publish_original_kernel_read_view(&mut epoch, &closed)
        .is_none());
    assert!(matches!(
        peers.try_capture_original_kernel_read_peer(PEER, TARGET.parse().unwrap(), None),
        Err(OverlayCreditOutcome::Contended(CreditLock::Epoch))
    ));
    drop(epoch);
    assert!(matches!(
        peers.try_capture_original_kernel_read_peer(PEER, TARGET.parse().unwrap(), None),
        Err(OverlayCreditOutcome::Stale(CreditStale::PeerState))
    ));
}
