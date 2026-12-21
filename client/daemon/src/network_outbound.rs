//! Network outbound path selection: choose direct UDP vs relay fallback for

//! each encrypted peer packet and forward it over the selected path.

//!

//! The outbound worker is a bounded, event-driven PER-PEER actor.  It receives

//! RAW (unencrypted) routed packets from the TUN dataplane, NOT

//! already-encrypted packets.  The worker is the ONLY place that encrypts

//! business packets, and it does so ONLY when the peer's path is usable —

//! this enforces the four ordering invariants:

//!

//!   1. A business packet for a peer whose path is not yet usable is parked as

//!      PLAINTEXT (`PendingPacket::Plain`): it is never encrypted, never

//!      occupies a WireGuard counter, and never holds the peer's emit lock.

//!   2. Relay probes, relay ACKs and direct-validation control packets use the

//!      `encrypt_and_emit_outbound` control lane and are therefore never

//!      blocked by parked business traffic: a parked packet holds no lock.

//!   3. Once a business packet IS encrypted, the per-peer emit lock is held

//!      from encryption through the ACTUAL send (UDP datagram or relay frame),

//!      so wire order == WireGuard counter order per peer.  A control packet

//!      encrypted later can only have a HIGHER counter and is sent only after

//!      the earlier packet's send completed — a low counter can never fall

//!      behind a higher counter into the receiver's replay window.

//!      A retry releases the guard and re-encrypts from plaintext.

//!   4. Plaintext traffic stays FIFO within its class. QoS can schedule

//!      classes before encryption, and retries re-park at the front of their

//!      class.

//!

//! Every peer with queued packets shares ONE startup deadline per peer +

//! generation, the queue is flushed event-driven on RelayPeerConfirmed /

//! DirectConfirmed. Loss decisions carry structured events. Aggregate drops

//! in `/status.stats.outbound_drops` and detailed peer/generation attribution

//! are attempted within the report owner's deadline; unfinished accounting

//! is explicitly unknown. Transient attempts use `outbound_send_failures`.

#[cfg(test)]
use std::collections::HashSet;
use std::collections::{HashMap, VecDeque};

use std::net::SocketAddr;

use std::sync::atomic::{AtomicBool, Ordering};

use std::sync::Arc;

use std::time::{Duration, Instant};

use p2pnet_tun::{IpPacket, Ipv4Packet, Protocol};

use tokio::sync::{mpsc, watch, RwLock};

use tokio::task::JoinSet;

use tokio::time::{interval, timeout, MissedTickBehavior};

use tracing::{debug, warn};

use crate::connection_timeline::ConnectionTimeline;

use crate::dataplane::{global_dataplane_profiler, DataplaneTailMetrics, OutboundPacket};

use crate::peer::{
    ActiveBusinessPath, ActivePathSnapshot, NetworkPath, PathSelection, PeerManager,
    REASON_DIRECT_SEND_FAILED, REASON_PATH_UNAVAILABLE,
};

use crate::relay::RelayTransport;

use crate::request_carriage::{
    EncryptedRequestDelivery, RawOutboundReceiver, RawRequestDelivery, RequestEncryptionAttempt,
};
use crate::transport::{EncryptedPeerPacket, WireGuardTransport};

use crate::udp::{
    DirectBusinessBudgetGate, DirectBusinessUdpSendError, PreparedDirectBusinessSend, UdpTransport,
};

const OUTBOUND_RETRY_DELAY: Duration = Duration::from_millis(50);

/// A contended deadline observation/commit is advisory work and must never
/// join the fair connection-map queue. Retry promptly while remaining
/// cancellable by daemon shutdown and lifecycle wakeups.
const DIRECT_FIRST_DEADLINE_RETRY: Duration = Duration::from_millis(10);

