//! Generation-safe path-state reducer.
//!
//! The legacy `ConnectionState` remains a compatibility projection for the
//! public status API.  This module is the authority for the active business
//! path and for Direct/Relay progress.  It deliberately models those domains
//! with enums instead of another collection of independently mutable flags.

mod direct;

use super::{ConnectionState, NetworkPath, PeerSessionGeneration};
use std::collections::VecDeque;
use std::net::SocketAddr;
use std::time::{Duration, Instant};

pub(crate) const DIRECT_FIRST_WINDOW: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct DirectFirstWindow {
    deadline: Instant,
    released: bool,
}

/// Minimum quiet time before opt-in adaptive startup releases a queued packet.
pub(crate) const ADAPTIVE_DIRECT_GRACE: Duration = Duration::from_millis(750);

const MAX_ACCEPTED_HEALTH_OBSERVATIONS: usize = 64;

/// The three independent generations that fence every path event.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct PathEpoch {
    pub(crate) network_generation: u64,
    pub(crate) peer_session_generation: PeerSessionGeneration,
    pub(crate) remote_candidate_epoch: u64,
}

impl PathEpoch {
    pub(crate) const fn new(
        network_generation: u64,
        peer_session_generation: PeerSessionGeneration,
        remote_candidate_epoch: u64,
    ) -> Self {
        Self {
            network_generation,
            peer_session_generation,
            remote_candidate_epoch,
        }
    }

    pub(crate) const fn unbound(network_generation: u64, remote_candidate_epoch: u64) -> Self {
        Self::new(
            network_generation,
            PeerSessionGeneration::UNBOUND,
            remote_candidate_epoch,
        )
    }
}

/// Endpoint evidence carried by a Direct validation identity.
///
/// The request target and the authenticated ACK source are deliberately
/// distinct. A NAT may allocate a peer-reflexive port after the request was
/// sent, so encrypted/authenticated ACK evidence can legitimately commit an
/// observed endpoint that differs from the original target.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum DirectEndpointEvidence {
    RequestPending,
    AuthenticatedAck {
        observed_endpoint: SocketAddr,
        independently_verified: bool,
    },
    Compatibility {
        selected_endpoint: Option<SocketAddr>,
    },
}

/// Process-local identity of an encrypted Direct validation transaction.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct DirectValidationIdentity {
    pub(crate) epoch: PathEpoch,
    pub(crate) owner_token: Option<u64>,
    pub(crate) request_id: Option<u16>,
    request_endpoint: Option<SocketAddr>,
    endpoint_evidence: DirectEndpointEvidence,
}

impl DirectValidationIdentity {
    pub(crate) const fn owned(
        epoch: PathEpoch,
        owner_token: u64,
        request_id: Option<u16>,
        endpoint: Option<SocketAddr>,
    ) -> Self {
        Self {
            epoch,
            owner_token: Some(owner_token),
            request_id,
            request_endpoint: endpoint,
            endpoint_evidence: DirectEndpointEvidence::RequestPending,
        }
    }

    /// Build commit evidence only after the encrypted ACK expectation has
    /// authenticated `observed_endpoint` for this exact request identity.
    pub(crate) const fn authenticated_ack(
        epoch: PathEpoch,
        owner_token: u64,
        request_id: u16,
        request_endpoint: Option<SocketAddr>,
        observed_endpoint: SocketAddr,
    ) -> Self {
        Self {
            epoch,
            owner_token: Some(owner_token),
            request_id: Some(request_id),
            request_endpoint,
            endpoint_evidence: DirectEndpointEvidence::AuthenticatedAck {
                observed_endpoint,
                independently_verified: false,
            },
        }
    }

    pub(crate) fn with_verified_return(mut self, independently_verified: bool) -> Self {
        if let DirectEndpointEvidence::AuthenticatedAck {
            independently_verified: confirmed,
            ..
        } = &mut self.endpoint_evidence
        {
            *confirmed = independently_verified && self.request_endpoint.is_some();
        }
        self
    }

    fn alternate_return_matches(self) -> bool {
        let (
            Some(target),
            DirectEndpointEvidence::AuthenticatedAck {
                observed_endpoint,
                independently_verified,
            },
        ) = (self.request_endpoint(), self.endpoint_evidence)
        else {
            return false;
        };
        target == observed_endpoint
            || (independently_verified && target.ip() == observed_endpoint.ip())
    }

    pub(crate) const fn compatibility(epoch: PathEpoch, endpoint: Option<SocketAddr>) -> Self {
        Self {
            epoch,
            owner_token: None,
            request_id: None,
            request_endpoint: endpoint,
            endpoint_evidence: DirectEndpointEvidence::Compatibility {
                selected_endpoint: endpoint,
            },
        }
    }

    pub(crate) const fn request_endpoint(self) -> Option<SocketAddr> {
        self.request_endpoint
    }

    pub(crate) const fn commit_endpoint(self) -> Option<SocketAddr> {
        match self.endpoint_evidence {
            DirectEndpointEvidence::RequestPending => None,
            DirectEndpointEvidence::AuthenticatedAck {
                observed_endpoint, ..
            } => Some(observed_endpoint),
            DirectEndpointEvidence::Compatibility { selected_endpoint } => selected_endpoint,
        }
    }

    fn can_start_validation(self) -> bool {
        matches!(
            self.endpoint_evidence,
            DirectEndpointEvidence::RequestPending
        )
    }

    fn can_commit(self) -> bool {
        matches!(
            (self.owner_token, self.endpoint_evidence),
            (Some(_), DirectEndpointEvidence::AuthenticatedAck { .. })
                | (None, DirectEndpointEvidence::Compatibility { .. })
        )
    }

    fn with_epoch(self, epoch: PathEpoch) -> Self {
        Self { epoch, ..self }
    }

    fn same_owner(self, other: Self) -> bool {
        match (self.owner_token, other.owner_token) {
            (Some(current), Some(incoming)) => current == incoming,
            // Compatibility confirmations have no daemon-owned worker.  They
            // remain available to old internal callers but can never match an
            // owned validation lease by accident.
            (None, None) => true,
            _ => false,
        }
    }

    fn same_validation_request(self, other: Self) -> bool {
        self.epoch == other.epoch
            && self.owner_token == other.owner_token
            && self.request_id == other.request_id
            && self.request_endpoint == other.request_endpoint
    }
}

/// A Relay connection can be unknown only for compatibility callers.  Real
/// relay runtime traffic always carries a process-local incarnation ID.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RelayConnectionIncarnation {
    Known(u64),
    CompatibilityUnknown,
}

impl From<Option<u64>> for RelayConnectionIncarnation {
    fn from(value: Option<u64>) -> Self {
        value.map_or(Self::CompatibilityUnknown, Self::Known)
    }
}

/// Exact identity of one local Relay transport publication.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RelayConnectionIdentity {
    pub(crate) epoch: PathEpoch,
    pub(crate) endpoint: String,
    pub(crate) incarnation: RelayConnectionIncarnation,
}

/// A business packet is an observation in one concrete direction.  Keeping
/// the direction in the typed event lets a send followed by a receive execute
/// two distinct side effects even though the first observation already made
/// Relay the usable path; replaying either direction remains a duplicate.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RelayBusinessObservation {
    Sent,
    Received,
}

/// Identity of one periodic Relay health sample.  The token is allocated at
/// the relay writer boundary and echoed by the ACK, so retries of the same
/// encrypted observation retain this identity while a later sample gets a
/// distinct one.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct RelayHealthObservationIdentity {
    pub(crate) owner_token: u64,
    pub(crate) request_id: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum PathEventReceipt {
    PeerOnline(PathEpoch),
    NetworkGenerationAdvanced {
        epoch: PathEpoch,
        retained: PathRetention,
    },
    RelayPeerConfirmed(RelayConnectionIdentity),
    RelayBusiness {
        relay: RelayConnectionIdentity,
        observation: RelayBusinessObservation,
    },
    DirectCommitted(DirectValidationIdentity),
}

impl PathEventReceipt {
    fn epoch(&self) -> PathEpoch {
        match self {
            Self::PeerOnline(epoch) | Self::NetworkGenerationAdvanced { epoch, .. } => *epoch,
            Self::RelayPeerConfirmed(relay) | Self::RelayBusiness { relay, .. } => relay.epoch,
            Self::DirectCommitted(validation) => validation.epoch,
        }
    }

    fn is_relay(&self) -> bool {
        matches!(
            self,
            Self::RelayPeerConfirmed(_) | Self::RelayBusiness { .. }
        )
    }

