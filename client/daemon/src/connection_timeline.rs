//! Per-process connection timeline: a bounded, serializable record of the
//! observable milestones of one daemon connection/round.
//!
//! Every event carries the same stable `correlation_id`, the optional bounded
//! harness `run_id`, and a `t_ms` relative to daemon start, so the dual-end
//! harness can correlate the two daemons' logs and diagnostics into one round
//! without wall-clock reconciliation.
//!
//! Definitions (strict):
//! - `relay_transport_connected` means only that a relay transport is
//!   registered in the shared slot;
//! - `relay_peer_confirmed` means a verifiably decrypted encrypted relay path
//!   to a peer;
//! - `first_real_business_ingress` is production evidence: the first normal,
//!   authenticated, decrypted overlay business packet received by the real
//!   dataplane, with its direct/relay ingress known from the packet envelope;
//! - `first_usable_confirmed` and `first_usable_bidirectional_overlay_ms` are
//!   stronger validation-harness milestones that additionally require a
//!   nonce-matched bidirectional echo; neither local send, queue acceptance,
//!   TCP connect, writer completion, nor metrics is business evidence;
//! - `direct_promoted` still requires the existing encrypted validation chain.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use serde::{Deserialize, Serialize};
use tracing::{debug, info};

use crate::peer::{HardHardAttemptReport, HardHardBusinessAttributionIdentity};

/// Bound on the diagnostics ring so `/status` stays bounded while retaining
/// a complete burst/failure window. 64 events was too small for a 256-packet
/// acceptance burst: the timeline evicted its own queue-overflow records even
/// though the structured counters still retained them. Keep the ring bounded,
/// but large enough to correlate a burst, handshake, retries, and teardown.
pub const TIMELINE_MAX_EVENTS: usize = 512;

/// Additive schema for the durable first-usable evidence ledger. The ordinary
/// timeline is intentionally a bounded ring and may evict the transition that
/// proved usability; this summary remains available to `/status` after that
/// eviction and carries the status revision fence used by the NAT harness.
pub const FIRST_USABLE_SUMMARY_SCHEMA_VERSION: u32 = 2;
pub const FIRST_USABLE_SUMMARY_MAX_ENTRIES: usize = 1024;
pub const HARD_HARD_TERMINAL_SUMMARY_MAX_ENTRIES: usize = 16;

/// Diagnostic-only hot-path categories. Packet observations never own path or
/// session state, so counting them must not advance the status revision on
/// every packet. Keep this a fixed set rather than a dynamic peer-keyed map.
#[derive(Debug, Clone, Copy)]
#[repr(usize)]
pub(crate) enum HotPathObservation {
    ResponderBindingContended,
    ResponderBindingStale,
    DirectIngressContended,
    DirectIngressStale,
    BusinessIngressDeferred,
    BusinessIngressStale,
    OutboundFlushBatch,
    MatchedAckValidationQueued,
    MatchedAckValidationCoalesced,
    MatchedAckValidationBackpressured,
    MatchedAckValidationInactive,
}

impl HotPathObservation {
    fn event(self) -> &'static str {
        match self {
            Self::ResponderBindingContended | Self::DirectIngressContended => {
                "session_evidence_contended"
            }
            Self::ResponderBindingStale | Self::DirectIngressStale | Self::BusinessIngressStale => {
                "stale_session_evidence"
            }
            Self::BusinessIngressDeferred => "business_ingress_evidence_deferred",
            Self::OutboundFlushBatch => "outbound_first_packet_flushed",
            Self::MatchedAckValidationQueued
            | Self::MatchedAckValidationCoalesced
            | Self::MatchedAckValidationBackpressured
            | Self::MatchedAckValidationInactive => "direct_validation_admission",
        }
    }
}

const HOT_PATH_OBSERVATION_COUNT: usize = 11;

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize)]
pub struct HotPathObservationCounts {
    pub responder_binding_contended: u64,
    pub responder_binding_stale: u64,
    pub direct_ingress_contended: u64,
    pub direct_ingress_stale: u64,
    pub business_ingress_deferred: u64,
    pub business_ingress_stale: u64,
    pub outbound_flush_batches: u64,
    pub matched_ack_validation_queued: u64,
    pub matched_ack_validation_coalesced: u64,
    pub matched_ack_validation_backpressured: u64,
    pub matched_ack_validation_inactive: u64,
}

/// Compact historical HH terminal evidence. This is copied only after the
/// attempt owner seals its report; it has no authority to commit a path or
/// resurrect a replaced peer session.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HardHardTerminalSummary {
    pub at_ms: u64,
    pub peer_id: String,
    pub session_tag: String,
    pub plan_tag: String,
    pub network_generation: u64,
    pub peer_session_generation: u64,
    pub remote_candidate_epoch: u64,
    pub attempt: u8,
    pub mode: String,
    pub failure_class: String,
    pub terminal_reason: String,
    pub direct_confirmed: bool,
    pub send_success_datagrams: u32,
    pub matched_probe_acks: u64,
    pub current_connection_committed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub archive_reason: Option<String>,
}