/// Own DirectFirst wall-clock progression independently of application
/// traffic. Without this task an idle peer could wait forever: the validation
/// harness (and a real app with no queued packets yet) waits for an active
/// path, while the old deadline was advanced only from the packet admission
/// path. The path reducer remains the sole authority; this task only submits
/// the typed deadline event under its exact current epoch.
pub(crate) async fn run_direct_first_deadline_loop(
    peers: Arc<PeerManager>,
    mut shutdown_rx: watch::Receiver<bool>,
) {
    let mut changes = peers.subscribe_direct_first_deadline_changes();
    loop {
        if *shutdown_rx.borrow_and_update() {
            return;
        }
        let deadline = match peers.try_next_direct_first_deadline() {
            Ok(deadline) => deadline,
            Err(()) => {
                tokio::select! {
                    _ = tokio::time::sleep(DIRECT_FIRST_DEADLINE_RETRY) => {}
                    changed = changes.changed() => {
                        if changed.is_err() { return; }
                    }
                    changed = shutdown_rx.changed() => {
                        if changed.is_err() || *shutdown_rx.borrow_and_update() { return; }
                    }
                }
                continue;
            }
        };
        let Some(deadline) = deadline else {
            tokio::select! {
                changed = changes.changed() => {
                    if changed.is_err() { return; }
                }
                changed = shutdown_rx.changed() => {
                    if changed.is_err() || *shutdown_rx.borrow_and_update() { return; }
                }
            }
            continue;
        };

        tokio::select! {
            _ = tokio::time::sleep_until(tokio::time::Instant::from_std(deadline)) => {
                loop {
                    // Commit against the deadline that actually fired.  This
                    // is both monotonic and deterministic under Tokio's
                    // paused-time tests; contention is a scheduling delay,
                    // not a reason to rewrite the authoritative deadline.
                    match peers.try_advance_direct_first_deadlines_at(deadline) {
                        Ok(_) => break,
                        Err(()) => {
                            tokio::select! {
                                _ = tokio::time::sleep(DIRECT_FIRST_DEADLINE_RETRY) => {}
                                changed = changes.changed() => {
                                    if changed.is_err() { return; }
                                    break;
                                }
                                changed = shutdown_rx.changed() => {
                                    if changed.is_err() || *shutdown_rx.borrow_and_update() { return; }
                                }
                            }
                        }
                    }
                }
            }
            changed = changes.changed() => {
                if changed.is_err() { return; }
            }
            changed = shutdown_rx.changed() => {
                if changed.is_err() || *shutdown_rx.borrow_and_update() { return; }
            }
        }
    }
}

/// Bound a single path send so a stalled relay TCP write can never block the
/// shared outbound worker (per-peer waits are already event-driven; this
/// bounds the physical operation). Preparation has its own bounded admission
/// phase; the per-peer emit guard can span both phases. Once physical handoff
/// starts, its timeout is terminal and never replays the same ciphertext.
const OUTBOUND_SEND_TIMEOUT: Duration = Duration::from_secs(2);

/// A packet that has reached a usable-path actor may not remain in retry
/// limbo. This is a loss boundary, not an attempt to hide a slow relay by
/// increasing its timeout.
pub(crate) const OUTBOUND_DELIVERY_DEADLINE: Duration = Duration::from_secs(3);

/// Cadence of the outbound maintenance ticker (deadline expiry, peer
/// offline / generation-change cancellation, paced retries).
pub(crate) const OUTBOUND_MAINTENANCE_INTERVAL: Duration = Duration::from_millis(100);

/// Bounds for each FIFO owner of a peer. The actor may hold live arrivals
/// while the sole per-peer task owns the older batch, so two bounded batches
/// can coexist. Completion merges them under these same limits; these are
/// not a combined whole-peer or whole-pipeline resource ceiling.
// A relay validation round can contain one 256-packet request burst and the
// matching 256-packet echo burst.  The flush task owns part of the FIFO while
// new TUN packets continue arriving, so the live ingress queue needs room for
// the complete bidirectional burst without evicting its tail. Control and
// handshake packets use a separate lane, so they consume none of this bound.
// The independent 2 MiB cap prevents one owner from filling the limit with
// maximum-size IP packets.
const MAX_PENDING_PACKETS_PER_PEER: usize = 512;

const MAX_PENDING_BYTES_PER_PEER: usize = 2 * 1024 * 1024;

/// Maximum packets sent from ONE peer's queue in a single flush pass. Flushes
/// for different peers run concurrently; this bound still prevents one
/// peer's large queue from monopolising the shared transport locks.
// Keep a bounded batch so a large peer cannot monopolise the actor, while
// allowing a normal 65/96/256 packet burst to make progress without spending
// most of its delivery deadline on scheduler turns.  Different peers are
// still flushed as independent futures below, so this does not trade away
// cross-peer fairness.
const MAX_FLUSH_PER_PEER_PER_TICK: usize = 64;

/// Socket readiness can be a false positive. Bound immediate retries as well
/// as their time budget before returning to the paced maintenance fallback.
const MAX_DIRECT_WRITABLE_RETRIES_PER_FLUSH: usize = 4;

/// Stable reason code emitted when the first business packet has no usable
/// path because the daemon is configured direct-only (no relay candidates are
/// configured or expected).  Kept distinct from a relay startup timeout so the
/// operator can tell "relay not configured" apart from "relay not up in time".
pub(crate) const REASON_DIRECT_ONLY_NO_RELAY: &str = "direct_only_no_relay";

