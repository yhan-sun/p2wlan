use super::*;

// Exactly one owned evidence task per reader; never queues application bytes.
// Its lifetime is tied to the inbound actor JoinSet and its original arrival.
pub(super) struct Intent {
    pub(super) path: crate::peer::DeferredDirectPath,
    pub(super) read: crate::udp::OriginalUdpIngressSource,
    pub(super) session: OriginalSessionSource,
    pub(super) received: Instant,
    frame_bytes: usize,
    counter: Option<u64>,
}

pub(super) struct OriginalBusinessFrame<'a> {
    pub(super) source: Option<SocketAddr>,
    pub(super) bytes: &'a [u8],
    pub(super) counter: Option<u64>,
    pub(super) received: Instant,
}

impl Intent {
    pub(super) fn capture(
        peers: Option<&PeerManager>,
        read: Option<crate::udp::OriginalUdpIngressSource>,
        timeline: Option<&crate::connection_timeline::ConnectionTimeline>,
        session: &OriginalSessionSource,
        frame: OriginalBusinessFrame<'_>,
    ) -> Option<Self> {
        let OriginalBusinessFrame {
            source,
            bytes,
            counter,
            received,
        } = frame;
        let read = read?;
        if session.original_role() != OriginalSessionRole::Active
            || !is_real_overlay_business_packet(bytes)
            || !timeline?.may_need_deferred_direct(session.peer_id(), read.network_generation())
        {
            return None;
        }
        let path = peers?.capture_deferred_direct_path(
            session.peer_id(),
            read.network_generation(),
            source?,
        )?;
        Some(Self {
            path,
            read,
            session: session.clone(),
            received,
            frame_bytes: bytes.len(),
            counter,
        })
    }
}

impl WireGuardTransport {
    pub(super) fn queue_deferred_direct(
        &self,
        queue: &mut tokio::task::JoinSet<()>,
        udp_source: &InboundUdpTransport,
        peers: &Arc<PeerManager>,
        timeline: Option<&Arc<crate::connection_timeline::ConnectionTimeline>>,
        intent: Option<Intent>,
    ) -> bool {
        while queue.try_join_next().is_some() {}
        let (true, InboundUdpTransport::Watch(updates), Some(timeline), Some(intent)) =
            (queue.is_empty(), udp_source, timeline, intent)
        else {
            return false;
        };
        let (transport, peers, updates, timeline) = (
            self.clone(),
            peers.clone(),
            updates.clone(),
            timeline.clone(),
        );
        queue.spawn(async move {
            transport
                .publish_deferred_direct(&peers, &updates, &timeline, intent)
                .await
        });
        true
    }

    pub(super) async fn publish_deferred_direct(
        &self,
        peers: &PeerManager,
        updates: &watch::Receiver<Option<crate::udp::UdpTransport>>,
        timeline: &crate::connection_timeline::ConnectionTimeline,
        intent: Intent,
    ) {
        let original_deadline = intent.received + DIRECT_VALIDATION_EMIT_LOCK_TIMEOUT;
        let peer = intent.session.peer_id();
        let outcome = self
            .commit_deferred_direct_intent(peers, updates, timeline, &intent, original_deadline)
            .await;
        if let Err(reason) = outcome {
            timeline.emit_first_scoped(
                &format!("peer:{peer}:{}", intent.read.network_generation()),
                "deferred_direct_business_evidence_dropped",
                Some("direct"),
                Some(reason),
                Some(format!(
                    "peer={peer} generation={}",
                    intent.read.network_generation()
                )),
            );
        }
    }

