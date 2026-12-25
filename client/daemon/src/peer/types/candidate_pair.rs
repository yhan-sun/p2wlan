/// Reachability state for one direct candidate pair.
///
/// The daemon currently has a single local UDP socket per network generation.
/// A pair is scoped by both the local network generation and the remote
/// candidate epoch; an endpoint can be reused after a peer handover, but its
/// old proof must not be treated as proof for the new remote socket.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CandidatePairState {
    /// Candidate is known but not scheduled yet.
    Frozen,
    /// Candidate is ready for probing.
    Waiting,
    /// Probe traffic has been sent or an inbound punch was observed.
    Probing,
    /// Bidirectional probe succeeded but the pair is not selected.
    Succeeded,
    /// Selected direct traffic path.
    Selected,
    /// Probe failed before selection.
    Failed,
    /// Previously usable pair became stale or unhealthy.
    Degraded,
}

/// Where a candidate pair endpoint came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CandidatePairSource {
    /// Endpoint was signaled by the control plane or static peer metadata.
    Signaled,
    /// Endpoint came from the peer's host/local-interface candidate.
    Host,
    /// Endpoint came from the peer's STUN-observed server-reflexive candidate.
    StunObserved,
    /// Endpoint was opened through local gateway port mapping such as UPnP IGD.
    Upnp,
    /// Endpoint was opened through PCP MAP.
    Pcp,
    /// Endpoint was opened through NAT-PMP UDP mapping.
    NatPmp,
    /// Endpoint was predicted from the remote peer's NAT mapping delta.
    Predicted,
    /// Endpoint was synthesized by bounded birthday probing around a public candidate.
    Birthday,
    /// Endpoint was learned from legacy candidate-matched traffic.
    Learned,
    /// Endpoint was learned from an authenticated Probe v2 source address.
    PeerReflexive,
}

impl CandidatePairSource {
    pub fn history_label(self) -> &'static str {
        match self {
            Self::Signaled => "signaled",
            Self::Host => "host",
            Self::StunObserved => "stun_observed",
            Self::Upnp => "upnp",
            Self::Pcp => "pcp",
            Self::NatPmp => "nat_pmp",
            Self::Predicted => "predicted",
            Self::Birthday => "birthday",
            Self::Learned => "learned",
            Self::PeerReflexive => "peer_reflexive",
        }
    }

    pub fn is_persisted_history_source(self) -> bool {
        !matches!(self, Self::Signaled)
    }
}