/// One recorded timeline event (serializable, bounded).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConnectionTimelineEvent {
    /// The explicit run identity supplied by the acceptance harness. It is
    /// accepted only from `P2WLAN_TEST_RUN_ID` after strict character/length
    /// validation; credentials and arbitrary environment values never enter
    /// the diagnostics payload.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run_id: Option<String>,
    pub event: String,
    pub at_ms: u64,
    pub path: Option<String>,
    pub reason_code: Option<String>,
    pub detail: Option<String>,
    /// Structured copies of the audit dimensions when an event detail carries
    /// the conventional `key=value` fields. The original bounded detail is
    /// retained for backwards-compatible human diagnostics.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peer_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub connection_generation: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay_region: Option<String>,
    /// The monotonic status-event sequence assigned at the same commit. A
    /// missing value means this timeline is running without a status event bus
    /// (standalone/unit mode), never that a production transition has an
    /// unknown revision.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transition_revision: Option<u64>,
    /// Authoritative DirectFirst protection remaining when Relay became ready.
    /// This is captured once at the Relay-ready commit and never reconstructed
    /// from the later first-usable timestamp.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub direct_first_remaining_ms: Option<u64>,
    /// Exact local validation/commit/transport/socket identity when the event
    /// can be tied to one committed Direct path.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub business_attribution_identity: Option<HardHardBusinessAttributionIdentity>,
}

/// Persistent, per-peer/per-network-generation first-usable commit summary.
///
/// This is written only after the authoritative peer state has accepted a
/// real authenticated business ingress. Relay confirmation, socket readiness,
/// queue acceptance, and writer completion are represented separately and
/// cannot create one of these records.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FirstUsableEvidenceSummary {
    pub schema_version: u32,
    pub peer_id: String,
    pub path: String,
    pub network_generation: u64,
    pub first_usable_at_ms: u64,
    /// Status-event revision assigned to the `first_usable_path` commit. Zero
    /// means the timeline is used without an attached status event bus (unit
    /// tests and standalone diagnostics fixtures).
    #[serde(default)]
    pub transition_revision: u64,
    /// The closest same-peer/same-generation relay-ready commit known to the
    /// process-local timeline. It is optional because a long-running daemon
    /// may have evicted the ready event before the first-usable commit.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay_ready_at_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub first_usable_delta_ms: Option<u64>,
    /// DirectFirst protection remaining at the exact Relay-ready commit.  The
    /// NAT gate adds its independent 3000-ms post-protection SLO to this raw
    /// value; the raw ready/usable timestamps and delta remain unchanged.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub direct_first_remaining_ms_at_relay_ready: Option<u64>,
    /// Business evidence dimensions are explicit so a collector cannot treat
    /// `relay_connected` or `relay_peer_confirmed` as first usability.
    #[serde(default)]
    pub business_sent: bool,
    #[serde(default)]
    pub business_received: bool,
    #[serde(default)]
    pub business_exchange: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relay_connection_id: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason_code: Option<String>,
    /// Stable producer label; kept additive for machine evidence audits.
    pub source: String,
}

/// Bounded, serializable snapshot exposed by diagnostics `/status`.
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ConnectionTimelineDiagnostics {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run_id: Option<String>,
    pub correlation_id: String,
    pub events: Vec<ConnectionTimelineEvent>,
    /// Persistent first-usable summaries are not subject to the event-ring
    /// eviction window.
    #[serde(default)]
    pub first_usable_summaries: Vec<FirstUsableEvidenceSummary>,
    /// Exact process-lifetime counts, independent of the bounded event ring.
    #[serde(default)]
    pub hot_path_observations: HotPathObservationCounts,
    /// Last sealed HH terminals survive replacement of the current peer
    /// connection object, within this fixed process-level retention window.
    #[serde(default)]
    pub hard_hard_terminal_summaries: Vec<HardHardTerminalSummary>,
}

/// Structured INFO timeline emitter shared across daemon subsystems.
pub struct ConnectionTimeline {
    run_id: Option<String>,
    correlation_id: String,
    started_at: Instant,
    events: Mutex<VecDeque<ConnectionTimelineEvent>>,
    first_usable_summaries: Mutex<VecDeque<FirstUsableEvidenceSummary>>,
    /// Same-peer/same-generation relay-ready times used to compute a local
    /// delta even when the ready event later leaves the bounded event ring.
    relay_ready_timing: Mutex<HashMap<(String, u64), RelayReadyTiming>>,
    /// Events that must be emitted at most once per scope.  The scope is a
    /// stable string (`""` for process-level milestones, `peer:<id>:<generation>`
    /// for per-peer + generation milestones), so a first-milestone can never be
    /// deduplicated across different peers or generations of the same peer.
    first_events: Mutex<HashSet<(String, String)>>,
    /// Optional forwarder to the diagnostics status event bus. When present,
    /// every recorded timeline event is also mirrored to `/events`, giving a
    /// single choke point that covers all timeline emits without touching each
    /// call site. Absent in tests that do not need the diagnostics surface.
    status_events: Mutex<Option<Arc<crate::diagnostics::StatusEventBus>>>,
    /// Monotonic control-plane registration count. This deliberately lives
    /// outside the bounded event ring so reconnects remain observable after
    /// older timeline entries have been evicted.
    control_registration_count: AtomicU64,
    hot_path_observations: [AtomicU64; HOT_PATH_OBSERVATION_COUNT],
    hard_hard_terminal_summaries: Mutex<VecDeque<HardHardTerminalSummary>>,
}

#[derive(Debug, Clone)]
struct RelayReadyTiming {
    relay_id: Option<String>,
    relay_connection_id: Option<u64>,
    at_ms: u64,
    direct_first_remaining_ms: Option<u64>,
}

impl ConnectionTimeline {
    /// Create a timeline for one daemon process.  The correlation id is derived
    /// from the local node id and the persistent monotonic boot epoch, so it is
    /// stable across restarts of the same node and unique between nodes.
    pub fn new(node_id: &str, boot_epoch_ms: u64) -> Arc<Self> {
        Self::new_with_run_id(node_id, boot_epoch_ms, safe_test_run_id())
    }

