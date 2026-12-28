//! Real encrypted validation ACK -> selected return identity -> original
//! bidirectional echo, plus missing Selected-local fill and generation replace.
use super::*;

async fn selected_pair_local(
    endpoint: &Endpoint,
    remote: SocketAddr,
    generation: u64,
) -> Result<Option<SocketAddr>, String> {
    let map = endpoint.peers.connection_map_for_test();
    let connections = map
        .try_read()
        .map_err(|_| "selected-pair connection map contended".to_string())?;
    let connection = connections
        .get(endpoint.remote_node)
        .ok_or("selected-pair connection missing")?;
    let pair = connection
        .candidate_pairs
        .iter()
        .find(|pair| {
            pair.remote_endpoint == remote
                && pair.local_generation == generation
                && pair.state == crate::peer::CandidatePairState::Selected
        })
        .ok_or("selected candidate pair missing")?;
    Ok(pair.local_endpoint)
}

pub(in super::super) async fn exercise_selected_return_identity_generation() -> Check {
    let budget = Budget::new();
    let mut owners = Owners::default();
    let body = AssertUnwindSafe(tokio::time::timeout_at(
        budget.body_end(),
        Box::pin(async {
            let mut a =
                Endpoint::create_for_validation(NODE_A, VIP_A, NODE_B, VIP_B, &mut owners, budget)
                    .await?;
            let mut b = Endpoint::create_inner(
                NODE_B,
                VIP_B,
                NODE_A,
                VIP_A,
                PathKind::Direct,
                None,
                &mut owners,
                budget,
                false,
                true,
                2,
                None,
            )
            .await?;
            let a_addr = a.local_udp().await?.ok_or("A local UDP missing")?;
            let b_primary = b.local_udp().await?.ok_or("B primary UDP missing")?;
            let b_udp = b
                .udp
                .read()
                .await
                .as_ref()
                .cloned()
                .ok_or("B actual UDP missing")?;
            let b_alt = b_udp
                .socket_for_inbound_peer_index(NODE_A, 1)
                .await
                .ok_or("B alternate socket missing")?
                .local_addr()
                .map_err(|e| e.to_string())?;
            require(b_alt != b_primary, "alternate local socket collapsed")?;
            let (sa, sb, ak, bk) = session_pair_for(&a.identity, &b.identity)?;
            super::asymmetric_endpoint::register_noise_peer(&a, bk, sa, b_primary, budget).await?;
            super::asymmetric_endpoint::register_noise_peer(&b, ak, sb, a_addr, budget).await?;
            let generation = b.peers.current_network_generation_sync();
            require(
                b.peers.direct_commit_pair_snapshot_sync(NODE_A).is_none(),
                "selected identity was not missing before the real ACK",
            )?;
            super::asymmetric_endpoint::start_actual_dpl(&a, &mut owners, budget).await?;
            super::asymmetric_endpoint::start_actual_dpl(&b, &mut owners, budget).await?;
            super::asymmetric_endpoint::start_actual_validator(&a, b_primary, &mut owners, budget)
                .await?;
            super::asymmetric_endpoint::start_actual_validator(&b, a_addr, &mut owners, budget)
                .await?;
            super::asymmetric_endpoint::require_real_budget(&a, budget).await?;
            super::asymmetric_endpoint::require_real_budget(&b, budget).await?;

            // Real encrypted validation ACK filled the previously missing
            // Selected local endpoint from the committed receive/TX socket.
            require(
                super::asymmetric_endpoint::owned_return_identity(&b, a_addr),
                "real encrypted ACK did not establish owned return identity",
            )?;
            require(
                selected_pair_local(&b, a_addr, generation).await? == Some(b_primary),
                "real ACK did not fill the missing Selected local endpoint",
            )?;
            let committed = b
                .peers
                .direct_commit_pair_snapshot_sync(NODE_A)
                .ok_or("committed selected pair missing after real ACK")?;
            require(
                committed.generation == generation && committed.local_endpoint == Some(b_primary),
                "real ACK did not publish the exact Selected local identity",
            )?;

            // A matched late probe ACK from an alternate local socket must not
            // rewrite the committed Selected return identity.
            require(
                b.peers
                    .record_direct_probe_success_with_latency_for_generation_and_local_endpoint(
                        NODE_A,
                        a_addr,
                        Some(Duration::from_millis(1)),
                        generation,
                        Some(b_alt),
                    )
                    .await,
                "real matched probe ACK handler rejected current generation",
            )?;
            require(
                selected_pair_local(&b, a_addr, generation).await? == Some(b_primary),
                "late ACK rewrote Selected local endpoint",
            )?;

            // Real REQUEST -> remote native echo -> real original ACK proves
            // the bidirectional reply identity still uses the committed socket.
            let (request, _echo, ack) =
                super::original_request_and_echo(&mut a, &mut b, PathKind::Direct, budget).await?;
            super::native_fresh(&mut a, &request, ack, PathKind::Direct, budget).await?;
            let credited = a.stats.verified_round_trips;
            require(
                credited >= 1 && request.native_ack_credited_for_test(),
                "real bidirectional echo did not produce native credit",
            )?;

            // Generation replacement: fresh sessions/candidates, then a real
            // encrypted ACK must replace the Selected identity in the new
            // generation; an old-generation ACK remains rejected.
            let new_generation = b
                .peers
                .advance_network_generation("r3a-selected-return-generation")
                .await;
            require(
                new_generation == generation + 1,
                "network generation did not advance exactly once",
            )?;
            let (sa2, sb2, ak2, bk2) = session_pair_for(&a.identity, &b.identity)?;
            super::asymmetric_endpoint::register_noise_peer(&a, bk2, sa2, b_primary, budget)
                .await?;
            super::asymmetric_endpoint::register_noise_peer(&b, ak2, sb2, a_addr, budget).await?;
            super::asymmetric_endpoint::start_actual_validator(&a, b_primary, &mut owners, budget)
                .await?;
            super::asymmetric_endpoint::start_actual_validator(&b, a_addr, &mut owners, budget)
                .await?;
            super::asymmetric_endpoint::require_real_budget(&a, budget).await?;
            super::asymmetric_endpoint::require_real_budget(&b, budget).await?;
            require(
                super::asymmetric_endpoint::owned_return_identity(&b, a_addr),
                "new generation real encrypted ACK did not replace return identity",
            )?;
            require(
                selected_pair_local(&b, a_addr, new_generation).await? == Some(b_primary),
                "new generation Selected local endpoint missing",
            )?;
            let replaced = b
                .peers
                .direct_commit_pair_snapshot_sync(NODE_A)
                .ok_or("replacement committed pair missing")?;
            require(
                replaced.generation == new_generation && replaced.local_endpoint == Some(b_primary),
                "replacement committed pair did not bind the new generation",
            )?;
            require(
                !b.peers
                    .record_direct_probe_success_with_latency_for_generation_and_local_endpoint(
                        NODE_A,
                        a_addr,
                        Some(Duration::from_millis(1)),
                        generation,
                        Some(b_alt),
                    )
                    .await,
                "old-generation probe ACK was not rejected",
            )?;
            require(
                selected_pair_local(&b, a_addr, new_generation).await? == Some(b_primary),
                "old-generation ACK overwrote the replacement Selected local",
            )?;

            let (request2, _echo2, ack2) =
                super::original_request_and_echo(&mut a, &mut b, PathKind::Direct, budget).await?;
            super::native_fresh(&mut a, &request2, ack2, PathKind::Direct, budget).await?;
            require(
                a.stats.verified_round_trips == credited + 1
                    && request2.native_ack_credited_for_test(),
                "new generation real bidirectional echo did not add one fresh credit",
            )
        }),
    ))
    .catch_unwind()
    .await;
    let cleanup = owners.close(budget).await;
    let body = match body {
        Ok(Ok(result)) => result,
        Ok(Err(_)) => Err("selected return body exceeded fixture end".into()),
        Err(panic) => std::panic::resume_unwind(panic),
    };
    match (body, cleanup) {
        (Ok(()), Ok(())) => Ok(()),
        (Err(error), Ok(())) | (Ok(()), Err(error)) => Err(error),
        (Err(error), Err(cleanup)) => Err(format!("{error}; cleanup: {cleanup}")),
    }
}