/// State and health for one direct candidate pair.
#[derive(Debug, Clone)]
pub struct CandidatePair {
    /// Local UDP endpoint that last probed or confirmed this pair.
    pub local_endpoint: Option<SocketAddr>,
    /// Remote UDP candidate endpoint.
    pub remote_endpoint: SocketAddr,
    /// Endpoint source used for probe ranking and diagnostics.
    pub source: CandidatePairSource,
    /// Rank order within the signaled candidate list for `Predicted`
    /// endpoints (0 = the sender's top-1 prediction).
    ///
    /// The stable side must probe the sender's predicted window in signal
    /// order (top-1 first, then successors) so a linear-symmetric peer's
    /// peer-facing mapping is hit before wider fallbacks.
    pub signal_rank: Option<u32>,
    /// When this source/endpoint combination was last refreshed by a real
    /// signal or authenticated observation, not merely by scheduler reuse.
    pub source_observed_at: Option<Instant>,
    /// Local network generation this pair belongs to.
    pub local_generation: u64,
    /// Monotonic remote candidate-set epoch this pair belongs to.
    pub remote_candidate_epoch: u64,
    /// Current reachability state.
    pub state: CandidatePairState,
    /// Whether the selector has nominated this pair for direct data trials.
    pub nominated: bool,
    /// When this pair was first nominated for direct data trials.
    pub nominated_at: Option<Instant>,
    /// When this pair was first selected by encrypted direct data confirmation.
    pub selected_at: Option<Instant>,
    /// Most recent active probe sent for this pair.
    pub last_probe_at: Option<Instant>,
    /// Active probe packets sent to this pair.
    pub probe_count: u64,
    /// First successful bidirectional probe or encrypted packet.
    pub first_success_at: Option<Instant>,
    /// Most recent successful bidirectional probe or encrypted packet.
    pub last_success_at: Option<Instant>,
    /// Most recent bidirectional probe/validation that was reachable but too
    /// slow to displace a confirmed relay.  This is deliberately separate
    /// from `last_success_at`: reachability evidence must remain observable,
    /// while a delayed mapping must not be ranked as a fresh usable pair.
    pub last_slow_validation_at: Option<Instant>,
    /// Number of reachable-but-too-slow validation samples for this pair.
    pub slow_validation_count: u64,
    /// Most recent failed probe/path event.
    pub last_failure_at: Option<Instant>,
    /// Consecutive pair-level failures since the last success.
    pub consecutive_failures: u32,
    /// Stable machine-readable reason for the last failure.
    pub last_error_code: Option<String>,
    /// Human-readable last failure detail.
    pub last_error: Option<String>,
    /// Most recent RTT measurement for this pair.
    pub rtt_ms: Option<u64>,
    /// Smoothed RTT estimate for this pair.
    pub rtt_ewma_ms: Option<u64>,
    /// Smoothed absolute RTT variation for this pair.
    pub jitter_ms: Option<u64>,
    /// Number of authoritative encrypted data-plane RTT samples in the
    /// current lifecycle. The first one replaces candidate-probe history;
    /// later authoritative samples continue the EWMA.
    authoritative_sample_count: u64,
    /// Successful reachability samples observed for this pair.
    pub success_count: u64,
    /// Failed reachability samples observed for this pair.
    pub failure_count: u64,
}

impl CandidatePair {
    pub(super) fn new_with_source(
        remote_endpoint: SocketAddr,
        local_generation: u64,
        source: CandidatePairSource,
    ) -> Self {
        Self {
            local_endpoint: None,
            remote_endpoint,
            source,
            signal_rank: None,
            source_observed_at: Some(Instant::now()),
            local_generation,
            remote_candidate_epoch: 0,
            state: CandidatePairState::Waiting,
            nominated: false,
            nominated_at: None,
            selected_at: None,
            last_probe_at: None,
            probe_count: 0,
            first_success_at: None,
            last_success_at: None,
            last_slow_validation_at: None,
            slow_validation_count: 0,
            last_failure_at: None,
            consecutive_failures: 0,
            last_error_code: None,
            last_error: None,
            rtt_ms: None,
            rtt_ewma_ms: None,
            jitter_ms: None,
            authoritative_sample_count: 0,
            success_count: 0,
            failure_count: 0,
        }
    }

    pub(super) fn promote_source(&mut self, source: CandidatePairSource) {
        if candidate_pair_source_rank(source) < candidate_pair_source_rank(self.source) {
            self.source = source;
        }
    }

    pub(super) fn observe_source(&mut self, source: CandidatePairSource) {
        if candidate_pair_source_rank(source) <= candidate_pair_source_rank(self.source) {
            self.source = source;
            self.source_observed_at = Some(Instant::now());
        }
    }

    /// The Selected pair's local endpoint is the committed Direct return
    /// identity (paired with the validation/socket publication). A late probe
    /// ACK from an alternate local socket must not rewrite an existing
    /// Selected local; only an authoritative encrypted Direct commit may
    /// replace it. A Selected pair that has not learned its local yet may
    /// still fill the missing value.
    fn set_matching_local_endpoint(
        &mut self,
        local_endpoint: Option<SocketAddr>,
        authoritative_selection: bool,
    ) {
        if let Some(endpoint) = local_endpoint {
            let preserves_selected_local = self.local_endpoint.is_some()
                && (self.state == CandidatePairState::Selected || self.selected_at.is_some());
            if endpoint.is_ipv4() == self.remote_endpoint.is_ipv4()
                && (authoritative_selection || !preserves_selected_local)
            {
                self.local_endpoint = Some(endpoint);
            }
        }
    }