    fn new_with_run_id(node_id: &str, boot_epoch_ms: u64, run_id: Option<String>) -> Arc<Self> {
        let short_node = node_id.get(..8).unwrap_or(node_id).to_string();
        let correlation_id = if boot_epoch_ms == 0 {
            format!("{short_node}-boot0")
        } else {
            format!("{short_node}-{boot_epoch_ms:x}")
        };
        Arc::new(Self {
            run_id,
            correlation_id,
            started_at: Instant::now(),
            events: Mutex::new(VecDeque::new()),
            first_usable_summaries: Mutex::new(VecDeque::new()),
            relay_ready_timing: Mutex::new(HashMap::new()),
            first_events: Mutex::new(HashSet::new()),
            status_events: Mutex::new(None),
            control_registration_count: AtomicU64::new(0),
            hot_path_observations: std::array::from_fn(|_| AtomicU64::new(0)),
            hard_hard_terminal_summaries: Mutex::new(VecDeque::new()),
        })
    }

    /// Preserve exact counts while emitting only the first and exponentially
    /// spaced diagnostic samples. This avoids log writes, event-ring eviction,
    /// and `/events` revision churn proportional to business packet volume.
    /// The detail closure runs only for an emitted sample and outside locks.
    pub(crate) fn observe_hot_path<F>(
        &self,
        observation: HotPathObservation,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: F,
    ) -> u64
    where
        F: FnOnce() -> String,
    {
        let total = self.hot_path_observations[observation as usize]
            .fetch_add(1, Ordering::Relaxed)
            .saturating_add(1);
        if total.is_power_of_two() {
            self.emit(
                observation.event(),
                path,
                reason_code,
                Some(format!("observed_total={total} {}", detail())),
            );
        }
        total
    }

    pub(crate) fn record_outbound_flush_batch(&self) {
        self.count_hot_path(HotPathObservation::OutboundFlushBatch);
    }

