//! Real capture, peer and epoch owners for retention contention. No test mints
//! a KernelRead, Full, physical-send or native-credit fact.
use super::*;
use crate::os_request_capture::FullRetentionLossReason;
use std::sync::mpsc;
use std::time::Duration;

fn context(scope: &CaptureSession) -> crate::peer::EpochTryContext {
    let key = scope.state.lock().unwrap().flows[0].plan.requests[0];
    crate::peer::EpochTryContext {
        capture_owner: scope.owner,
        capture_id: scope.capture_id,
        run: key.run,
        round: key.round,
        request_nonce: key.request_nonce,
        sequence: key.sequence,
        protocol: "udp",
        kind: "request",
        first_read_ordinal: 0,
        read_peer_input_ordinal: Some(20),
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn retention_epoch_contention_before_read_view_publication_is_deferred() {
    let (setup, _parent, peers) = setup().await;
    let first = collect(&setup.session);
    let context = context(&setup.session);
    assert!(first.is_known());
    let prepared = peers
        .prepare_original_kernel_read_view(PEER, TARGET)
        .unwrap();
    let (held_tx, held_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let holder_peers = peers.clone();
    let holder = std::thread::spawn(move || {
        holder_peers.with_original_kernel_view_write_held_for_test(|| {
            held_tx.send(()).unwrap();
            release_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        });
    });
    held_rx.recv_timeout(Duration::from_secs(5)).unwrap();
    // This real production grant owns the original epoch. Its attempt to
    // publish the prepared view cannot install the view while the registry
    // writer is held, matching the pre-publication contention window.
    let grant = peers
        .lock_original_identity_preparation(Some(prepared))
        .await;
    assert_eq!(
        first.current_rejection_observed(&peers, Instant::now(), Some(context)),
        None
    );
    release_tx.send(()).unwrap();
    holder.join().unwrap();
    drop(grant);
    assert!(first
        .original()
        .unwrap()
        .try_identity_at(&peers, Instant::now())
        .is_ok());
    no_kernel_credit(&setup.session);
}

#[tokio::test]
async fn deferred_retention_contention_still_rejects_changed_identity() {
    let (setup, _parent, peers) = setup().await;
    let first = collect(&setup.session);
    let context = context(&setup.session);
    let gate = peers.network_epoch_gate();
    let held = gate.try_lock().unwrap();
    assert_eq!(
        first.current_rejection_observed(&peers, Instant::now(), Some(context)),
        None
    );
    assert!(matches!(
        first
            .original()
            .unwrap()
            .try_identity_at(&peers, Instant::now()),
        Err(OverlayCreditOutcome::Contended(
            OverlayCreditLockSite::Epoch
        ))
    ));
    drop(held);
    peers.remove_peer(PEER).await;
    peers.add_peer(&info()).await;
    let later = encrypted(&peers).await;
    let source = later.source().unwrap();
    let owner = Arc::downgrade(&peers);
    let original = first.original().unwrap();
    assert!(!original.matches_original_encryption(&owner, original.generation(), source));
    assert_eq!(
        first.current_rejection_observed(&peers, Instant::now(), None),
        Some(FullRetentionLossReason::ReadPeerLifecycleChanged)
    );
    // Even when contention hides the retired lifecycle again at route time,
    // the immutable crypto-source identity check still rejects it.
    let held = gate.try_lock().unwrap();
    assert_eq!(
        first.current_rejection_observed(&peers, Instant::now(), Some(context)),
        None
    );
    drop(held);
    assert!(!original.matches_original_encryption(&owner, original.generation(), source));
    no_kernel_credit(&setup.session);
}

#[tokio::test]
async fn only_epoch_contention_is_deferred_by_retention_context() {
    use FullRetentionLossReason as Reason;
    let (setup, _parent, peers) = setup().await;
    let first = collect(&setup.session);
    let fresh_context = || context(&setup.session);
    peers.with_original_kernel_peer_connections_held_for_test(|| {
        assert_eq!(
            first.current_rejection_observed(&peers, Instant::now(), Some(fresh_context())),
            Some(Reason::ReadPeerConnectionsContended)
        );
    });
    peers.with_original_kernel_peer_membership_held_for_test(|| {
        assert_eq!(
            first.current_rejection_observed(&peers, Instant::now(), Some(fresh_context())),
            Some(Reason::ReadPeerMembershipContended)
        );
    });
    let gate = peers.network_epoch_gate();
    let held = gate.try_lock().unwrap();
    assert_eq!(
        first.current_rejection_observed(&peers, Instant::now(), Some(fresh_context())),
        None
    );
    assert_eq!(
        first.current_rejection_observed(&peers, Instant::now(), None),
        Some(Reason::ReadPeerEpochContended)
    );
    drop(held);
    no_kernel_credit(&setup.session);
}

#[tokio::test]
async fn original_first_read_refusal_is_not_deferred_by_retention_context() {
    let (setup, _parent, peers) = setup().await;
    let context = context(&setup.session);
    let gate = peers.network_epoch_gate();
    let held = gate.lock().await;
    let first = collect(&setup.session);
    assert!(!first.is_known());
    assert!(first
        .current_rejection_observed(&peers, Instant::now(), Some(context))
        .is_some());
    drop(held);
    no_kernel_credit(&setup.session);
}