/// Stable reason code emitted when a packet is dropped because the peer's
/// shared relay/direct startup deadline expired with no usable path.
pub(crate) const REASON_RELAY_STARTUP_WAIT_EXPIRED: &str = "relay_startup_wait_expired";

/// Stable reason code for a pending packet dropped because the per-peer queue
/// exceeded its packet/byte bound.
pub(crate) const REASON_OUTBOUND_QUEUE_FULL: &str = "outbound_queue_full";
pub(crate) const REASON_OUTBOUND_QOS_EXPIRED: &str = "outbound_qos_expired";

/// Stable reason code for a waiting peer that went offline.
pub(crate) const REASON_OUTBOUND_PEER_OFFLINE: &str = "outbound_peer_offline";

/// Stable reason code for a waiting peer whose local network generation
/// advanced mid-wait (old NAT mappings are invalid; the wait restarts fresh).
pub(crate) const REASON_OUTBOUND_GENERATION_CHANGED: &str = "outbound_generation_changed";

/// Stable reason code for a relay send attempt that failed transiently
/// (counted as an ATTEMPT in `/status.stats.outbound_send_failures`; the
/// packet is re-parked and retried, never silently discarded).
pub(crate) const REASON_RELAY_SEND_NOT_HANDED: &str = "relay_send_not_handed";

pub(crate) const REASON_RELAY_DELIVERY_UNCERTAIN: &str = "relay_delivery_uncertain";

pub(crate) const REASON_DIRECT_DELIVERY_UNCERTAIN: &str = "direct_delivery_uncertain";

pub(crate) const REASON_OUTBOUND_ENCRYPT_FAILED: &str = "outbound_encrypt_failed";

pub(crate) const REASON_OUTBOUND_ADMISSION_TIMEOUT: &str = "outbound_pre_handoff_admission_timeout";

pub(crate) const REASON_OUTBOUND_SESSION_NOT_READY: &str = "outbound_session_not_ready";

pub(crate) const REASON_OUTBOUND_DELIVERY_DEADLINE: &str = "outbound_delivery_deadline_expired";

/// Stable terminal reason for plaintext packets still owned by the worker
/// when its ingress/watch channels close.  A worker shutdown is a lifecycle
/// boundary, not permission to let its per-peer queues disappear silently.
pub(crate) const REASON_OUTBOUND_WORKER_STOPPED: &str = "outbound_worker_stopped";

pub(crate) const REASON_DIRECT_BUDGET_PENDING: &str = "direct_business_budget_pending";

pub(crate) const REASON_DIRECT_BUDGET_STALE: &str = "direct_business_budget_stale";

pub(crate) const REASON_DIRECT_BUDGET_OVERSIZE: &str = "direct_business_budget_oversize";

pub(crate) const REASON_DIRECT_CIPHERTEXT_OVERSIZE: &str = "direct_business_ciphertext_oversize";

pub(crate) const REASON_DIRECT_BUSINESS_EMSGSIZE: &str = "direct_business_emsgsize";

const REASON_DIRECT_PADDING_EMSGSIZE: &str = "direct_business_padding_emsgsize";

pub(crate) const REASON_DIRECT_LOCAL_BACKPRESSURE: &str = "direct_business_local_backpressure";

pub(crate) const REASON_DIRECT_LOCAL_BACKPRESSURE_DEADLINE: &str =
    "direct_business_local_backpressure_deadline_expired";

pub(crate) const REASON_DIRECT_BUDGET_REROUTE_EXHAUSTED: &str =
    "direct_business_budget_reroute_exhausted";

pub(crate) const REASON_DIRECT_BUSINESS_MALFORMED: &str = "direct_business_malformed_ip";

pub(crate) const REASON_IPV6_BUDGET_BELOW_MINIMUM_MTU: &str = "ipv6_budget_below_minimum_mtu";

pub(crate) const REASON_ORIGINAL_ECHO_SOURCE_CONTENDED: &str = "original_echo_source_contended";
const REASON_ORIGINAL_ECHO_ENCRYPTION_CONTENDED: &str = "original_echo_encryption_contended";