    /// Exact fixed-cardinality counters for admissions whose individual
    /// outcome is already represented by a typed traversal event when needed.
    pub(crate) fn count_hot_path(&self, observation: HotPathObservation) {
        self.hot_path_observations[observation as usize].fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn record_hard_hard_terminal(
        &self,
        peer_id: &str,
        report: &HardHardAttemptReport,
        current_connection_committed: bool,
        archive_reason: Option<&'static str>,
    ) {
        let summary = HardHardTerminalSummary {
            at_ms: self.uptime_ms(),
            peer_id: peer_id.to_string(),
            session_tag: report.session_tag.clone(),
            plan_tag: report.plan_tag.clone(),
            network_generation: report.network_generation,
            peer_session_generation: report.peer_session_generation,
            remote_candidate_epoch: report.remote_candidate_epoch,
            attempt: report.attempt,
            mode: report.mode.clone(),
            failure_class: report.failure_class.clone(),
            terminal_reason: report.terminal_reason.clone(),
            direct_confirmed: report.direct_confirmed,
            send_success_datagrams: report.counts.send_success_datagrams,
            matched_probe_acks: report.matched_probe_acks,
            current_connection_committed,
            archive_reason: archive_reason.map(str::to_string),
        };
        let mut summaries = self
            .hard_hard_terminal_summaries
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if summaries.len() == HARD_HARD_TERMINAL_SUMMARY_MAX_ENTRIES {
            summaries.pop_front();
        }
        summaries.push_back(summary);
    }

    /// Attach the diagnostics status event bus so every timeline record is
    /// mirrored to `/events`. Called once by the daemon after constructing the
    /// shared timeline (construction precedes run(), so before any emit).
    pub fn set_status_event_bus(&self, bus: Arc<crate::diagnostics::StatusEventBus>) {
        let mut guard = self.status_events.lock().unwrap_or_else(|p| p.into_inner());
        *guard = Some(bus);
    }

    pub fn run_id(&self) -> Option<&str> {
        self.run_id.as_deref()
    }

    pub fn correlation_id(&self) -> &str {
        &self.correlation_id
    }

    /// Monotonic milliseconds since this daemon process started (the same
    /// clock used for every event's `at_ms`).  Exposed at `/status` top level
    /// so a single snapshot can be placed on the daemon's own timeline without
    /// wall-clock reconciliation.
    pub fn uptime_ms(&self) -> u64 {
        self.started_at.elapsed().as_millis().min(u64::MAX as u128) as u64
    }

    pub(crate) fn may_need_deferred_direct(&self, peer: &str, generation: u64) -> bool {
        self.first_usable_summaries
            .try_lock()
            .ok()
            .is_some_and(|summaries| {
                !summaries.iter().any(|summary| {
                    summary.peer_id == peer
                        && summary.network_generation == generation
                        && summary.business_received
                })
            })
    }

    /// Retain original arrival separately; the authoritative timestamp and
    /// revision refer to the actual, current-owner-verified publication.
    pub(crate) fn emit_deferred_direct_business(
        &self,
        peer: &str,
        generation: u64,
        received: Instant,
        detail: &str,
        fallback: Option<&str>,
    ) {
        if received < self.started_at || received > Instant::now() {
            return;
        }
        let scope = format!("peer:{peer}:{generation}");
        let detail = format!(
            "peer={peer} generation={generation} ingress=direct deferred=true original_received_t_ms={} deferred_lag_ms={} {detail}",
            received.saturating_duration_since(self.started_at).as_millis(),
            received.elapsed().as_millis(),
        );
        if self.emit_first_usable(
            peer,
            generation,
            "direct",
            fallback,
            Some(detail.clone()),
            false,
            true,
            false,
            None,
            None,
        ) {
            self.emit_first_scoped(
                &scope,
                "first_real_business_ingress",
                Some("direct"),
                None,
                Some(detail),
            );
        }
    }

    fn record_event(
        &self,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
        business_attribution_identity: Option<HardHardBusinessAttributionIdentity>,
    ) -> (u64, u64) {
        let at_ms = self.started_at.elapsed().as_millis().min(u64::MAX as u128) as u64;
        if event == "control_registered" {
            self.control_registration_count
                .fetch_add(1, Ordering::Relaxed);
        }
        let fields = detail
            .as_deref()
            .map(parse_detail_fields)
            .unwrap_or_default();
        if event == "relay_transport_ready_peer" {
            if let (Some(peer_id), Some(generation)) =
                (fields.peer_id.as_ref(), fields.connection_generation)
            {
                let mut ready_times = self
                    .relay_ready_timing
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                ready_times.insert(
                    (peer_id.clone(), generation),
                    RelayReadyTiming {
                        relay_id: fields.relay_id.clone(),
                        relay_connection_id: fields.relay_connection_id,
                        at_ms,
                        direct_first_remaining_ms: fields.direct_first_remaining_ms,
                    },
                );
                while ready_times.len() > FIRST_USABLE_SUMMARY_MAX_ENTRIES {
                    let Some(oldest_key) = ready_times
                        .iter()
                        .min_by_key(|(_, timing)| timing.at_ms)
                        .map(|(key, _)| key.clone())
                    else {
                        break;
                    };
                    ready_times.remove(&oldest_key);
                }
            }
        }
        // Hold the event-ring lock while assigning the status sequence so
        // concurrent producers cannot make the ring order disagree with the
        // `/events` cursor order.
        let mirror_peer_id = fields.peer_id.clone();
        let mut events = self
            .events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let revision = if let Some(bus) = self
            .status_events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .as_ref()
        {
            bus.record(event, at_ms, path, reason_code, mirror_peer_id.as_deref())
        } else {
            0
        };
        events.push_back(ConnectionTimelineEvent {
            run_id: self.run_id.clone(),
            event: event.to_string(),
            at_ms,
            path: path.map(str::to_string),
            reason_code: reason_code.map(str::to_string),
            detail: detail.clone(),
            peer_id: fields.peer_id,
            connection_generation: fields.connection_generation,
            path_id: fields.path_id.or_else(|| path.map(str::to_string)),
            relay_id: fields.relay_id,
            relay_region: fields.relay_region,
            transition_revision: (revision != 0).then_some(revision),
            direct_first_remaining_ms: fields.direct_first_remaining_ms,
            business_attribution_identity,
        });
        while events.len() > TIMELINE_MAX_EVENTS {
            events.pop_front();
        }
        drop(events);
        // A detached timeline (no bus) intentionally returns revision zero;
        // that value is omitted from the serialized event in standalone/unit
        // mode rather than being mistaken for a production cursor.
        (at_ms, revision)
    }

    /// Number of control-plane reconnects observed after the initial
    /// registration. Unlike the event timeline, this counter is not bounded
    /// by `TIMELINE_MAX_EVENTS` and therefore survives ring eviction.
    pub fn control_reconnects(&self) -> u64 {
        self.control_registration_count
            .load(Ordering::Relaxed)
            .saturating_sub(1)
    }

    /// Record and log one timeline event with the shared correlation id and the
    /// relative startup time (`t_ms`).
    #[allow(clippy::too_many_arguments)]
    pub fn emit(
        &self,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
    ) {
        self.emit_with_business_attribution_identity(event, path, reason_code, detail, None);
    }

    /// Emit a timeline event with the exact current Direct path identity when
    /// the caller has verified the source socket and transport publication.
    pub fn emit_with_business_attribution_identity(
        &self,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
        business_attribution_identity: Option<HardHardBusinessAttributionIdentity>,
    ) {
        let (at_ms, _) = self.record_event(
            event,
            path,
            reason_code,
            detail.clone(),
            business_attribution_identity,
        );
        info!(
            event = event,
            run_id = ?self.run_id,
            corr_id = %self.correlation_id,
            t_ms = at_ms,
            path = path,
            reason_code = reason_code,
            detail = detail,
            business_attribution_identity = ?business_attribution_identity,
            "{event}",
        );
    }

    /// Emit a correlation-aware DEBUG line without retaining another event in
    /// the bounded process timeline.  High-volume Direct request attempts use
    /// this path: `/status` keeps its own protected direct-validation ring,
    /// while the process-level milestone ring remains useful after a burst.
    #[allow(clippy::too_many_arguments)]
    pub fn log_debug(
        &self,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
    ) {
        let at_ms = self.started_at.elapsed().as_millis().min(u64::MAX as u128) as u64;
        debug!(
            event = event,
            run_id = ?self.run_id,
            corr_id = %self.correlation_id,
            t_ms = at_ms,
            path = path,
            reason_code = reason_code,
            detail = detail,
            "{event}",
        );
    }

    /// Emit an event at most once per scope.  `scope` is a stable per-peer +
    /// generation key (e.g. `peer:node-b:3`) or `""` for a process-level
    /// milestone.  Returns `true` when it emitted (the first occurrence);
    /// subsequent calls for the SAME scope are no-ops, while the same event for
    /// a DIFFERENT peer or generation still emits.  Used for first-milestone
    /// events such as `first_usable_path`, which must be reported per peer +
    /// generation, never deduplicated process-globally.
    pub fn emit_first_scoped(
        &self,
        scope: &str,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
    ) -> bool {
        self.emit_first_scoped_with_key(scope, event, event, path, reason_code, detail)
    }

    /// Emit a bounded diagnostic milestone once for a caller-defined identity
    /// within a peer+generation scope.  This is useful for a state transition
    /// that is not process-global: for example, record the first business
    /// ingress observed on Direct and the first one observed on the current
    /// Relay connection, while suppressing the remaining packets in a burst.
    ///
    /// `key` is diagnostic-only and must not contain secrets.  The event ring
    /// still has the same global bound, and the identity is kept in the same
    /// bounded-lifetime timeline object as the existing first-milestone set.
    pub fn emit_first_scoped_with_key(
        &self,
        scope: &str,
        key: &str,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
    ) -> bool {
        self.emit_first_scoped_with_business_attribution_identity(
            scope,
            key,
            event,
            path,
            reason_code,
            detail,
            None,
        )
    }

    /// Emit an exact-identity first milestone, preserving the identity in the
    /// same bounded status event as its timestamp.
    #[allow(clippy::too_many_arguments)]
    pub fn emit_first_scoped_with_business_attribution_identity(
        &self,
        scope: &str,
        key: &str,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
        business_attribution_identity: Option<HardHardBusinessAttributionIdentity>,
    ) -> bool {
        let mut firsts = self
            .first_events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let identity = format!("{event}:{key}");
        if !firsts.insert((scope.to_string(), identity)) {
            return false;
        }
        drop(firsts);
        self.emit_with_business_attribution_identity(
            event,
            path,
            reason_code,
            detail,
            business_attribution_identity,
        );
        true
    }

    /// Emit an event at most once per process.  Returns `true` when it emitted
    /// (the first occurrence); subsequent calls are no-ops.  Used for
    /// first-milestone events such as `first_direct_probe_sent`.
    pub fn emit_first(
        &self,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: Option<String>,
    ) -> bool {
        self.emit_first_scoped("", event, path, reason_code, detail)
    }

    /// Record the durable first-usable summary and its event-ring milestone as
    /// one deduplicated commit. Callers must invoke this only after the
    /// authoritative PeerConnection state transition returned `true`.
    #[allow(clippy::too_many_arguments)]
    pub fn emit_first_usable(
        &self,
        peer_id: &str,
        generation: u64,
        path: &str,
        reason_code: Option<&str>,
        detail: Option<String>,
        business_sent: bool,
        business_received: bool,
        business_exchange: bool,
        relay_id: Option<&str>,
        relay_connection_id: Option<u64>,
    ) -> bool {
        let scope = format!("peer:{peer_id}:{generation}");
        let mut firsts = self
            .first_events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if !firsts.insert((scope, "first_usable_path:first_usable_path".to_string())) {
            return false;
        }
        drop(firsts);

        let fields = detail
            .as_deref()
            .map(parse_detail_fields)
            .unwrap_or_default();
        let (at_ms, transition_revision) = self.record_event(
            "first_usable_path",
            Some(path),
            reason_code,
            detail.clone(),
            None,
        );
        let ready_key = (peer_id.to_string(), generation);
        let relay_ready_timing = self
            .relay_ready_timing
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&ready_key)
            .filter(|timing| {
                path != "relay"
                    || (relay_connection_id.is_some()
                        && timing.relay_id.is_some()
                        && timing.relay_id.as_deref() == relay_id.or(fields.relay_id.as_deref())
                        && timing.relay_connection_id == relay_connection_id)
            })
            .cloned();
        let relay_ready_at_ms = relay_ready_timing.as_ref().map(|timing| timing.at_ms);
        let first_usable_delta_ms = relay_ready_at_ms
            .filter(|ready_at_ms| at_ms >= *ready_at_ms)
            .map(|ready_at_ms| at_ms.saturating_sub(ready_at_ms));
        let summary = FirstUsableEvidenceSummary {
            schema_version: FIRST_USABLE_SUMMARY_SCHEMA_VERSION,
            peer_id: peer_id.to_string(),
            path: path.to_string(),
            network_generation: generation,
            first_usable_at_ms: at_ms,
            transition_revision,
            relay_ready_at_ms,
            first_usable_delta_ms,
            direct_first_remaining_ms_at_relay_ready: relay_ready_timing
                .and_then(|timing| timing.direct_first_remaining_ms),
            business_sent,
            business_received,
            business_exchange,
            relay_id: relay_id.map(str::to_string).or(fields.relay_id),
            relay_connection_id,
            reason_code: reason_code.map(str::to_string),
            source: "authoritative_business_ingress_commit".to_string(),
        };
        let mut summaries = self
            .first_usable_summaries
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        summaries.push_back(summary);
        while summaries.len() > FIRST_USABLE_SUMMARY_MAX_ENTRIES {
            summaries.pop_front();
        }
        drop(summaries);
        info!(
            event = "first_usable_path",
            run_id = ?self.run_id,
            corr_id = %self.correlation_id,
            t_ms = at_ms,
            path = path,
            reason_code = reason_code,
            peer_id = peer_id,
            generation,
            transition_revision,
            business_sent,
            business_received,
            business_exchange,
            "first_usable_path run_id={:?} corr_id={} t_ms={} peer_id={} generation={} path={} transition_revision={} business_sent={} business_received={} business_exchange={}",
            self.run_id,
            self.correlation_id,
            at_ms,
            peer_id,
            generation,
            path,
            transition_revision,
            business_sent,
            business_received,
            business_exchange,
        );
        true
    }

