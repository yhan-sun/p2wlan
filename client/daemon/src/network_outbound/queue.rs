use super::*;
use crate::dataplane::{NetworkOutboundResourceSnapshot, PendingQueueResidence};
use crate::dataplane_resources::{QueueAggregateLease, QueueStage, QueueTotals, ResourceCapture};
use crate::transport_tuning::LocalQueueDropReason;

mod actor;
mod scheduler;
use actor::*;
use scheduler::PacketQueues;

/// Loss metadata travels with the existing FIFO owner, never with retained
/// ciphertext or a second report task. At saturation, reason totals remain
/// exact while generation detail is explicitly omitted.
const MAX_DEFERRED_LOSS_RECORDS: usize = 18;
const AUTO_FEC_CAPACITY_PRESSURE: Duration = Duration::from_millis(150);

struct DeferredLoss {
    generation: Option<u64>,
    reason: QueueLossReason,
    packets: usize,
    bytes: usize,
    counter_complete: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum QueueLossReason {
    QueueFull,
    QosExpired,
    GenerationChanged,
    WorkerStopped,
    DirectOnly,
    StartupExpired,
    Offline,
    DeliveryExpired,
    BackpressureExpired,
}

impl QueueLossReason {
    fn code(self) -> &'static str {
        match self {
            Self::QueueFull => REASON_OUTBOUND_QUEUE_FULL,
            Self::QosExpired => REASON_OUTBOUND_QOS_EXPIRED,
            Self::GenerationChanged => REASON_OUTBOUND_GENERATION_CHANGED,
            Self::WorkerStopped => REASON_OUTBOUND_WORKER_STOPPED,
            Self::DirectOnly => REASON_DIRECT_ONLY_NO_RELAY,
            Self::StartupExpired => REASON_RELAY_STARTUP_WAIT_EXPIRED,
            Self::Offline => REASON_OUTBOUND_PEER_OFFLINE,
            Self::DeliveryExpired => REASON_OUTBOUND_DELIVERY_DEADLINE,
            Self::BackpressureExpired => REASON_DIRECT_LOCAL_BACKPRESSURE_DEADLINE,
        }
    }

