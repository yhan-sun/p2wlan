use super::{PendingPacket, OUTBOUND_DELIVERY_DEADLINE};
use p2pnet_tun::packet::{traffic_class, TrafficClass};
use std::collections::VecDeque;
use std::time::{Duration, Instant};

// Negotiation and feedback remain control traffic; FEC parity is
// expendable redundancy over originals that have already been transmitted.
// Interleave it with bulk data instead of letting it monopolize control turns.
const PARITY: usize = 3;
const SCHEDULE: [usize; 16] = [0, 0, 1, 2, 0, 0, 1, PARITY, 0, 0, 1, 2, 0, 0, 1, PARITY];
const QUEUE_AGE: Duration = Duration::from_millis(220);
// Half the FEC record's 40ms lifetime. Require multiple actual business
// packets to avoid treating one slow packet as sustained congestion.
const FEC_PRESSURE_AGE: Duration = Duration::from_millis(20);

#[derive(Default)]
pub(super) struct PacketQueues {
    lanes: [VecDeque<PendingPacket>; 4],
    cursor: usize,
    pub(super) enabled: bool,
}

impl PacketQueues {
    fn lane(&self, packet: &PendingPacket) -> usize {
        if crate::transport_tuning::is_internal(packet.raw_packet()) {
            return if matches!(
                crate::transport_tuning::decode(packet.raw_packet()),
                Some(crate::transport_tuning::Message::Parity(_))
            ) {
                PARITY
            } else {
                0
            };
        }
        let PendingPacket::Plain { packet: raw, .. } = packet;
        if !self.enabled || !raw.tunes_transport() {
            return 2;
        }
        match traffic_class(packet.raw_packet()) {
            TrafficClass::Control => 0,
            TrafficClass::Interactive => 1,
            TrafficClass::Bulk => 2,
        }
    }

    pub(super) fn len(&self) -> usize {
        self.lanes.iter().map(VecDeque::len).sum()
    }

    pub(super) fn is_empty(&self) -> bool {
        self.lanes.iter().all(VecDeque::is_empty)
    }

    #[cfg(test)]
    pub(super) fn iter(&self) -> impl Iterator<Item = &PendingPacket> {
        self.lanes.iter().flatten()
    }

    pub(super) fn iter_mut(&mut self) -> impl Iterator<Item = &mut PendingPacket> {
        self.lanes.iter_mut().flatten()
    }

    pub(super) fn push_back(&mut self, packet: PendingPacket) {
        let lane = self.lane(&packet);
        self.lanes[lane].push_back(packet);
    }

    pub(super) fn push_front(&mut self, packet: PendingPacket) {
        let lane = self.lane(&packet);
        self.lanes[lane].push_front(packet);
    }

    fn next(&self, prefer_business: bool) -> Option<usize> {
        let next = |skip_parity: bool| {
            (0..SCHEDULE.len())
                .map(|step| (self.cursor + step) % SCHEDULE.len())
                .find(|index| {
                    let lane = SCHEDULE[*index];
                    !(skip_parity && lane == PARITY) && !self.lanes[lane].is_empty()
                })
        };
        next(prefer_business).or_else(|| next(false))
    }

    /// Inspect a bounded number of head records, not the whole FIFO.
    /// Actual TUN traffic always owns a read trace (even when not sampled).
    pub(super) fn local_fec_pressure(&self, ready: Instant, now: Instant) -> bool {
        let business_time = |packet: &PendingPacket| {
            let PendingPacket::Plain { packet, .. } = packet;
            packet
                .tunes_transport()
                .then(|| packet.trace.as_ref().map(|trace| trace.tun_read_completed))
                .flatten()
        };
        // Half capacity is immediate evidence even on a high-rate path that
        // has not yet accumulated 20ms of waiting.
        if self.lanes[2].len() >= super::MAX_PENDING_PACKETS_PER_PEER / 2
            && self.lanes[2].front().and_then(business_time).is_some()
        {
            return true;
        }
        let mut recent = self.lanes[..PARITY]
            .iter()
            .flat_map(|lane| lane.iter().take(2))
            .filter_map(business_time);
        let Some(first) = recent.next() else {
            return false;
        };
        let Some(second) = recent.next() else {
            return false;
        };
        let oldest = recent.fold(first.min(second), Instant::min);
        now.saturating_duration_since(oldest.max(ready)) >= FEC_PRESSURE_AGE
    }

    pub(super) fn front(&self) -> Option<&PendingPacket> {
        self.lanes[SCHEDULE[self.next(false)?]].front()
    }

    pub(super) fn pop_front(&mut self) -> Option<PendingPacket> {
        self.pop_front_with_pressure(false)
    }

    pub(super) fn pop_front_with_pressure(
        &mut self,
        prefer_business: bool,
    ) -> Option<PendingPacket> {
        let next = self.next(prefer_business)?;
        self.cursor = (next + 1) % SCHEDULE.len();
        self.lanes[SCHEDULE[next]].pop_front()
    }

    /// Remove the oldest packet an arriving packet may displace.
    ///
    /// Live ingress keeps the original freshness policy: lower-priority
    /// classes are displaced first (parity, bulk, interactive), and a full
    /// same-class lane drops its oldest packet so the freshest arrival fits.
    /// The completed-flush merge path sets `protect_same_lane` so already
    /// admitted FIFO packets keep their order and newer tail arrivals drop.
    pub(super) fn evict_for(
        &mut self,
        arriving: &PendingPacket,
        protect_same_lane: bool,
    ) -> Option<PendingPacket> {
        let lane = self.lane(arriving);
        let start = if protect_same_lane { lane + 1 } else { lane };
        (start..self.lanes.len())
            .rev()
            .find_map(|candidate| self.lanes[candidate].pop_front())
    }