/// Outcome of handing one business packet to the network.
enum SendOutcome {
    /// The packet was handed to the selected transport.
    Sent,
    /// The send failed before transport handoff; retry from plaintext with a
    /// newly allocated counter.
    Retryable(RetryableSendFailure),
    /// Delivery status is uncertain; terminally account the packet and drop
    /// the ciphertext after releasing the emit lock.
    Terminal(TerminalSendFailure),
    DirectBudgetStale {
        reason: String,
    },
    DirectPaddingRejected {
        reason: String,
    },
    /// The local send is known not to have handed off any bytes. This is
    /// neither path/budget staleness nor a Direct-health signal and must
    /// never enter Relay fallback.
    RetryableLocalBackpressure {
        reason: String,
        /// Only exact UDP WouldBlock carries readiness. Publication contention
        /// keeps the original paced retry without inventing a socket signal.
        socket: Option<Arc<tokio::net::UdpSocket>>,
    },
    LocalMtuFailure {
        reason_code: &'static str,
        reason: String,
        inner_ip_mtu: u32,
    },
}

enum RetryableSendFailure {
    NoSelectedPath {
        reason: String,
        reason_code: &'static str,
    },
    RelaySendNotHanded {
        err: String,
    },
}

enum TerminalSendFailure {
    DeliveryUncertain { reason: &'static str, err: String },
}

/// Result of an already-encrypted packet attempt on a confirmed Direct path.
/// A successful UDP `send_to` is only a local kernel handoff, not a peer ACK;
/// once it succeeds the WireGuard counter is consumed and the same ciphertext
/// must never be replayed through Relay.
enum DirectSendOutcome {
    /// No datagram was handed to the local kernel. The counter can still be
    /// handed to a confirmed Relay without replaying it.
    NotHanded { err: String },
    /// The kernel accepted the datagram; peer delivery remains unknown.
    HandoffAccepted,
    /// The result cannot be safely replayed through another path.
    DeliveryUncertain { err: String },
    /// The local kernel synchronously rejected the datagram with EMSGSIZE.
    /// No handoff occurred, but this must not count as path-health failure or
    /// trigger a Relay fallback.
    PacketTooLarge { err: String },
}

struct DirectBusinessSendPlan {
    udp: UdpTransport,
    prepared: PreparedDirectBusinessSend,
}

use fast_path::FastPathAttempt;

impl RetryableSendFailure {
    fn reason_code(&self) -> &'static str {
        match self {
            RetryableSendFailure::NoSelectedPath { reason_code, .. } => reason_code,
            RetryableSendFailure::RelaySendNotHanded { .. } => REASON_RELAY_SEND_NOT_HANDED,
        }
    }

    fn reason(&self) -> String {
        match self {
            Self::NoSelectedPath { reason, .. } => reason.clone(),
            Self::RelaySendNotHanded { err } => err.clone(),
        }
    }
}

pub(crate) use queue::RelayStartupWait;

use diagnostics::overlay_packet_identity;

use diagnostics::raw_packet_summary;

use diagnostics::complete_inner_ip_packet_len;

use fast_path::try_lan_direct_fast_path;

#[cfg(test)]
pub(crate) use queue::run_network_outbound;
pub(crate) use queue::run_network_outbound_with_request_carriage;

/// Outcome of encrypting and sending one RAW packet.
enum EncryptSendOutcome {
    Sent,
    SentWithTuning(Vec<RawRequestDelivery>),
    BudgetPending {
        packet: RawRequestDelivery,
        reason: String,
    },
    Retryable {
        packet: RawRequestDelivery,
        reason_code: &'static str,
        reason: String,
    },
    RetryableLocalBackpressure {
        packet: RawRequestDelivery,
        reason: String,
        socket: Option<Arc<tokio::net::UdpSocket>>,
    },
    Terminal {
        packet: RawRequestDelivery,
        reason_code: &'static str,
        reason: String,
    },
}

use send::encrypt_then_send_with_deadline;

use direct::direct_business_budget_ready_for_active_path;

use direct::relay_make_before_break_fallback;

#[cfg(test)]
use relay::relay_send_failure;

use diagnostics::record_loss_event;

use relay::send_via_relay;

use direct::send_direct_if_selected;
use direct::send_direct_if_selected_with_origin;
mod diagnostics;
mod direct;
mod fast_path;
mod physical_attempt;
mod preparation_log;
mod queue;
mod relay;
mod send;
use physical_attempt::PhysicalAttempt;

#[cfg(test)]
mod test_support;

#[cfg(test)]
mod path_log_test_entry;
#[cfg(test)]
pub(crate) use path_log_test_entry::one_direct_budget_preparation_without_session_for_test;
#[cfg(test)]
pub(crate) use path_log_test_entry::one_emit_preparation_with_resources_for_test;
#[cfg(test)]
pub(crate) use path_log_test_entry::one_expiring_session_send_for_path_log_test;
#[cfg(test)]
pub(crate) use path_log_test_entry::one_missing_session_send_for_path_log_test;