    pub(super) fn record_probing(&mut self, local_endpoint: Option<SocketAddr>) {
        self.set_matching_local_endpoint(local_endpoint, false);
        self.last_probe_at = Some(Instant::now());
        self.probe_count = self.probe_count.saturating_add(1);
        if !matches!(
            self.state,
            CandidatePairState::Succeeded | CandidatePairState::Selected
        ) {
            self.state = CandidatePairState::Probing;
        }
    }

    pub(super) fn record_success(
        &mut self,
        latency: Option<Duration>,
        selected: bool,
        local_endpoint: Option<SocketAddr>,
    ) {
        let now = Instant::now();
        self.set_matching_local_endpoint(local_endpoint, selected);
        if self.first_success_at.is_none() {
            self.first_success_at = Some(now);
        }
        self.last_success_at = Some(now);
        self.consecutive_failures = 0;
        self.success_count = self.success_count.saturating_add(1);
        self.last_error_code = None;
        self.last_error = None;
        if let Some(latency) = latency {
            let latency_ms = duration_millis(latency);
            self.rtt_ms = Some(latency_ms);
            update_latency_ewma(&mut self.rtt_ewma_ms, &mut self.jitter_ms, latency_ms);
        }
        if selected {
            self.nominated = true;
            if self.nominated_at.is_none() {
                self.nominated_at = Some(now);
            }
            if self.selected_at.is_none() {
                self.selected_at = Some(now);
            }
            self.state = CandidatePairState::Selected;
        } else if self.state != CandidatePairState::Selected {
            self.state = CandidatePairState::Succeeded;
        }
    }

    /// Record an encrypted validation success whose RTT is authoritative for
    /// this generation. The first authoritative sample replaces a delayed
    /// candidate probe; later samples continue the pair's EWMA.
    pub(super) fn record_authoritative_success(
        &mut self,
        latency: Duration,
        selected: bool,
        local_endpoint: Option<SocketAddr>,
    ) {
        if self.authoritative_sample_count == 0 {
            self.rtt_ewma_ms = None;
            self.jitter_ms = None;
        }
        self.record_success(Some(latency), selected, local_endpoint);
        // An exact encrypted Request -> ACK supersedes any earlier
        // probe-only slow-path quarantine for this endpoint.  Keeping that
        // marker would make the selector retain relay even after the current
        // generation had a fresh, authenticated Direct proof.
        self.last_slow_validation_at = None;
        self.authoritative_sample_count = self.authoritative_sample_count.saturating_add(1);
    }

    /// Record bidirectional reachability without treating the pair as a
    /// usable Direct path.  A slow ACK is valuable evidence, but it commonly
    /// comes from a delayed/queued NAT mapping.  Marking it `Succeeded` made
    /// the same endpoint outrank newly refreshed candidates and caused the
    /// observed repeated 500ms+ validation ACKs.
    pub(super) fn record_slow_validation(
        &mut self,
        latency: Duration,
        local_endpoint: Option<SocketAddr>,
        reason_code: impl Into<String>,
        reason: impl Into<String>,
    ) {
        self.record_success(Some(latency), false, local_endpoint);
        self.last_slow_validation_at = Some(Instant::now());
        self.slow_validation_count = self.slow_validation_count.saturating_add(1);
        self.last_error_code = Some(reason_code.into());
        self.last_error = Some(reason.into());
        self.state = CandidatePairState::Degraded;
    }

    pub(super) fn clear_selection(&mut self) {
        if self.state == CandidatePairState::Selected {
            self.state = CandidatePairState::Succeeded;
        }
        self.nominated = false;
        self.nominated_at = None;
        self.selected_at = None;
    }

    pub(super) fn nominate(&mut self, local_endpoint: Option<SocketAddr>) -> bool {
        self.set_matching_local_endpoint(local_endpoint, false);
        if !matches!(
            self.state,
            CandidatePairState::Probing
                | CandidatePairState::Succeeded
                | CandidatePairState::Degraded
                | CandidatePairState::Selected
        ) || self.nominated
        {
            return false;
        }

        self.nominated = true;
        self.nominated_at = Some(Instant::now());
        true
    }

