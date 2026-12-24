/// Identity of the committed candidate state from which one unlocked gather
/// started. A later gather or peer-reflexive publication must not be replaced
/// by this older result just because its gateway discovery completed last.
#[derive(Debug, Clone, Copy)]
pub(crate) struct CandidateGatherFence {
    snapshot_version: Option<u64>,
    network_generation: u64,
    transport_instance: u64,
    publication_owner: u64,
    local_addr: Option<SocketAddr>,
}

impl CandidateGatherFence {
    pub(crate) async fn capture(
        _refresh_guard: &tokio::sync::MutexGuard<'_, ()>,
        udp: &UdpTransport,
        peers: &PeerManager,
        snapshots: &Arc<RwLock<Option<CandidateSnapshotLease>>>,
    ) -> Self {
        let snapshot_version = snapshots
            .read()
            .await
            .as_ref()
            .map(|snapshot| snapshot.version);
        Self {
            snapshot_version,
            network_generation: peers.current_network_generation_sync(),
            transport_instance: udp.transport_instance_id(),
            publication_owner: udp.inbound_publication_owner(),
            local_addr: udp.local_addr().ok(),
        }
    }

    /// The caller keeps the existing refresh lock through the ensuing local
    /// profile/candidate commit, so a checked snapshot version cannot change
    /// between this comparison and that commit. Generation and publication
    /// checks also reject changes during discovery; they do not claim to make
    /// the existing later generation-advance/publication path one transaction.
    async fn stale_reason(
        &self,
        refresh_guard: &tokio::sync::MutexGuard<'_, ()>,
        udp: &UdpTransport,
        peers: &PeerManager,
        snapshots: &Arc<RwLock<Option<CandidateSnapshotLease>>>,
    ) -> Option<&'static str> {
        let current = Self::capture(refresh_guard, udp, peers, snapshots).await;
        if current.snapshot_version != self.snapshot_version {
            Some("candidate_snapshot_replaced")
        } else if current.network_generation != self.network_generation {
            Some("network_generation_changed")
        } else if current.transport_instance != self.transport_instance
            || current.publication_owner != self.publication_owner
            || current.local_addr != self.local_addr
        {
            Some("udp_transport_replaced")
        } else {
            None
        }
    }

    fn stale_reason_sync(
        &self,
        snapshot_version: Option<u64>,
        udp: &UdpTransport,
        peers: &PeerManager,
    ) -> Option<&'static str> {
        if snapshot_version != self.snapshot_version {
            Some("candidate_snapshot_replaced")
        } else if peers.current_network_generation_sync() != self.network_generation {
            Some("network_generation_changed")
        } else if !self.udp_identity_current(udp) {
            Some("udp_transport_replaced")
        } else {
            None
        }
    }

    fn udp_identity_current(&self, udp: &UdpTransport) -> bool {
        udp.transport_instance_id() == self.transport_instance
            && udp.inbound_publication_owner() == self.publication_owner
            && udp.local_addr().ok() == self.local_addr
    }
}

use crate::peer::NatProfilePublication;

type CandidateGatherSnapshotUpdate = (Vec<String>, HashMap<String, String>, Vec<String>);

#[derive(Debug)]
pub(super) struct CandidateGatherCommitOutcome {
    pub(super) nat_publication: NatProfilePublication,
    pub(super) profile_changed: bool,
    pub(super) endpoint_fence: crate::control::EndpointPublicationFence,
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn commit_candidate_gather(
    fence: &CandidateGatherFence,
    refresh_guard: &tokio::sync::MutexGuard<'_, ()>,
    udp: &UdpTransport,
    peers: &Arc<PeerManager>,
    candidate_snapshot: &Arc<RwLock<Option<CandidateSnapshotLease>>>,
    nat_profile_store: &Arc<RwLock<Option<NatProfile>>>,
    local_candidates: &Arc<RwLock<Vec<String>>>,
    local_candidate_sources: &Arc<RwLock<HashMap<String, String>>>,
    local_network_identity: &Arc<RwLock<Vec<String>>>,
    profile: NatProfile,
    snapshot_update: Option<CandidateGatherSnapshotUpdate>,
    generation_reason: Option<&str>,
) -> Option<CandidateGatherCommitOutcome> {
    let _ = refresh_guard;
    let mut snapshot_guard = candidate_snapshot.write().await;
    let mut nat_profile_guard = nat_profile_store.write().await;
    let mut local_candidates_guard = local_candidates.write().await;
    let mut local_sources_guard = local_candidate_sources.write().await;
    let mut local_identity_guard = local_network_identity.write().await;
    let snapshot_version = snapshot_guard.as_ref().map(|snapshot| snapshot.version);
    if fence
        .stale_reason_sync(snapshot_version, udp, peers)
        .is_some()
    {
        return None;
    }
    let expected_generation = fence.network_generation;
    let expected_instance = fence.transport_instance;
    let expected_owner = fence.publication_owner;
    let expected_local_addr = fence.local_addr;
    let (nat_publication, capabilities_changed) = peers
        .update_nat_profile_fenced(profile.clone(), expected_generation, || {
            udp.transport_instance_id() == expected_instance
                && udp.inbound_publication_owner() == expected_owner
                && udp.local_addr().ok() == expected_local_addr
        })
        .await?;
    let profile_changed = nat_profile_guard.as_ref() != Some(&profile);
    *nat_profile_guard = Some(profile);
    if let Some((candidates, sources, identity)) = snapshot_update {
        let version = snapshot_guard
            .as_ref()
            .map_or(1, |previous| previous.version.saturating_add(1));
        let hash = candidate_set_hash(&candidates, &sources);
        *snapshot_guard = Some(CandidateSnapshotLease {
            candidates: candidates.clone(),
            candidate_sources: sources.clone(),
            network_identity: identity.clone(),
            version,
            hash,
            initial_gather_complete: true,
            early_offer_ready: false,
            gathered_at: Instant::now(),
        });
        *local_candidates_guard = candidates;
        *local_sources_guard = sources;
        *local_identity_guard = identity;
    }
    drop(local_identity_guard);
    drop(local_sources_guard);
    drop(local_candidates_guard);
    drop(nat_profile_guard);
    drop(snapshot_guard);
    if capabilities_changed {
        peers.clear_hard_hard_sessions(None).await;
    }
    if let Some(reason) = generation_reason {
        if peers.current_network_generation_sync() == fence.network_generation {
            peers.advance_network_generation(reason).await;
        }
    }
    let endpoint_fence = crate::control::EndpointPublicationFence::new(udp, peers);
    Some(CandidateGatherCommitOutcome {
        nat_publication,
        profile_changed,
        endpoint_fence,
    })
}