#[cfg(test)]
pub(crate) use queue::echo_queue_test_support::OriginalEchoQueueForTest;

/// Test entry into the original bounded sender, using genuine carriage input.
#[cfg(test)]
#[allow(clippy::too_many_arguments)]
pub(crate) async fn send_original_for_test(
    packet: RawRequestDelivery,
    transport: &WireGuardTransport,
    peers: &PeerManager,
    generation: u64,
    prefer_direct: bool,
    udp: &RwLock<Option<UdpTransport>>,
    relay: &RwLock<Option<RelayTransport>>,
    relay_expected: bool,
) -> bool {
    let deadline = Instant::now() + OUTBOUND_SEND_TIMEOUT;
    let send = async {
        let mut packet = packet;
        let mut fast_paths = HashMap::new();
        let mut ineligible = HashMap::new();
        loop {
            if Instant::now() >= deadline {
                return false;
            }
            // Echo sources use the original guarded slow boundary. Ordinary
            // LAN attempts retain only plaintext after a safe fast fallback.
            if packet.original_echo().is_some() {
                break;
            }
            // Only an unopened or proven not-handed original A may attempt
            // again. A Full, uncertain or terminal publication ends dispatch.
            if packet
                .binding()
                .and_then(|binding| binding.token().request())
                .is_some_and(|request| {
                    !matches!(request.physical_publication.state(),
                    crate::overlay_requests::PhysicalPublicationState::Idle |
                    crate::overlay_requests::PhysicalPublicationState::DefinitelyNotHanded)
                })
            {
                return false;
            }
            packet = match fast_path::try_lan_direct_fast_path(
                packet,
                transport,
                peers,
                prefer_direct,
                udp,
                &mut fast_paths,
                &mut ineligible,
            ) {
                fast_path::FastPathAttempt::Sent => return true,
                fast_path::FastPathAttempt::Fallback(packet) => packet,
                _ => return false,
            };
            if peers
                .active_direct_path_snapshot(&packet.peer_id, generation, prefer_direct)
                .await
                .is_none()
            {
                break;
            }
            // A real current LAN does not turn a try-lock race into qualified
            // slow Full. Retry the original fenced sender, never ciphertext.
            tokio::task::yield_now().await;
        }
        matches!(
            send::encrypt_then_send_with_deadline(
                packet,
                transport,
                peers,
                generation,
                prefer_direct,
                udp,
                relay,
                relay_expected,
                Some(deadline),
                None
            )
            .await,
            EncryptSendOutcome::Sent | EncryptSendOutcome::SentWithTuning(_)
        )
    };
    tokio::time::timeout_at(tokio::time::Instant::from_std(deadline), send)
        .await
        .unwrap_or(false)
}

/// The unmodified general sender; unmanaged Direct is intentionally Unknown.
#[cfg(test)]
#[allow(clippy::too_many_arguments)]
pub(crate) async fn send_original_slow_for_test(
    packet: RawRequestDelivery,
    transport: &WireGuardTransport,
    peers: &PeerManager,
    generation: u64,
    prefer_direct: bool,
    udp: &RwLock<Option<UdpTransport>>,
    relay: &RwLock<Option<RelayTransport>>,
    relay_expected: bool,
) -> bool {
    matches!(
        send::encrypt_then_send_with_deadline(
            packet,
            transport,
            peers,
            generation,
            prefer_direct,
            udp,
            relay,
            relay_expected,
            Some(Instant::now() + OUTBOUND_SEND_TIMEOUT),
            None,
        )
        .await,
        EncryptSendOutcome::Sent | EncryptSendOutcome::SentWithTuning(_)
    )
}

/// Fixture entry into the original managed slow core, with genuine carriage.
#[cfg(test)]
pub(crate) async fn send_original_managed_for_test(
    packet: RawRequestDelivery,
    transport: &WireGuardTransport,
    peers: &PeerManager,
    udp: &RwLock<Option<UdpTransport>>,
    relay: &RwLock<Option<RelayTransport>>,
) -> bool {
    let deadline = Instant::now() + OUTBOUND_SEND_TIMEOUT;
    tokio::time::timeout_at(tokio::time::Instant::from_std(deadline), async {
        matches!(
            send::encrypt_then_send_with_deadline(
                packet,
                transport,
                peers,
                peers.current_network_generation_sync(),
                true,
                udp,
                relay,
                false,
                Some(deadline),
                None,
            )
            .await,
            EncryptSendOutcome::Sent | EncryptSendOutcome::SentWithTuning(_)
        )
    })
    .await
    .unwrap_or(false)
}