    fn remains_current(&self, state: &PathState) -> bool {
        if state.epoch != Some(self.epoch()) {
            return false;
        }
        match self {
            Self::PeerOnline(_) | Self::NetworkGenerationAdvanced { .. } => true,
            Self::RelayPeerConfirmed(receipt) => state
                .relay
                .confirmed_identity()
                .is_some_and(|current| current.same_transport(receipt)),
            Self::RelayBusiness { relay, .. } => {
                matches!(&state.relay, RelayPathState::Usable(current) if current.same_transport(relay))
            }
            Self::DirectCommitted(receipt) => {
                matches!(state.direct, DirectPathState::Committed(current) if current == *receipt)
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum PathObservationIdentity {
    RelayHealth {
        relay: RelayConnectionIdentity,
        observation: RelayHealthObservationIdentity,
    },
}

impl RelayConnectionIdentity {
    pub(crate) fn new(
        epoch: PathEpoch,
        endpoint: impl Into<String>,
        connection_id: Option<u64>,
    ) -> Self {
        Self {
            epoch,
            endpoint: endpoint.into(),
            incarnation: connection_id.into(),
        }
    }

    fn with_epoch(&self, epoch: PathEpoch) -> Self {
        Self {
            epoch,
            endpoint: self.endpoint.clone(),
            incarnation: self.incarnation,
        }
    }

    pub(crate) fn same_transport(&self, other: &Self) -> bool {
        self.endpoint == other.endpoint && self.incarnation == other.incarnation
    }

    fn rejects_ready_replacement(&self, incoming: &Self) -> bool {
        match (self.incarnation, incoming.incarnation) {
            (
                RelayConnectionIncarnation::Known(current),
                RelayConnectionIncarnation::Known(replacement),
            ) => {
                replacement < current
                    || (replacement == current && self.endpoint != incoming.endpoint)
            }
            (
                RelayConnectionIncarnation::Known(_),
                RelayConnectionIncarnation::CompatibilityUnknown,
            ) => true,
            (
                RelayConnectionIncarnation::CompatibilityUnknown,
                RelayConnectionIncarnation::Known(_)
                | RelayConnectionIncarnation::CompatibilityUnknown,
            ) => false,
        }
    }
}

/// Monotonic retry identity used to order one Direct probing/retry cycle.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct DirectAttemptNumber(pub(crate) u64);

/// Which already-proven paths survive a local generation advance.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PathRetention {
    None,
    Direct,
    Relay,
    DirectAndRelay,
}

impl PathRetention {
    fn keeps_direct(self) -> bool {
        matches!(self, Self::Direct | Self::DirectAndRelay)
    }

    fn keeps_relay(self) -> bool {
        matches!(self, Self::Relay | Self::DirectAndRelay)
    }
}

/// Whether a remote candidate refresh preserves the exact encrypted Direct
/// transport or represents a real handover.
#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum DirectCandidateContinuity {
    RetainCommitted,
    Invalidate,
}

/// Typed input to the reducer.  Every asynchronous path result carries all
/// three epoch domains; Direct and Relay results additionally carry their
/// concrete validation/transport identity.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum PathEvent {
    /// Local policy admission at a new online peer lifecycle. Replays cannot
    /// extend the deadline; candidate refreshes do not create another window.
    DirectFirstStarted {
        epoch: PathEpoch,
        now: Instant,
    },
    /// Driven by the existing outbound scheduler; carries no remote clock.
    DirectFirstDeadline {
        epoch: PathEpoch,
        now: Instant,
    },
    /// Only submitted by the real plaintext queue with a live relay writer.
    QueuedRelayRequested {
        epoch: PathEpoch,
        now: Instant,
        last_direct_progress: Option<Instant>,
    },
    /// An encrypted-confirmed Direct path is ready for a business send,
    /// including the negotiated MTU budget. This is not a delivery receipt.
    DirectFirstSatisfied {
        validation: DirectValidationIdentity,
    },
    PeerOnline {
        epoch: PathEpoch,
    },
    PeerLeft {
        epoch: PathEpoch,
    },
    IdentityReset,
    NetworkGenerationAdvanced {
        epoch: PathEpoch,
        retained: PathRetention,
    },
    RemoteCandidateEpochAdvanced {
        epoch: PathEpoch,
        direct: DirectCandidateContinuity,
    },
    RelayTransportReady {
        relay: RelayConnectionIdentity,
    },
    RelayPeerConfirmed {
        relay: RelayConnectionIdentity,
    },
    RelayBusinessUsable {
        relay: RelayConnectionIdentity,
        observation: RelayBusinessObservation,
    },
    RelayHealthObserved {
        relay: RelayConnectionIdentity,
        observation: RelayHealthObservationIdentity,
    },
    RelayTransportLost {
        relay: RelayConnectionIdentity,
    },
    RelayPathFailed {
        relay: RelayConnectionIdentity,
    },
    DirectProbeStarted {
        epoch: PathEpoch,
        attempt: DirectAttemptNumber,
    },
    DirectValidationStarted {
        validation: DirectValidationIdentity,
    },
    DirectAlternateValidationStarted {
        current: DirectValidationIdentity,
        validation: DirectValidationIdentity,
    },
    DirectCommitted {
        validation: DirectValidationIdentity,
    },
    DirectProbeFailed {
        epoch: PathEpoch,
    },
    DirectPathFailed {
        epoch: PathEpoch,
    },
    DirectAttemptCancelled {
        epoch: PathEpoch,
        owner_token: Option<u64>,
    },
    DirectRetryScheduled {
        epoch: PathEpoch,
        attempt: DirectAttemptNumber,
    },
    /// Compatibility seam for existing synchronous state callers.  New path
    /// decisions use the specific events above.
    CompatibilityStateRequested {
        epoch: PathEpoch,
        state: ConnectionState,
        direct_endpoint: Option<SocketAddr>,
        relay_endpoint: Option<String>,
        relay_connection_id: Option<u64>,
    },
}

impl PathEvent {
    pub(crate) fn epoch(&self) -> Option<PathEpoch> {
        match self {
            Self::DirectFirstStarted { epoch, .. }
            | Self::DirectFirstDeadline { epoch, .. }
            | Self::QueuedRelayRequested { epoch, .. }
            | Self::PeerOnline { epoch }
            | Self::PeerLeft { epoch }
            | Self::NetworkGenerationAdvanced { epoch, .. }
            | Self::RemoteCandidateEpochAdvanced { epoch, .. }
            | Self::DirectProbeStarted { epoch, .. }
            | Self::DirectProbeFailed { epoch }
            | Self::DirectPathFailed { epoch }
            | Self::DirectAttemptCancelled { epoch, .. }
            | Self::DirectRetryScheduled { epoch, .. }
            | Self::CompatibilityStateRequested { epoch, .. } => Some(*epoch),
            Self::RelayTransportReady { relay }
            | Self::RelayPeerConfirmed { relay }
            | Self::RelayBusinessUsable { relay, .. }
            | Self::RelayHealthObserved { relay, .. }
            | Self::RelayTransportLost { relay }
            | Self::RelayPathFailed { relay } => Some(relay.epoch),
            Self::DirectFirstSatisfied { validation }
            | Self::DirectAlternateValidationStarted { validation, .. }
            | Self::DirectValidationStarted { validation }
            | Self::DirectCommitted { validation } => Some(validation.epoch),
            Self::IdentityReset => None,
        }
    }

    fn idempotency_receipt(&self) -> Option<PathEventReceipt> {
        match self {
            Self::PeerOnline { epoch } => Some(PathEventReceipt::PeerOnline(*epoch)),
            Self::NetworkGenerationAdvanced { epoch, retained } => {
                Some(PathEventReceipt::NetworkGenerationAdvanced {
                    epoch: *epoch,
                    retained: *retained,
                })
            }
            Self::RelayPeerConfirmed { relay } => {
                Some(PathEventReceipt::RelayPeerConfirmed(relay.clone()))
            }
            Self::RelayBusinessUsable { relay, observation } => {
                Some(PathEventReceipt::RelayBusiness {
                    relay: relay.clone(),
                    observation: *observation,
                })
            }
            Self::DirectCommitted { validation } => {
                Some(PathEventReceipt::DirectCommitted(*validation))
            }
            _ => None,
        }
    }

    fn observation_identity(&self) -> Option<PathObservationIdentity> {
        match self {
            Self::RelayHealthObserved { relay, observation } => {
                Some(PathObservationIdentity::RelayHealth {
                    relay: relay.clone(),
                    observation: *observation,
                })
            }
            _ => None,
        }
    }
}

/// There is exactly one active business path.  `Unavailable` is a real state,
/// not the accidental combination of several false flags.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum ActiveBusinessPath {
    Unavailable,
    Relay(RelayConnectionIdentity),
    Direct(DirectValidationIdentity),
}

impl ActiveBusinessPath {
    pub(crate) fn network_path(&self) -> Option<NetworkPath> {
        match self {
            Self::Unavailable => None,
            Self::Relay(_) => Some(NetworkPath::Relay),
            Self::Direct(_) => Some(NetworkPath::Direct),
        }
    }
}

/// Relay's delivery proof is stronger at every successive variant.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum RelayPathState {
    Unavailable,
    Ready(RelayConnectionIdentity),
    Confirmed(RelayConnectionIdentity),
    Usable(RelayConnectionIdentity),
}

impl RelayPathState {
    fn identity(&self) -> Option<&RelayConnectionIdentity> {
        match self {
            Self::Unavailable => None,
            Self::Ready(identity) | Self::Confirmed(identity) | Self::Usable(identity) => {
                Some(identity)
            }
        }
    }

    fn confirmed_identity(&self) -> Option<&RelayConnectionIdentity> {
        match self {
            Self::Confirmed(identity) | Self::Usable(identity) => Some(identity),
            Self::Unavailable | Self::Ready(_) => None,
        }
    }

    fn with_epoch(&self, epoch: PathEpoch) -> Self {
        match self {
            Self::Unavailable => Self::Unavailable,
            Self::Ready(identity) => Self::Ready(identity.with_epoch(epoch)),
            Self::Confirmed(identity) => Self::Confirmed(identity.with_epoch(epoch)),
            Self::Usable(identity) => Self::Usable(identity.with_epoch(epoch)),
        }
    }
}

/// Direct discovery and validation are explicit even while Relay remains the
/// active business path in the background.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum DirectPathState {
    Idle,
    Probing {
        epoch: PathEpoch,
        attempt: DirectAttemptNumber,
    },
    Validating(DirectValidationIdentity),
    Committed(DirectValidationIdentity),
}

impl DirectPathState {
    fn with_epoch_if_committed(&self, epoch: PathEpoch) -> Self {
        match self {
            Self::Committed(identity) => Self::Committed(identity.with_epoch(epoch)),
            Self::Idle | Self::Probing { .. } | Self::Validating(_) => Self::Idle,
        }
    }
}