    pub(super) fn nomination_age(&self) -> Option<Duration> {
        self.nominated_at.map(|nominated_at| nominated_at.elapsed())
    }

    pub(super) fn is_stale_nomination(&self, window: Duration) -> bool {
        self.nominated
            && self.selected_at.is_none()
            && self.nomination_age().is_some_and(|age| age > window)
    }

    pub(super) fn expire_stale_nomination(
        &mut self,
        window: Duration,
        reason: impl Into<String>,
        local_endpoint: Option<SocketAddr>,
    ) -> bool {
        if !self.is_stale_nomination(window) {
            return false;
        }

        self.nominated = false;
        self.nominated_at = None;
        self.record_failure(REASON_DIRECT_TRIAL_EXPIRED, reason, local_endpoint);
        true
    }

    pub(super) fn record_failure(
        &mut self,
        code: impl Into<String>,
        reason: impl Into<String>,
        local_endpoint: Option<SocketAddr>,
    ) {
        self.set_matching_local_endpoint(local_endpoint, false);
        self.last_failure_at = Some(Instant::now());
        self.consecutive_failures = self.consecutive_failures.saturating_add(1);
        self.failure_count = self.failure_count.saturating_add(1);
        self.last_error_code = Some(code.into());
        self.last_error = Some(reason.into());
        self.state = if matches!(
            self.state,
            CandidatePairState::Succeeded | CandidatePairState::Selected
        ) {
            CandidatePairState::Degraded
        } else {
            CandidatePairState::Failed
        };
    }

    pub(super) fn record_generation_change(&mut self, reason: impl Into<String>) {
        self.record_failure(REASON_NETWORK_GENERATION_CHANGED, reason, None);
        self.state = CandidatePairState::Degraded;
        self.authoritative_sample_count = 0;
    }

    pub(super) fn record_remote_candidate_generation_change(&mut self, reason: impl Into<String>) {
        self.record_failure(REASON_REMOTE_CANDIDATE_GENERATION_CHANGED, reason, None);
        self.state = CandidatePairState::Degraded;
        self.authoritative_sample_count = 0;
    }

    pub(super) fn retained_for_generation(&self, local_generation: u64) -> Self {
        let mut retained = self.clone();
        let now = Instant::now();
        retained.local_generation = local_generation;
        retained.state = CandidatePairState::Selected;
        retained.nominated = true;
        retained.nominated_at.get_or_insert(now);
        retained.selected_at.get_or_insert(now);
        retained.first_success_at.get_or_insert(now);
        retained.last_success_at.get_or_insert(now);
        retained.consecutive_failures = 0;
        retained.last_error_code = None;
        retained.last_error = None;
        // A retained endpoint crosses a candidate-refresh generation only as
        // a transport hint.  Slow-validation quarantine is proof scoped to
        // the old generation and must not suppress the new generation's own
        // Direct validation.
        retained.last_slow_validation_at = None;
        retained.authoritative_sample_count = 0;
        retained
    }

    pub(super) fn failure_age(&self) -> Option<Duration> {
        self.last_failure_at
            .map(|last_failure| last_failure.elapsed())
    }

    pub(super) fn first_success_age(&self) -> Option<Duration> {
        self.first_success_at
            .map(|first_success| first_success.elapsed())
    }

    pub(super) fn success_age(&self) -> Option<Duration> {
        self.last_success_at
            .map(|last_success| last_success.elapsed())
    }

    pub(super) fn slow_validation_is_recent_at(&self, now: Instant, cooldown: Duration) -> bool {
        let Some(slow_validation_at) = self.last_slow_validation_at else {
            return false;
        };
        if self
            .source_observed_at
            .is_some_and(|observed_at| observed_at > slow_validation_at)
        {
            return false;
        }
        now.saturating_duration_since(slow_validation_at) < cooldown
    }

    pub(super) fn slow_validation_age(&self) -> Option<Duration> {
        self.last_slow_validation_at
            .map(|last_slow_validation| last_slow_validation.elapsed())
    }
}
