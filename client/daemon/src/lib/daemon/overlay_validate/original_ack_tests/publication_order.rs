//! A real ACK read before the original Full publication's real observation
//! cannot inherit that later publication. No timestamp/phase setter is used.
use super::*;
use crate::overlay_requests::OverlayCreditStale as Stale;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::SyncSender;
use tokio::sync::oneshot;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum PublicationOrderCase {
    Normal,
    RelayPolicyRejected,
}

struct PublicationRelease(Option<SyncSender<()>>);
impl PublicationRelease {
    fn release(&mut self) -> Check {
        self.0
            .take()
            .ok_or("publication gate already released")?
            .send(())
            .map_err(|_| "actual publication gate ended before release".into())
    }
}
impl Drop for PublicationRelease {
    fn drop(&mut self) {
        // Always release the bounded fixture barrier on a body error. This is
        // not a publication/source guard and does not reset either fact.
        if let Some(sender) = self.0.take() {
            let _ = sender.send(());
        }
    }
}

pub(super) async fn exercise_publication_order(
    a: &mut Endpoint,
    b: &mut Endpoint,
    owners: &mut Owners,
    budget: Budget,
    path: PathKind,
    case: PublicationOrderCase,
) -> Check {
    let (request, routed) = mint_actual(a, budget).await?;
    let (entered_tx, entered_rx) = oneshot::channel();
    let (release_tx, release_rx) = std::sync::mpsc::sync_channel(1);
    let mut release = PublicationRelease(Some(release_tx));
    let gate_failed = Arc::new(AtomicBool::new(false));
    let hook_failed = gate_failed.clone();
    request
        .physical_publication
        .set_recorded_observation_hook_for_test(move || {
            // The original LAN core has already released UDP slot, epoch and
            // emit before its original publisher invokes this one-shot hook.
            // B/A can therefore run the actual echo/decrypt path on the other
            // worker. Timeout is an explicit failure, never a negative pass.
            let announced = entered_tx.send(()).is_ok();
            let released = release_rx.recv_timeout(Duration::from_millis(500)).is_ok();
            if !announced || !released {
                hook_failed.store(true, Ordering::Release);
            }
        });
    let wg = a.wireguard.clone();
    let peers = a.peers.clone();
    let udp = a.udp.clone();
    let relay = a.relay.clone();
    let generation = a.peers.current_network_generation_sync();
    let (finished_tx, finished_rx) = oneshot::channel();
    owners.spawn("owned actual LAN causal sender", async move {
        let sent = crate::network_outbound::send_original_for_test(
            routed,
            &wg,
            &peers,
            generation,
            path == PathKind::Direct,
            &udp,
            &relay,
            path == PathKind::Relay,
        )
        .await;
        let _ = finished_tx.send(sent);
        require(
            sent,
            "actual causal LAN sender failed instead of physically completing",
        )
    });
    budget
        .step("actual Full enters bounded observation gap", entered_rx)
        .await?
        .map_err(|_| "actual sender never reached the original observation gap")?;
    let received = actual_delivery(b, budget).await?;
    require(
        received.event.packet == request.original_packet(),
        "observation-gap remote did not actually decrypt original REQUEST",
    )?;
    let echo = inject_actual_echo(b, received, budget).await?;
    actual_send(b, echo.clone(), path, budget).await?;
    let early = actual_delivery(a, budget).await?;
    require(
        request.physical_publication.state() == PhysicalPublicationState::Publishing
            && request.physical_publication.record().is_none()
            && request
                .physical_publication
                .recorded_observed_at()
                .is_none(),
        "real observation gap ended before the actual ACK arrived",
    )?;
    require(
        commit(a, &request, &early)?
            == OverlayCreditOutcome::Unknown(OverlayCreditUnknown::OriginalPublication),
        "early real ACK gained credit before Full was observably published",
    )?;
    let completed_before = burst_complete_count(a);
    a.bursts.insert(
        a.remote_node.to_string(),
        OverlayBurst {
            armed: true,
            nonces: vec![request.clone()],
            sent: 1,
            received: 0,
            fired_at: Some(Instant::now()),
        },
    );
    native_handler(a, early.clone(), budget).await?;
    require(
        !request.native_ack_credited_for_test()
            && a.stats.received_valid == 0
            && a.stats.verified_round_trips == 0,
        "native early ACK gained credit in the real publication gap",
    )?;
    require(
        a.bursts.contains_key(a.remote_node),
        "unknown-publication rejection consumed a delivery burst",
    )?;
    release.release()?;
    require(
        budget
            .step(
                "actual publisher completes after explicit release",
                finished_rx,
            )
            .await?
            .map_err(|_| "actual causal sender disappeared")?,
        "actual causal sender did not report Sent",
    )?;
    require(
        !gate_failed.load(Ordering::Acquire),
        "actual publication barrier exceeded its original 500ms failure bound",
    )?;
    require(
        request.physical_publication.state() == PhysicalPublicationState::Recorded,
        "actual publisher did not finish its real original Full record",
    )?;
    let observed_at = request
        .physical_publication
        .recorded_observed_at()
        .ok_or("real original publication observation is absent")?;
    let source = early
        .source
        .as_ref()
        .ok_or("actual early ACK source missing")?;
    let read_at = match path {
        PathKind::Direct => source.original_udp_read().map(|read| read.received_at()),
        PathKind::Relay => source.original_relay_read().map(|read| read.completed_at()),
    }
    .ok_or("actual early original read missing")?;
    require(
        read_at < observed_at && source.session().authenticated_at() < observed_at,
        "early provenance was not actually before the later original publication",
    )?;
    if path == PathKind::Relay {
        let record = request
            .physical_publication
            .record()
            .ok_or("actual Relay publication record missing")?;
        let relay = record
            .relay()
            .ok_or("actual Relay publication fact missing")?;
        let write = relay
            .original()
            .ok_or("actual Relay original write completion missing")?;
        require(
            write.completed_at() <= read_at,
            "Relay early ACK read actually preceded physical write completion",
        )?;
    }
    if case == PublicationOrderCase::RelayPolicyRejected {
        require(
            path == PathKind::Relay,
            "Relay policy rejection control requires Relay",
        )?;
        let relay = request
            .physical_publication
            .record()
            .ok_or("Relay policy rejection record missing")?
            .relay()
            .ok_or("Relay policy rejection fact missing")?;
        let endpoint = relay.endpoint().to_string();
        let replacement_id = relay.connection_id().saturating_add(1);
        a.peers
            .mark_relay_transport_ready_with_transport(
                a.remote_node,
                &endpoint,
                generation,
                Some(replacement_id),
            )
            .await;
        require(
            a.peers
                .confirm_relay_peer_with_transport(
                    a.remote_node,
                    &endpoint,
                    generation,
                    Some(replacement_id),
                )
                .await,
            "Relay policy rejection could not update confirmed connection identity",
        )?;
        let outcome = commit(a, &request, &early)?;
        require(
            outcome == OverlayCreditOutcome::Stale(Stale::Policy),
            &format!("early ACK under Relay policy rejection returned {outcome:?}"),
        )?;
        native_handler(a, early, budget).await?;
        require(
            !request.native_ack_credited_for_test()
                && a.stats.received_valid == 0
                && a.stats.verified_round_trips == 0
                && a.bursts.contains_key(a.remote_node)
                && burst_complete_count(a) == completed_before,
            "Relay policy-rejected early ACK completed burst or gained credit",
        )?;
        return Ok(());
    }
    let anomalous = {
        let mut copy = early.clone();
        copy.source = Some(
            early
                .source
                .as_ref()
                .ok_or("abnormal early ACK source missing")?
                .with_read_after_authentication_for_test(),
        );
        copy
    };
    require(
        commit(a, &request, &anomalous)?
            == OverlayCreditOutcome::Stale(Stale::ReadAfterAuthentication),
        "abnormal read-after-authentication ACK was not rejected",
    )?;
    native_handler(a, anomalous, budget).await?;
    require(
        !request.native_ack_credited_for_test()
            && a.stats.received_valid == 0
            && a.stats.verified_round_trips == 0
            && a.bursts.contains_key(a.remote_node)
            && burst_complete_count(a) == completed_before,
        "abnormal read-after-authentication ACK completed burst or gained credit",
    )?;
    require(
        commit(a, &request, &early)? == OverlayCreditOutcome::Stale(Stale::ReadBeforePublication),
        "early actual ACK inherited a later observable Full publication",
    )?;
    native_handler(a, early, budget).await?;
    require(
        !request.native_ack_credited_for_test()
            && a.stats.received_valid == 0
            && a.stats.verified_round_trips == 0
            && a.bursts.contains_key(a.remote_node)
            && burst_complete_count(a) == completed_before,
        "stale ReadBeforePublication echo completed a Fresh-only burst",
    )?;
    // Independently encrypt the actual sealed echo again. The canonical is
    // unchanged, while the new actual reader/authentication times are later.
    let fresh_ack = repeat_actual_echo(a, b, echo, path, budget).await?;
    let duplicate_ack = fresh_ack.clone();
    native_fresh(a, &request, fresh_ack, path, budget).await?;
    require(
        !a.bursts.contains_key(a.remote_node) && burst_complete_count(a) == completed_before + 1,
        "one later normal ACK did not complete the still-armed burst exactly once",
    )?;
    let valid_before = a.stats.received_valid;
    let rounds_before = a.stats.verified_round_trips;
    native_handler(a, duplicate_ack, budget).await?;
    require(
        a.stats.received_valid == valid_before
            && a.stats.verified_round_trips == rounds_before
            && !a.bursts.contains_key(a.remote_node)
            && burst_complete_count(a) == completed_before + 1,
        "duplicate normal ACK re-completed burst or inflated diagnostics",
    )?;
    let (fresh, _echo, ack) = original_request_and_echo(a, b, path, budget).await?;
    require(
        !Arc::ptr_eq(&request, &fresh),
        "causal recovery reused canonical identity",
    )?;
    native_fresh(a, &fresh, ack, path, budget).await
}