/// Degradation and recovery are first-class state, not log-only side effects.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum PathRecoveryState {
    Stable,
    Degraded {
        epoch: PathEpoch,
        from: NetworkPath,
        fallback: Option<NetworkPath>,
    },
    Recovering {
        epoch: PathEpoch,
        target: NetworkPath,
        attempt: DirectAttemptNumber,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PeerPathLifecycle {
    Unbound,
    Online,
    Offline,
}

/// Complete typed state.  `compatibility_state` is a projection maintained in
/// the same commit as the authoritative fields; it is never reduced on its
/// own by production path decisions.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PathState {
    direct_first: Option<DirectFirstWindow>,
    alternate: Option<(DirectValidationIdentity, DirectValidationIdentity)>,
    pub(crate) lifecycle: PeerPathLifecycle,
    pub(crate) epoch: Option<PathEpoch>,
    pub(crate) active: ActiveBusinessPath,
    pub(crate) relay: RelayPathState,
    pub(crate) direct: DirectPathState,
    pub(crate) recovery: PathRecoveryState,
    pub(crate) compatibility_state: ConnectionState,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PathTransitionDecision {
    Applied,
    AcceptedObservation,
    Duplicate,
    RejectedNetworkGeneration,
    RejectedPeerSessionGeneration,
    RejectedRemoteCandidateEpoch,
    RejectedPeerOffline,
    RejectedDirectValidationIdentity,
    RejectedRelayConnectionIdentity,
    RejectedRevision,
    RejectedIllegalTransition,
}

impl PathTransitionDecision {
    pub(crate) fn accepted(self) -> bool {
        matches!(
            self,
            Self::Applied | Self::AcceptedObservation | Self::Duplicate
        )
    }

    pub(crate) fn applies_side_effects(self) -> bool {
        matches!(self, Self::Applied | Self::AcceptedObservation)
    }
}

/// Minimal typed side-effect interface reserved for observability and future
/// DPLPMTUD consumers.  It does not change any wire format.
#[allow(dead_code)]
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum PathAction {
    ActivePath {
        previous: Option<NetworkPath>,
        current: Option<NetworkPath>,
    },
    CompatibilityState {
        previous: ConnectionState,
        current: ConnectionState,
    },
    RelayState,
    DirectState,
    RecoveryState,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PathTransition {
    base_revision: u64,
    decision: PathTransitionDecision,
    next: PathState,
    actions: Vec<PathAction>,
    receipt: Option<PathEventReceipt>,
    observation: Option<PathObservationIdentity>,
    clear_relay_receipts: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PathStateMachineSnapshot {
    pub(crate) state: PathState,
    pub(crate) revision: u64,
    pub(crate) rejected_transitions: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PathTransitionOutcome {
    pub(crate) decision: PathTransitionDecision,
    pub(crate) previous: PathState,
    pub(crate) snapshot: PathStateMachineSnapshot,
    pub(crate) actions: Vec<PathAction>,
}

impl PathTransitionOutcome {
    pub(crate) fn accepted(&self) -> bool {
        self.decision.accepted()
    }

    pub(crate) fn applies_side_effects(&self) -> bool {
        self.decision.applies_side_effects()
    }
}

#[derive(Debug, Clone)]
pub(crate) struct PathStateMachine {
    state: PathState,
    revision: u64,
    rejected_transitions: u64,
    accepted_event_receipts: Vec<PathEventReceipt>,
    accepted_observations: VecDeque<PathObservationIdentity>,
}

impl PathStateMachine {
    pub(crate) fn new(initial_state: ConnectionState) -> Self {
        Self {
            state: PathState {
                direct_first: None,
                alternate: None,
                lifecycle: PeerPathLifecycle::Unbound,
                epoch: None,
                active: ActiveBusinessPath::Unavailable,
                relay: RelayPathState::Unavailable,
                direct: DirectPathState::Idle,
                recovery: PathRecoveryState::Stable,
                compatibility_state: initial_state,
            },
            revision: 0,
            rejected_transitions: 0,
            accepted_event_receipts: Vec::new(),
            accepted_observations: VecDeque::new(),
        }
    }

    pub(crate) fn snapshot(&self) -> PathStateMachineSnapshot {
        PathStateMachineSnapshot {
            state: self.state.clone(),
            revision: self.revision,
            rejected_transitions: self.rejected_transitions,
        }
    }

    pub(crate) fn current_epoch(&self) -> Option<PathEpoch> {
        self.state.epoch
    }

    pub(crate) fn active_path(&self) -> Option<NetworkPath> {
        self.state.active.network_path()
    }

    pub(crate) fn alternate_validation_owner(&self) -> Option<u64> {
        self.state
            .alternate
            .and_then(|(_, pending)| pending.owner_token)
    }

    pub(crate) fn matches_alternate_ack(&self, validation: DirectValidationIdentity) -> bool {
        self.state
            .alternate
            .is_some_and(|(_, pending)| pending.same_validation_request(validation))
    }

    /// Borrow the original active validation without cloning diagnostic state.
    pub(crate) fn active_direct_validation(&self) -> Option<DirectValidationIdentity> {
        if self.state.lifecycle != PeerPathLifecycle::Online {
            return None;
        }
        match self.state.active {
            ActiveBusinessPath::Direct(identity) if self.state.epoch == Some(identity.epoch) => {
                Some(identity)
            }
            _ => None,
        }
    }

    pub(crate) fn direct_first_configured(&self) -> bool {
        self.state.direct_first.is_some()
    }

    pub(crate) fn direct_first_pending(&self) -> bool {
        self.state
            .direct_first
            .is_some_and(|window| !window.released)
    }

    pub(crate) fn direct_first_deadline_due(&self, now: Instant) -> bool {
        self.state
            .direct_first
            .is_some_and(|window| !window.released && now >= window.deadline)
    }

    pub(crate) fn direct_first_deadline(&self) -> Option<Instant> {
        self.state
            .direct_first
            .filter(|window| !window.released)
            .map(|window| window.deadline)
    }

    /// Pure reducer: no compatibility mirror or transport side effect is
    /// touched until `PeerConnection::commit_path_transition` accepts it.
    pub(crate) fn reduce(&self, event: PathEvent) -> PathTransition {
        let previous = &self.state;
        let mut next = previous.clone();
        let receipt = event.idempotency_receipt();
        let observation = event.observation_identity();
        let clear_relay_receipts = matches!(&event, PathEvent::RelayPathFailed { .. });

        let result: Result<(), PathTransitionDecision> = (|| match event {
            PathEvent::DirectFirstStarted { epoch, now } => {
                self.validate_exact_epoch(epoch)?;
                if next.direct_first.is_none() {
                    next.direct_first = Some(DirectFirstWindow {
                        deadline: now + DIRECT_FIRST_WINDOW,
                        released: !matches!(next.active, ActiveBusinessPath::Unavailable),
                    });
                }
                Ok(())
            }
            PathEvent::DirectFirstDeadline { epoch, now } => {
                self.validate_exact_epoch(epoch)?;
                if self.direct_first_deadline_due(now) {
                    if let Some(window) = next.direct_first.as_mut() {
                        window.released = true;
                    }
                    if !matches!(next.active, ActiveBusinessPath::Direct(_)) {
                        if let Some(relay) = next.relay.confirmed_identity().cloned() {
                            next.active = ActiveBusinessPath::Relay(relay);
                            next.compatibility_state = ConnectionState::Relay;
                        }
                    }
                }
                Ok(())
            }
            PathEvent::QueuedRelayRequested {
                epoch,
                now,
                last_direct_progress,
            } => {
                self.validate_exact_epoch(epoch)?;
                if let (Some(window), Some(relay)) =
                    (next.direct_first.as_mut(), next.relay.confirmed_identity())
                {
                    let started = window.deadline - DIRECT_FIRST_WINDOW;
                    let last = last_direct_progress.unwrap_or(started).max(started);
                    if !window.released
                        && now.saturating_duration_since(last) >= ADAPTIVE_DIRECT_GRACE
                        && !matches!(
                            next.direct,
                            DirectPathState::Validating(_) | DirectPathState::Committed(_)
                        )
                    {
                        window.released = true;
                        next.active = ActiveBusinessPath::Relay(relay.clone());
                        next.compatibility_state = ConnectionState::Relay;
                    }
                }
                Ok(())
            }
            PathEvent::DirectFirstSatisfied { validation } => {
                self.validate_exact_epoch(validation.epoch)?;
                if self.state.active != ActiveBusinessPath::Direct(validation)
                    || self.state.direct != DirectPathState::Committed(validation)
                {
                    return Err(PathTransitionDecision::RejectedDirectValidationIdentity);
                }
                if let Some(window) = next.direct_first.as_mut() {
                    window.released = true;
                }
                Ok(())
            }
            PathEvent::IdentityReset => {
                next = Self::unbound_state();
                Ok(())
            }
            PathEvent::PeerOnline { epoch } => self.reduce_peer_online(&mut next, epoch),
            PathEvent::PeerLeft { epoch } => {
                if self.state.lifecycle == PeerPathLifecycle::Unbound {
                    next.epoch = Some(epoch);
                } else if self.state.lifecycle == PeerPathLifecycle::Offline {
                    if self.state.epoch != Some(epoch) {
                        return Err(PathTransitionDecision::RejectedPeerSessionGeneration);
                    }
                } else {
                    let current = self.online_epoch()?;
                    if epoch.peer_session_generation < current.peer_session_generation {
                        return Err(PathTransitionDecision::RejectedPeerSessionGeneration);
                    }
                    if epoch.peer_session_generation == current.peer_session_generation {
                        self.validate_epoch_values(current, epoch)?;
                    } else {
                        next.epoch = Some(epoch);
                    }
                }
                next.lifecycle = PeerPathLifecycle::Offline;
                next.active = ActiveBusinessPath::Unavailable;
                next.relay = RelayPathState::Unavailable;
                next.direct = DirectPathState::Idle;
                next.recovery = PathRecoveryState::Stable;
                next.compatibility_state = ConnectionState::Closed;
                Ok(())
            }
            PathEvent::NetworkGenerationAdvanced { epoch, retained } => {
                self.reduce_network_advance(&mut next, epoch, retained)
            }
            PathEvent::RemoteCandidateEpochAdvanced { epoch, direct } => {
                self.reduce_remote_candidate_advance(&mut next, epoch, direct)
            }
            PathEvent::RelayTransportReady { relay } => {
                self.validate_exact_epoch(relay.epoch)?;
                self.reduce_relay_ready(&mut next, relay)
            }
            PathEvent::RelayPeerConfirmed { relay } => {
                self.validate_exact_epoch(relay.epoch)?;
                self.reduce_relay_confirmed(&mut next, relay)
            }
            PathEvent::RelayBusinessUsable { relay, .. } => {
                self.validate_exact_epoch(relay.epoch)?;
                self.reduce_relay_usable(&mut next, relay)
            }
            PathEvent::RelayHealthObserved { relay, .. } => {
                self.validate_exact_epoch(relay.epoch)?;
                self.reduce_relay_health_observed(&relay)
            }
            PathEvent::RelayTransportLost { relay } => {
                self.validate_bound_epoch(relay.epoch)?;
                self.reduce_relay_lost(&mut next, relay)
            }
            PathEvent::RelayPathFailed { relay } => {
                self.validate_exact_epoch(relay.epoch)?;
                self.reduce_relay_path_failed(&mut next, relay)
            }
            PathEvent::DirectProbeStarted { epoch, attempt }
            | PathEvent::DirectRetryScheduled { epoch, attempt } => {
                self.validate_exact_epoch(epoch)?;
                self.reduce_direct_probe_started(&mut next, epoch, attempt);
                Ok(())
            }
            PathEvent::DirectAlternateValidationStarted {
                current,
                validation,
            } => {
                self.validate_exact_epoch(validation.epoch)?;
                self.start_alternate_validation(&mut next, current, validation)
            }
            PathEvent::DirectValidationStarted { validation } => {
                self.validate_exact_epoch(validation.epoch)?;
                self.reduce_direct_validation_started(&mut next, validation)
            }
            PathEvent::DirectCommitted { validation } => {
                self.validate_exact_epoch(validation.epoch)?;
                self.reduce_direct_committed(&mut next, validation)
            }
            PathEvent::DirectProbeFailed { epoch } => {
                self.validate_exact_epoch(epoch)?;
                self.reduce_direct_probe_failed(&mut next, epoch);
                Ok(())
            }
            PathEvent::DirectPathFailed { epoch } => {
                self.validate_exact_epoch(epoch)?;
                self.reduce_direct_path_failed(&mut next, epoch);
                Ok(())
            }
            PathEvent::DirectAttemptCancelled { epoch, owner_token } => {
                self.validate_exact_epoch(epoch)?;
                self.reduce_direct_cancelled(&mut next, epoch, owner_token)
            }
            PathEvent::CompatibilityStateRequested {
                epoch,
                state,
                direct_endpoint,
                relay_endpoint,
                relay_connection_id,
            } => self.reduce_compatibility_state(
                &mut next,
                epoch,
                state,
                direct_endpoint,
                relay_endpoint,
                relay_connection_id,
            ),
        })();

        if let Err(decision) = result {
            return PathTransition {
                base_revision: self.revision,
                decision,
                next: previous.clone(),
                actions: Vec::new(),
                receipt: None,
                observation: None,
                clear_relay_receipts: false,
            };
        }
        if next.alternate.is_some_and(|(original, _)| {
            next.active != ActiveBusinessPath::Direct(original)
                || next.direct != DirectPathState::Committed(original)
                || next.epoch != Some(original.epoch)
        }) {
            next.alternate = None;
        }
        if !Self::state_is_valid(&next) {
            return PathTransition {
                base_revision: self.revision,
                decision: PathTransitionDecision::RejectedIllegalTransition,
                next: previous.clone(),
                actions: Vec::new(),
                receipt: None,
                observation: None,
                clear_relay_receipts: false,
            };
        }

        if receipt
            .as_ref()
            .is_some_and(|identity| self.accepted_event_receipts.contains(identity))
            || observation
                .as_ref()
                .is_some_and(|identity| self.accepted_observations.contains(identity))
        {
            return PathTransition {
                base_revision: self.revision,
                decision: PathTransitionDecision::Duplicate,
                next: previous.clone(),
                actions: Vec::new(),
                receipt: None,
                observation: None,
                clear_relay_receipts: false,
            };
        }

        let actions = Self::actions(previous, &next);
        PathTransition {
            base_revision: self.revision,
            decision: if next == *previous {
                PathTransitionDecision::AcceptedObservation
            } else {
                PathTransitionDecision::Applied
            },
            next,
            actions,
            receipt,
            observation,
            clear_relay_receipts,
        }
    }

    pub(crate) fn commit(&mut self, transition: PathTransition) -> PathTransitionOutcome {
        let previous = self.state.clone();
        let decision =
            if transition.decision.accepted() && transition.base_revision != self.revision {
                PathTransitionDecision::RejectedRevision
            } else {
                transition.decision
            };
        let actions = if decision.accepted() {
            transition.actions.clone()
        } else {
            Vec::new()
        };
        if decision.applies_side_effects() {
            if transition.clear_relay_receipts {
                self.accepted_event_receipts
                    .retain(|receipt| !receipt.is_relay());
            }
            if decision == PathTransitionDecision::Applied {
                self.state = transition.next;
                self.accepted_event_receipts
                    .retain(|receipt| receipt.remains_current(&self.state));
            }
            if let Some(receipt) = transition.receipt {
                self.accepted_event_receipts.push(receipt);
            }
            if let Some(observation) = transition.observation {
                self.accepted_observations.push_back(observation);
                while self.accepted_observations.len() > MAX_ACCEPTED_HEALTH_OBSERVATIONS {
                    self.accepted_observations.pop_front();
                }
            }
            self.revision = self.revision.wrapping_add(1);
        } else if !decision.accepted() {
            self.rejected_transitions = self.rejected_transitions.wrapping_add(1);
        }
        PathTransitionOutcome {
            decision,
            previous,
            snapshot: self.snapshot(),
            actions,
        }
    }

    fn unbound_state() -> PathState {
        PathState {
            direct_first: None,
            alternate: None,
            lifecycle: PeerPathLifecycle::Unbound,
            epoch: None,
            active: ActiveBusinessPath::Unavailable,
            relay: RelayPathState::Unavailable,
            direct: DirectPathState::Idle,
            recovery: PathRecoveryState::Stable,
            compatibility_state: ConnectionState::Idle,
        }
    }

    fn reduce_peer_online(
        &self,
        next: &mut PathState,
        epoch: PathEpoch,
    ) -> Result<(), PathTransitionDecision> {
        if let Some(current) = self.state.epoch {
            if epoch.peer_session_generation < current.peer_session_generation {
                return Err(PathTransitionDecision::RejectedPeerSessionGeneration);
            }
            if epoch.peer_session_generation == current.peer_session_generation {
                if self.state.lifecycle == PeerPathLifecycle::Offline {
                    return Err(PathTransitionDecision::RejectedPeerOffline);
                }
                if epoch.network_generation != current.network_generation {
                    return Err(PathTransitionDecision::RejectedNetworkGeneration);
                }
                if epoch.remote_candidate_epoch != current.remote_candidate_epoch {
                    return Err(PathTransitionDecision::RejectedRemoteCandidateEpoch);
                }
                return Ok(());
            }
        }
        *next = PathState {
            direct_first: None,
            alternate: None,
            lifecycle: PeerPathLifecycle::Online,
            epoch: Some(epoch),
            active: ActiveBusinessPath::Unavailable,
            relay: RelayPathState::Unavailable,
            direct: DirectPathState::Idle,
            recovery: PathRecoveryState::Stable,
            compatibility_state: ConnectionState::Idle,
        };
        Ok(())
    }

    fn reduce_network_advance(
        &self,
        next: &mut PathState,
        epoch: PathEpoch,
        retained: PathRetention,
    ) -> Result<(), PathTransitionDecision> {
        let current = self.online_epoch()?;
        if epoch.peer_session_generation != current.peer_session_generation {
            return Err(PathTransitionDecision::RejectedPeerSessionGeneration);
        }
        if epoch.network_generation < current.network_generation {
            return Err(PathTransitionDecision::RejectedNetworkGeneration);
        }
        if epoch.remote_candidate_epoch != current.remote_candidate_epoch {
            return Err(PathTransitionDecision::RejectedRemoteCandidateEpoch);
        }
        if epoch.network_generation == current.network_generation {
            return Ok(());
        }

        let previous_active = self.state.active.network_path();
        // Preserve the original admission deadline across epoch changes.
        // DirectCommitted can precede its managed business MTU budget;
        // only DirectFirstSatisfied (or the deadline) releases startup.
        next.epoch = Some(epoch);
        next.relay = if retained.keeps_relay() {
            self.state.relay.with_epoch(epoch)
        } else {
            RelayPathState::Unavailable
        };
        next.direct = if retained.keeps_direct() {
            self.state.direct.with_epoch_if_committed(epoch)
        } else {
            DirectPathState::Idle
        };
        next.active = match (&self.state.active, &next.direct, &next.relay) {
            (ActiveBusinessPath::Direct(_), DirectPathState::Committed(identity), _) => {
                ActiveBusinessPath::Direct(*identity)
            }
            (ActiveBusinessPath::Direct(_), _, relay) => relay
                .confirmed_identity()
                .cloned()
                .map_or(ActiveBusinessPath::Unavailable, ActiveBusinessPath::Relay),
            (ActiveBusinessPath::Relay(_), _, relay) => relay
                .confirmed_identity()
                .cloned()
                .map_or(ActiveBusinessPath::Unavailable, ActiveBusinessPath::Relay),
            _ => ActiveBusinessPath::Unavailable,
        };
        if self.direct_first_pending() && matches!(next.active, ActiveBusinessPath::Relay(_)) {
            next.active = ActiveBusinessPath::Unavailable;
        }
        Self::set_projection_after_epoch_change(next, previous_active, epoch);
        if previous_active == Some(NetworkPath::Direct)
            && next.active.network_path() == Some(NetworkPath::Relay)
        {
            next.recovery = PathRecoveryState::Degraded {
                epoch,
                from: NetworkPath::Direct,
                fallback: Some(NetworkPath::Relay),
            };
        }
        Ok(())
    }

    fn reduce_remote_candidate_advance(
        &self,
        next: &mut PathState,
        epoch: PathEpoch,
        continuity: DirectCandidateContinuity,
    ) -> Result<(), PathTransitionDecision> {
        let current = self.online_epoch()?;
        if epoch.peer_session_generation != current.peer_session_generation {
            return Err(PathTransitionDecision::RejectedPeerSessionGeneration);
        }
        if epoch.network_generation != current.network_generation {
            return Err(PathTransitionDecision::RejectedNetworkGeneration);
        }
        if epoch.remote_candidate_epoch < current.remote_candidate_epoch {
            return Err(PathTransitionDecision::RejectedRemoteCandidateEpoch);
        }
        if epoch.remote_candidate_epoch == current.remote_candidate_epoch {
            return Ok(());
        }

        let previous_active = self.state.active.network_path();
        // Preserve the original admission deadline across epoch changes.
        // DirectCommitted can precede its managed business MTU budget;
        // only DirectFirstSatisfied (or the deadline) releases startup.
        next.epoch = Some(epoch);
        // Relay delivery is not invalidated by a candidate refresh, but its
        // state stamp is rebased so future old-candidate events fail closed.
        next.relay = self.state.relay.with_epoch(epoch);
        next.direct = match continuity {
            DirectCandidateContinuity::RetainCommitted => {
                self.state.direct.with_epoch_if_committed(epoch)
            }
            DirectCandidateContinuity::Invalidate => DirectPathState::Idle,
        };
        next.active = match (&self.state.active, &next.direct) {
            (ActiveBusinessPath::Direct(_), DirectPathState::Committed(identity)) => {
                ActiveBusinessPath::Direct(*identity)
            }
            (ActiveBusinessPath::Direct(_), _) => next
                .relay
                .confirmed_identity()
                .cloned()
                .map_or(ActiveBusinessPath::Unavailable, ActiveBusinessPath::Relay),
            (ActiveBusinessPath::Relay(_), _) => next
                .relay
                .confirmed_identity()
                .cloned()
                .map_or(ActiveBusinessPath::Unavailable, ActiveBusinessPath::Relay),
            (ActiveBusinessPath::Unavailable, _) => ActiveBusinessPath::Unavailable,
        };
        if self.direct_first_pending() && matches!(next.active, ActiveBusinessPath::Relay(_)) {
            next.active = ActiveBusinessPath::Unavailable;
        }
        Self::set_projection_after_epoch_change(next, previous_active, epoch);
        Ok(())
    }

    fn reduce_relay_ready(
        &self,
        next: &mut PathState,
        relay: RelayConnectionIdentity,
    ) -> Result<(), PathTransitionDecision> {
        if let Some(current) = self.state.relay.identity() {
            if current.rejects_ready_replacement(&relay) {
                return Err(PathTransitionDecision::RejectedRelayConnectionIdentity);
            }
            if current.same_transport(&relay)
                && matches!(
                    self.state.relay,
                    RelayPathState::Confirmed(_) | RelayPathState::Usable(_)
                )
            {
                return Ok(());
            }
        }
        let replaced_active_relay = matches!(
            &self.state.active,
            ActiveBusinessPath::Relay(active) if !active.same_transport(&relay)
        );
        next.relay = RelayPathState::Ready(relay);
        if replaced_active_relay {
            next.active = ActiveBusinessPath::Unavailable;
            let epoch = next
                .epoch
                .expect("validated online events always have an epoch");
            next.recovery = PathRecoveryState::Degraded {
                epoch,
                from: NetworkPath::Relay,
                fallback: None,
            };
            next.compatibility_state = ConnectionState::FallbackToRelay;
        }
        Ok(())
    }

    fn reduce_relay_confirmed(
        &self,
        next: &mut PathState,
        relay: RelayConnectionIdentity,
    ) -> Result<(), PathTransitionDecision> {
        if let Some(current) = self.state.relay.identity() {
            if !current.same_transport(&relay) {
                return Err(PathTransitionDecision::RejectedRelayConnectionIdentity);
            }
        }
        next.relay = match &self.state.relay {
            RelayPathState::Usable(current) if current.same_transport(&relay) => {
                RelayPathState::Usable(relay.clone())
            }
            _ => RelayPathState::Confirmed(relay.clone()),
        };
        if !matches!(next.active, ActiveBusinessPath::Direct(_)) && !self.direct_first_pending() {
            next.active = ActiveBusinessPath::Relay(relay);
            next.compatibility_state = ConnectionState::Relay;
            if !matches!(
                next.direct,
                DirectPathState::Probing { .. } | DirectPathState::Validating(_)
            ) {
                next.recovery = PathRecoveryState::Stable;
            }
        }
        Ok(())
    }

    fn reduce_relay_usable(
        &self,
        next: &mut PathState,
        relay: RelayConnectionIdentity,
    ) -> Result<(), PathTransitionDecision> {
        let Some(current) = self.state.relay.confirmed_identity() else {
            return Err(PathTransitionDecision::RejectedIllegalTransition);
        };
        if !current.same_transport(&relay) {
            return Err(PathTransitionDecision::RejectedRelayConnectionIdentity);
        }
        next.relay = RelayPathState::Usable(relay.clone());
        if !matches!(next.active, ActiveBusinessPath::Direct(_)) && !self.direct_first_pending() {
            next.active = ActiveBusinessPath::Relay(relay);
            next.compatibility_state = ConnectionState::Relay;
        }
        Ok(())
    }

    fn reduce_relay_health_observed(
        &self,
        relay: &RelayConnectionIdentity,
    ) -> Result<(), PathTransitionDecision> {
        let Some(current) = self.state.relay.confirmed_identity() else {
            return Err(PathTransitionDecision::RejectedIllegalTransition);
        };
        if !current.same_transport(relay) {
            return Err(PathTransitionDecision::RejectedRelayConnectionIdentity);
        }
        Ok(())
    }

    fn reduce_relay_lost(
        &self,
        next: &mut PathState,
        relay: RelayConnectionIdentity,
    ) -> Result<(), PathTransitionDecision> {
        let Some(current) = self.state.relay.identity() else {
            return Ok(());
        };
        if !current.same_transport(&relay) {
            return Err(PathTransitionDecision::RejectedRelayConnectionIdentity);
        }
        next.relay = RelayPathState::Unavailable;
        if matches!(
            &self.state.active,
            ActiveBusinessPath::Relay(active) if active.same_transport(&relay)
        ) {
            next.active = ActiveBusinessPath::Unavailable;
            next.recovery = PathRecoveryState::Degraded {
                epoch: relay.epoch,
                from: NetworkPath::Relay,
                fallback: None,
            };
            next.compatibility_state = ConnectionState::FallbackToRelay;
        }
        Ok(())
    }

    fn reduce_relay_path_failed(
        &self,
        next: &mut PathState,
        relay: RelayConnectionIdentity,
    ) -> Result<(), PathTransitionDecision> {
        let Some(current) = self.state.relay.confirmed_identity() else {
            return Ok(());
        };
        if !current.same_transport(&relay) {
            return Err(PathTransitionDecision::RejectedRelayConnectionIdentity);
        }
        if matches!(
            &self.state.active,
            ActiveBusinessPath::Relay(active) if active.same_transport(&relay)
        ) {
            next.active = ActiveBusinessPath::Unavailable;
            next.recovery = PathRecoveryState::Degraded {
                epoch: relay.epoch,
                from: NetworkPath::Relay,
                fallback: None,
            };
            next.compatibility_state = ConnectionState::FallbackToRelay;
        }
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    fn reduce_compatibility_state(
        &self,
        next: &mut PathState,
        epoch: PathEpoch,
        state: ConnectionState,
        direct_endpoint: Option<SocketAddr>,
        relay_endpoint: Option<String>,
        relay_connection_id: Option<u64>,
    ) -> Result<(), PathTransitionDecision> {
        if self.state.lifecycle == PeerPathLifecycle::Unbound {
            next.lifecycle = PeerPathLifecycle::Online;
            next.epoch = Some(epoch);
        } else {
            self.validate_exact_epoch(epoch)?;
        }
        match state {
            ConnectionState::Direct => {
                let validation = DirectValidationIdentity::compatibility(epoch, direct_endpoint);
                next.direct = DirectPathState::Committed(validation);
                next.active = ActiveBusinessPath::Direct(validation);
                next.recovery = PathRecoveryState::Stable;
            }
            ConnectionState::Relay => {
                let relay = RelayConnectionIdentity::new(
                    epoch,
                    relay_endpoint.unwrap_or_else(|| "compatibility-relay".to_string()),
                    relay_connection_id,
                );
                next.relay = RelayPathState::Confirmed(relay.clone());
                next.direct = DirectPathState::Idle;
                next.active = ActiveBusinessPath::Relay(relay);
                next.recovery = PathRecoveryState::Stable;
            }
            ConnectionState::HolePunching => {
                next.active = ActiveBusinessPath::Unavailable;
                next.direct = DirectPathState::Probing {
                    epoch,
                    attempt: DirectAttemptNumber(0),
                };
                next.recovery = PathRecoveryState::Recovering {
                    epoch,
                    target: NetworkPath::Direct,
                    attempt: DirectAttemptNumber(0),
                };
            }
            ConnectionState::FallbackToRelay => {
                let from = next.active.network_path().unwrap_or(NetworkPath::Direct);
                next.active = ActiveBusinessPath::Unavailable;
                next.direct = DirectPathState::Idle;
                next.recovery = PathRecoveryState::Degraded {
                    epoch,
                    from,
                    fallback: None,
                };
            }
            ConnectionState::Closed => {
                next.lifecycle = PeerPathLifecycle::Offline;
                next.active = ActiveBusinessPath::Unavailable;
                next.relay = RelayPathState::Unavailable;
                next.direct = DirectPathState::Idle;
                next.recovery = PathRecoveryState::Stable;
            }
            ConnectionState::Idle | ConnectionState::Connecting | ConnectionState::Failed => {
                next.active = ActiveBusinessPath::Unavailable;
                next.direct = DirectPathState::Idle;
                next.recovery = PathRecoveryState::Stable;
            }
        }
        if state == ConnectionState::Relay && self.direct_first_pending() {
            next.active = ActiveBusinessPath::Unavailable;
            next.compatibility_state = ConnectionState::Connecting;
        } else {
            next.compatibility_state = state;
        }
        Ok(())
    }

    fn validate_exact_epoch(&self, incoming: PathEpoch) -> Result<(), PathTransitionDecision> {
        let current = self.online_epoch()?;
        self.validate_epoch_values(current, incoming)
    }

    fn validate_bound_epoch(&self, incoming: PathEpoch) -> Result<(), PathTransitionDecision> {
        let current = self
            .state
            .epoch
            .ok_or(PathTransitionDecision::RejectedIllegalTransition)?;
        self.validate_epoch_values(current, incoming)
    }

    fn validate_epoch_values(
        &self,
        current: PathEpoch,
        incoming: PathEpoch,
    ) -> Result<(), PathTransitionDecision> {
        if incoming.peer_session_generation != current.peer_session_generation {
            return Err(PathTransitionDecision::RejectedPeerSessionGeneration);
        }
        if incoming.network_generation != current.network_generation {
            return Err(PathTransitionDecision::RejectedNetworkGeneration);
        }
        if incoming.remote_candidate_epoch != current.remote_candidate_epoch {
            return Err(PathTransitionDecision::RejectedRemoteCandidateEpoch);
        }
        Ok(())
    }

    fn online_epoch(&self) -> Result<PathEpoch, PathTransitionDecision> {
        if self.state.lifecycle != PeerPathLifecycle::Online {
            return Err(PathTransitionDecision::RejectedPeerOffline);
        }
        self.state
            .epoch
            .ok_or(PathTransitionDecision::RejectedIllegalTransition)
    }

    fn set_projection_after_epoch_change(
        next: &mut PathState,
        previous_active: Option<NetworkPath>,
        epoch: PathEpoch,
    ) {
        // An epoch change retires any in-flight Direct probe or validation.
        // In particular, Relay can remain active while its old Direct
        // recovery stamp still names the previous candidate epoch; carrying
        // that stamp forward makes the entire handover fail validation and
        // strands the cancelled validation owner in Validating.
        next.recovery = PathRecoveryState::Stable;
        next.compatibility_state = match next.active.network_path() {
            Some(NetworkPath::Direct | NetworkPath::TcpDirect) => ConnectionState::Direct,
            Some(NetworkPath::Relay) => ConnectionState::Relay,
            None => {
                if let Some(from) = previous_active {
                    next.recovery = PathRecoveryState::Degraded {
                        epoch,
                        from,
                        fallback: None,
                    };
                    ConnectionState::FallbackToRelay
                } else {
                    // Generation publication alone never changed the legacy
                    // user-visible state. Preserve Idle/Connecting/
                    // HolePunching here; explicit probe events own recovery.
                    next.recovery = PathRecoveryState::Stable;
                    next.compatibility_state
                }
            }
        };
    }

    fn state_is_valid(state: &PathState) -> bool {
        // Standby readiness is never first-business permission. Keep this
        // invariant in the authoritative reducer, not just its selector.
        if state.direct_first.is_some_and(|window| !window.released)
            && matches!(state.active, ActiveBusinessPath::Relay(_))
        {
            return false;
        }
        if state.lifecycle == PeerPathLifecycle::Unbound {
            return state.epoch.is_none()
                && matches!(state.active, ActiveBusinessPath::Unavailable)
                && matches!(state.relay, RelayPathState::Unavailable)
                && matches!(state.direct, DirectPathState::Idle);
        }
        if state.lifecycle == PeerPathLifecycle::Offline {
            return matches!(state.active, ActiveBusinessPath::Unavailable)
                && matches!(state.relay, RelayPathState::Unavailable)
                && matches!(state.direct, DirectPathState::Idle)
                && matches!(state.recovery, PathRecoveryState::Stable)
                && state.compatibility_state == ConnectionState::Closed;
        }
        let Some(epoch) = state.epoch else {
            return false;
        };
        if state
            .relay
            .identity()
            .is_some_and(|identity| identity.epoch != epoch)
        {
            return false;
        }
        let direct_epoch = match state.direct {
            DirectPathState::Idle => None,
            DirectPathState::Probing { epoch, .. } => Some(epoch),
            DirectPathState::Validating(identity) | DirectPathState::Committed(identity) => {
                Some(identity.epoch)
            }
        };
        if direct_epoch.is_some_and(|direct_epoch| direct_epoch != epoch) {
            return false;
        }
        let recovery_epoch = match state.recovery {
            PathRecoveryState::Stable => None,
            PathRecoveryState::Degraded { epoch, .. }
            | PathRecoveryState::Recovering { epoch, .. } => Some(epoch),
        };
        if recovery_epoch.is_some_and(|recovery_epoch| recovery_epoch != epoch) {
            return false;
        }
        match &state.active {
            ActiveBusinessPath::Unavailable => !matches!(
                state.compatibility_state,
                ConnectionState::Direct | ConnectionState::Relay
            ),
            ActiveBusinessPath::Direct(active) => {
                state.compatibility_state == ConnectionState::Direct
                    && matches!(
                        state.direct,
                        DirectPathState::Committed(identity) if identity == *active
                    )
            }
            ActiveBusinessPath::Relay(active) => {
                state.compatibility_state == ConnectionState::Relay
                    && state
                        .relay
                        .confirmed_identity()
                        .is_some_and(|identity| identity == active)
            }
        }
    }

    fn actions(previous: &PathState, next: &PathState) -> Vec<PathAction> {
        let mut actions = Vec::new();
        let previous_active = previous.active.network_path();
        let next_active = next.active.network_path();
        if previous_active != next_active {
            actions.push(PathAction::ActivePath {
                previous: previous_active,
                current: next_active,
            });
        }
        if previous.compatibility_state != next.compatibility_state {
            actions.push(PathAction::CompatibilityState {
                previous: previous.compatibility_state,
                current: next.compatibility_state,
            });
        }
        if previous.relay != next.relay {
            actions.push(PathAction::RelayState);
        }
        if previous.direct != next.direct {
            actions.push(PathAction::DirectState);
        }
        if previous.recovery != next.recovery {
            actions.push(PathAction::RecoveryState);
        }
        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn epoch(network: u64, session: u64, candidate: u64) -> PathEpoch {
        PathEpoch::new(network, PeerSessionGeneration::for_test(session), candidate)
    }

    fn commit(machine: &mut PathStateMachine, event: PathEvent) -> PathTransitionOutcome {
        let transition = machine.reduce(event);
        machine.commit(transition)
    }

    fn online_machine(epoch: PathEpoch) -> PathStateMachine {
        let mut machine = PathStateMachine::new(ConnectionState::Idle);
        assert!(commit(&mut machine, PathEvent::PeerOnline { epoch }).accepted());
        machine
    }

    fn relay(epoch: PathEpoch, endpoint: &str, id: u64) -> RelayConnectionIdentity {
        RelayConnectionIdentity::new(epoch, endpoint, Some(id))
    }

    fn validation(epoch: PathEpoch, owner: u64, request: u16) -> DirectValidationIdentity {
        DirectValidationIdentity::owned(
            epoch,
            owner,
            Some(request),
            Some("198.51.100.7:4000".parse().unwrap()),
        )
    }

    fn authenticated_ack(
        validation: DirectValidationIdentity,
        observed_endpoint: SocketAddr,
    ) -> DirectValidationIdentity {
        DirectValidationIdentity::authenticated_ack(
            validation.epoch,
            validation.owner_token.unwrap(),
            validation.request_id.unwrap(),
            validation.request_endpoint(),
            observed_endpoint,
        )
    }

    fn matching_ack(validation: DirectValidationIdentity) -> DirectValidationIdentity {
        authenticated_ack(validation, validation.request_endpoint().unwrap())
    }

    fn commit_direct(
        machine: &mut PathStateMachine,
        validation: DirectValidationIdentity,
    ) -> PathTransitionOutcome {
        assert!(commit(machine, PathEvent::DirectValidationStarted { validation },).accepted());
        commit(
            machine,
            PathEvent::DirectCommitted {
                validation: matching_ack(validation),
            },
        )
    }

    #[test]
    fn alternate_direct_ack_requires_original_commit_owner_request_and_endpoint() {
        let epoch = epoch(7, 11, 13);
        let mut machine = online_machine(epoch);
        let original = validation(epoch, 10, 17);
        assert!(commit_direct(&mut machine, original).accepted());
        let active = matching_ack(original);
        let moved = "198.51.100.7:4001".parse().unwrap();
        let pending = DirectValidationIdentity::owned(epoch, 12, Some(21), Some(moved));
        let start = PathEvent::DirectAlternateValidationStarted {
            current: active,
            validation: pending,
        };
        let ack = PathEvent::DirectCommitted {
            validation: matching_ack(pending),
        };
        assert!(!commit(&mut machine, ack.clone()).accepted());
        assert!(commit(&mut machine, start.clone()).accepted());
        assert_eq!(machine.active_direct_validation(), Some(active));
        let other = validation(epoch, 14, 21);
        for wrong in [
            matching_ack(other),
            authenticated_ack(pending, active.commit_endpoint().unwrap()),
        ] {
            assert!(!commit(
                &mut machine,
                PathEvent::DirectCommitted { validation: wrong }
            )
            .accepted());
            assert_eq!(machine.active_direct_validation(), Some(active));
        }
        assert!(commit(
            &mut machine,
            PathEvent::DirectAttemptCancelled {
                epoch,
                owner_token: pending.owner_token
            }
        )
        .accepted());
        assert!(!commit(&mut machine, ack.clone()).accepted());
        assert_eq!(machine.active_direct_validation(), Some(active));
        assert!(commit(&mut machine, start).accepted());
        assert!(commit(&mut machine, ack).accepted());
        assert_eq!(
            machine.active_direct_validation(),
            Some(matching_ack(pending))
        );
        assert!(!commit(
            &mut machine,
            PathEvent::DirectCommitted { validation: active }
        )
        .accepted());
    }

    #[test]
    fn alternate_direct_drift_requires_an_independently_verified_port_on_the_same_ip() {
        let epoch = epoch(3, 4, 5);
        let original = validation(epoch, 2, 3);
        let target = "198.51.100.7:5001".parse().unwrap();
        let next = DirectValidationIdentity::owned(epoch, 4, Some(8), Some(target));
        for (source, verified, expected) in [
            ("198.51.100.7:5002", false, false),
            ("198.51.100.8:5002", true, false),
            ("198.51.100.7:5002", true, true),
        ] {
            let mut machine = online_machine(epoch);
            assert!(commit_direct(&mut machine, original).accepted());
            assert!(commit(
                &mut machine,
                PathEvent::DirectAlternateValidationStarted {
                    current: matching_ack(original),
                    validation: next
                }
            )
            .accepted());
            let ack =
                authenticated_ack(next, source.parse().unwrap()).with_verified_return(verified);
            assert_eq!(
                commit(&mut machine, PathEvent::DirectCommitted { validation: ack }).accepted(),
                expected
            );
            assert_eq!(
                machine.active_direct_validation(),
                Some(if expected {
                    ack
                } else {
                    matching_ack(original)
                })
            );
        }
    }

    #[test]
    fn old_alternate_ack_cannot_restore_direct_after_failure_or_peer_departure() {
        let epoch = epoch(1, 5, 8);
        let original = validation(epoch, 9, 2);
        let pending = DirectValidationIdentity::owned(
            epoch,
            10,
            Some(3),
            Some("198.51.100.7:4001".parse().unwrap()),
        );
        for event in [
            PathEvent::DirectPathFailed { epoch },
            PathEvent::PeerLeft { epoch },
        ] {
            let mut machine = online_machine(epoch);
            assert!(commit_direct(&mut machine, original).accepted());
            assert!(commit(
                &mut machine,
                PathEvent::DirectAlternateValidationStarted {
                    current: matching_ack(original),
                    validation: pending,
                }
            )
            .accepted());
            assert!(commit(&mut machine, event).accepted());
            assert!(!commit(
                &mut machine,
                PathEvent::DirectCommitted {
                    validation: matching_ack(pending)
                }
            )
            .accepted());
        }
    }

    #[test]
    fn stale_direct_ack_late_is_rejected_by_each_generation_domain_table() {
        let current = epoch(7, 11, 13);
        let cases = [
            (
                epoch(6, 11, 13),
                PathTransitionDecision::RejectedNetworkGeneration,
            ),
            (
                epoch(7, 10, 13),
                PathTransitionDecision::RejectedPeerSessionGeneration,
            ),
            (
                epoch(7, 11, 12),
                PathTransitionDecision::RejectedRemoteCandidateEpoch,
            ),
        ];
        for (stale, expected) in cases {
            let mut machine = online_machine(current);
            let confirmed_relay = relay(current, "relay.test:443", 41);
            commit(
                &mut machine,
                PathEvent::RelayPeerConfirmed {
                    relay: confirmed_relay,
                },
            );
            let outcome = commit(
                &mut machine,
                PathEvent::DirectCommitted {
                    validation: matching_ack(validation(stale, 1, 2)),
                },
            );
            assert_eq!(outcome.decision, expected);
            assert_eq!(
                outcome.snapshot.state.active.network_path(),
                Some(NetworkPath::Relay)
            );
        }

        let mut machine = online_machine(current);
        let current_validation = validation(current, 22, 3);
        commit(
            &mut machine,
            PathEvent::DirectValidationStarted {
                validation: current_validation,
            },
        );
        let stale_owner = commit(
            &mut machine,
            PathEvent::DirectCommitted {
                validation: matching_ack(validation(current, 21, 2)),
            },
        );
        assert_eq!(
            stale_owner.decision,
            PathTransitionDecision::RejectedDirectValidationIdentity
        );
        let stale_request = commit(
            &mut machine,
            PathEvent::DirectCommitted {
                validation: matching_ack(validation(current, 22, 2)),
            },
        );
        assert_eq!(
            stale_request.decision,
            PathTransitionDecision::RejectedDirectValidationIdentity
        );
        assert!(commit(
            &mut machine,
            PathEvent::DirectCommitted {
                validation: matching_ack(current_validation),
            },
        )
        .accepted());
        assert_eq!(
            commit(
                &mut machine,
                PathEvent::DirectCommitted {
                    validation: matching_ack(validation(current, 21, 2)),
                },
            )
            .decision,
            PathTransitionDecision::RejectedDirectValidationIdentity
        );
        assert_eq!(
            commit(
                &mut machine,
                PathEvent::DirectValidationStarted {
                    validation: validation(current, 23, 4),
                },
            )
            .decision,
            PathTransitionDecision::RejectedDirectValidationIdentity
        );
    }

    #[test]
    fn authenticated_direct_ack_endpoint_drift_commits_exact_request_identity() {
        let current = epoch(7, 11, 13);
        let request_endpoint: SocketAddr = "127.0.0.1:46004".parse().unwrap();
        let observed_endpoint: SocketAddr = "127.0.0.1:46005".parse().unwrap();
        let request =
            DirectValidationIdentity::owned(current, 22, Some(0x4401), Some(request_endpoint));
        let ack = authenticated_ack(request, observed_endpoint);
        let mut machine = online_machine(current);

        assert_eq!(
            commit(
                &mut machine,
                PathEvent::DirectCommitted {
                    validation: request,
                },
            )
            .decision,
            PathTransitionDecision::RejectedDirectValidationIdentity,
            "a pending request is not authenticated commit evidence"
        );
        assert!(commit(
            &mut machine,
            PathEvent::DirectValidationStarted {
                validation: request,
            },
        )
        .accepted());
        let committed = commit(&mut machine, PathEvent::DirectCommitted { validation: ack });
        assert!(committed.accepted());
        assert!(matches!(
            committed.snapshot.state.active,
            ActiveBusinessPath::Direct(identity)
                if identity.request_endpoint() == Some(request_endpoint)
                    && identity.commit_endpoint() == Some(observed_endpoint)
        ));

        let duplicate = commit(&mut machine, PathEvent::DirectCommitted { validation: ack });
        assert_eq!(duplicate.decision, PathTransitionDecision::Duplicate);
        assert_eq!(duplicate.snapshot.revision, committed.snapshot.revision);

        let wrong_request_endpoint = DirectValidationIdentity::authenticated_ack(
            current,
            22,
            0x4401,
            Some("127.0.0.1:46006".parse().unwrap()),
            observed_endpoint,
        );
        assert_eq!(
            commit(
                &mut machine,
                PathEvent::DirectCommitted {
                    validation: wrong_request_endpoint,
                },
            )
            .decision,
            PathTransitionDecision::RejectedDirectValidationIdentity
        );
    }

    #[test]
    fn stale_relay_ack_late_cannot_replace_current_relay() {
        let current = epoch(3, 5, 8);
        let mut machine = online_machine(current);
        let live = relay(current, "relay.test:443", 102);
        commit(
            &mut machine,
            PathEvent::RelayTransportReady {
                relay: live.clone(),
            },
        );
        let stale = relay(epoch(3, 4, 8), "relay.test:443", 101);
        let outcome = commit(&mut machine, PathEvent::RelayPeerConfirmed { relay: stale });
        assert_eq!(
            outcome.decision,
            PathTransitionDecision::RejectedPeerSessionGeneration
        );
        assert!(matches!(
            outcome.snapshot.state.relay,
            RelayPathState::Ready(_)
        ));
    }

    #[test]
    fn network_generation_switch_rejects_old_completion() {
        let first = epoch(1, 1, 2);
        let second = epoch(2, 1, 2);
        let mut machine = online_machine(first);
        let mixed_epoch = commit(
            &mut machine,
            PathEvent::NetworkGenerationAdvanced {
                epoch: epoch(2, 1, 1),
                retained: PathRetention::None,
            },
        );
        assert_eq!(
            mixed_epoch.decision,
            PathTransitionDecision::RejectedRemoteCandidateEpoch
        );
        commit(
            &mut machine,
            PathEvent::NetworkGenerationAdvanced {
                epoch: second,
                retained: PathRetention::None,
            },
        );
        let outcome = commit(
            &mut machine,
            PathEvent::DirectCommitted {
                validation: matching_ack(validation(first, 9, 1)),
            },
        );
        assert_eq!(
            outcome.decision,
            PathTransitionDecision::RejectedNetworkGeneration
        );
    }

    #[test]
    fn candidate_refresh_wins_over_concurrent_old_direct_commit() {
        let old = epoch(4, 2, 10);
        let refreshed = epoch(4, 2, 11);
        let mut machine = online_machine(old);
        let in_flight = validation(old, 7, 3);
        assert!(commit(
            &mut machine,
            PathEvent::DirectValidationStarted {
                validation: in_flight,
            },
        )
        .accepted());
        commit(
            &mut machine,
            PathEvent::RemoteCandidateEpochAdvanced {
                epoch: refreshed,
                direct: DirectCandidateContinuity::Invalidate,
            },
        );
        let outcome = commit(
            &mut machine,
            PathEvent::DirectCommitted {
                validation: matching_ack(in_flight),
            },
        );
        assert_eq!(
            outcome.decision,
            PathTransitionDecision::RejectedRemoteCandidateEpoch
        );
        assert_eq!(outcome.snapshot.state.active.network_path(), None);
    }

    include!("tests/path_state_machine_regression.rs");

    #[test]
    fn candidate_refresh_retains_an_established_encrypted_direct_path_when_proven() {
        let before = epoch(4, 2, 10);
        let after = epoch(5, 2, 10);
        let mut machine = online_machine(before);
        commit_direct(&mut machine, validation(before, 8, 4));

        let retained = commit(
            &mut machine,
            PathEvent::NetworkGenerationAdvanced {
                epoch: after,
                retained: PathRetention::Direct,
            },
        );
        assert_eq!(
            retained.snapshot.state.active.network_path(),
            Some(NetworkPath::Direct)
        );
        assert!(matches!(
            retained.snapshot.state.direct,
            DirectPathState::Committed(identity) if identity.epoch == after
        ));
    }

    #[test]
    fn network_generation_relay_only_retention_falls_back_from_direct_to_relay() {
        let before = epoch(4, 2, 10);
        let after = epoch(5, 2, 10);
        let mut machine = online_machine(before);
        let confirmed_relay = relay(before, "relay.test:443", 51);
        assert!(commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed {
                relay: confirmed_relay,
            },
        )
        .accepted());
        commit_direct(&mut machine, validation(before, 8, 4));

        let retained = commit(
            &mut machine,
            PathEvent::NetworkGenerationAdvanced {
                epoch: after,
                retained: PathRetention::Relay,
            },
        );

        assert_eq!(retained.decision, PathTransitionDecision::Applied);
        assert!(matches!(
            retained.snapshot.state.active,
            ActiveBusinessPath::Relay(ref identity) if identity.epoch == after
        ));
        assert!(matches!(
            retained.snapshot.state.relay,
            RelayPathState::Confirmed(ref identity) if identity.epoch == after
        ));
        assert!(matches!(
            retained.snapshot.state.direct,
            DirectPathState::Idle
        ));
        assert_eq!(
            retained.snapshot.state.recovery,
            PathRecoveryState::Degraded {
                epoch: after,
                from: NetworkPath::Direct,
                fallback: Some(NetworkPath::Relay),
            }
        );
        assert_eq!(
            retained.snapshot.state.compatibility_state,
            ConnectionState::Relay
        );
    }

    #[test]
    fn compatibility_direct_confirmation_can_replace_endpoint_without_weakening_owned_identity() {
        let current = epoch(4, 2, 10);
        let mut machine = online_machine(current);
        let first = DirectValidationIdentity::compatibility(
            current,
            Some("198.51.100.7:4000".parse().unwrap()),
        );
        let replacement = DirectValidationIdentity::compatibility(
            current,
            Some("192.168.31.20:51820".parse().unwrap()),
        );
        assert!(commit(
            &mut machine,
            PathEvent::DirectCommitted { validation: first },
        )
        .accepted());
        let replaced = commit(
            &mut machine,
            PathEvent::DirectCommitted {
                validation: replacement,
            },
        );
        assert!(replaced.accepted());
        assert!(matches!(
            replaced.snapshot.state.active,
            ActiveBusinessPath::Direct(identity) if identity == replacement
        ));
    }

    #[test]
    fn direct_and_relay_simultaneous_success_always_leave_one_direct_active_path() {
        let current = epoch(9, 3, 4);
        for direct_first in [false, true] {
            let mut machine = online_machine(current);
            let relay = relay(current, "relay.test:443", 71);
            let direct = validation(current, 88, 5);
            let direct_ack = matching_ack(direct);
            let events = if direct_first {
                vec![
                    PathEvent::DirectValidationStarted { validation: direct },
                    PathEvent::DirectCommitted {
                        validation: direct_ack,
                    },
                    PathEvent::RelayPeerConfirmed { relay },
                ]
            } else {
                vec![
                    PathEvent::RelayPeerConfirmed { relay },
                    PathEvent::DirectValidationStarted { validation: direct },
                    PathEvent::DirectCommitted {
                        validation: direct_ack,
                    },
                ]
            };
            for event in events {
                assert!(commit(&mut machine, event).accepted());
            }
            assert_eq!(machine.active_path(), Some(NetworkPath::Direct));
        }
    }

    #[test]
    fn relay_available_direct_probe_failure_keeps_peer_online_and_relay_active() {
        let current = epoch(2, 4, 6);
        let mut machine = online_machine(current);
        let relay = relay(current, "relay.test:443", 1);
        commit(&mut machine, PathEvent::RelayPeerConfirmed { relay });
        commit(
            &mut machine,
            PathEvent::DirectProbeStarted {
                epoch: current,
                attempt: DirectAttemptNumber(1),
            },
        );
        let outcome = commit(
            &mut machine,
            PathEvent::DirectProbeFailed { epoch: current },
        );
        assert_eq!(outcome.snapshot.state.lifecycle, PeerPathLifecycle::Online);
        assert_eq!(
            outcome.snapshot.state.active.network_path(),
            Some(NetworkPath::Relay)
        );
        assert_eq!(
            outcome.snapshot.state.compatibility_state,
            ConnectionState::Relay
        );
    }

    #[test]
    fn relay_reconnect_same_endpoint_invalidates_old_id_and_old_ack() {
        let current = epoch(5, 5, 5);
        let mut machine = online_machine(current);
        let old = relay(current, "relay.test:443", 200);
        commit(
            &mut machine,
            PathEvent::RelayTransportReady { relay: old.clone() },
        );
        commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed { relay: old.clone() },
        );
        let replacement = relay(current, "relay.test:443", 201);
        let replaced = commit(
            &mut machine,
            PathEvent::RelayTransportReady {
                relay: replacement.clone(),
            },
        );
        assert_eq!(replaced.snapshot.state.active.network_path(), None);
        let stale_ready = commit(
            &mut machine,
            PathEvent::RelayTransportReady { relay: old.clone() },
        );
        assert_eq!(
            stale_ready.decision,
            PathTransitionDecision::RejectedRelayConnectionIdentity
        );
        let stale = commit(&mut machine, PathEvent::RelayPeerConfirmed { relay: old });
        assert_eq!(
            stale.decision,
            PathTransitionDecision::RejectedRelayConnectionIdentity
        );
        let confirmed = commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed { relay: replacement },
        );
        assert_eq!(
            confirmed.snapshot.state.active.network_path(),
            Some(NetworkPath::Relay)
        );
    }

    #[test]
    fn peer_left_blocks_old_probe_validation_and_timer_completion() {
        let old = epoch(1, 1, 1);
        let replacement = epoch(1, 2, 1);
        let mut machine = online_machine(old);
        commit(&mut machine, PathEvent::PeerLeft { epoch: old });
        for event in [
            PathEvent::DirectProbeStarted {
                epoch: old,
                attempt: DirectAttemptNumber(1),
            },
            PathEvent::DirectCommitted {
                validation: matching_ack(validation(old, 1, 1)),
            },
            PathEvent::DirectRetryScheduled {
                epoch: old,
                attempt: DirectAttemptNumber(2),
            },
        ] {
            assert_eq!(
                commit(&mut machine, event).decision,
                PathTransitionDecision::RejectedPeerOffline
            );
        }
        assert!(commit(&mut machine, PathEvent::PeerOnline { epoch: replacement }).accepted());
        assert_eq!(
            commit(
                &mut machine,
                PathEvent::DirectCommitted {
                    validation: matching_ack(validation(old, 1, 1)),
                },
            )
            .decision,
            PathTransitionDecision::RejectedPeerSessionGeneration
        );
    }

    #[test]
    fn duplicate_events_are_idempotent_and_do_not_advance_revision() {
        let current = epoch(1, 1, 1);
        let mut machine = online_machine(current);
        let relay = relay(current, "relay.test:443", 4);
        let first = commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed {
                relay: relay.clone(),
            },
        );
        let duplicate = commit(&mut machine, PathEvent::RelayPeerConfirmed { relay });
        assert_eq!(duplicate.decision, PathTransitionDecision::Duplicate);
        assert_eq!(duplicate.snapshot.revision, first.snapshot.revision);
    }

    #[test]
    fn observations_are_accepted_once_per_typed_identity_without_state_churn() {
        let current = epoch(1, 1, 1);
        let mut machine = online_machine(current);
        let relay = relay(current, "relay.test:443", 4);
        assert!(commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed {
                relay: relay.clone(),
            },
        )
        .accepted());

        let sent = commit(
            &mut machine,
            PathEvent::RelayBusinessUsable {
                relay: relay.clone(),
                observation: RelayBusinessObservation::Sent,
            },
        );
        assert_eq!(sent.decision, PathTransitionDecision::Applied);
        let sent_revision = sent.snapshot.revision;
        let duplicate_sent = commit(
            &mut machine,
            PathEvent::RelayBusinessUsable {
                relay: relay.clone(),
                observation: RelayBusinessObservation::Sent,
            },
        );
        assert_eq!(duplicate_sent.decision, PathTransitionDecision::Duplicate);
        assert_eq!(duplicate_sent.snapshot.revision, sent_revision);

        let received = commit(
            &mut machine,
            PathEvent::RelayBusinessUsable {
                relay: relay.clone(),
                observation: RelayBusinessObservation::Received,
            },
        );
        assert_eq!(
            received.decision,
            PathTransitionDecision::AcceptedObservation
        );
        assert_eq!(received.snapshot.state, sent.snapshot.state);
        assert_eq!(received.snapshot.revision, sent_revision + 1);
        let duplicate_received = commit(
            &mut machine,
            PathEvent::RelayBusinessUsable {
                relay: relay.clone(),
                observation: RelayBusinessObservation::Received,
            },
        );
        assert_eq!(
            duplicate_received.decision,
            PathTransitionDecision::Duplicate
        );
        assert_eq!(
            duplicate_received.snapshot.revision,
            received.snapshot.revision
        );

        let first_health = RelayHealthObservationIdentity {
            owner_token: 70,
            request_id: 8,
        };
        let first_sample = commit(
            &mut machine,
            PathEvent::RelayHealthObserved {
                relay: relay.clone(),
                observation: first_health,
            },
        );
        assert_eq!(
            first_sample.decision,
            PathTransitionDecision::AcceptedObservation
        );
        assert_eq!(first_sample.snapshot.state, received.snapshot.state);
        let duplicate_sample = commit(
            &mut machine,
            PathEvent::RelayHealthObserved {
                relay: relay.clone(),
                observation: first_health,
            },
        );
        assert_eq!(duplicate_sample.decision, PathTransitionDecision::Duplicate);
        assert_eq!(
            duplicate_sample.snapshot.revision,
            first_sample.snapshot.revision
        );

        let independent_sample = commit(
            &mut machine,
            PathEvent::RelayHealthObserved {
                relay,
                observation: RelayHealthObservationIdentity {
                    owner_token: 71,
                    request_id: 9,
                },
            },
        );
        assert_eq!(
            independent_sample.decision,
            PathTransitionDecision::AcceptedObservation
        );
        assert_eq!(
            independent_sample.snapshot.revision,
            first_sample.snapshot.revision + 1
        );
    }

    #[test]
    fn direct_to_relay_to_direct_recovery_is_explicit() {
        let current = epoch(6, 7, 8);
        let mut machine = online_machine(current);
        let relay = relay(current, "relay.test:443", 90);
        commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed {
                relay: relay.clone(),
            },
        );
        commit_direct(&mut machine, validation(current, 1, 1));
        let degraded = commit(&mut machine, PathEvent::DirectPathFailed { epoch: current });
        assert_eq!(
            degraded.snapshot.state.active.network_path(),
            Some(NetworkPath::Relay)
        );
        assert!(matches!(
            degraded.snapshot.state.recovery,
            PathRecoveryState::Degraded {
                fallback: Some(NetworkPath::Relay),
                ..
            }
        ));
        let recovered = commit_direct(&mut machine, validation(current, 2, 2));
        assert_eq!(
            recovered.snapshot.state.active.network_path(),
            Some(NetworkPath::Direct)
        );
        assert!(matches!(
            recovered.snapshot.state.recovery,
            PathRecoveryState::Stable
        ));
    }

    #[test]
    fn cancel_and_retry_require_the_current_validation_owner() {
        let current = epoch(2, 2, 2);
        let mut machine = online_machine(current);
        let identity = validation(current, 55, 9);
        commit(
            &mut machine,
            PathEvent::DirectValidationStarted {
                validation: identity,
            },
        );
        let stale_cancel = commit(
            &mut machine,
            PathEvent::DirectAttemptCancelled {
                epoch: current,
                owner_token: Some(54),
            },
        );
        assert_eq!(
            stale_cancel.decision,
            PathTransitionDecision::RejectedDirectValidationIdentity
        );
        assert_eq!(
            commit(
                &mut machine,
                PathEvent::DirectAttemptCancelled {
                    epoch: current,
                    owner_token: None,
                },
            )
            .decision,
            PathTransitionDecision::RejectedDirectValidationIdentity
        );
        assert!(commit(
            &mut machine,
            PathEvent::DirectAttemptCancelled {
                epoch: current,
                owner_token: Some(55),
            },
        )
        .accepted());
        let retried = commit(
            &mut machine,
            PathEvent::DirectRetryScheduled {
                epoch: current,
                attempt: DirectAttemptNumber(3),
            },
        );
        assert!(matches!(
            retried.snapshot.state.direct,
            DirectPathState::Probing {
                attempt: DirectAttemptNumber(3),
                ..
            }
        ));
    }

    #[test]
    fn relay_background_direct_upgrade_never_destroys_healthy_relay() {
        let current = epoch(8, 8, 8);
        let mut machine = online_machine(current);
        let relay = relay(current, "relay.test:443", 8);
        commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed {
                relay: relay.clone(),
            },
        );
        commit(
            &mut machine,
            PathEvent::DirectProbeStarted {
                epoch: current,
                attempt: DirectAttemptNumber(1),
            },
        );
        let validating = commit(
            &mut machine,
            PathEvent::DirectValidationStarted {
                validation: validation(current, 8, 1),
            },
        );
        assert_eq!(
            validating.snapshot.state.active.network_path(),
            Some(NetworkPath::Relay)
        );
        assert!(matches!(
            validating.snapshot.state.relay,
            RelayPathState::Confirmed(_)
        ));
    }

    #[test]
    fn rejected_connection_commit_executes_no_partial_side_effects() {
        let current = epoch(5, 7, 9);
        let stale = epoch(4, 7, 9);
        let mut connection = crate::peer::PeerConnection::new("peer-atomic", "10.20.0.9");
        assert!(connection
            .commit_path_transition(PathEvent::PeerOnline { epoch: current }, |_| {})
            .accepted());
        connection.bytes_sent = crate::peer::TrafficBytes::new(7);

        let rejected = connection
            .commit_path_transition(PathEvent::DirectPathFailed { epoch: stale }, |conn| {
                conn.bytes_sent = crate::peer::TrafficBytes::new(99)
            });

        assert_eq!(
            rejected.decision,
            PathTransitionDecision::RejectedNetworkGeneration
        );
        assert_eq!(connection.bytes_sent.get(), 7);
        assert_eq!(connection.state, ConnectionState::Idle);
        assert_eq!(connection.active_path(), None);
        assert_eq!(connection.path_state_snapshot().rejected_transitions, 1);
    }

    #[test]
    fn stale_reducer_transition_cannot_overwrite_a_newer_commit() {
        let current = epoch(9, 9, 9);
        let mut machine = online_machine(current);
        let delayed = machine.reduce(PathEvent::DirectProbeStarted {
            epoch: current,
            attempt: DirectAttemptNumber(1),
        });
        let relay = relay(current, "relay.test:443", 9);
        assert!(commit(
            &mut machine,
            PathEvent::RelayPeerConfirmed {
                relay: relay.clone(),
            },
        )
        .accepted());

        let stale_commit = machine.commit(delayed);
        assert_eq!(
            stale_commit.decision,
            PathTransitionDecision::RejectedRevision
        );
        assert_eq!(
            stale_commit.snapshot.state.active,
            ActiveBusinessPath::Relay(relay)
        );
        assert!(stale_commit.actions.is_empty());
    }
}