    /// Serialize the bounded event ring for diagnostics.
    pub fn snapshot(&self) -> ConnectionTimelineDiagnostics {
        let events = self
            .events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .iter()
            .cloned()
            .collect();
        ConnectionTimelineDiagnostics {
            run_id: self.run_id.clone(),
            correlation_id: self.correlation_id.clone(),
            events,
            first_usable_summaries: self
                .first_usable_summaries
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .iter()
                .cloned()
                .collect(),
            hot_path_observations: HotPathObservationCounts {
                responder_binding_contended: self.hot_path_observations
                    [HotPathObservation::ResponderBindingContended as usize]
                    .load(Ordering::Relaxed),
                responder_binding_stale: self.hot_path_observations
                    [HotPathObservation::ResponderBindingStale as usize]
                    .load(Ordering::Relaxed),
                direct_ingress_contended: self.hot_path_observations
                    [HotPathObservation::DirectIngressContended as usize]
                    .load(Ordering::Relaxed),
                direct_ingress_stale: self.hot_path_observations
                    [HotPathObservation::DirectIngressStale as usize]
                    .load(Ordering::Relaxed),
                business_ingress_deferred: self.hot_path_observations
                    [HotPathObservation::BusinessIngressDeferred as usize]
                    .load(Ordering::Relaxed),
                business_ingress_stale: self.hot_path_observations
                    [HotPathObservation::BusinessIngressStale as usize]
                    .load(Ordering::Relaxed),
                outbound_flush_batches: self.hot_path_observations
                    [HotPathObservation::OutboundFlushBatch as usize]
                    .load(Ordering::Relaxed),
                matched_ack_validation_queued: self.hot_path_observations
                    [HotPathObservation::MatchedAckValidationQueued as usize]
                    .load(Ordering::Relaxed),
                matched_ack_validation_coalesced: self.hot_path_observations
                    [HotPathObservation::MatchedAckValidationCoalesced as usize]
                    .load(Ordering::Relaxed),
                matched_ack_validation_backpressured: self.hot_path_observations
                    [HotPathObservation::MatchedAckValidationBackpressured as usize]
                    .load(Ordering::Relaxed),
                matched_ack_validation_inactive: self.hot_path_observations
                    [HotPathObservation::MatchedAckValidationInactive as usize]
                    .load(Ordering::Relaxed),
            },
            hard_hard_terminal_summaries: self
                .hard_hard_terminal_summaries
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .iter()
                .cloned()
                .collect(),
        }
    }
}