    /// Total packets/bytes available in lanes this arrival may evict. Called
    /// before any eviction so a byte-full arrival that still cannot fit after
    /// displacing all allowed lower-priority packets does not cause an extra
    /// lower-priority drop before the arrival itself is rejected.
    pub(super) fn evictable_totals(
        &self,
        arriving: &PendingPacket,
        protect_same_lane: bool,
    ) -> (usize, usize) {
        let lane = self.lane(arriving);
        let start = if protect_same_lane { lane + 1 } else { lane };
        let mut packets = 0usize;
        let mut bytes = 0usize;
        for lane in self.lanes.iter().skip(start) {
            for packet in lane {
                packets = packets.saturating_add(1);
                bytes = bytes.saturating_add(packet.stored_bytes());
            }
        }
        (packets, bytes)
    }

    pub(super) fn is_expired(&self, packet: &PendingPacket, delivery: Option<Instant>) -> bool {
        let PendingPacket::Plain { packet: raw, .. } = packet;
        if raw.tuning_expired() {
            return true;
        }
        if !self.enabled || !raw.tunes_transport() || self.lane(packet) == 0 {
            return false;
        }
        let packet = raw;
        let Some(ready) =
            delivery.and_then(|deadline| deadline.checked_sub(OUTBOUND_DELIVERY_DEADLINE))
        else {
            return false;
        };
        // The existing startup deadline remains the authority while waiting
        // for a peer's first usable path.
        packet.trace.as_ref().is_some_and(|trace| {
            let start = ready.max(trace.tun_read_completed);
            tokio::time::Instant::now().saturating_duration_since(start.into()) > QUEUE_AGE
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        dataplane::{DataplaneTxTrace, OutboundPacket},
        network_outbound::{
            queue::PeerPendingQueue, MAX_PENDING_BYTES_PER_PEER, MAX_PENDING_PACKETS_PER_PEER,
        },
    };

    fn packet(class: usize, at: Instant) -> PendingPacket {
        let size: u16 = [64, 128, 1400][class];
        let mut ip = vec![0; usize::from(size)];
        ip[0] = 0x45;
        ip[2..4].copy_from_slice(&size.to_be_bytes());
        ip[8] = 64;
        ip[9] = if class == 0 { 1 } else { 17 };
        ip[12..20].copy_from_slice(&[10, 80, 0, 1, 10, 80, 0, 2]);
        ip[20..24].copy_from_slice(&[48, 1, 48, 2]);
        ip[24..26].copy_from_slice(&(size - 20).to_be_bytes());
        PendingPacket::plain(
            crate::request_carriage::RawRequestDelivery::from(OutboundPacket {
                room_authorization: None,
                peer_id: "selected-peer".into(),
                dst_ip: "10.80.0.2".into(),
                packet: ip,
                trace: Some(DataplaneTxTrace {
                    sampled: false,
                    tun_read_started: at,
                    tun_read_completed: at,
                    route_ready: Some(at),
                    dataplane_queue_send_started: None,
                    transport_queue_dequeued: None,
                    transport_queue_send_started: None,
                    network_queue_dequeued: None,
                }),
            })
            .mark_tun_read(),
        )
    }

    // Construct structurally valid parity via the production encoder, rather
    // than simulating an arbitrary priority marker.
    fn parity_records(at: Instant) -> Vec<PendingPacket> {
        use crate::{
            config::{FecMode, TransportConfig},
            transport_tuning::{self, IngressKey, Message, SessionKey, Tuning},
        };
        let tuning = Tuning::default();
        let key = SessionKey {
            generation: 1,
            instance: 1,
        };
        let config = TransportConfig {
            fec_mode: FecMode::Strong,
            ..TransportConfig::default()
        };
        tuning.input(
            "selected-peer",
            key,
            IngressKey {
                relay: None,
                socket_owner: None,
                socket_index: None,
                address: None,
            },
            Some(Message::Hello {
                acknowledgement: true,
                fixed_fec: true,
                accept_fec: true,
            }),
            0,
            None,
            &config,
        );
        (0..6)
            .flat_map(|counter| {
                tuning.sent(
                    "selected-peer",
                    key,
                    None,
                    None,
                    counter,
                    &[0; 1432],
                    &config,
                    false,
                )
            })
            .map(|mut record| {
                assert!(matches!(
                    transport_tuning::decode(&record),
                    Some(Message::Parity(_))
                ));
                transport_tuning::stamp(&mut record, key);
                PendingPacket::plain(crate::request_carriage::RawRequestDelivery::tuning_record(
                    OutboundPacket {
                        room_authorization: None,
                        peer_id: "selected-peer".into(),
                        dst_ip: "10.80.0.2".into(),
                        packet: record,
                        trace: None,
                    },
                    tokio::time::Instant::from_std(at) + Duration::from_millis(40),
                ))
            })
            .collect()
    }

    fn is_parity(packet: &PendingPacket) -> bool {
        matches!(
            crate::transport_tuning::decode(packet.raw_packet()),
            Some(crate::transport_tuning::Message::Parity(_))
        )
    }

    #[tokio::test(start_paused = true)]
    async fn pressure_requires_real_business_backlog_or_capacity_loss_and_yields_only_parity() {
        use std::sync::atomic::Ordering;
        let start = tokio::time::Instant::now().into_std();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        queue.enqueue(packet(2, start));
        tokio::time::advance(Duration::from_millis(50)).await;
        let now = tokio::time::Instant::now().into_std();
        assert!(!queue.local_fec_pressure(now), "not yet delivering");
        queue.delivery_deadline = Some(start + OUTBOUND_DELIVERY_DEADLINE);
        assert!(
            !queue.local_fec_pressure(now),
            "single aged packet is not sustained backlog"
        );
        queue.enqueue(packet(2, now));
        queue.enqueue(packet(0, now));
        for record in parity_records(now) {
            queue.enqueue(record);
        }
        assert!(queue.local_fec_pressure(now));
        // Sending under pressure still gives control its turn and retains
        // per-lane FIFO. Valid parity is deferred, not sent before originals.
        let control = queue.pop_front_for_delivery(true).unwrap();
        assert_eq!(traffic_class(control.raw_packet()), TrafficClass::Control);
        for _ in 0..2 {
            let original = queue.pop_front_for_delivery(true).unwrap();
            assert!(!is_parity(&original));
        }
        assert!(!queue.local_fec_pressure(now));
        assert!(is_parity(&queue.pop_front_for_delivery(false).unwrap()));

        let mut queue = PeerPendingQueue::new();
        queue.delivery_deadline = Some(now + OUTBOUND_DELIVERY_DEADLINE);
        for _ in 0..MAX_PENDING_PACKETS_PER_PEER {
            assert!(queue.enqueue(packet(2, now)).0.is_empty());
        }
        let (dropped, _) = queue.enqueue(packet(2, now));
        assert_eq!(dropped.len(), 1);
        let tuning = crate::transport_tuning::Tuning::default();
        dropped[0].count_local_queue_drop(
            &tuning,
            crate::transport_tuning::LocalQueueDropReason::Capacity,
        );
        let (dropped, _) = queue.enqueue(parity_records(now).remove(0));
        dropped[0].count_local_queue_drop(
            &tuning,
            crate::transport_tuning::LocalQueueDropReason::Capacity,
        );
        assert_eq!(tuning.local_original_queue_drops.load(Ordering::Relaxed), 1);
        assert_eq!(tuning.local_parity_queue_drops.load(Ordering::Relaxed), 1);
        let counts = tuning.local_original_queue_drop_breakdown();
        assert_eq!(counts[0][1][2], 1);
        assert_eq!(counts.iter().flatten().flatten().sum::<u64>(), 1);
        let shell = queue.timing_shell();
        assert!(
            shell.local_fec_pressure(now),
            "actor shell retains same-generation capacity evidence"
        );
        tokio::time::advance(Duration::from_millis(151)).await;
        assert!(!shell.local_fec_pressure(tokio::time::Instant::now().into_std()));
    }

    #[tokio::test(start_paused = true)]
    async fn saturated_queue_never_trades_unsent_originals_for_parity() {
        let now = tokio::time::Instant::now().into_std();
        for enabled in [true, false] {
            let mut queue = PeerPendingQueue::new();
            queue.queue.enabled = enabled;
            for _ in 0..MAX_PENDING_PACKETS_PER_PEER {
                assert!(queue.enqueue(packet(2, now)).0.is_empty());
            }
            let parity = parity_records(now);
            assert_eq!(parity.len(), 6);
            for record in parity {
                let (dropped, _) = queue.enqueue(record);
                assert_eq!(dropped.len(), 1);
                assert!(
                    is_parity(&dropped[0]),
                    "redundancy must not evict a queued, never-transmitted original"
                );
            }
            assert!(queue.queue.iter().all(|record| !is_parity(record)));
            assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
        }
    }

    #[tokio::test(start_paused = true)]
    async fn mixed_queue_evicts_optional_redundancy_before_business() {
        let now = tokio::time::Instant::now().into_std();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        for record in parity_records(now) {
            assert!(queue.enqueue(record).0.is_empty());
        }
        for _ in 6..MAX_PENDING_PACKETS_PER_PEER {
            assert!(queue.enqueue(packet(2, now)).0.is_empty());
        }
        let (dropped, _) = queue.enqueue(packet(2, now));
        assert_eq!(dropped.len(), 1);
        assert!(is_parity(&dropped[0]));
        assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
    }

    #[tokio::test(start_paused = true)]
    async fn redundancy_respects_byte_limit_and_expiry() {
        let now = tokio::time::Instant::now().into_std();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        for _ in 0..32 {
            let mut jumbo = packet(2, now);
            let PendingPacket::Plain { packet, .. } = &mut jumbo;
            let length = 65_503u16;
            packet.packet.resize(usize::from(length), 0);
            packet.packet[2..4].copy_from_slice(&length.to_be_bytes());
            packet.packet[24..26].copy_from_slice(&(length - 20).to_be_bytes());
            assert!(queue.enqueue(jumbo).0.is_empty());
        }
        let before = (queue.queue.len(), queue.bytes);
        let record = parity_records(now).remove(0);
        let len = record.stored_bytes();
        assert!(before.1 + len > MAX_PENDING_BYTES_PER_PEER);
        let (dropped, bytes) = queue.enqueue(record);
        assert_eq!((dropped.len(), bytes), (1, len));
        assert!(is_parity(&dropped[0]));
        assert_eq!((queue.queue.len(), queue.bytes), before);
        let record = parity_records(now).remove(0);
        assert!(!queue.queue.is_expired(&record, None));
        tokio::time::advance(Duration::from_millis(40)).await;
        assert!(queue.queue.is_expired(&record, None));
    }

    #[tokio::test(start_paused = true)]
    async fn control_and_current_originals_get_service_during_parity_bursts() {
        let now = tokio::time::Instant::now().into_std();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        for _ in 0..4 {
            for record in parity_records(now) {
                assert!(queue.enqueue(record).0.is_empty());
            }
        }
        for _ in 0..24 {
            assert!(queue.enqueue(packet(2, now)).0.is_empty());
            assert!(queue.enqueue(packet(1, now)).0.is_empty());
            assert!(queue.enqueue(packet(0, now)).0.is_empty());
        }
        let control = queue.pop_front().unwrap();
        assert_eq!(traffic_class(control.raw_packet()), TrafficClass::Control);
        let mut counts = [0; 3];
        let mut since_control = 0;
        for _ in 0..15 {
            let record = queue.pop_front().unwrap();
            if traffic_class(record.raw_packet()) == TrafficClass::Control {
                since_control = 0;
            } else {
                since_control += 1;
            }
            assert!(
                since_control <= 2,
                "control service gap exceeded three turns"
            );
            if is_parity(&record) {
                counts[0] += 1;
            } else if traffic_class(record.raw_packet()) == TrafficClass::Bulk {
                counts[1] += 1;
            } else {
                counts[2] += 1;
            }
        }
        assert!(counts[0] > 0, "FEC remains serviceable with spare capacity");
        assert!(counts[1] >= counts[0], "original={:?}", counts);
        assert!(counts[2] > 0, "control and interactive service retained");
    }

    #[tokio::test(start_paused = true)]
    async fn qos_off_preserves_business_fifo_and_backpressure_repark() {
        let now = tokio::time::Instant::now().into_std();
        let mut queue = PeerPendingQueue::new();
        for (index, class) in [2, 0, 1, 2, 0, 1].into_iter().enumerate() {
            let mut record = packet(class, now);
            let PendingPacket::Plain { packet, .. } = &mut record;
            packet.packet[30] = index as u8;
            assert!(queue.enqueue(record).0.is_empty());
        }
        for record in parity_records(now) {
            assert!(queue.enqueue(record).0.is_empty());
        }
        let first = queue.pop_front().unwrap();
        assert_eq!(first.raw_packet()[30], 0);
        queue.push_front(first);
        let mut originals = Vec::new();
        let mut parity = 0;
        while let Some(record) = queue.pop_front() {
            if is_parity(&record) {
                parity += 1;
            } else {
                originals.push(record.raw_packet()[30]);
            }
        }
        assert_eq!(originals, [0, 1, 2, 3, 4, 5]);
        assert_eq!(parity, 6);
        assert_eq!(queue.bytes, 0);
    }

    #[tokio::test(start_paused = true)]
    async fn paced_udp_stream_preserves_originals_and_redundancy_with_spare_capacity() {
        const PACKETS: usize = 600;
        for input_mbps in [4u64, 8] {
            // 1,400-byte original at 4 or 8 Mbit/s, with a deterministic
            // two-times faster link to leave room for strong FEC.
            let arrival_us = 1400 * 8 / input_mbps;
            let link_mbps = input_mbps * 2;
            let start = tokio::time::Instant::now();
            let mut queue = PeerPendingQueue::new();
            queue.queue.enabled = true;
            let mut next_arrival = 0;
            let mut ready = 0;
            let mut sent = Vec::new();
            let mut parity = 0;
            let mut dropped = 0;
            let mut expired = 0;
            let mut tick = 0;
            while tick <= PACKETS as u64 * arrival_us + 100_000 {
                let now = tokio::time::Instant::now().into_std();
                if next_arrival < PACKETS && tick >= next_arrival as u64 * arrival_us {
                    dropped += queue.enqueue(packet(2, now)).0.len();
                    next_arrival += 1;
                }
                if tick >= ready {
                    while let Some(record) = queue.pop_front() {
                        if queue.queue.is_expired(
                            &record,
                            Some(start.into_std() + OUTBOUND_DELIVERY_DEADLINE),
                        ) {
                            expired += 1;
                            continue;
                        }
                        let bytes = record.stored_bytes() as u64 + 60;
                        ready = tick + (bytes * 8).div_ceil(link_mbps);
                        if is_parity(&record) {
                            parity += 1;
                        } else {
                            let PendingPacket::Plain { packet, .. } = record;
                            let age = now
                                .duration_since(packet.trace.as_ref().unwrap().tun_read_completed);
                            sent.push(age.as_micros() as u64);
                            if sent.len().is_multiple_of(6) {
                                for record in parity_records(now) {
                                    dropped += queue.enqueue(record).0.len();
                                }
                            }
                        }
                        break;
                    }
                }
                if next_arrival == PACKETS && queue.queue.is_empty() {
                    break;
                }
                tick += 100;
                tokio::time::advance(Duration::from_micros(100)).await;
            }
            assert_eq!(
                (sent.len(), parity, dropped, expired),
                (PACKETS, PACKETS, 0, 0)
            );
            sent.sort_unstable();
            let p95 = sent[(sent.len() * 95).div_ceil(100) - 1];
            let p99 = sent[(sent.len() * 99).div_ceil(100) - 1];
            eprintln!(
                "{input_mbps} Mbit/s stream with strong FEC; original p95={p95}us p99={p99}us; sent {parity} parity frames"
            );
            assert!(p95 < 10_000);
        }
    }

    #[derive(Default, Debug)]
    struct BurstResult {
        offered: usize,
        original_sent: usize,
        original_local_drop: usize,
        parity_local_drop: usize,
        original_wire_loss: usize,
        parity_wire_loss: usize,
        parity_generated: usize,
        original_age_us: Vec<u64>,
    }

    impl BurstResult {
        fn local_drop(&mut self, packet: &PendingPacket) {
            if is_parity(packet) {
                self.parity_local_drop += 1;
            } else {
                self.original_local_drop += 1;
            }
        }

        fn p95(&mut self) -> u64 {
            self.original_age_us.sort_unstable();
            self.original_age_us[(self.original_age_us.len() * 95).div_ceil(100) - 1]
        }
    }

    // Two 60fps UDP flows produce staggered 18-packet video bursts, totaling
    // about 24.2Mbit/s of original IP payload. The service link is 32Mbit/s
    // before serialization overhead: it can sustain originals, not strong
    // FEC continuously. Missing authenticated wire counters (including
    // parity) feed the real receive estimator; pre-encryption queue drops
    // do not allocate counters. This is a deterministic service/feedback
    // model, not an actual socket or a real-device throughput measurement.
    async fn two_flow_burst(pressure_policy: bool) -> BurstResult {
        use crate::{
            config::TransportConfig,
            request_carriage::RawRequestDelivery,
            transport_tuning::{self, IngressKey, Message, SessionKey, Tuning},
        };
        let mut result = BurstResult::default();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        let config = TransportConfig::default();
        let key = SessionKey {
            generation: 1,
            instance: 1,
        };
        let path = IngressKey {
            relay: None,
            socket_owner: Some(1),
            socket_index: Some(1),
            address: None,
        };
        let sender = Tuning::default();
        let receiver = Tuning::default();
        for tuning in [&sender, &receiver] {
            tuning.input(
                "selected-peer",
                key,
                path,
                Some(Message::Hello {
                    acknowledgement: true,
                    fixed_fec: false,
                    accept_fec: true,
                }),
                0,
                None,
                &config,
            );
        }
        // Start with plausible high loss feedback, already seen on the real
        // streaming session, then feed subsequent reports from this model.
        for counter in 1..=64 {
            sender.sent(
                "selected-peer",
                key,
                None,
                None,
                counter,
                &[0; 1432],
                &config,
                false,
            );
        }
        sender.input(
            "selected-peer",
            key,
            path,
            Some(Message::Feedback {
                loss_bp: 1000,
                through_counter: 64,
            }),
            1,
            None,
            &config,
        );
        let start = tokio::time::Instant::now();
        queue.delivery_deadline = Some(start.into_std() + OUTBOUND_DELIVERY_DEADLINE);
        let mut next_burst = 0u64;
        let mut tick = 0u64;
        let mut ready = 0u64;
        let mut counter = 65u64;
        let mut feedback_counter = 2u64;
        let mut random = 0x612eccbad99459a3u64;
        while tick <= 2_500_000 {
            let now = tokio::time::Instant::now().into_std();
            if tick >= next_burst && next_burst < 2_000_000 {
                // Two port pairs, each emits every second burst.
                let flow = ((next_burst / 8333) % 2) as u8;
                for _ in 0..18 {
                    let mut original = packet(2, now);
                    let PendingPacket::Plain { packet, .. } = &mut original;
                    packet.packet[21] += flow;
                    result.offered += 1;
                    for dropped in queue.enqueue(original).0 {
                        result.local_drop(&dropped);
                    }
                }
                next_burst += 8333;
            }
            if tick >= ready {
                while !queue.queue.is_empty() {
                    let pressure = pressure_policy && queue.local_fec_pressure(now);
                    let record = queue.pop_front_for_delivery(pressure).unwrap();
                    if queue.queue.is_expired(&record, queue.delivery_deadline) {
                        result.local_drop(&record);
                        continue;
                    }
                    let parity = is_parity(&record);
                    let bytes = record.stored_bytes() as u64 + 60;
                    ready = tick + (bytes * 8).div_ceil(32);
                    // Reproducible burst-correlated loss and a small random
                    // background component, only after assigning a counter.
                    random ^= random << 13;
                    random ^= random >> 7;
                    random ^= random << 17;
                    let lost = counter % 113 < 8 || random % 100 < 2;
                    if parity {
                        result.parity_wire_loss += usize::from(lost);
                    } else {
                        result.original_sent += 1;
                        result.original_wire_loss += usize::from(lost);
                        let PendingPacket::Plain { packet, .. } = &record;
                        result.original_age_us.push(
                            now.duration_since(packet.trace.as_ref().unwrap().tun_read_completed)
                                .as_micros() as u64,
                        );
                        for mut parity in sender.sent(
                            "selected-peer",
                            key,
                            None,
                            None,
                            counter,
                            &[0; 1432],
                            &config,
                            pressure,
                        ) {
                            assert!(matches!(
                                transport_tuning::decode(&parity),
                                Some(Message::Parity(_))
                            ));
                            result.parity_generated += 1;
                            transport_tuning::stamp(&mut parity, key);
                            let packet = PendingPacket::plain(RawRequestDelivery::tuning_record(
                                OutboundPacket {
                                    room_authorization: None,
                                    peer_id: "selected-peer".into(),
                                    dst_ip: "10.80.0.2".into(),
                                    packet: parity,
                                    trace: None,
                                },
                                tokio::time::Instant::from_std(now) + Duration::from_millis(40),
                            ));
                            for dropped in queue.enqueue(packet).0 {
                                result.local_drop(&dropped);
                            }
                        }
                    }
                    if !lost {
                        // All authenticated record kinds reach the same
                        // Loss::observe. There is no physical encrypted wire
                        // or recovery claim in this service model.
                        let feedback = receiver
                            .input("selected-peer", key, path, None, counter, None, &config)
                            .record;
                        if let Some(feedback) = feedback {
                            sender.input(
                                "selected-peer",
                                key,
                                path,
                                transport_tuning::decode(&feedback),
                                feedback_counter,
                                None,
                                &config,
                            );
                            feedback_counter += 1;
                        }
                    }
                    counter += 1;
                    break;
                }
            }
            if next_burst >= 2_000_000 && queue.queue.is_empty() {
                break;
            }
            tick += 50;
            tokio::time::advance(Duration::from_micros(50)).await;
        }
        assert!(queue.queue.is_empty());
        assert_eq!(
            result.offered,
            result.original_sent + result.original_local_drop
        );
        assert!(result.original_wire_loss > 0);
        result
    }

    #[tokio::test(start_paused = true)]
    async fn burst_feedback_pressure_reduces_local_original_loss_without_removing_fec() {
        let mut blind = two_flow_burst(false).await;
        let mut adaptive = two_flow_burst(true).await;
        let summary = |result: &BurstResult| {
            (
                result.offered,
                result.original_sent,
                result.original_local_drop,
                result.parity_generated,
                result.parity_local_drop,
                result.original_wire_loss,
                result.parity_wire_loss,
            )
        };
        let blind_p95 = blind.p95();
        let adaptive_p95 = adaptive.p95();
        eprintln!("24Mbit/s bursts (offered, sent, local original drops, parity generated, local parity drops, wire original loss, wire parity loss): blind={:?} age_p95={}us guarded={:?} age_p95={}us", summary(&blind), blind_p95, summary(&adaptive), adaptive_p95);
        assert!(
            blind.original_local_drop > 20,
            "model must reproduce capacity/age loss"
        );
        assert!(adaptive.original_local_drop * 4 < blind.original_local_drop);
        assert!(adaptive_p95 < blind_p95);
        assert!(
            adaptive.parity_generated > 0,
            "adaptive parity must resume when headroom returns"
        );
        assert!(adaptive.parity_generated < blind.parity_generated);
    }

    #[tokio::test(start_paused = true)]
    async fn priorities_bound_mean_and_tail_latency_with_bulk_saturation() {
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        let start = tokio::time::Instant::now();
        let deadline = start.into_std() + OUTBOUND_DELIVERY_DEADLINE;
        let mut delays = [Vec::new(), Vec::new(), Vec::new()];
        let mut arrivals = [0; 3];
        let mut allocated = 0;
        let mut max_resident = 0;
        let mut evicted = 0;
        let mut expired = 0;
        let mut link_ready = start;
        const BYTES_PER_MS: u64 = 500;
        for tick in 0..4000 {
            let now = tokio::time::Instant::now();
            for class in [2, 2, 2]
                .into_iter()
                .chain((tick % 17 == 0).then_some(0))
                .chain((tick % 13 == 0).then_some(1))
            {
                arrivals[class] += 1;
                let (dropped, _) = queue.enqueue(packet(class, now.into_std()));
                evicted += dropped.len();
            }
            max_resident = max_resident.max(queue.queue.len());
            allocated = allocated.max(queue.bytes);
            if now >= link_ready {
                while let Some(packet) = queue.pop_front() {
                    if queue.queue.is_expired(&packet, Some(deadline)) {
                        expired += 1;
                        continue;
                    }
                    let bucket = queue.queue.lane(&packet);
                    let PendingPacket::Plain { packet, .. } = packet;
                    let trace = packet.trace.as_ref().unwrap();
                    delays[bucket].push(
                        now.duration_since(trace.tun_read_completed.into())
                            .as_micros() as u64,
                    );
                    link_ready = now
                        + Duration::from_micros(
                            (packet.payload().len() as u64 * 1000).div_ceil(BYTES_PER_MS),
                        );
                    break;
                }
            }
            tokio::time::advance(Duration::from_millis(1)).await;
        }
        assert!(
            max_resident <= MAX_PENDING_PACKETS_PER_PEER && allocated <= MAX_PENDING_BYTES_PER_PEER
        );
        assert!(evicted > 0 || expired > 0);
        assert!(delays[2].len() > 300);
        assert!(delays[0].len() + 1 >= arrivals[0] && delays[1].len() + 1 >= arrivals[1]);
        let latencies = delays.each_mut().map(|samples| {
            samples.sort_unstable();
            let mean = samples.iter().sum::<u64>() as f64 / samples.len() as f64;
            let p99 = samples[(samples.len() * 99).div_ceil(100) - 1];
            (mean, p99)
        });
        eprintln!("4 Mbit/s queue mean/P99 µs {latencies:?}, peak {max_resident} frames and {allocated} bytes, dropped {evicted}+{expired}");
        for (mean, p99) in &latencies[..2] {
            assert!(*mean < latencies[2].0 / 5.0);
            assert!(*p99 < latencies[2].1 / 5);
        }
    }

    #[tokio::test(start_paused = true)]
    async fn stale_bulk_is_discarded_after_delivery_begins() {
        let lanes = PacketQueues {
            enabled: true,
            ..PacketQueues::default()
        };
        let now = tokio::time::Instant::now();
        let bulk = packet(2, now.into_std());
        let control = packet(0, now.into_std());
        tokio::time::advance(QUEUE_AGE + Duration::from_millis(1)).await;
        assert!(!lanes.is_expired(&bulk, None));
        let delivery = Some(now.into_std() + OUTBOUND_DELIVERY_DEADLINE);
        assert!(lanes.is_expired(&bulk, delivery));
        assert!(!lanes.is_expired(&control, delivery));
        let tuning = crate::transport_tuning::Tuning::default();
        bulk.count_local_queue_drop(
            &tuning,
            crate::transport_tuning::LocalQueueDropReason::Expiry,
        );
        let counts = tuning.local_original_queue_drop_breakdown();
        assert_eq!(counts[1][1][2], 1);
        assert_eq!(counts.iter().flatten().flatten().sum::<u64>(), 1);
        assert_eq!(
            tuning
                .local_original_queue_drops
                .load(std::sync::atomic::Ordering::Relaxed),
            1
        );
    }

    fn tagged_packet(class: usize, at: Instant, marker: u16) -> PendingPacket {
        let mut record = packet(class, at);
        let PendingPacket::Plain { packet, .. } = &mut record;
        packet.packet[30] = (marker >> 8) as u8;
        packet.packet[31] = (marker & 0xff) as u8;
        record
    }

    fn packet_marker(record: &PendingPacket) -> u16 {
        let raw = record.raw_packet();
        u16::from_be_bytes([raw[30], raw[31]])
    }

    fn packet_with_size(class: usize, at: Instant, size: usize) -> PendingPacket {
        let mut record = packet(class, at);
        let PendingPacket::Plain { packet, .. } = &mut record;
        packet.packet.resize(size, 0);
        let ip_len = u16::try_from(size).expect("IP packet fits u16");
        packet.packet[2..4].copy_from_slice(&ip_len.to_be_bytes());
        if class != 0 {
            let udp_len = u16::try_from(size.saturating_sub(20)).unwrap_or(u16::MAX);
            packet.packet[24..26].copy_from_slice(&udp_len.to_be_bytes());
        }
        record
    }

    #[tokio::test(start_paused = true)]
    async fn live_ingress_same_class_overflow_keeps_fresh_tail_and_fifo_order() {
        let now = tokio::time::Instant::now().into_std();
        for (enabled, class) in [(true, 0usize), (true, 1), (true, 2), (false, 2)] {
            let mut queue = PeerPendingQueue::new();
            queue.queue.enabled = enabled;
            for index in 0..MAX_PENDING_PACKETS_PER_PEER {
                assert!(queue
                    .enqueue(tagged_packet(class, now, index as u16))
                    .0
                    .is_empty());
            }
            let (dropped, _) = queue.enqueue(tagged_packet(class, now, 0xffff));
            assert_eq!(dropped.len(), 1);
            assert_eq!(
                packet_marker(&dropped[0]),
                0,
                "live ingress drops the oldest same-class packet"
            );
            assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
            let markers: Vec<u16> = queue.queue.iter().map(packet_marker).collect();
            assert_eq!(markers[0], 1);
            assert_eq!(*markers.last().unwrap(), 0xffff);
            assert!(markers.windows(2).all(|pair| pair[0] < pair[1]));
        }
    }

    #[tokio::test(start_paused = true)]
    async fn live_ingress_drops_near_expiry_old_packet_before_fresh_lifetime() {
        let start = tokio::time::Instant::now();
        let old_at = start.into_std();
        let deadline = old_at + OUTBOUND_DELIVERY_DEADLINE;
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        queue.delivery_deadline = Some(deadline);
        for index in 0..MAX_PENDING_PACKETS_PER_PEER {
            assert!(queue
                .enqueue(tagged_packet(2, old_at, index as u16))
                .0
                .is_empty());
        }
        tokio::time::advance(QUEUE_AGE + Duration::from_millis(1)).await;
        let fresh_at = tokio::time::Instant::now().into_std();
        let fresh = tagged_packet(2, fresh_at, 9000);
        assert!(queue
            .queue
            .is_expired(queue.queue.front().unwrap(), Some(deadline)));
        assert!(!queue.queue.is_expired(&fresh, Some(deadline)));
        let (dropped, _) = queue.enqueue(fresh);
        assert_eq!(dropped.len(), 1);
        assert_eq!(packet_marker(&dropped[0]), 0);
        assert!(queue.queue.is_expired(&dropped[0], Some(deadline)));
        assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);
        assert!(queue
            .queue
            .iter()
            .any(|record| packet_marker(record) == 9000));
    }

    #[tokio::test(start_paused = true)]
    async fn live_ingress_displaces_parity_then_lower_class_before_same_class() {
        let now = tokio::time::Instant::now().into_std();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        for index in 0..(MAX_PENDING_PACKETS_PER_PEER - 3) {
            assert!(queue
                .enqueue(tagged_packet(2, now, index as u16))
                .0
                .is_empty());
        }
        assert!(queue.enqueue(tagged_packet(1, now, 2000)).0.is_empty());
        assert!(queue.enqueue(tagged_packet(0, now, 2001)).0.is_empty());
        assert!(queue.enqueue(parity_records(now).remove(0)).0.is_empty());
        assert_eq!(queue.queue.len(), MAX_PENDING_PACKETS_PER_PEER);

        let (dropped, _) = queue.enqueue(tagged_packet(2, now, 3000));
        assert_eq!(dropped.len(), 1);
        assert!(is_parity(&dropped[0]));
        assert!(queue
            .queue
            .iter()
            .any(|record| packet_marker(record) == 2000));
        assert!(queue
            .queue
            .iter()
            .any(|record| packet_marker(record) == 2001));
        assert!(queue
            .queue
            .iter()
            .any(|record| packet_marker(record) == 3000));

        let bulk_before = queue
            .queue
            .iter()
            .filter(|record| queue.queue.lane(record) == 2)
            .count();
        let (dropped, _) = queue.enqueue(tagged_packet(0, now, 3001));
        assert_eq!(dropped.len(), 1);
        assert_eq!(queue.queue.lane(&dropped[0]), 2);
        let bulk_after = queue
            .queue
            .iter()
            .filter(|record| queue.queue.lane(record) == 2)
            .count();
        assert_eq!(bulk_after + 1, bulk_before);
    }

    #[tokio::test(start_paused = true)]
    async fn byte_capacity_failure_rejects_arrival_without_evicting_parity() {
        let now = tokio::time::Instant::now().into_std();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = true;
        let parity = parity_records(now).remove(0);
        let parity_len = parity.stored_bytes();
        let arrival = packet_with_size(2, now, 4096);
        let arrival_len = arrival.stored_bytes();
        assert!(arrival_len > parity_len + 1);
        let mut remaining = MAX_PENDING_BYTES_PER_PEER - 1 - parity_len;
        while remaining > 0 {
            let size = remaining.min(65_000);
            assert!(queue.enqueue(packet_with_size(0, now, size)).0.is_empty());
            remaining -= size;
        }
        assert!(queue.enqueue(parity).0.is_empty());
        assert_eq!(queue.bytes, MAX_PENDING_BYTES_PER_PEER - 1);
        let len_before = queue.queue.len();
        let (dropped, dropped_bytes) = queue.enqueue(arrival);
        assert_eq!(dropped.len(), 1, "only the arriving packet is discarded");
        assert_eq!(dropped_bytes, arrival_len);
        assert_eq!(queue.bytes, MAX_PENDING_BYTES_PER_PEER - 1);
        assert_eq!(queue.queue.len(), len_before);
        assert!(
            queue.queue.iter().any(is_parity),
            "parity must not be sacrificed for an arrival that still cannot fit"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn qos_off_burst_reports_throughput_latency_and_loss() {
        const LINK_BYTES_PER_MS: u64 = 500;
        let start = tokio::time::Instant::now();
        let mut queue = PeerPendingQueue::new();
        queue.queue.enabled = false;
        queue.delivery_deadline = Some(start.into_std() + OUTBOUND_DELIVERY_DEADLINE);
        let mut next_ready = start;
        let mut offered = 0usize;
        let mut sent_bytes = 0usize;
        let mut capacity_drops = 0usize;
        let mut expired = 0usize;
        let mut ages = Vec::new();
        let mut peak_frames = 0usize;
        let mut peak_bytes = 0usize;
        for tick in 0..10_000u64 {
            let now = tokio::time::Instant::now();
            if tick < 1_000 {
                for _ in 0..3 {
                    let record = packet(2, now.into_std());
                    offered += record.stored_bytes();
                    for dropped in queue.enqueue(record).0 {
                        capacity_drops += 1;
                        drop(dropped);
                    }
                }
            }
            if now >= next_ready {
                while let Some(record) = queue.pop_front() {
                    if queue.queue.is_expired(&record, queue.delivery_deadline) {
                        expired += 1;
                        continue;
                    }
                    let bytes = record.stored_bytes();
                    let PendingPacket::Plain { packet, .. } = &record;
                    ages.push(
                        now.duration_since(packet.trace.as_ref().unwrap().tun_read_completed.into())
                            .as_micros() as u64,
                    );
                    sent_bytes += bytes;
                    next_ready = now
                        + Duration::from_micros((bytes as u64 * 1000).div_ceil(LINK_BYTES_PER_MS));
                    break;
                }
            }
            peak_frames = peak_frames.max(queue.queue.len());
            peak_bytes = peak_bytes.max(queue.bytes);
            tokio::time::advance(Duration::from_millis(1)).await;
        }
        ages.sort_unstable();
        let p95 = ages[ages.len() * 95 / 100];
        let p99 = ages[ages.len() * 99 / 100];
        eprintln!(
            "QoS off 4 Mbit/s burst: offered={offered} sent={sent_bytes} capacity_drops={capacity_drops} expired={expired} p95_us={p95} p99_us={p99} peak_frames={peak_frames} peak_bytes={peak_bytes}"
        );
        assert!(peak_frames <= MAX_PENDING_PACKETS_PER_PEER);
        assert!(peak_bytes <= MAX_PENDING_BYTES_PER_PEER);
        assert!(capacity_drops > 0);
        assert!(ages.len() > 300);
        assert!(sent_bytes > 1_000_000);
    }
}