    /// Local queue pressure is ordinary packet loss, not evidence of an
    /// unreachable destination. An injected ICMP hard error could terminate
    /// a UDP application or poison a concurrent transport's error state.
    fn emits_unreachable(self) -> bool {
        match self {
            Self::QueueFull | Self::QosExpired | Self::BackpressureExpired => false,
            Self::GenerationChanged
            | Self::WorkerStopped
            | Self::DirectOnly
            | Self::StartupExpired
            | Self::Offline
            | Self::DeliveryExpired => true,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum DirectBudgetReroute {
    Available,
    Used,
    WithoutPadding,
}

/// One queued per-peer packet. The queue intentionally contains plaintext
/// only. An encrypted packet and its emit guard exist only in one lexical send
/// operation; a retry releases the guard and allocates a fresh counter.
pub(super) enum PendingPacket {
    Plain {
        packet: RawRequestDelivery,
        direct_budget_reroute: DirectBudgetReroute,
        local_backpressure_retries: u32,
        pending_residence: Option<PendingQueueResidence>,
    },
}

impl PendingPacket {
    fn observe_residency(
        &mut self,
        capture: Option<&Arc<ResourceCapture>>,
        stage: crate::dataplane_resources::ResidencyStage,
    ) {
        let Self::Plain { packet, .. } = self;
        packet.observe_resources(capture, stage);
    }

    fn relocate_residency(&mut self, stage: crate::dataplane_resources::ResidencyStage) {
        let Self::Plain { packet, .. } = self;
        packet.relocate_resources(stage);
    }

    fn plain(packet: impl Into<RawRequestDelivery>) -> Self {
        let packet = packet.into();
        let pending_residence =
            PendingQueueResidence::start(packet.trace.as_ref().is_some_and(|trace| trace.sampled));
        Self::Plain {
            packet,
            direct_budget_reroute: DirectBudgetReroute::Available,
            local_backpressure_retries: 0,
            pending_residence,
        }
    }

    fn stored_bytes(&self) -> usize {
        match self {
            Self::Plain { packet, .. } => packet.payload().len(),
        }
    }

    fn stored_capacity(&self) -> usize {
        match self {
            Self::Plain { packet, .. } => packet.allocated_payload_capacity(),
        }
    }

    fn raw_packet(&self) -> &[u8] {
        match self {
            Self::Plain { packet, .. } => packet.payload(),
        }
    }

    fn is_tuned_business(&self) -> bool {
        let Self::Plain { packet, .. } = self;
        packet.tunes_transport()
    }

    fn count_local_queue_drop(
        &self,
        tuning: &crate::transport_tuning::Tuning,
        reason: LocalQueueDropReason,
    ) {
        if self.is_tuned_business() {
            tuning.record_local_original_queue_drop(reason, self.raw_packet());
        } else if matches!(
            crate::transport_tuning::decode(self.raw_packet()),
            Some(crate::transport_tuning::Message::Parity(_))
        ) {
            tuning
                .local_parity_queue_drops
                .fetch_add(1, Ordering::Relaxed);
        }
    }

    fn experienced_local_backpressure(&self) -> bool {
        match self {
            Self::Plain {
                local_backpressure_retries,
                ..
            } => *local_backpressure_retries > 0,
        }
    }

    fn take_pending_residence(&mut self) -> Option<PendingQueueResidence> {
        match self {
            Self::Plain {
                pending_residence, ..
            } => pending_residence.take(),
        }
    }
}

fn record_pending_residence(residence: Option<PendingQueueResidence>, stage: &'static str) {
    if let Some(residence) = residence {
        global_dataplane_profiler().record(true, stage, residence.finish());
    }
}

fn resource_snapshot(
    channel_packets: usize,
    pending: &HashMap<String, PeerPendingQueue>,
    active_flush_tasks: usize,
) -> NetworkOutboundResourceSnapshot {
    // This actor cannot inspect task-owned queues or an mpsc channel's byte
    // contents. Do not reinterpret a peer/task count as packets or fabricate
    // a whole-pipeline byte total from this partial ownership boundary.
    let (actor_pending_packets, actor_pending_bytes) =
        pending
            .values()
            .fold((0usize, 0usize), |(packets, bytes), queue| {
                (
                    packets.saturating_add(queue.queue.len()),
                    bytes.saturating_add(queue.bytes),
                )
            });
    NetworkOutboundResourceSnapshot {
        channel_packets,
        actor_pending_packets,
        actor_pending_bytes,
        active_flush_tasks,
    }
}

/// Bounded, event-driven first-packet wait policy.
///
/// `Some(timeout)` means a relay transport may still become available (relay
/// candidates are configured) and the first packet of a peer waits up to
/// `timeout` — SHARED across every queued packet of the same peer + generation
/// — for RelayPeerConfirmed or DirectConfirmed before being dropped with a
/// stable reason. Transport expectation is a separate fact: Direct-first can
/// wait for a Direct-only topology without inventing a configured Relay.
#[derive(Debug, Clone, Copy)]
pub(crate) struct RelayStartupWait {
    pub(crate) relay_expected: bool,
    pub(crate) timeout: Option<Duration>,
}

/// One bounded per-peer collection of plaintext traffic classes.
pub(super) struct PeerPendingQueue {
    queue: PacketQueues,
    bytes: usize,
    resource_capture: Option<PendingQueueCapture>,
    /// When the peer's FIRST packet started waiting (None = not waiting).
    wait_started: Option<Instant>,
    /// Shared startup deadline for this peer + generation.
    wait_deadline: Option<Instant>,
    /// Network generation the current wait belongs to.
    wait_generation: Option<u64>,
    /// Next time a paced retry of this peer is allowed (after a transient
    /// send failure), so the maintenance ticker does not hot-loop a failed
    /// relay.
    retry_after: Option<Instant>,
    /// Terminal deadline after a path became usable or a send retry began.
    delivery_deadline: Option<Instant>,
    /// Prevent the maintenance tick from flooding diagnostics while the same
    /// queue remains behind one missing Direct business budget.
    budget_pending_reported: bool,
    /// Evidence of TUN business dropped before encryption by this generation's
    /// bounded queue. Not a receiver/network loss estimate.
    fec_capacity_pressure_at: Option<Instant>,
    deferred_losses: VecDeque<DeferredLoss>,
    loss_report_deadline: Option<tokio::time::Instant>,
}

/// Diagnostics move with the actual FIFO owner. A failed local capacity sum
/// stays unknown; it never changes enqueue, retry, overflow or drop decisions.
struct PendingQueueCapture {
    lease: QueueAggregateLease,
    vec_capacity: Option<usize>,
}

impl PeerPendingQueue {
    fn new() -> Self {
        Self {
            queue: PacketQueues::default(),
            bytes: 0,
            resource_capture: None,
            wait_started: None,
            wait_deadline: None,
            wait_generation: None,
            retry_after: None,
            delivery_deadline: None,
            budget_pending_reported: false,
            fec_capacity_pressure_at: None,
            deferred_losses: VecDeque::new(),
            loss_report_deadline: None,
        }
    }

    fn attach_resource_capture(&mut self, capture: Option<&Arc<ResourceCapture>>) {
        if self.resource_capture.is_some() {
            return;
        }
        let Some(lease) = capture
            .and_then(|capture| QueueAggregateLease::new(capture.clone(), QueueStage::ActorFifo))
        else {
            return;
        };
        // Usually the first ingress attaches to an empty new FIFO or timing
        // shell. An existing bounded FIFO is adopted once, never scanned on
        // each packet; every later mutation adjusts capacity in constant work.
        let mut vec_capacity = Some(0usize);
        for packet in self.queue.iter_mut() {
            packet.observe_residency(
                capture,
                crate::dataplane_resources::ResidencyStage::PendingFifo,
            );
            vec_capacity =
                vec_capacity.and_then(|value| value.checked_add(packet.stored_capacity()));
        }
        self.resource_capture = Some(PendingQueueCapture {
            lease,
            vec_capacity,
        });
        self.observe_resource_totals();
    }

    fn relocate_resources(&mut self, stage: QueueStage) {
        if let Some(capture) = self.resource_capture.as_mut() {
            let _ = capture.lease.relocate(stage);
        }
    }

    fn change_resource_capacity(&mut self, capacity: usize, increase: bool) {
        let Some(capture) = self.resource_capture.as_mut() else {
            return;
        };
        capture.vec_capacity = capture.vec_capacity.and_then(|previous| {
            if increase {
                previous.checked_add(capacity)
            } else {
                previous.checked_sub(capacity)
            }
        });
        self.observe_resource_totals();
    }

    fn observe_resource_totals(&mut self) {
        let Some(capture) = self.resource_capture.as_mut() else {
            return;
        };
        let totals = if let Some(vec_capacity) = capture.vec_capacity {
            QueueTotals {
                packets: self.queue.len(),
                plaintext_len: self.bytes,
                vec_capacity,
            }
        } else {
            // Typed invalid observation, without inventing a saturated sum.
            QueueTotals {
                packets: 0,
                plaintext_len: 1,
                vec_capacity: 0,
            }
        };
        let _ = capture.lease.set_totals(totals);
    }

    /// Park a packet in the bounded queue. A higher class can displace older
    /// traffic from a lower class. Live ingress preserves the freshness
    /// policy (a full same-class lane drops its oldest packet); the merge path
    /// uses `enqueue_merge` to protect already-admitted same-class FIFO order.
    fn enqueue(&mut self, packet: PendingPacket) -> (Vec<PendingPacket>, usize) {
        self.enqueue_with_eviction_policy(packet, false)
    }

    /// Merge completed flush work ahead of newer live arrivals. Equal-class
    /// arrivals may not displace already-admitted packets; only strictly
    /// lower-priority lanes are evictable, and a failure to make enough room
    /// rejects the arriving packet without wasting lower-priority packets.
    fn enqueue_merge(&mut self, packet: PendingPacket) -> (Vec<PendingPacket>, usize) {
        self.enqueue_with_eviction_policy(packet, true)
    }

    fn enqueue_with_eviction_policy(
        &mut self,
        mut packet: PendingPacket,
        protect_same_lane: bool,
    ) -> (Vec<PendingPacket>, usize) {
        let packet_len = packet.stored_bytes();
        let capture = self.resource_capture.as_ref().map(|c| c.lease.capture());
        if packet_len > MAX_PENDING_BYTES_PER_PEER {
            packet.observe_residency(
                capture,
                crate::dataplane_resources::ResidencyStage::DiscardBatch,
            );
            return (vec![packet], packet_len);
        }
        packet.observe_residency(
            capture,
            crate::dataplane_resources::ResidencyStage::PendingFifo,
        );
        if self.queue.len() >= MAX_PENDING_PACKETS_PER_PEER
            || self.bytes.saturating_add(packet_len) > MAX_PENDING_BYTES_PER_PEER
        {
            let need_packets = self
                .queue
                .len()
                .saturating_add(1)
                .saturating_sub(MAX_PENDING_PACKETS_PER_PEER);
            let need_bytes = self
                .bytes
                .saturating_add(packet_len)
                .saturating_sub(MAX_PENDING_BYTES_PER_PEER);
            let (evictable_packets, evictable_bytes) =
                self.queue.evictable_totals(&packet, protect_same_lane);
            if evictable_packets < need_packets || evictable_bytes < need_bytes {
                self.note_fec_capacity_pressure(&packet);
                packet.relocate_residency(crate::dataplane_resources::ResidencyStage::DiscardBatch);
                return (vec![packet], packet_len);
            }
        }
        let mut dropped_packets = Vec::new();
        let mut dropped_bytes = 0usize;
        while !self.queue.is_empty()
            && (self.queue.len() >= MAX_PENDING_PACKETS_PER_PEER
                || self.bytes.saturating_add(packet_len) > MAX_PENDING_BYTES_PER_PEER)
        {
            if let Some(old) = self.queue.evict_for(&packet, protect_same_lane) {
                let mut old = self.finish_pop(old);
                self.note_fec_capacity_pressure(&old);
                old.relocate_residency(crate::dataplane_resources::ResidencyStage::DiscardBatch);
                let old_len = old.stored_bytes();
                dropped_bytes = dropped_bytes.saturating_add(old_len);
                dropped_packets.push(old);
            } else {
                self.note_fec_capacity_pressure(&packet);
                packet.relocate_residency(crate::dataplane_resources::ResidencyStage::DiscardBatch);
                dropped_packets.push(packet);
                return (dropped_packets, dropped_bytes.saturating_add(packet_len));
            }
        }
        let packet_capacity = packet.stored_capacity();
        self.bytes = self.bytes.saturating_add(packet_len);
        self.queue.push_back(packet);
        self.change_resource_capacity(packet_capacity, true);
        (dropped_packets, dropped_bytes)
    }

    fn pop_front(&mut self) -> Option<PendingPacket> {
        let packet = self.queue.pop_front()?;
        Some(self.finish_pop(packet))
    }

    fn note_fec_capacity_pressure(&mut self, dropped: &PendingPacket) {
        if self.delivery_deadline.is_some() && dropped.is_tuned_business() {
            self.fec_capacity_pressure_at = Some(tokio::time::Instant::now().into_std());
        }
    }

    fn local_fec_pressure(&self, now: Instant) -> bool {
        let Some(ready) = self
            .delivery_deadline
            .and_then(|deadline| deadline.checked_sub(OUTBOUND_DELIVERY_DEADLINE))
        else {
            return false;
        };
        self.fec_capacity_pressure_at
            .is_some_and(|at| now.saturating_duration_since(at) < AUTO_FEC_CAPACITY_PRESSURE)
            || self.queue.local_fec_pressure(ready, now)
    }

    fn pop_front_for_delivery(&mut self, auto_fec_pressure: bool) -> Option<PendingPacket> {
        let packet = self.queue.pop_front_with_pressure(auto_fec_pressure)?;
        Some(self.finish_pop(packet))
    }

    fn finish_pop(&mut self, mut packet: PendingPacket) -> PendingPacket {
        self.bytes = self.bytes.saturating_sub(packet.stored_bytes());
        self.change_resource_capacity(packet.stored_capacity(), false);
        packet.relocate_residency(crate::dataplane_resources::ResidencyStage::DetachedRaw);
        packet
    }

    fn push_front(&mut self, mut packet: PendingPacket) {
        let capture = self.resource_capture.as_ref().map(|c| c.lease.capture());
        packet.observe_residency(
            capture,
            crate::dataplane_resources::ResidencyStage::PendingFifo,
        );
        let packet_capacity = packet.stored_capacity();
        self.bytes = self.bytes.saturating_add(packet.stored_bytes());
        self.queue.push_front(packet);
        self.change_resource_capacity(packet_capacity, true);
    }

    fn delivery_deadline_reason(&self) -> &'static str {
        if self
            .queue
            .front()
            .is_some_and(PendingPacket::experienced_local_backpressure)
        {
            REASON_DIRECT_LOCAL_BACKPRESSURE_DEADLINE
        } else {
            REASON_OUTBOUND_DELIVERY_DEADLINE
        }
    }

    fn has_work(&self) -> bool {
        !self.queue.is_empty() || !self.deferred_losses.is_empty()
    }

    /// The actor keeps only this workflow timing shell while the old packet
    /// batch is task-owned. New arrivals share its original deadlines.
    fn timing_shell(&self) -> Self {
        let mut shell = Self::new();
        shell.queue.enabled = self.queue.enabled;
        shell.wait_started = self.wait_started;
        shell.wait_deadline = self.wait_deadline;
        shell.wait_generation = self.wait_generation;
        shell.delivery_deadline = self.delivery_deadline;
        shell.budget_pending_reported = self.budget_pending_reported;
        shell.fec_capacity_pressure_at = self.fec_capacity_pressure_at;
        shell.loss_report_deadline = self.loss_report_deadline;
        shell
    }
}

/// Bump the relay probe kick so the forced-relay probe loop fires immediately
/// for any peer whose first business packet is now waiting.
pub(super) fn bump_probe_kick(kick: &mut u64, relay_probe_kick_tx: &watch::Sender<u64>) {
    *kick = kick.wrapping_add(1);
    let _ = relay_probe_kick_tx.send(*kick);
}

#[allow(clippy::too_many_arguments)]
#[allow(dead_code)] // Preserve the original raw-only compatibility entry.
pub(crate) async fn run_network_outbound(
    outbound_rx: mpsc::Receiver<OutboundPacket>,
    transport: WireGuardTransport,
    peers: Arc<PeerManager>,
    prefer_direct: bool,
    udp_transport: Arc<RwLock<Option<UdpTransport>>>,
    relay_transport: Arc<RwLock<Option<RelayTransport>>>,
    relay_available_rx: watch::Receiver<bool>,
    relay_startup_wait: RelayStartupWait,
    relay_probe_kick_tx: watch::Sender<u64>,
    timeline: Arc<ConnectionTimeline>,
) {
    run_network_outbound_with_request_carriage(
        outbound_rx.into(),
        transport,
        peers,
        prefer_direct,
        udp_transport,
        relay_transport,
        relay_available_rx,
        relay_startup_wait,
        relay_probe_kick_tx,
        timeline,
    )
    .await
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn run_network_outbound_with_request_carriage(
    mut outbound_rx: RawOutboundReceiver,
    transport: WireGuardTransport,
    peers: Arc<PeerManager>,
    prefer_direct: bool,
    udp_transport: Arc<RwLock<Option<UdpTransport>>>,
    relay_transport: Arc<RwLock<Option<RelayTransport>>>,
    relay_available_rx: watch::Receiver<bool>,
    relay_startup_wait: RelayStartupWait,
    relay_probe_kick_tx: watch::Sender<u64>,
    timeline: Arc<ConnectionTimeline>,
) {
    let mut pending: HashMap<String, PeerPendingQueue> = HashMap::new();
    let direct_notify = peers.direct_commit_notify();
    let relay_notify = peers.relay_confirm_notify();
    let mut path_changes = peers.subscribe_committed_business_path_changes();
    let mut budget_changes = peers.subscribe_direct_business_budget_changes();
    let mut relay_available_rx = relay_available_rx;
    let mut ticker = interval(OUTBOUND_MAINTENANCE_INTERVAL);
    ticker.set_missed_tick_behavior(MissedTickBehavior::Skip);
    #[cfg(test)]
    if let Some(initial_pending) = admission_test_hooks::take_initial_pending() {
        ticker.tick().await;
        pending = initial_pending;
        admission_test_hooks::worker_ready();
    }
    let ctx = PeerWorkContext {
        transport,
        peers,
        prefer_direct,
        udp_transport,
        relay_transport,
        startup_wait: relay_startup_wait,
        timeline,
        stopping: Arc::new(AtomicBool::new(false)),
    };
    let mut probe_kick = 0u64;
    let _ = relay_probe_kick_tx.send(probe_kick);
    let mut flush_tasks = JoinSet::new();
    let mut flushing_peers = HashMap::new();
    let mut fast_paths = HashMap::new();
    let mut fast_path_ineligible = HashMap::new();
    let pacing = ctx.peers.transport_config().max_tx_mbps.is_some();
    loop {
        let pacing_wake = pacing
            .then(|| {
                let now = Instant::now();
                pending
                    .values()
                    .filter_map(|queue| queue.retry_after)
                    .filter(|deadline| *deadline > now)
                    .min()
            })
            .flatten();
        tokio::select! {
            packet = outbound_rx.recv() => {
                let Some(packet) = packet else { break; };
                let mut first = Some(packet);
                let batch = if ctx.transport.accepts_request_carriage() { 1 } else { 32 };
                for _ in 0..batch {
                    let Some(mut packet) = first.take().or_else(|| outbound_rx.try_recv().ok()) else { break; };
                    let now = Instant::now();
                    if let Some(trace) = packet.trace.as_mut() {
                        trace.network_queue_dequeued = Some(now);
                        if trace.sampled {
                            global_dataplane_profiler().record_network_outbound_resources(true,
                                resource_snapshot(outbound_rx.len(), &pending, flush_tasks.len()));
                        }
                        if let Some(enqueued) = trace.transport_queue_send_started {
                            global_dataplane_profiler().record(trace.sampled,
                                "tx_network_outbound_queue_wait_us", now.duration_since(enqueued));
                        }
                    }
                    packet.observe_initial_queue_intervals();
                    let peer_id = packet.peer_id.clone();
                    let can_try_fast = !pacing && ctx.prefer_direct && ctx.peers.is_direct_sync(&peer_id)
                        && !pending.contains_key(&peer_id) && !flushing_peers.contains_key(&peer_id);
                    let packet = if can_try_fast {
                        match try_lan_direct_fast_path(packet, &ctx.transport, &ctx.peers,
                            ctx.prefer_direct, &ctx.udp_transport, &mut fast_paths, &mut fast_path_ineligible) {
                            FastPathAttempt::Sent => continue,
                            FastPathAttempt::Fallback(packet) => packet,
                            FastPathAttempt::Terminal { packet, generation, reason_code, reason } => {
                                let active_peer = peer_id.clone();
                                let ctx = ctx.clone();
                                let task = flush_tasks.spawn(async move {
                                    report_fast_path_terminal(&ctx.transport, &ctx.peers, &peer_id,
                                        generation, packet.payload().len(), reason_code, reason, &ctx.timeline, None).await;
                                    (peer_id, PeerPendingQueue::new())
                                });
                                flushing_peers.insert(active_peer, task.id());
                                continue;
                            }
                            FastPathAttempt::TerminalBytes { peer_id, path, local_endpoint, bytes, reason_code, reason } => {
                                let active_peer = peer_id.clone();
                                let ctx = ctx.clone();
                                let task = flush_tasks.spawn(async move {
                                    report_fast_path_terminal(&ctx.transport, &ctx.peers, &peer_id,
                                        path.generation, bytes, reason_code, reason, &ctx.timeline,
                                        Some((path, local_endpoint))).await;
                                    (peer_id, PeerPendingQueue::new())
                                });
                                flushing_peers.insert(active_peer, task.id());
                                continue;
                            }
                        }
                    } else { packet };
                    append_ingress(packet, &mut pending, &ctx, &mut probe_kick, &relay_probe_kick_tx);
                }
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            _ = direct_notify.notified() => {
                #[cfg(test)]
                admission_test_hooks::before_scan(admission_test_hooks::Scan::DirectNotify).await;
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            _ = relay_notify.notified() => {
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            changed = path_changes.changed() => {
                if changed.is_err() { break; }
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            changed = budget_changes.changed() => {
                if changed.is_err() { break; }
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            changed = relay_available_rx.changed() => {
                if changed.is_err() { break; }
                bump_probe_kick(&mut probe_kick, &relay_probe_kick_tx);
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            _ = async {
                if let Some(deadline) = pacing_wake {
                    tokio::time::sleep_until(deadline.into()).await;
                }
            }, if pacing_wake.is_some() => {
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            _ = ticker.tick() => {
                #[cfg(test)]
                admission_test_hooks::before_scan(admission_test_hooks::Scan::Ticker).await;
                schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
            }
            result = flush_tasks.join_next(), if !flush_tasks.is_empty() => {
                match result {
                    Some(Ok((peer_id, queue))) => {
                        flushing_peers.remove(&peer_id);
                        merge_peer_work(&mut pending, peer_id, queue, &ctx);
                        #[cfg(test)]
                        admission_test_hooks::peer_completed(&pending, flushing_peers.len());
                        schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
                    }
                    Some(Err(err)) => {
                        let failed_peer = flushing_peers.iter()
                            .find(|(_, task)| **task == err.id()).map(|(peer, _)| peer.clone());
                        if let Some(peer) = failed_peer.as_ref() { flushing_peers.remove(peer); }
                        ctx.timeline.emit("outbound_peer_task_failed", None, None,
                            Some(format!("peer={failed_peer:?} accounting_complete=false old_task_fifo_unknown=true owner_released=true")));
                        warn!(event="outbound_peer_task_failed", peer_id=?failed_peer, error=%err,
                            "failed owner released; old task FIFO accounting remains unconfirmed");
                        #[cfg(test)]
                        {
                            let actor = failed_peer.as_ref().and_then(|peer| pending.get(peer));
                            let front = actor.and_then(|queue| queue.queue.front());
                            let (front_token, front_len, front_capacity) = match front {
                                Some(PendingPacket::Plain { packet, .. }) =>
                                    (packet.binding().map(|binding| binding.token().clone()),
                                     packet.payload().len(), packet.allocated_payload_capacity()),
                                None => (None, 0, 0),
                            };
                            ctx.transport.observe_worker_loss_for_test(crate::transport::WorkerLossObservation {
                                task_id: err.id(), cancelled: err.is_cancelled(),
                                active_removed: failed_peer.as_ref().is_some_and(|peer| !flushing_peers.contains_key(peer)),
                                actor_packets: actor.map_or(0, |queue| queue.queue.len()),
                                front_token, front_len, front_capacity,
                                generation: actor.and_then(|queue| queue.wait_generation),
                                delivery_deadline: actor.and_then(|queue| queue.delivery_deadline),
                                wait_deadline: actor.and_then(|queue| queue.wait_deadline),
                            }).await;
                        }
                        schedule_peer_work(&mut pending, &mut flush_tasks, &mut flushing_peers, &ctx);
                    }
                    None => {}
                }
            }
        }
    }
    // Closing first also bounds the final channel drain under live producers.
    // Do not cancel already-started physical work with a replayable timeout.
    outbound_rx.close();
    ctx.stopping.store(true, Ordering::Release);
    #[cfg(test)]
    if ctx.transport.abort_worker_loss_children_for_test() {
        // Test-only cleanup is requested at this original JoinSet owner;
        // the unchanged join loops below still await every original child.
        flush_tasks.abort_all();
    }
    while let Ok(packet) = outbound_rx.try_recv() {
        append_ingress(
            packet,
            &mut pending,
            &ctx,
            &mut probe_kick,
            &relay_probe_kick_tx,
        );
    }
    while let Some(result) = flush_tasks.join_next().await {
        match result {
            Ok((peer_id, queue)) => merge_peer_work(&mut pending, peer_id, queue, &ctx),
            Err(err) => {
                #[cfg(test)]
                ctx.transport.observe_worker_loss_join_for_test(err.id());
                warn!(event="outbound_peer_task_failed", error=%err,
                    "task failed during shutdown; accounting remains unconfirmed");
            }
        }
    }
    // Reuse the same task owner for final discard/reporting. Every report has
    // an overall two-second deadline; incomplete phases stay explicit.
    for (peer_id, mut queue) in pending.drain() {
        queue.attach_resource_capture(ctx.transport.resource_capture());
        queue.relocate_resources(QueueStage::TaskOrUnjoinedFifo);
        flush_tasks.spawn(process_peer_queue(peer_id, queue, ctx.clone()));
    }
    while let Some(result) = flush_tasks.join_next().await {
        if let Ok((peer_id, queue)) = result {
            report_shutdown_unknown(&queue, &peer_id, &ctx);
        }
    }
    ctx.timeline.emit(
        "outbound_worker_stopped",
        None,
        Some(REASON_OUTBOUND_WORKER_STOPPED),
        Some("all packet owners stopped; incomplete accounting is reported explicitly".to_string()),
    );
}

#[cfg(test)]
#[path = "queue/echo_queue_test_support.rs"]
pub(super) mod echo_queue_test_support;

/// Deterministic actor scheduling only for the admission contention tests.
/// The seed is transferred once into the existing actor-owned FIFO; it is
/// never a second live queue and is absent from production builds.
#[cfg(test)]
pub(super) mod admission_test_hooks {
    use super::*;
    use std::sync::atomic::AtomicBool;
    use std::sync::Mutex;
    use tokio::sync::Semaphore;

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(in crate::network_outbound) enum Scan {
        Ticker,
        DirectNotify,
    }

    pub(in crate::network_outbound) struct WorkerHook {
        initial_pending: Mutex<Option<HashMap<String, PeerPendingQueue>>>,
        events: mpsc::UnboundedSender<Option<Scan>>,
        pause_scan: Option<Scan>,
        armed: AtomicBool,
        release: Semaphore,
        completions: mpsc::UnboundedSender<Completion>,
        completion_receiver: Mutex<Option<mpsc::UnboundedReceiver<Completion>>>,
    }

    #[derive(Debug)]
    pub(in crate::network_outbound) struct Completion {
        pub(in crate::network_outbound) actor_packets: usize,
        pub(in crate::network_outbound) loss_records: usize,
        pub(in crate::network_outbound) active_tasks: usize,
    }

    tokio::task_local! {
        pub(in crate::network_outbound) static WORKER: Arc<WorkerHook>;
    }

    impl WorkerHook {
        pub(in crate::network_outbound) fn new(
            initial_pending: HashMap<String, PeerPendingQueue>,
            pause_scan: Option<Scan>,
        ) -> (Arc<Self>, mpsc::UnboundedReceiver<Option<Scan>>) {
            let (events, receiver) = mpsc::unbounded_channel();
            let (completions, completion_receiver) = mpsc::unbounded_channel();
            (
                Arc::new(Self {
                    initial_pending: Mutex::new(Some(initial_pending)),
                    events,
                    pause_scan,
                    armed: AtomicBool::new(true),
                    release: Semaphore::new(0),
                    completions,
                    completion_receiver: Mutex::new(Some(completion_receiver)),
                }),
                receiver,
            )
        }

        pub(in crate::network_outbound) fn release_scan(&self) {
            self.release.add_permits(1);
        }

        pub(in crate::network_outbound) fn completion_receiver(
            &self,
        ) -> mpsc::UnboundedReceiver<Completion> {
            self.completion_receiver.lock().unwrap().take().unwrap()
        }
    }

    pub(in crate::network_outbound) fn confirmed_direct_queue(
        generation: u64,
        packet: OutboundPacket,
    ) -> HashMap<String, PeerPendingQueue> {
        let peer_id = packet.peer_id.clone();
        let mut queue = PeerPendingQueue::new();
        queue.wait_generation = Some(generation);
        queue.delivery_deadline = Some(Instant::now() + OUTBOUND_DELIVERY_DEADLINE);
        assert!(queue.enqueue(PendingPacket::plain(packet)).0.is_empty());
        HashMap::from([(peer_id, queue)])
    }

    pub(in crate::network_outbound) fn append_test_packet(
        queue: &mut PeerPendingQueue,
        packet: OutboundPacket,
    ) {
        assert!(queue.enqueue(PendingPacket::plain(packet)).0.is_empty());
    }

    pub(in crate::network_outbound) fn has_retry_deadline(queue: &PeerPendingQueue) -> bool {
        queue.retry_after.is_some()
    }

    pub(in crate::network_outbound) fn set_delivery_deadline(
        queue: &mut PeerPendingQueue,
        deadline: Instant,
    ) {
        queue.delivery_deadline = Some(deadline);
    }

    pub(in crate::network_outbound) fn queue_view(
        queue: &PeerPendingQueue,
    ) -> (Option<Instant>, Vec<Vec<u8>>) {
        (
            queue.delivery_deadline,
            queue
                .queue
                .iter()
                .map(|packet| packet.raw_packet().to_vec())
                .collect(),
        )
    }

    pub(super) fn take_initial_pending() -> Option<HashMap<String, PeerPendingQueue>> {
        WORKER
            .try_with(|hook| hook.initial_pending.lock().unwrap().take())
            .ok()
            .flatten()
    }

    pub(super) fn worker_ready() {
        let _ = WORKER.try_with(|hook| {
            let _ = hook.events.send(None);
        });
    }

    pub(super) fn peer_completed(pending: &HashMap<String, PeerPendingQueue>, active_tasks: usize) {
        let _ = WORKER.try_with(|hook| {
            let _ = hook.completions.send(Completion {
                actor_packets: pending.values().map(|queue| queue.queue.len()).sum(),
                loss_records: pending
                    .values()
                    .map(|queue| queue.deferred_losses.len())
                    .sum(),
                active_tasks,
            });
        });
    }

    pub(super) async fn before_scan(scan: Scan) {
        let hook = WORKER
            .try_with(|hook| {
                (hook.pause_scan == Some(scan) && hook.armed.swap(false, Ordering::SeqCst))
                    .then(|| hook.clone())
            })
            .ok()
            .flatten();
        if let Some(hook) = hook {
            let _ = hook.events.send(Some(scan));
            hook.release.acquire().await.unwrap().forget();
        }
    }
}

fn record_outbound_flush_batch(
    timeline: &ConnectionTimeline,
    peers: &PeerManager,
    peer_id: &str,
    flushed: usize,
    remaining: usize,
) {
    timeline.record_outbound_flush_batch();
    let relay_confirm_seq = peers.relay_confirm_seq_sync(peer_id);
    let direct_commit_seq = peers.direct_commit_seq_sync(peer_id);
    timeline.emit_first_scoped(
        &format!("peer:{peer_id}"),
        "outbound_first_packet_flushed",
        None,
        None,
        Some(format!(
            "peer={peer_id} flushed={flushed} remaining={remaining} relay_confirm_seq={relay_confirm_seq:?} direct_commit_seq={direct_commit_seq:?}"
        )),
    );
    debug!(peer_id, flushed, remaining, "Flushed a queued packet batch");
}

#[cfg(test)]
#[allow(clippy::too_many_arguments)]
pub(super) async fn flush_one_peer(
    peer_id: String,
    queue: PeerPendingQueue,
    transport: WireGuardTransport,
    peers: Arc<PeerManager>,
    prefer_direct: bool,
    udp_transport: Arc<RwLock<Option<UdpTransport>>>,
    relay_transport: Arc<RwLock<Option<RelayTransport>>>,
    relay_expected: bool,
    timeline: Arc<ConnectionTimeline>,
) -> (String, PeerPendingQueue) {
    let ctx = PeerWorkContext {
        transport: transport.clone(),
        peers: peers.clone(),
        prefer_direct,
        udp_transport: udp_transport.clone(),
        relay_transport: relay_transport.clone(),
        startup_wait: RelayStartupWait {
            relay_expected,
            timeout: None,
        },
        timeline: timeline.clone(),
        stopping: Arc::new(AtomicBool::new(false)),
    };
    let (peer_id, mut remaining) = flush_one_peer_until_stopped(
        peer_id,
        queue,
        transport,
        peers,
        prefer_direct,
        udp_transport,
        relay_transport,
        relay_expected,
        timeline,
        ctx.stopping.clone(),
    )
    .await;
    report_deferred_losses(&mut remaining, &peer_id, &ctx).await;
    (peer_id, remaining)
}

/// Flush one peer's queue. This is the sole owner of that peer's queue while
/// it is in flight. A terminal/uncertain physical handoff stops the batch:
/// that counter is consumed, while later plaintext packets remain available
/// for a replacement path and receive fresh counters.
#[allow(clippy::too_many_arguments)]
pub(super) async fn flush_one_peer_until_stopped(
    peer_id: String,
    mut queue: PeerPendingQueue,
    transport: WireGuardTransport,
    peers: Arc<PeerManager>,
    prefer_direct: bool,
    udp_transport: Arc<RwLock<Option<UdpTransport>>>,
    relay_transport: Arc<RwLock<Option<RelayTransport>>>,
    relay_expected: bool,
    timeline: Arc<ConnectionTimeline>,
    stopping: Arc<AtomicBool>,
) -> (String, PeerPendingQueue) {
    let ctx = PeerWorkContext {
        transport: transport.clone(),
        peers: peers.clone(),
        prefer_direct,
        udp_transport: udp_transport.clone(),
        relay_transport: relay_transport.clone(),
        startup_wait: RelayStartupWait {
            relay_expected,
            timeout: None,
        },
        timeline: timeline.clone(),
        stopping,
    };
    let mut flushed = 0usize;
    // A rejected packet consumes a fair work turn, but was never sent.
    let mut preflight_rejected = 0usize;
    let mut writable_retries = 0usize;
    let mut writable_retry_deadline = None;
    while flushed + preflight_rejected < MAX_FLUSH_PER_PEER_PER_TICK && !queue.queue.is_empty() {
        let generation = peers.current_network_generation_sync();
        let expired = queue
            .delivery_deadline
            .is_some_and(|deadline| Instant::now() >= deadline);
        let reason = if ctx.stopping.load(Ordering::Acquire) {
            Some(QueueLossReason::WorkerStopped)
        } else if queue.wait_generation.is_some_and(|old| old != generation) {
            Some(QueueLossReason::GenerationChanged)
        } else if expired {
            Some(
                if queue.delivery_deadline_reason() == REASON_DIRECT_LOCAL_BACKPRESSURE_DEADLINE {
                    QueueLossReason::BackpressureExpired
                } else {
                    QueueLossReason::DeliveryExpired
                },
            )
        } else {
            None
        };
        if let Some(reason) = reason {
            discard_packets(&mut queue, &peer_id, reason, &ctx);
            break;
        }
        // Only untouched plaintext remains in the FIFO during this bounded
        // authority wait. No ciphertext or send future is cancelled here.
        let admitted = timeout(admission_bound(&queue), async {
            let relay_available = relay_transport.read().await.is_some();
            peers
                .queued_data_path_admitted(
                    &peer_id,
                    generation,
                    relay_available || relay_expected,
                    relay_available,
                )
                .await
        })
        .await;
        if !matches!(admitted, Ok(true)) {
            queue.retry_after = Some(Instant::now() + OUTBOUND_RETRY_DELAY);
            break;
        }
        if ctx.stopping.load(Ordering::Acquire) {
            discard_packets(&mut queue, &peer_id, QueueLossReason::WorkerStopped, &ctx);
            break;
        }
        // The current generation-owned plaintext queue can prove local
        // pressure, unlike receiver counter gaps. Only adaptive FEC yields.
        let auto_fec_pressure = peers.transport_config().fec_mode == crate::config::FecMode::Auto
            && queue.local_fec_pressure(tokio::time::Instant::now().into_std());
        let Some(front) = queue.pop_front_for_delivery(auto_fec_pressure) else {
            break;
        };
        if queue.queue.is_expired(&front, queue.delivery_deadline) {
            front.count_local_queue_drop(peers.tuning(), LocalQueueDropReason::Expiry);
            let mut front = front;
            record_pending_residence(
                front.take_pending_residence(),
                "tx_pending_residence_dropped_us",
            );
            defer_loss(
                &mut queue,
                &peer_id,
                Some(generation),
                QueueLossReason::QosExpired,
                1,
                front.stored_bytes(),
                &ctx,
            );
            flushed += 1;
            continue;
        }
        if let Some(delay) = peers.transport_send_delay(front.stored_bytes()) {
            queue.push_front(front);
            queue.retry_after = Some(Instant::now() + delay);
            break;
        }

        let PendingPacket::Plain {
            packet,
            direct_budget_reroute,
            local_backpressure_retries,
            mut pending_residence,
        } = front;
        // Removing a queue from the actor, merging queues, or checking a
        // temporarily unusable path is still pending residence. Pause only
        // immediately before an actual encryption/send attempt.
        if let Some(residence) = pending_residence.as_mut() {
            residence.pause();
        }
        // Keep the current session owners and omit padding only for the packet
        // whose padded datagram was rejected before reaching the network.
        let unpadded_transport = (direct_budget_reroute == DirectBudgetReroute::WithoutPadding)
            .then(|| transport.clone().with_business_padding_16(false));
        match super::send::encrypt_then_send_with_fec_pressure(
            packet,
            unpadded_transport.as_ref().unwrap_or(&transport),
            &peers,
            generation,
            prefer_direct,
            &udp_transport,
            &relay_transport,
            relay_expected,
            queue.delivery_deadline,
            Some(&ctx.stopping),
            auto_fec_pressure,
        )
        .await
        {
            outcome @ (EncryptSendOutcome::Sent | EncryptSendOutcome::SentWithTuning(_)) => {
                if let EncryptSendOutcome::SentWithTuning(records) = outcome {
                    for record in records {
                        let is_parity = matches!(
                            crate::transport_tuning::decode(record.payload()),
                            Some(crate::transport_tuning::Message::Parity(_))
                        );
                        let (dropped, bytes) = queue.enqueue(PendingPacket::plain(record));
                        let count = dropped.len();
                        // Follow-up frames share the current peer queue and its bounds, so
                        // parity is available before this worker drains the remaining bulk.
                        if is_parity {
                            peers
                                .tuning()
                                .fec_parity_queued
                                .fetch_add(1, Ordering::Relaxed);
                        }
                        for mut packet in dropped {
                            packet.count_local_queue_drop(
                                peers.tuning(),
                                LocalQueueDropReason::Capacity,
                            );
                            actor::finish_discard(
                                &mut packet,
                                &peer_id,
                                QueueLossReason::QueueFull,
                                &ctx,
                            );
                        }
                        defer_loss(
                            &mut queue,
                            &peer_id,
                            Some(generation),
                            QueueLossReason::QueueFull,
                            count,
                            bytes,
                            &ctx,
                        );
                    }
                }
                #[cfg(test)]
                transport
                    .pause_worker_loss_for_test(
                        crate::transport::WorkerLossPoint::AfterRecordedSent,
                        queue.delivery_deadline,
                    )
                    .await;
                record_pending_residence(pending_residence, "tx_pending_residence_sent_us");
                flushed = flushed.saturating_add(1);
            }
            EncryptSendOutcome::BudgetPending { packet, reason } => {
                if let Some(residence) = pending_residence.as_mut() {
                    residence.resume();
                }
                queue.push_front(PendingPacket::Plain {
                    packet,
                    direct_budget_reroute,
                    local_backpressure_retries,
                    pending_residence,
                });
                queue
                    .delivery_deadline
                    .get_or_insert_with(|| Instant::now() + OUTBOUND_DELIVERY_DEADLINE);
                timeline.emit(
                    "direct_business_budget_pending",
                    Some("direct"),
                    Some(REASON_DIRECT_BUDGET_PENDING),
                    Some(format!(
                        "peer={peer_id} queued={} queued_bytes={} detail={reason}",
                        queue.queue.len(),
                        queue.bytes
                    )),
                );
                break;
            }
            EncryptSendOutcome::Retryable {
                packet,
                reason_code,
                reason,
            } => {
                let reroute = match reason_code {
                    REASON_DIRECT_BUDGET_STALE => Some(DirectBudgetReroute::Used),
                    REASON_DIRECT_PADDING_EMSGSIZE => Some(DirectBudgetReroute::WithoutPadding),
                    _ => None,
                };
                if reroute.is_some() && direct_budget_reroute != DirectBudgetReroute::Available {
                    record_pending_residence(pending_residence, "tx_pending_residence_dropped_us");
                    record_terminal_drop(
                        &transport,
                        &peers,
                        &peer_id,
                        generation,
                        packet,
                        REASON_DIRECT_BUDGET_REROUTE_EXHAUSTED,
                        format!(
                            "Direct token became stale again after one plaintext reroute: {reason}"
                        ),
                        &timeline,
                    )
                    .await;
                    if !queue.queue.is_empty() {
                        queue.retry_after = Some(Instant::now() + OUTBOUND_RETRY_DELAY);
                    }
                    break;
                }
                record_retry_and_repark(
                    &transport,
                    &peers,
                    &peer_id,
                    &mut queue,
                    packet,
                    reroute.unwrap_or(direct_budget_reroute),
                    local_backpressure_retries,
                    pending_residence,
                    reason_code,
                    reason,
                    &timeline,
                )
                .await;
                break;
            }
            EncryptSendOutcome::RetryableLocalBackpressure {
                packet,
                reason,
                socket,
            } => {
                let next_backpressure_retries = local_backpressure_retries.saturating_add(1);
                record_retry_and_repark(
                    &transport,
                    &peers,
                    &peer_id,
                    &mut queue,
                    packet,
                    direct_budget_reroute,
                    next_backpressure_retries,
                    pending_residence,
                    REASON_DIRECT_LOCAL_BACKPRESSURE,
                    reason,
                    &timeline,
                )
                .await;
                timeline.emit(
                    "direct_business_local_backpressure",
                    Some("direct"),
                    Some(REASON_DIRECT_LOCAL_BACKPRESSURE),
                    Some(format!(
                        "peer={peer_id} direct_budget_reroutes={} local_backpressure_retries={next_backpressure_retries} retry_after_ms={} writable_retries={writable_retries}",
                        u8::from(direct_budget_reroute != DirectBudgetReroute::Available),
                        OUTBOUND_RETRY_DELAY.as_millis(),
                    )),
                );
                if let Some(socket) =
                    socket.filter(|_| writable_retries < MAX_DIRECT_WRITABLE_RETRIES_PER_FLUSH)
                {
                    // Only the exact socket's readiness escapes the send
                    // operation: ciphertext, emit/epoch guards and the old
                    // budget token are already gone. Wake promptly instead
                    // of rounding a brief WouldBlock up to a maintenance tick.
                    // False positives share one bounded window and cannot
                    // restart this FIFO's original delivery deadline.
                    let retry_deadline = *writable_retry_deadline
                        .get_or_insert_with(|| Instant::now() + OUTBOUND_RETRY_DELAY);
                    let wait = queue
                        .delivery_deadline
                        .unwrap_or(retry_deadline)
                        .min(retry_deadline)
                        .saturating_duration_since(Instant::now());
                    if !wait.is_zero()
                        && matches!(timeout(wait, socket.writable()).await, Ok(Ok(())))
                    {
                        writable_retries += 1;
                        queue.retry_after = None;
                        // Start again from plaintext, revalidating generation,
                        // path and budget and allocating a fresh counter.
                        continue;
                    }
                }
                break;
            }
            EncryptSendOutcome::Terminal {
                packet,
                reason_code,
                reason,
            } => {
                // The head is outside the FIFO while preparation rechecks
                // the original deadline. Keep its previous WouldBlock cause
                // when that deadline expires inside the send attempt too.
                let reason_code = if reason_code == REASON_OUTBOUND_DELIVERY_DEADLINE
                    && local_backpressure_retries > 0
                {
                    REASON_DIRECT_LOCAL_BACKPRESSURE_DEADLINE
                } else {
                    reason_code
                };
                record_pending_residence(pending_residence, "tx_pending_residence_dropped_us");
                record_terminal_drop(
                    &transport,
                    &peers,
                    &peer_id,
                    generation,
                    packet,
                    reason_code,
                    reason,
                    &timeline,
                )
                .await;
                // This is a per-datagram size check before counter allocation or
                // any UDP handoff. Its ICMP feedback/terminal accounting stand.
                // The suffix may fit; it must run its own full admission and
                // budget checks instead of inheriting a 50ms peer failure.
                if reason_code == REASON_DIRECT_BUDGET_OVERSIZE {
                    preflight_rejected += 1;
                    continue;
                }
                // The failed packet's counter is terminal, but later entries
                // are still plaintext and have no counter yet. Keep them in
                // FIFO order so a newly confirmed path can encrypt them with
                // fresh counters. Never replay the uncertain ciphertext and
                // never silently erase later business packets.
                if !queue.queue.is_empty() {
                    queue.retry_after = Some(Instant::now() + OUTBOUND_RETRY_DELAY);
                    timeline.emit(
                        "outbound_fifo_reparked_after_terminal",
                        None,
                        Some(reason_code),
                        Some(format!(
                            "peer={peer_id} remaining_packets={} remaining_bytes={} prior_counter_terminal=true",
                            queue.queue.len(),
                            queue.bytes
                        )),
                    );
                }
                break;
            }
        }
    }

    if flushed > 0 {
        record_outbound_flush_batch(&timeline, &peers, &peer_id, flushed, queue.queue.len());
    }
    // Exhausting the fair work quota is not local backpressure. A completed
    // task already yielded to the actor and all other per-peer tasks; there
    // is no reason to sleep 50ms before the next bounded batch. Only an
    // actual early repark (e.g. pending MTU budget) needs the fallback delay.
    // Explicit socket/pacing/admission retry deadlines still take priority.
    if flushed + preflight_rejected < MAX_FLUSH_PER_PEER_PER_TICK && !queue.queue.is_empty() {
        queue
            .retry_after
            .get_or_insert_with(|| Instant::now() + OUTBOUND_RETRY_DELAY);
    }
    (peer_id, queue)
}

#[cfg(test)]
pub(super) async fn merge_completed_flush(
    pending: &mut HashMap<String, PeerPendingQueue>,
    peer_id: String,
    completed: PeerPendingQueue,
    peers: &Arc<PeerManager>,
    timeline: &Arc<ConnectionTimeline>,
) {
    let ctx = queue_test_context(peers.clone(), timeline.clone(), true);
    merge_peer_work(pending, peer_id.clone(), completed, &ctx);
    if let Some(queue) = pending.get_mut(&peer_id) {
        report_deferred_losses(queue, &peer_id, &ctx).await;
    }
    pending.retain(|_, queue| queue.has_work());
}

/// Record a pre-handoff failure and re-park plaintext at the FRONT of the
/// queue. The old encrypted counter has already been abandoned and is never
/// retried.
#[allow(clippy::too_many_arguments)]
pub(super) async fn record_retry_and_repark(
    transport: &WireGuardTransport,
    peers: &PeerManager,
    peer_id: &str,
    entry: &mut PeerPendingQueue,
    packet: impl Into<RawRequestDelivery> + Send,
    direct_budget_reroute: DirectBudgetReroute,
    local_backpressure_retries: u32,
    mut pending_residence: Option<PendingQueueResidence>,
    reason_code: &'static str,
    reason: String,
    timeline: &ConnectionTimeline,
) {
    let packet = packet.into();
    let bytes = packet.payload().len();
    let generation = entry
        .wait_generation
        .unwrap_or_else(|| peers.current_network_generation_sync());
    if let Some(residence) = pending_residence.as_mut() {
        residence.resume();
    }
    entry.push_front(PendingPacket::Plain {
        packet,
        direct_budget_reroute,
        local_backpressure_retries,
        pending_residence,
    });
    entry.retry_after = Some(Instant::now() + OUTBOUND_RETRY_DELAY);
    entry
        .delivery_deadline
        .get_or_insert_with(|| Instant::now() + OUTBOUND_DELIVERY_DEADLINE);
    let mut counter_complete = false;
    let report = async {
        transport
            .record_outbound_send_failure(reason_code, 1, bytes)
            .await;
        counter_complete = true;
        record_loss_event(
            peers,
            "send_failure",
            peer_id,
            generation,
            reason_code,
            1,
            bytes,
            timeline,
        )
        .await;
    };
    if timeout(OUTBOUND_SEND_TIMEOUT, report).await.is_err() {
        timeline.emit("outbound_retry_report_timeout", None, Some(reason_code),
            Some(format!("peer={peer_id} generation={generation} bytes={bytes} counter_complete={counter_complete} accounting_complete=false plaintext_retained=true")));
        warn!(
            event = "outbound_retry_report_timeout",
            peer_id,
            generation,
            bytes,
            reason_code,
            counter_complete,
            "retry accounting incomplete; original plaintext remains in FIFO"
        );
    }
    debug!(
        event = "outbound_plaintext_reparked",
        peer_id = %peer_id,
        generation,
        reason_code,
        reason = %reason,
        queue_depth = entry.queue.len(),
        queue_bytes = entry.bytes,
        retry_after_ms = OUTBOUND_RETRY_DELAY.as_millis() as u64,
        direct_budget_reroutes = u8::from(direct_budget_reroute != DirectBudgetReroute::Available),
        local_backpressure_retries,
        "send failed before transport handoff; packet returned to the FIFO as plaintext with a fresh-counter retry"
    );
    timeline.emit(
        "outbound_send_failure",
        None,
        Some(reason_code),
        Some(format!(
            "peer={peer_id} generation={} detail={reason}",
            entry.wait_generation.unwrap_or(0)
        )),
    );
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn record_terminal_drop(
    transport: &WireGuardTransport,
    peers: &PeerManager,
    peer_id: &str,
    packet_generation: u64,
    packet: impl Into<RawRequestDelivery> + Send,
    reason_code: &'static str,
    reason: String,
    timeline: &ConnectionTimeline,
) {
    let packet = packet.into();
    report_fast_path_terminal(
        transport,
        peers,
        peer_id,
        packet_generation,
        packet.payload().len(),
        reason_code,
        reason,
        timeline,
        None,
    )
    .await;
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn report_fast_path_terminal(
    transport: &WireGuardTransport,
    peers: &PeerManager,
    peer_id: &str,
    generation: u64,
    bytes: usize,
    reason_code: &'static str,
    reason: String,
    timeline: &ConnectionTimeline,
    health_failure: Option<(ActivePathSnapshot, Option<SocketAddr>)>,
) {
    let mut accounting_complete = false;
    let report = async {
        // Loss belongs to the original packet even if its path was replaced.
        // Complete accounting before attempting optional path-health cleanup.
        record_terminal_drop_bytes(
            transport,
            peers,
            peer_id,
            generation,
            bytes,
            reason_code,
            reason.clone(),
            timeline,
        )
        .await;
        accounting_complete = true;
        if let Some((path, local_endpoint)) = health_failure {
            peers
                .record_direct_failure_for_active_path_snapshot(
                    peer_id,
                    path,
                    REASON_DIRECT_SEND_FAILED,
                    reason,
                    local_endpoint,
                )
                .await;
        }
    };
    if timeout(OUTBOUND_SEND_TIMEOUT, report).await.is_err() {
        let phase = if accounting_complete {
            "path_health"
        } else {
            "loss_accounting"
        };
        timeline.emit(
            "outbound_terminal_report_timeout", Some("direct"), Some(reason_code),
            Some(format!("peer={peer_id} generation={generation} bytes={bytes} accounting_complete={accounting_complete} phase={phase}; incomplete accounting may be partial")),
        );
        warn!(
            event = "outbound_terminal_report_timeout",
            peer_id,
            generation,
            bytes,
            reason_code,
            accounting_complete,
            phase,
            "bounded terminal report stopped; only completed accounting is confirmed"
        );
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn record_terminal_drop_bytes(
    transport: &WireGuardTransport,
    peers: &PeerManager,
    peer_id: &str,
    packet_generation: u64,
    bytes: usize,
    reason_code: &'static str,
    reason: String,
    timeline: &ConnectionTimeline,
) {
    transport.record_outbound_drop(reason_code, 1, bytes).await;
    record_loss_event(
        peers,
        "drop",
        peer_id,
        packet_generation,
        reason_code,
        1,
        bytes,
        timeline,
    )
    .await;
    timeline.emit(
        "outbound_packet_dropped",
        None,
        Some(reason_code),
        Some(format!(
            "peer={peer_id} generation={packet_generation} dropped=1 bytes={bytes} detail={reason}"
        )),
    );
    warn!(
        event = "outbound_terminal_drop",
        peer_id = %peer_id,
        generation = packet_generation,
        reason_code,
        packets = 1u64,
        bytes,
        detail = %reason,
        "plaintext business packet reached a terminal loss boundary"
    );
}

#[cfg(test)]
fn queue_test_context(
    peers: Arc<PeerManager>,
    timeline: Arc<ConnectionTimeline>,
    relay_expected: bool,
) -> PeerWorkContext {
    let (transport, _) = WireGuardTransport::new();
    PeerWorkContext {
        transport,
        peers,
        prefer_direct: true,
        udp_transport: Arc::new(RwLock::new(None)),
        relay_transport: Arc::new(RwLock::new(None)),
        startup_wait: RelayStartupWait {
            relay_expected,
            timeout: None,
        },
        timeline,
        stopping: Arc::new(AtomicBool::new(false)),
    }
}

#[cfg(test)]
#[allow(clippy::too_many_arguments)]
pub(super) async fn maintenance(
    transport: &WireGuardTransport,
    peers: &Arc<PeerManager>,
    pending: &mut HashMap<String, PeerPendingQueue>,
    prefer_direct: bool,
    udp_transport: &Arc<RwLock<Option<UdpTransport>>>,
    relay_transport: &Arc<RwLock<Option<RelayTransport>>>,
    relay_expected: bool,
    timeline: &Arc<ConnectionTimeline>,
    _flush_tasks: &mut JoinSet<(String, PeerPendingQueue)>,
    _flushing_peers: &mut HashSet<String>,
) {
    let ctx = PeerWorkContext {
        transport: transport.clone(),
        peers: peers.clone(),
        prefer_direct,
        udp_transport: udp_transport.clone(),
        relay_transport: relay_transport.clone(),
        startup_wait: RelayStartupWait {
            relay_expected,
            timeout: None,
        },
        timeline: timeline.clone(),
        stopping: Arc::new(AtomicBool::new(false)),
    };
    let ready: Vec<_> = pending.drain().collect();
    for (peer_id, queue) in ready {
        let (peer_id, remaining) = process_peer_queue(peer_id, queue, ctx.clone()).await;
        if remaining.has_work() {
            pending.insert(peer_id, remaining);
        }
    }
}

#[cfg(test)]
#[path = "tests/queue.rs"]
mod tests;

#[cfg(test)]
#[path = "tests/backpressure.rs"]
mod backpressure_tests;

#[cfg(test)]
#[path = "tests/profiling.rs"]
mod profiling_tests;

#[cfg(test)]
#[path = "queue/request_carriage_tests.rs"]
mod request_carriage_tests;