#[derive(Default)]
struct TimelineDetailFields {
    peer_id: Option<String>,
    connection_generation: Option<u64>,
    path_id: Option<String>,
    relay_id: Option<String>,
    relay_region: Option<String>,
    relay_connection_id: Option<u64>,
    direct_first_remaining_ms: Option<u64>,
}

fn safe_test_run_id() -> Option<String> {
    let value = std::env::var("P2WLAN_TEST_RUN_ID").ok()?;
    let value = value.trim();
    if value.is_empty()
        || value.len() > 128
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"_.:-".contains(&byte))
    {
        return None;
    }
    Some(value.to_string())
}

fn detail_value(detail: &str, keys: &[&str]) -> Option<String> {
    detail.split_whitespace().find_map(|part| {
        let (key, value) = part.split_once('=')?;
        if !keys.contains(&key) {
            return None;
        }
        let value = value.trim_matches(|ch: char| matches!(ch, ',' | ';' | ')' | ']' | '"' | '\''));
        (!value.is_empty()).then(|| value.to_string())
    })
}

fn parse_detail_fields(detail: &str) -> TimelineDetailFields {
    TimelineDetailFields {
        peer_id: detail_value(detail, &["peer_id", "peer"]),
        connection_generation: detail_value(detail, &["connection_generation", "generation"])
            .and_then(|value| value.parse().ok()),
        path_id: detail_value(detail, &["path_id"]),
        relay_id: detail_value(detail, &["relay_id", "relay_endpoint", "endpoint"]),
        relay_region: detail_value(detail, &["relay_region", "region"]),
        relay_connection_id: detail_value(detail, &["relay_connection_id"])
            .and_then(|value| value.strip_prefix("Some(").unwrap_or(&value).parse().ok()),
        direct_first_remaining_ms: detail_value(detail, &["direct_first_remaining_ms"])
            .and_then(|value| value.parse().ok()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hot_path_counters_remain_exact_without_packet_rate_status_revisions() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        let bus = crate::diagnostics::StatusEventBus::new();
        timeline.set_status_event_bus(bus.clone());
        let details_built = AtomicU64::new(0);
        for _ in 0..1_000 {
            timeline.observe_hot_path(
                HotPathObservation::DirectIngressContended,
                Some("direct"),
                Some("session_evidence_fence_contended"),
                || {
                    details_built.fetch_add(1, Ordering::Relaxed);
                    "peer=node-b".to_string()
                },
            );
            timeline.record_outbound_flush_batch();
            timeline.count_hot_path(HotPathObservation::MatchedAckValidationInactive);
        }
        timeline.observe_hot_path(
            HotPathObservation::DirectIngressStale,
            Some("direct"),
            Some("session_replaced_or_removed"),
            || "peer=node-b".to_string(),
        );

        let snapshot = timeline.snapshot();
        assert_eq!(
            snapshot.hot_path_observations.direct_ingress_contended,
            1_000
        );
        assert_eq!(snapshot.hot_path_observations.direct_ingress_stale, 1);
        assert_eq!(snapshot.hot_path_observations.outbound_flush_batches, 1_000);
        assert_eq!(
            snapshot
                .hot_path_observations
                .matched_ack_validation_inactive,
            1_000
        );
        // Powers of two through 512 produce ten samples; the stale category
        // starts independently at one. Exact counters do not churn /events.
        assert_eq!(details_built.load(Ordering::Relaxed), 10);
        assert_eq!(snapshot.events.len(), 11);
        assert_eq!(bus.current_seq(), 11);
        assert_eq!(snapshot.events[0].event, "session_evidence_contended");
        assert_eq!(snapshot.events[10].event, "stale_session_evidence");
    }

    #[test]
    fn timeline_events_are_bounded_and_serde_round_trip() {
        let timeline = ConnectionTimeline::new("node-a", 0x1234);
        assert_eq!(timeline.correlation_id(), "node-a-1234");
        timeline.emit("daemon_started", None, None, None);
        timeline.emit(
            "relay_transport_connected",
            Some("relay"),
            None,
            Some("endpoint=tcp://relay.test:18081".to_string()),
        );
        timeline.emit(
            "relay_unavailable_or_first_packet_expired",
            None,
            Some("path_unavailable"),
            None,
        );
        let snapshot = timeline.snapshot();
        assert_eq!(snapshot.correlation_id, "node-a-1234");
        assert_eq!(snapshot.events.len(), 3);
        // Serde round-trips and preserves every field.
        let json = serde_json::to_string(&snapshot).unwrap();
        let decoded: ConnectionTimelineDiagnostics = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded.correlation_id, "node-a-1234");
        assert_eq!(decoded.events.len(), 3);
        assert_eq!(decoded.events[0].event, "daemon_started");
        // at_ms is a relative startup time: later events are never earlier.
        assert!(decoded.events[1].at_ms >= decoded.events[0].at_ms);
        assert_eq!(decoded.events[1].path.as_deref(), Some("relay"));
        assert_eq!(
            decoded.events[1].relay_id.as_deref(),
            Some("tcp://relay.test:18081")
        );
        assert_eq!(
            decoded.events[2].reason_code.as_deref(),
            Some("path_unavailable")
        );
        // New/old JSON both deserialize: a legacy empty snapshot still parses.
        let empty: ConnectionTimelineDiagnostics =
            serde_json::from_str(r#"{"correlation_id":"x","events":[]}"#).unwrap();
        assert!(empty.events.is_empty());
    }

    #[test]
    fn direct_business_milestones_preserve_exact_path_identity() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        let identity = HardHardBusinessAttributionIdentity {
            validation_session_id: 11,
            direct_commit_sequence: 3,
            transport_instance_id: 30,
            socket_index: 4097,
        };
        assert!(
            timeline.emit_first_scoped_with_business_attribution_identity(
                "peer:node-b:5",
                "direct_commit=3 socket=4097",
                "business_ingress_observed",
                Some("direct"),
                None,
                None,
                Some(identity),
            )
        );
        let snapshot = timeline.snapshot();
        assert_eq!(
            snapshot.events[0].business_attribution_identity,
            Some(identity)
        );
        let encoded = serde_json::to_string(&snapshot).unwrap();
        assert!(encoded.contains("\"direct_commit_sequence\":3"));
        assert!(encoded.contains("\"transport_instance_id\":30"));
    }

    #[test]
    fn timeline_emit_first_fires_only_once() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        assert!(timeline.emit_first("first_direct_probe_sent", Some("direct"), None, None));
        assert!(!timeline.emit_first("first_direct_probe_sent", Some("direct"), None, None));
        // A DIFFERENT event is still a first occurrence.
        assert!(timeline.emit_first("first_usable_path", Some("relay"), None, None));
        let snapshot = timeline.snapshot();
        let direct_count = snapshot
            .events
            .iter()
            .filter(|event| event.event == "first_direct_probe_sent")
            .count();
        assert_eq!(direct_count, 1);
    }

    #[test]
    fn timeline_emit_first_scoped_dedupes_per_peer_and_generation() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        // The same milestone for the same peer + generation fires exactly once.
        assert!(timeline.emit_first_scoped(
            "peer:node-b:3",
            "first_usable_path",
            Some("relay"),
            None,
            None
        ));
        assert!(!timeline.emit_first_scoped(
            "peer:node-b:3",
            "first_usable_path",
            Some("relay"),
            None,
            None
        ));
        // A NEW generation of the SAME peer still emits (never process-global).
        assert!(timeline.emit_first_scoped(
            "peer:node-b:4",
            "first_usable_path",
            Some("relay"),
            None,
            None
        ));
        // A DIFFERENT peer emits too.
        assert!(timeline.emit_first_scoped(
            "peer:node-c:3",
            "first_usable_path",
            Some("direct"),
            None,
            None
        ));
        let snapshot = timeline.snapshot();
        let usable = snapshot
            .events
            .iter()
            .filter(|event| event.event == "first_usable_path")
            .count();
        assert_eq!(
            usable, 3,
            "three distinct peer+generation scopes must each emit once"
        );
    }

    #[test]
    fn timeline_emit_first_scoped_with_key_keeps_path_race_evidence() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        let scope = "peer:node-b:7";

        assert!(timeline.emit_first_scoped_with_key(
            scope,
            "path=direct relay_connection_id=none usable=false",
            "business_ingress_observed",
            Some("direct"),
            Some("first_usable_not_recorded"),
            Some("peer=node-b generation=7".to_string()),
        ));
        assert!(!timeline.emit_first_scoped_with_key(
            scope,
            "path=direct relay_connection_id=none usable=false",
            "business_ingress_observed",
            Some("direct"),
            Some("first_usable_not_recorded"),
            None,
        ));
        // A later Relay ingress is a distinct, useful transition even though
        // the scope is unchanged.  This is the exact Direct-first/Relay-later
        // race that must remain diagnosable after a WireGuard replay rejection.
        assert!(timeline.emit_first_scoped_with_key(
            scope,
            "path=relay relay_connection_id=12 usable=true",
            "business_ingress_observed",
            Some("relay"),
            Some("first_usable_recorded"),
            Some("peer=node-b generation=7 relay_id=relay.test".to_string()),
        ));

        let events = timeline.snapshot().events;
        let observed: Vec<_> = events
            .iter()
            .filter(|event| event.event == "business_ingress_observed")
            .collect();
        assert_eq!(observed.len(), 2);
        assert_eq!(observed[0].path.as_deref(), Some("direct"));
        assert_eq!(observed[1].path.as_deref(), Some("relay"));
        assert_eq!(observed[1].relay_id.as_deref(), Some("relay.test"));
    }

    #[test]
    fn first_usable_summary_is_revision_fenced_and_deduplicated() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        timeline.set_status_event_bus(crate::diagnostics::StatusEventBus::new());
        timeline.emit(
            "relay_transport_ready_peer",
            Some("relay"),
            None,
            Some(
                "peer=node-b generation=7 relay_endpoint=relay.test relay_connection_id=12 direct_first_remaining_ms=4200".to_string(),
            ),
        );
        assert!(timeline.emit_first_usable(
            "node-b",
            7,
            "relay",
            None,
            Some("peer=node-b generation=7 ingress=relay:relay.test".to_string()),
            true,
            true,
            true,
            Some("relay.test"),
            Some(12),
        ));
        assert!(!timeline.emit_first_usable(
            "node-b",
            7,
            "relay",
            None,
            None,
            true,
            true,
            true,
            Some("relay.test"),
            Some(12),
        ));
        let snapshot = timeline.snapshot();
        assert_eq!(snapshot.first_usable_summaries.len(), 1);
        let summary = &snapshot.first_usable_summaries[0];
        assert_eq!(summary.schema_version, FIRST_USABLE_SUMMARY_SCHEMA_VERSION);
        assert_eq!(summary.transition_revision, 2);
        assert_eq!(summary.direct_first_remaining_ms_at_relay_ready, Some(4200));
        assert_eq!(
            snapshot
                .events
                .iter()
                .find(|event| event.event == "relay_transport_ready_peer")
                .and_then(|event| event.direct_first_remaining_ms),
            Some(4200)
        );
        assert_eq!(
            snapshot
                .events
                .iter()
                .find(|event| event.event == "first_usable_path")
                .and_then(|event| event.transition_revision),
            Some(2)
        );
        let relay_ready_at_ms = summary.relay_ready_at_ms.expect("relay ready timestamp");
        assert!(summary.first_usable_at_ms >= relay_ready_at_ms);
        assert_eq!(
            summary.first_usable_delta_ms,
            Some(summary.first_usable_at_ms - relay_ready_at_ms)
        );
        assert!(summary.business_sent && summary.business_received && summary.business_exchange);
    }

    #[test]
    fn relay_readiness_does_not_cross_transport_incarnations() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        timeline.emit(
            "relay_transport_ready_peer",
            Some("relay"),
            None,
            Some("peer=node-b generation=7 relay_endpoint=relay.test relay_connection_id=Some(12) direct_first_remaining_ms=99".to_string()),
        );
        assert!(timeline.emit_first_usable(
            "node-b",
            7,
            "relay",
            None,
            None,
            true,
            true,
            true,
            Some("relay.test"),
            Some(13),
        ));
        let snapshot = timeline.snapshot();
        assert_eq!(snapshot.first_usable_summaries.len(), 1);
        let summary = &snapshot.first_usable_summaries[0];
        assert_eq!(summary.relay_connection_id, Some(13));
        assert_eq!(summary.relay_ready_at_ms, None);
        assert_eq!(summary.first_usable_delta_ms, None);
        assert_eq!(summary.direct_first_remaining_ms_at_relay_ready, None);
    }

    #[test]
    fn only_direct_can_reuse_ready_timing_without_a_relay_identity() {
        for (path, eligible) in [("relay", false), ("direct", true)] {
            let timeline = ConnectionTimeline::new("node-a", 0);
            timeline.emit(
                "relay_transport_ready_peer",
                Some("relay"),
                None,
                Some("peer=node-b generation=7 relay_endpoint=relay.test relay_connection_id=None direct_first_remaining_ms=17".to_string()),
            );
            assert!(timeline.emit_first_usable(
                "node-b",
                7,
                path,
                None,
                None,
                true,
                true,
                true,
                Some("relay.test"),
                None,
            ));
            let snapshot = timeline.snapshot();
            let summary = &snapshot.first_usable_summaries[0];
            assert_eq!(summary.relay_ready_at_ms.is_some(), eligible);
            assert_eq!(summary.first_usable_delta_ms.is_some(), eligible);
        }
    }

    #[test]
    fn first_usable_summary_survives_event_ring_eviction() {
        let timeline = ConnectionTimeline::new("node-a", 0);
        timeline.emit(
            "relay_transport_ready_peer",
            Some("relay"),
            None,
            Some("peer=node-b generation=9 relay_endpoint=relay.test".to_string()),
        );
        assert!(timeline.emit_first_usable(
            "node-b",
            9,
            "relay",
            None,
            Some("peer=node-b generation=9 ingress=relay:relay.test".to_string()),
            false,
            true,
            false,
            Some("relay.test"),
            None,
        ));
        for _ in 0..(TIMELINE_MAX_EVENTS + 8) {
            timeline.emit("diagnostic_noise", None, None, None);
        }
        let snapshot = timeline.snapshot();
        assert!(!snapshot
            .events
            .iter()
            .any(|event| event.event == "first_usable_path"));
        assert_eq!(snapshot.first_usable_summaries.len(), 1);
        assert_eq!(snapshot.first_usable_summaries[0].peer_id, "node-b");
        assert_eq!(snapshot.first_usable_summaries[0].network_generation, 9);
    }

    #[test]
    fn control_reconnect_counter_survives_timeline_eviction() {
        let timeline = ConnectionTimeline::new("node-a", 0);

        // The first registration is the initial connection, not a reconnect.
        timeline.emit("control_registered", None, None, None);
        for _ in 0..TIMELINE_MAX_EVENTS {
            timeline.record_event("diagnostic_noise", None, None, None, None);
        }
        // The initial registration has been evicted from the bounded ring.
        timeline.emit("control_registered", None, None, None);

        assert_eq!(
            timeline
                .snapshot()
                .events
                .iter()
                .filter(|event| event.event == "control_registered")
                .count(),
            1
        );
        assert_eq!(timeline.control_reconnects(), 1);
    }
}