    async fn commit_deferred_direct_intent(
        &self,
        peers: &PeerManager,
        updates: &watch::Receiver<Option<crate::udp::UdpTransport>>,
        timeline: &crate::connection_timeline::ConnectionTimeline,
        intent: &Intent,
        deadline: Instant,
    ) -> std::result::Result<(), &'static str> {
        let peer = intent.session.peer_id();
        if !intent.session.belongs_to(self)
            || intent.session.original_role() != OriginalSessionRole::Active
        {
            return Err("original_session_invalid");
        }
        let guard = self
            .wait_for_deferred_direct_session(
                peers,
                peer,
                intent.read.network_generation(),
                intent.session.session_instance(),
                deadline,
            )
            .await?;
        let slot = updates.borrow();
        let udp = slot
            .as_ref()
            .filter(|udp| {
                intent.read.belongs_to_transport(udp)
                    && intent.read.publication_owner() != 0
                    && udp.inbound_publication_owner() == intent.read.publication_owner()
            })
            .ok_or("original_udp_owner_changed")?;
        if !intent
            .path
            .matches_original_lifecycle(intent.session.authorized_peer_lifecycle())
        {
            return Err("original_peer_lifecycle_changed");
        }
        peers
            .commit_deferred_direct_ingress(
                peer,
                &intent.path,
                udp,
                &intent.read,
                deadline,
                intent.received,
                timeline,
                &format!("counter={:?} bytes={}", intent.counter, intent.frame_bytes),
            )
            .ok_or("original_direct_commit_not_proven")?;
        drop(guard);
        Ok(())
    }
    async fn wait_for_deferred_direct_session(
        &self,
        peers: &PeerManager,
        peer: &str,
        generation: u64,
        instance: u64,
        deadline: Instant,
    ) -> std::result::Result<OwnedEmitGuard, &'static str> {
        let mut remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err("original_evidence_expired");
        }
        tokio::time::timeout(remaining, async {
            loop {
                if peers.current_network_generation_sync() != generation {
                    return Err("original_generation_changed");
                }
                match self
                    .acquire_current_session_evidence_guard_outcome(peer, Some(instance))
                    .await
                {
                    CurrentSessionEvidenceGuardOutcome::Current(guard) => return Ok(guard),
                    CurrentSessionEvidenceGuardOutcome::Stale => {
                        return Err("original_session_replaced")
                    }
                    CurrentSessionEvidenceGuardOutcome::Contended => {}
                }
                remaining = deadline.saturating_duration_since(Instant::now());
                if remaining.is_zero() {
                    return Err("original_evidence_expired");
                }
                tokio::time::sleep(remaining.min(Duration::from_millis(1))).await;
            }
        })
        .await
        .map_err(|_| "original_evidence_expired")?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;

    #[tokio::test(start_paused = true)]
    async fn deferred_direct_worker_reacquires_each_actual_contention_source() {
        let peers = PeerManager::new(
            Config::generate_default("http://127.0.0.1:1", "deferred-test").unwrap(),
        );
        for sessions_busy in [false, true] {
            let (transport, _rx) = WireGuardTransport::new();
            let (_, session) = crate::transport::tests::establish_sessions();
            transport.add_session("remote", session).await;
            let instance = 1;
            let emit = transport.outbound_emit_lock("remote").await;
            let emit_held = if sessions_busy {
                None
            } else {
                Some(emit.lock().await)
            };
            let sessions_held = if sessions_busy {
                Some(transport.sessions.lock().await)
            } else {
                None
            };
            let wait = transport.wait_for_deferred_direct_session(
                &peers,
                "remote",
                0,
                instance,
                Instant::now() + Duration::from_millis(100),
            );
            tokio::pin!(wait);
            assert!(futures_util::poll!(&mut wait).is_pending());
            drop((emit_held, sessions_held));
            tokio::time::advance(Duration::from_millis(1)).await;
            assert!(wait.await.is_ok());
        }
    }
    #[tokio::test(start_paused = true)]
    async fn deferred_direct_worker_rejects_original_session_rollover_generation_and_expiry() {
        let (transport, _rx) = WireGuardTransport::new();
        let peers = PeerManager::new(
            Config::generate_default("http://127.0.0.1:1", "deferred-test").unwrap(),
        );
        let (_, session) = crate::transport::tests::establish_sessions();
        transport.add_session("remote", session).await;
        let instance = 1;
        let old_deadline = Instant::now();
        assert_eq!(
            transport
                .wait_for_deferred_direct_session(&peers, "remote", 0, instance, old_deadline,)
                .await
                .err(),
            Some("original_evidence_expired")
        );
        let emit = transport.outbound_emit_lock("remote").await;
        let held = emit.lock().await;
        let wait = transport.wait_for_deferred_direct_session(
            &peers,
            "remote",
            0,
            instance,
            Instant::now() + Duration::from_millis(100),
        );
        tokio::pin!(wait);
        assert!(futures_util::poll!(&mut wait).is_pending());
        drop(held);
        let (_, replacement) = crate::transport::tests::establish_sessions();
        transport.add_session("remote", replacement).await;
        tokio::time::advance(Duration::from_millis(1)).await;
        assert_eq!(wait.await.err(), Some("original_session_replaced"));
        peers
            .advance_network_generation("test_deferred_direct")
            .await;
        assert_eq!(
            transport
                .wait_for_deferred_direct_session(
                    &peers,
                    "remote",
                    0,
                    instance,
                    Instant::now() + Duration::from_millis(100),
                )
                .await
                .err(),
            Some("original_generation_changed")
        );
    }
}
