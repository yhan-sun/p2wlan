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

use crate::control::EndpointPublicationFence;
use crate::peer::{NatProfileFencedUpdate, NatProfilePublication};

type CandidateGatherSnapshotUpdate = (Vec<String>, HashMap<String, String>, Vec<String>);

const CANDIDATE_GATHER_COMMIT_LOCK_DEADLINE: Duration = Duration::from_millis(250);
const CANDIDATE_GATHER_COMMIT_LOCK_RETRY: Duration = Duration::from_millis(1);

/// Typed terminal outcomes for the candidate commit transaction.  Contention
/// happens only outside every lock; once all guards and the peer profile writer
/// are held, the state publication is synchronous and cannot time out midway.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum CandidateGatherCommitFailure {
    Stale(&'static str),
    LockContentionDeadline,
}

#[derive(Debug)]
pub(super) struct CandidateGatherCommitOutcome {
    pub(super) nat_publication: NatProfilePublication,
    pub(super) profile_changed: bool,
    pub(super) endpoint_fence: EndpointPublicationFence,
}

struct CandidateCommitGuards<'a> {
    snapshot: tokio::sync::RwLockWriteGuard<'a, Option<CandidateSnapshotLease>>,
    nat_profile: tokio::sync::RwLockWriteGuard<'a, Option<NatProfile>>,
    candidates: tokio::sync::RwLockWriteGuard<'a, Vec<String>>,
    sources: tokio::sync::RwLockWriteGuard<'a, HashMap<String, String>>,
    identity: tokio::sync::RwLockWriteGuard<'a, Vec<String>>,
}

/// Canonical candidate-commit lock order:
/// candidate_snapshot -> nat_profile_store -> local_candidates ->
/// local_candidate_sources -> local_network_identity, then (without waiting)
/// PeerManager::local_nat_profile.  Every acquisition is nonblocking and all
/// guards are dropped before any retry sleep or post-commit await.
fn try_acquire_candidate_commit_guards<'a>(
    candidate_snapshot: &'a Arc<RwLock<Option<CandidateSnapshotLease>>>,
    nat_profile_store: &'a Arc<RwLock<Option<NatProfile>>>,
    local_candidates: &'a Arc<RwLock<Vec<String>>>,
    local_candidate_sources: &'a Arc<RwLock<HashMap<String, String>>>,
    local_network_identity: &'a Arc<RwLock<Vec<String>>>,
) -> Option<CandidateCommitGuards<'a>> {
    let snapshot = candidate_snapshot.try_write().ok()?;
    let nat_profile = nat_profile_store.try_write().ok()?;
    let candidates = local_candidates.try_write().ok()?;
    let sources = local_candidate_sources.try_write().ok()?;
    let identity = local_network_identity.try_write().ok()?;
    Some(CandidateCommitGuards {
        snapshot,
        nat_profile,
        candidates,
        sources,
        identity,
    })
}

async fn wait_for_commit_lock_retry(
    deadline: tokio::time::Instant,
) -> std::result::Result<(), CandidateGatherCommitFailure> {
    if tokio::time::Instant::now() >= deadline {
        return Err(CandidateGatherCommitFailure::LockContentionDeadline);
    }
    tokio::time::sleep(CANDIDATE_GATHER_COMMIT_LOCK_RETRY).await;
    if tokio::time::Instant::now() >= deadline {
        return Err(CandidateGatherCommitFailure::LockContentionDeadline);
    }
    Ok(())
}

/// Commit one gathered report as a bounded, atomic, nonblocking-lock
/// transaction.  The candidate snapshot/nat-profile/mirror guards and the
/// peer profile writer are all acquired with `try_write`; no guard is held
/// across an await while acquiring another lock.  All authoritative writes are
/// synchronous once the final identity check passes, so a deadline/cancel can
/// only leave zero writes or a complete commit, never a partial transaction.
#[allow(clippy::too_many_arguments)]
pub(super) async fn commit_candidate_gather(
    fence: &CandidateGatherFence,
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
) -> std::result::Result<CandidateGatherCommitOutcome, CandidateGatherCommitFailure> {
    let deadline = tokio::time::Instant::now() + CANDIDATE_GATHER_COMMIT_LOCK_DEADLINE;
    loop {
        let Some(mut guards) = try_acquire_candidate_commit_guards(
            candidate_snapshot,
            nat_profile_store,
            local_candidates,
            local_candidate_sources,
            local_network_identity,
        ) else {
            wait_for_commit_lock_retry(deadline).await?;
            continue;
        };
        let snapshot_version = guards.snapshot.as_ref().map(|snapshot| snapshot.version);
        if let Some(reason) = fence.stale_reason_sync(snapshot_version, udp, peers) {
            return Err(CandidateGatherCommitFailure::Stale(reason));
        }
        let expected_generation = fence.network_generation;
        let expected_instance = fence.transport_instance;
        let expected_owner = fence.publication_owner;
        let expected_local_addr = fence.local_addr;
        match peers.try_update_nat_profile_fenced(profile.clone(), expected_generation, || {
            udp.transport_instance_id() == expected_instance
                && udp.inbound_publication_owner() == expected_owner
                && udp.local_addr().ok() == expected_local_addr
        }) {
            NatProfileFencedUpdate::Busy => {
                drop(guards);
                wait_for_commit_lock_retry(deadline).await?;
                continue;
            }
            NatProfileFencedUpdate::Stale => {
                return Err(CandidateGatherCommitFailure::Stale(
                    "nat_profile_publication_changed",
                ));
            }
            NatProfileFencedUpdate::Applied {
                publication,
                capabilities_changed,
            } => {
                let profile_changed = guards.nat_profile.as_ref() != Some(&profile);
                *guards.nat_profile = Some(profile);
                if let Some((candidates, sources, identity)) = snapshot_update {
                    let version = guards
                        .snapshot
                        .as_ref()
                        .map_or(1, |previous| previous.version.saturating_add(1));
                    let hash = candidate_set_hash(&candidates, &sources);
                    *guards.snapshot = Some(CandidateSnapshotLease {
                        candidates: candidates.clone(),
                        candidate_sources: sources.clone(),
                        network_identity: identity.clone(),
                        version,
                        hash,
                        initial_gather_complete: true,
                        early_offer_ready: false,
                        gathered_at: Instant::now(),
                    });
                    *guards.candidates = candidates;
                    *guards.sources = sources;
                    *guards.identity = identity;
                }
                let committed_snapshot_version = guards.snapshot.as_ref().map(|s| s.version);
                drop(guards);
                // No candidate/profile/mirror guard is held from here on.
                if capabilities_changed {
                    peers
                        .clear_hard_hard_sessions_before_profile_generation(publication.generation)
                        .await;
                }
                let advanced_generation = if let Some(reason) = generation_reason {
                    peers
                        .advance_network_generation_if_current(fence.network_generation, reason)
                        .await
                } else {
                    None
                };
                let effective_generation = advanced_generation.unwrap_or(fence.network_generation);
                let endpoint_fence = EndpointPublicationFence::from_identity_with_snapshot(
                    udp,
                    peers,
                    fence.publication_owner,
                    effective_generation,
                    candidate_snapshot,
                    committed_snapshot_version,
                );
                return Ok(CandidateGatherCommitOutcome {
                    nat_publication: publication,
                    profile_changed,
                    endpoint_fence,
                });
            }
        }
    }
}
