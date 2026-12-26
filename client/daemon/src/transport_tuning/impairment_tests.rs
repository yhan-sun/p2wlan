use super::*;
use crate::config::{FecMode, TransportConfig};
use crate::peer::{ActiveBusinessPath, DirectValidationIdentity, PathEpoch};
use p2pnet_crypto::NodeIdentity;
use p2pnet_wireguard::{HandshakeInitiator, HandshakeResponder, TransportSession};
use std::{collections::BTreeMap, num::NonZeroUsize, time::Duration};

const KEY: SessionKey = SessionKey {
    generation: 7,
    instance: 19,
};
const PATH: IngressKey = IngressKey {
    relay: None,
    socket_owner: Some(2),
    socket_index: Some(1),
    address: None,
};
const PEER: &str = "test-peer";

fn sessions() -> (TransportSession, TransportSession) {
    let first = NodeIdentity::generate();
    let second = NodeIdentity::generate();
    let mut a = HandshakeInitiator::new(first, second.public_key(), None);
    let mut b = HandshakeResponder::new(second, None);
    let offer = a.create_initiation().unwrap();
    let (answer, b) = b.consume_initiation_and_respond(&offer).unwrap();
    let a = a.consume_response(&answer).unwrap();
    (TransportSession::new(a), TransportSession::new(b))
}

#[derive(Clone, Copy)]
enum LossModel {
    Healthy,
    FixedEvery(NonZeroUsize),
    RandomPercent(u8),
    Bursty,
}

struct Link {
    random: u64,
    impaired: bool,
    phase: LossModel,
    arrived_originals: usize,
    serial: u64,
    mtu: usize,
    bytes_per_tick: Option<NonZeroUsize>,
    next_link_tick: u64,
    tick: u64,
    packets: BTreeMap<(u64, u64), Vec<u8>>,
    dropped_originals: usize,
    dropped_parity: usize,
}

impl Link {
    fn new() -> Self {
        Self {
            random: 0x612e_ccba_d994_59a3,
            impaired: false,
            phase: LossModel::Healthy,
            arrived_originals: 0,
            serial: 0,
            mtu: usize::MAX,
            bytes_per_tick: None,
            next_link_tick: 0,
            tick: 0,
            packets: BTreeMap::new(),
            dropped_originals: 0,
            dropped_parity: 0,
        }
    }

    fn draw(&mut self, max: u64) -> u64 {
        let mut x = self.random;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.random = x;
        x % max
    }

    fn send(&mut self, wire: Vec<u8>, original: bool) {
        let drop_packet = match self.phase {
            LossModel::Healthy => false,
            LossModel::FixedEvery(period) => (self.serial + 1).is_multiple_of(period.get() as u64),
            LossModel::RandomPercent(percent) => self.draw(100) < u64::from(percent),
            LossModel::Bursty => {
                // Stationary loss about 9%, with correlated misses in a bad state.
                let transition = self.draw(100);
                self.impaired = if self.impaired {
                    transition >= 34
                } else {
                    transition < 5
                };
                self.draw(100) < if self.impaired { 59 } else { 2 }
            }
        };
        self.serial += 1;
        let jitter = self.draw(7);
        if drop_packet || wire.len().saturating_add(28) > self.mtu {
            if original {
                self.dropped_originals += 1;
            } else {
                self.dropped_parity += 1;
            }
            return;
        }
        let start = self.tick.max(self.next_link_tick);
        if let Some(rate) = self.bytes_per_tick {
            self.next_link_tick = start + wire.len().div_ceil(rate.get()) as u64;
        }
        let earliest = start + 1 + jitter;
        self.arrived_originals += usize::from(original);
        self.packets.insert((earliest, self.serial), wire);
    }

    fn next(&mut self) -> Option<Vec<u8>> {
        if self.packets.first_key_value()?.0 .0 > self.tick {
            return None;
        }
        self.packets.pop_first().map(|(_, wire)| wire)
    }
}

fn ip_packet(index: u64, length: u16) -> Vec<u8> {
    let mut packet = vec![0; usize::from(length)];
    packet[0] = 0x45;
    packet[2..4].copy_from_slice(&length.to_be_bytes());
    packet[8] = 64;
    packet[9] = 17;
    packet[12..20].copy_from_slice(&[10, 3, 0, 1, 10, 3, 0, 2]);
    packet[28..36].copy_from_slice(&index.to_be_bytes());
    packet[36..].fill(index as u8);
    packet
}

fn direct_path(endpoint: &str, generation: u64) -> ActiveBusinessPath {
    let remote: std::net::SocketAddr = endpoint.parse().unwrap();
    ActiveBusinessPath::Direct(DirectValidationIdentity::authenticated_ack(
        PathEpoch::unbound(generation, 11),
        13,
        42,
        Some(remote),
        remote,
    ))
}

fn direct_ingress(endpoint: &str) -> IngressKey {
    IngressKey {
        relay: None,
        socket_owner: Some(1),
        socket_index: Some(1),
        address: Some(endpoint.parse().unwrap()),
    }
}

#[derive(Clone)]
struct RecordedFeedback {
    key: SessionKey,
    ingress: IngressKey,
    counter: u64,
    plaintext: Vec<u8>,
    encrypted: Vec<u8>,
}

struct Exchange {
    tx: Tuning,
    rx: Tuning,
    sender: TransportSession,
    receiver: TransportSession,
    config: TransportConfig,
    link: Link,
    received: Vec<bool>,
    raw_received: usize,
    fec_received: usize,
    parity: usize,
    length: u16,
    key: SessionKey,
    ingress: IngressKey,
    path: Option<ActiveBusinessPath>,
    local_pressure: bool,
    original_submitted: usize,
    original_wire_bytes: usize,
    parity_plain_bytes: usize,
    parity_wire_bytes: usize,
    last_parity_wire: Option<Vec<u8>>,
    last_path_loss: Option<(ActiveBusinessPath, u16, u64)>,
    feedback_log: Vec<RecordedFeedback>,
}

impl Exchange {
    fn new(length: u16, count: usize) -> Self {
        let (sender, receiver) = sessions();
        Self {
            tx: Tuning::default(),
            rx: Tuning::default(),
            sender,
            receiver,
            config: TransportConfig::default(),
            link: Link::new(),
            received: vec![false; count],
            raw_received: 0,
            fec_received: 0,
            parity: 0,
            length,
            key: KEY,
            ingress: PATH,
            path: None,
            local_pressure: false,
            original_submitted: 0,
            original_wire_bytes: 0,
            parity_plain_bytes: 0,
            parity_wire_bytes: 0,
            last_parity_wire: None,
            last_path_loss: None,
            feedback_log: Vec::new(),
        }
    }

    fn submit(&mut self, index: usize) {
        let ip = ip_packet(index as u64, self.length);
        let counter = self.sender.send_counter();
        let wire = self.sender.encrypt_to_bytes(&ip).unwrap();
        self.original_submitted += 1;
        self.original_wire_bytes += wire.len();
        let records = self.tx.sent(
            PEER,
            self.key,
            self.path.clone(),
            None,
            counter,
            &wire,
            &self.config,
            self.local_pressure,
        );
        self.link.send(wire, true);
        for record in records {
            let parity = matches!(decode(&record), Some(Message::Parity(_)));
            if parity {
                self.parity += 1;
                self.parity_plain_bytes += record.len();
            }
            let encrypted = self.sender.encrypt_to_bytes(&record).unwrap();
            if parity {
                self.parity_wire_bytes += encrypted.len();
                self.last_parity_wire = Some(encrypted.clone());
            }
            self.link.send(encrypted, false);
        }
    }

    fn deliver(&mut self) {
        while let Some(wire) = self.link.next() {
            let counter = crate::transport::wire_counter(&wire).unwrap();
            let opened = match self.receiver.decrypt_from_bytes(&wire) {
                Ok(packet) => packet,
                Err(p2pnet_wireguard::WireGuardError::ReplayDetected(_)) => {
                    if let Some((_, _, feedback)) =
                        self.rx
                            .late_original(self.key.generation, self.ingress, counter, &wire)
                    {
                        self.feedback(&feedback);
                    }
                    continue;
                }
                Err(error) => panic!("{error}"),
            };
            let message = decode(&opened);
            let input = self.rx.input(
                PEER,
                self.key,
                self.ingress,
                message,
                counter,
                Some(&wire),
                &self.config,
            );
            if let Some(record) = input.record {
                self.feedback(&record);
            }
            if message.is_none() {
                self.record(&opened, false);
            }
            for recovered in input.recovered {
                match self.receiver.decrypt_from_bytes(&recovered) {
                    Ok(plain) => {
                        self.rx.authenticated_recovery(
                            PEER,
                            self.key,
                            crate::transport::wire_counter(&recovered).unwrap(),
                            &recovered,
                        );
                        self.record(&plain, true);
                    }
                    Err(p2pnet_wireguard::WireGuardError::ReplayDetected(_)) => {}
                    Err(error) => {
                        panic!("FEC produced ciphertext that failed authentication: {error}")
                    }
                }
            }
        }
    }

    fn feedback(&mut self, record: &[u8]) {
        let counter = self.receiver.send_counter();
        let return_wire = self.receiver.encrypt_to_bytes(record).unwrap();
        let reported = self.sender.decrypt_from_bytes(&return_wire).unwrap();
        let message = decode(&reported);
        let is_feedback = matches!(&message, Some(Message::Feedback { .. }));
        let input = self.tx.input(
            PEER,
            self.key,
            self.ingress,
            message,
            counter,
            Some(&return_wire),
            &self.config,
        );
        self.last_path_loss = input.path_loss;
        if is_feedback {
            self.feedback_log.push(RecordedFeedback {
                key: self.key,
                ingress: self.ingress,
                counter,
                plaintext: record.to_vec(),
                encrypted: return_wire,
            });
        }
    }

    fn switch_session(
        &mut self,
        key: SessionKey,
        path: Option<ActiveBusinessPath>,
        ingress: IngressKey,
    ) {
        let (sender, receiver) = sessions();
        self.sender = sender;
        self.receiver = receiver;
        self.key = key;
        self.path = path;
        self.ingress = ingress;
        self.link = Link::new();
        self.feedback_log.clear();
        self.last_path_loss = None;
    }

    fn record(&mut self, packet: &[u8], fec: bool) {
        let index = u64::from_be_bytes(packet[28..36].try_into().unwrap()) as usize;
        assert_eq!(
            packet,
            ip_packet(index as u64, self.length),
            "payload integrity"
        );
        assert!(
            !std::mem::replace(&mut self.received[index], true),
            "replay passed"
        );
        if fec {
            self.fec_received += 1;
        } else {
            self.raw_received += 1;
        }
    }

    async fn tick(&mut self) {
        self.link.tick += 1;
        tokio::time::advance(Duration::from_millis(1)).await;
        self.deliver();
    }

    async fn send_range(&mut self, indices: std::ops::Range<usize>) {
        for index in indices {
            self.submit(index);
            self.tick().await;
        }
        for _ in 0..8 {
            self.tick().await;
        }
    }
}

#[test]
fn fixed_loss_queueing_and_mtu_blackhole_are_deterministic() {
    let mut link = Link::new();
    link.phase = LossModel::FixedEvery(NonZeroUsize::new(20).unwrap());
    link.bytes_per_tick = NonZeroUsize::new(500);
    link.mtu = 1340;
    let too_large = vec![0; 1313];
    link.send(too_large, false);
    for _ in 0..999 {
        link.send(vec![0; 1200], true);
    }
    assert_eq!(link.arrived_originals, 949);
    assert_eq!(link.packets.len(), 949);
    let end = link.packets.last_key_value().unwrap().0 .0;
    assert!(end >= 2845);
    link.tick = end;
    assert_eq!(std::iter::from_fn(|| link.next()).count(), 949);
}

#[tokio::test(start_paused = true)]
async fn adaptive_fec_authenticates_recovery_and_retires_parity_on_a_healthy_path() {
    const WARM: usize = 500;
    const SAMPLE: usize = 18_000;
    const COOL: usize = 3000;
    for (name, model, threshold) in [
        ("random 10%", LossModel::RandomPercent(10), 0.97),
        ("Gilbert–Elliott", LossModel::Bursty, 0.97),
    ] {
        let mut link = Exchange::new(800, WARM + SAMPLE + COOL * 2);
        link.send_range(0..WARM).await;
        assert_eq!(link.parity, 0);
        assert_eq!(link.raw_received, WARM);
        link.link.phase = model;
        link.send_range(WARM..WARM + SAMPLE).await;
        let raw = (link.link.arrived_originals - WARM) as f64 / SAMPLE as f64;
        let recovered = (link.raw_received + link.fec_received - WARM) as f64 / SAMPLE as f64;
        eprintln!(
            "{name}: unprotected={raw:.4} delivered={recovered:.4} recovered_packets={} parity={}",
            link.fec_received, link.parity
        );
        assert!(link.parity > 0);
        assert!(recovered >= threshold && recovered > raw + 0.025);
        link.link.phase = LossModel::Healthy;
        link.send_range(WARM + SAMPLE..WARM + SAMPLE + COOL).await;
        let stable_parity = link.parity;
        assert_eq!(
            link.tx
                .peer_metrics(PEER, KEY.generation, link.config.fec_mode)
                .1,
            "off"
        );
        link.send_range(WARM + SAMPLE + COOL..WARM + SAMPLE + COOL * 2)
            .await;
        assert_eq!(link.parity, stable_parity);
    }
}

#[tokio::test(start_paused = true)]
async fn lz4_roundtrips_ip_skips_small_packets_and_suspends_incompressible_flow() {
    let mut encoder = Compression::default();
    let now = tokio::time::Instant::now();
    let packet = ip_packet(16, 1400);
    let compressed = encoder.encode(&packet, now).unwrap();
    assert!(compressed.len() < packet.len() / 4);
    let Some(Message::Compressed { length, data }) = decode(&compressed) else {
        panic!("expected compressed packet")
    };
    assert_eq!(Compression::decode(length, data).unwrap(), packet);
    assert!(encoder.encode(&ip_packet(1, 100), now).is_none());
    let mut link = Link::new();
    let mut entropy = packet.clone();
    for byte in &mut entropy[20..] {
        *byte = link.draw(256) as u8;
    }
    let copy = entropy.clone();
    for _ in 0..4 {
        assert!(encoder.encode(&entropy, now).is_none());
    }
    assert_eq!(entropy, copy);
    assert!(!encoder.should_try(packet.len(), now));
    assert!(encoder.encode(&packet, now).is_none());
    tokio::time::advance(Duration::from_secs(2)).await;
    assert!(encoder
        .encode(&packet, tokio::time::Instant::now())
        .is_some());
    eprintln!(
        "LZ4 translated {} into {} bytes",
        packet.len(),
        compressed.len()
    );
}

#[tokio::test(start_paused = true)]
async fn inbound_actor_authenticates_recovered_fragments_and_counts_replays() {
    use crate::{
        config::Config,
        control::PeerInfo,
        peer::PeerManager,
        transport::{ReceivedEncryptedPacket, WireGuardTransport},
    };
    use std::sync::{atomic::Ordering, Arc};
    use tokio::sync::mpsc;

    let mut config = Config::generate_default("https://control.invalid", "test-net").unwrap();
    config.transport.fec_mode = crate::config::FecMode::Strong;
    let peers = Arc::new(PeerManager::new(config));
    peers
        .add_peer(&PeerInfo {
            capabilities: Default::default(),
            registration_seq: 0,
            node_id: PEER.into(),
            virtual_ip: "10.3.0.1".into(),
            device_name: "Sender".into(),
            app_version: String::new(),
            public_key: "test-session".into(),
            endpoint: "127.0.0.1:1234".into(),
            nat_type: "Unknown".into(),
            online: true,
            last_seen: 0,
            relay_rtt_ms: None,
        })
        .await;

    let (mut sender, receiver) = sessions();
    let (transport, _outbound) = WireGuardTransport::new();
    let _ = transport.add_session(PEER, receiver).await;
    let generation = peers.current_network_generation_sync();
    let (wire_tx, wire_rx) = mpsc::channel(32);
    let (tun_tx, mut tun_rx) = mpsc::channel(16);
    let worker = tokio::spawn({
        let peers = peers.clone();
        async move {
            transport
                .run_inbound_with_peers(wire_rx, tun_tx, Some(peers), None)
                .await
        }
    });
    let envelope = |wire_bytes| ReceivedEncryptedPacket {
        source: None,
        local_endpoint: None,
        relay_endpoint: Some("tls://127.0.0.1:1234".into()),
        relay_connection_id: Some(3),
        relay_peer_id: Some(PEER.into()),
        socket_index: None,
        direct_socket: None,
        udp_transport_owner: None,
        network_generation: Some(generation),
        profile_sampled: false,
        udp_received: None,
        transport_queue_send_started: None,
        wire_bytes,
        physical_ingress: None,
        original_relay_read: None,
        original_udp_read: None,
    };
    let hello = sender
        .encrypt_to_bytes(&wire::hello(false, true, true))
        .unwrap();
    wire_tx.send(envelope(hello)).await.unwrap();

    let mut encoder = super::erasure::Encoder::default();
    let mut originals = Vec::new();
    let mut parity = Vec::new();
    for index in 0..wire::DATA {
        let counter = sender.send_counter();
        let wire = sender
            .encrypt_to_bytes(&ip_packet(index as u64, 1300))
            .unwrap();
        parity.extend(encoder.add(counter, &wire, 3, tokio::time::Instant::now()));
        originals.push(wire);
    }
    for (index, frame) in originals.iter().enumerate() {
        assert_eq!(frame.len(), 1332);
        if !matches!(index, 1 | 3) {
            wire_tx.send(envelope(frame.clone())).await.unwrap();
        }
    }
    assert_eq!(parity.len(), 6);
    for record in parity {
        let wire = sender.encrypt_to_bytes(&record).unwrap();
        wire_tx.send(envelope(wire)).await.unwrap();
    }
    // Identical bytes of a now-recovered packet are a replay at TUN delivery.
    wire_tx.send(envelope(originals[1].clone())).await.unwrap();
    drop(wire_tx);
    worker.await.unwrap().unwrap();
    let mut packets = Vec::new();
    while let Some(delivered) = tun_rx.recv().await {
        assert_eq!(delivered.peer_id, PEER);
        packets.push(delivered.packet);
    }
    packets.sort_unstable();
    let mut expected: Vec<_> = (0..wire::DATA)
        .map(|index| ip_packet(index as u64, 1300))
        .collect();
    expected.sort_unstable();
    assert_eq!(packets, expected);
    assert_eq!(peers.tuning().fec_recovered.load(Ordering::Relaxed), 2);
    assert_eq!(peers.tuning().replay_rejected.load(Ordering::Relaxed), 1);
}

#[tokio::test(start_paused = true)]
async fn production_path_local_pressure_and_random_loss_report_overhead_and_recover_auto_fec() {
    use std::sync::atomic::Ordering;
    let mut exchange = Exchange::new(800, 2000);
    exchange.send_range(0..8).await;
    assert_eq!(exchange.parity, 0);
    exchange.link.phase = LossModel::RandomPercent(10);
    exchange.send_range(8..420).await;
    assert!(
        exchange.parity > 0,
        "random loss must activate Auto FEC before pressure"
    );
    assert_ne!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "off"
    );
    let baseline_suppressed = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed);
    let parity_before_pressure = exchange.parity;
    exchange.local_pressure = true;
    exchange.send_range(420..760).await;
    let suppressed_during = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed)
        .saturating_sub(baseline_suppressed);
    assert_eq!(
        suppressed_during, 340,
        "every original under local pressure must suppress Auto FEC"
    );
    assert_eq!(
        exchange.parity, parity_before_pressure,
        "no new parity may be generated while local pressure holds Auto FEC"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "congestion_suppressed"
    );
    exchange.local_pressure = false;
    let parity_before_recovery = exchange.parity;
    exchange.send_range(760..1120).await;
    assert!(
        exchange.parity > parity_before_recovery,
        "Auto FEC must resume after the local pressure hold expires"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "strong",
        "Auto FEC must recover to strong after local pressure clears"
    );
    assert_eq!(
        exchange.original_submitted,
        exchange.link.arrived_originals + exchange.link.dropped_originals,
        "every submitted original is either delivered on the wire or counted as a wire drop"
    );
    assert!(exchange.raw_received <= exchange.link.arrived_originals);
    assert!(
        exchange.raw_received + exchange.fec_received >= exchange.link.arrived_originals,
        "every arrived original must be delivered raw or already recovered"
    );
    assert!(exchange.raw_received + exchange.fec_received <= exchange.original_submitted);
    assert!(
        exchange.fec_received > 0,
        "random loss must recover originals"
    );
    assert!(exchange.original_wire_bytes > 0 && exchange.parity_plain_bytes > 0);
    assert!(exchange.parity_wire_bytes > exchange.parity_plain_bytes);
    eprintln!(
        "FEC_LOCAL_PRESSURE original_submitted={} original_wire_bytes={} parity_frames={} parity_plain_bytes={} parity_wire_bytes={} parity_overhead_bp={} wire_dropped_originals={} wire_dropped_parity={} raw_received={} recovered_originals={} suppressed_during={} suppressed_total={}",
        exchange.original_submitted,
        exchange.original_wire_bytes,
        exchange.parity,
        exchange.parity_plain_bytes,
        exchange.parity_wire_bytes,
        exchange.parity_wire_bytes.saturating_mul(10_000) / exchange.original_wire_bytes.max(1),
        exchange.link.dropped_originals,
        exchange.link.dropped_parity,
        exchange.raw_received,
        exchange.fec_received,
        suppressed_during,
        exchange
            .tx
            .fec_auto_suppressed_originals
            .load(Ordering::Relaxed),
    );
}

#[tokio::test(start_paused = true)]
async fn production_path_path_switch_and_generation_switch_fence_hold_and_overhead() {
    use std::sync::atomic::Ordering;
    const ENDPOINT_A: &str = "127.0.0.1:3201";
    const ENDPOINT_B: &str = "127.0.0.1:3202";
    const ENDPOINT_C: &str = "127.0.0.1:3203";
    let mut exchange = Exchange::new(800, 2500);
    let path_a = direct_path(ENDPOINT_A, KEY.generation);
    exchange.path = Some(path_a.clone());
    exchange.ingress = direct_ingress(ENDPOINT_A);
    assert!(exchange.ingress.matches_downstream(&path_a));
    exchange.send_range(0..8).await;
    exchange.link.phase = LossModel::RandomPercent(10);
    exchange.send_range(8..420).await;
    assert!(
        exchange.parity > 0,
        "gen1 random loss must activate Auto FEC"
    );
    assert!(!exchange.feedback_log.is_empty());
    let old_feedback = exchange.feedback_log.last().cloned().unwrap();
    let old_key = old_feedback.key;
    let old_ingress = old_feedback.ingress;
    let old_counter = old_feedback.counter;
    let old_plain = old_feedback.plaintext;
    let old_encrypted = old_feedback.encrypted;
    let old_parity_wire = exchange.last_parity_wire.clone().unwrap();
    let gen1_original = exchange.original_submitted;
    let gen1_original_wire = exchange.original_wire_bytes;
    let gen1_parity = exchange.parity;
    let gen1_parity_plain = exchange.parity_plain_bytes;
    let gen1_parity_wire = exchange.parity_wire_bytes;
    let gen1_recovered = exchange.fec_received;
    let gen1_suppressed_before = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed);
    exchange.local_pressure = true;
    exchange.send_range(420..440).await;
    let gen1_suppressed = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed)
        .saturating_sub(gen1_suppressed_before);
    assert!(gen1_suppressed > 0);
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "congestion_suppressed"
    );

    // Same-generation path switch: old hold is cleared and old-path feedback
    // cannot re-enable Auto on the new path.
    let path_b = direct_path(ENDPOINT_B, KEY.generation);
    exchange.path = Some(path_b.clone());
    exchange.ingress = direct_ingress(ENDPOINT_B);
    assert!(exchange.ingress.matches_downstream(&path_b));
    exchange.local_pressure = false;
    exchange.send_range(440..448).await;
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "off",
        "path switch must clear the old-path pressure hold and loss state"
    );
    let parity_before_old_feedback = exchange.parity;
    let old_report = exchange.tx.input(
        PEER,
        old_key,
        old_ingress,
        decode(&old_plain),
        old_counter,
        Some(&old_encrypted),
        &exchange.config,
    );
    let old_path_feedback_rejected = old_report.path_loss.is_none();
    assert!(
        old_path_feedback_rejected,
        "old-path feedback must be fenced on the new path"
    );
    assert_eq!(exchange.parity, parity_before_old_feedback);
    let fec_before_path_recovery = exchange.fec_received;
    exchange.send_range(448..700).await;
    assert!(
        exchange.parity > parity_before_old_feedback,
        "new path must activate Auto FEC only from its own loss feedback"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "strong",
        "new path must recover Auto FEC from its own loss feedback"
    );
    assert!(
        exchange.fec_received > fec_before_path_recovery,
        "new path must recover originals from its own parity"
    );

    // Cross-generation switch: old hold/parity/feedback must not carry over.
    exchange.local_pressure = true;
    exchange.send_range(700..708).await;
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "congestion_suppressed"
    );
    let parity_before_generation_switch = exchange.parity;
    let raw_before_gen2 = exchange.raw_received;
    let fec_before_gen2 = exchange.fec_received;
    let original_before_gen2 = exchange.original_submitted;
    let original_wire_before_gen2 = exchange.original_wire_bytes;
    let parity_plain_before_gen2 = exchange.parity_plain_bytes;
    let parity_wire_before_gen2 = exchange.parity_wire_bytes;
    let suppressed_before_gen2 = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed);
    let key2 = SessionKey {
        generation: KEY.generation + 1,
        instance: 1,
    };
    let path_c = direct_path(ENDPOINT_C, key2.generation);
    exchange.switch_session(key2, Some(path_c.clone()), direct_ingress(ENDPOINT_C));
    exchange.local_pressure = false;
    let old_generation_parity_rejected = exchange
        .receiver
        .decrypt_from_bytes(&old_parity_wire)
        .is_err();
    assert!(
        old_generation_parity_rejected,
        "old-generation parity ciphertext must not authenticate in the new session"
    );
    let old_generation_feedback_ciphertext_rejected =
        exchange.sender.decrypt_from_bytes(&old_encrypted).is_err();
    assert!(
        old_generation_feedback_ciphertext_rejected,
        "old-generation feedback ciphertext must not authenticate in the new session"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, key2.generation, FecMode::Auto)
            .1,
        "off",
        "old hold and loss state must not survive the new generation"
    );
    let old_generation_report = exchange.tx.input(
        PEER,
        old_key,
        old_ingress,
        decode(&old_plain),
        old_counter,
        None,
        &exchange.config,
    );
    let old_generation_feedback_rejected = old_generation_report.path_loss.is_none();
    assert!(
        old_generation_feedback_rejected,
        "old-generation feedback must be fenced by SessionKey"
    );
    exchange.send_range(708..728).await;
    assert_eq!(
        exchange.parity, parity_before_generation_switch,
        "healthy new generation must not inherit old-generation parity"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, key2.generation, FecMode::Auto)
            .1,
        "off"
    );
    exchange.link.phase = LossModel::RandomPercent(10);
    exchange.send_range(728..1100).await;
    assert!(
        exchange.parity > parity_before_generation_switch,
        "new generation must independently activate Auto FEC after its own loss feedback"
    );
    assert!(
        exchange.fec_received > fec_before_gen2,
        "new generation must independently recover originals"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, key2.generation, FecMode::Auto)
            .1,
        "strong",
        "new generation must independently reach strong Auto FEC"
    );
    assert_eq!(
        exchange
            .tx
            .fec_auto_suppressed_originals
            .load(Ordering::Relaxed),
        suppressed_before_gen2,
        "new generation must not be suppressed by the old generation hold"
    );
    let gen2_original = exchange.original_submitted - original_before_gen2;
    let gen2_original_wire = exchange.original_wire_bytes - original_wire_before_gen2;
    let gen2_parity_frames = exchange.parity - parity_before_generation_switch;
    let gen2_parity_plain = exchange.parity_plain_bytes - parity_plain_before_gen2;
    let gen2_parity_wire = exchange.parity_wire_bytes - parity_wire_before_gen2;
    let gen2_raw = exchange.raw_received - raw_before_gen2;
    let gen2_recovered = exchange.fec_received - fec_before_gen2;
    let gen2_suppressed_delta = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed)
        - suppressed_before_gen2;
    let gen2_parity_overhead_bp =
        gen2_parity_wire.saturating_mul(10_000) / gen2_original_wire.max(1);
    eprintln!(
        "FEC_PATH_GEN gen1_original={} gen1_original_wire={} gen1_parity_frames={} gen1_parity_plain={} gen1_parity_wire={} gen1_recovered={} gen1_suppressed={} path_switch_old_feedback_rejected={} generation_switch_old_parity_rejected={} generation_switch_old_feedback_ciphertext_rejected={} generation_switch_old_feedback_rejected={} gen2_original={} gen2_original_wire={} gen2_parity_frames={} gen2_parity_plain={} gen2_parity_wire={} gen2_raw={} gen2_recovered={} gen2_parity_overhead_bp={} gen2_suppressed_delta={}",
        gen1_original,
        gen1_original_wire,
        gen1_parity,
        gen1_parity_plain,
        gen1_parity_wire,
        gen1_recovered,
        gen1_suppressed,
        old_path_feedback_rejected,
        old_generation_parity_rejected,
        old_generation_feedback_ciphertext_rejected,
        old_generation_feedback_rejected,
        gen2_original,
        gen2_original_wire,
        gen2_parity_frames,
        gen2_parity_plain,
        gen2_parity_wire,
        gen2_raw,
        gen2_recovered,
        gen2_parity_overhead_bp,
        gen2_suppressed_delta,
    );
    assert!(gen2_original > 0 && gen2_parity_frames > 0 && gen2_raw > 0 && gen2_recovered > 0);
    assert!(gen2_parity_plain > 0 && gen2_parity_wire > gen2_parity_plain);
}

#[tokio::test(start_paused = true)]
async fn production_path_downstream_delay_hold_suppresses_then_recovers_auto_fec() {
    use std::sync::atomic::Ordering;
    const ENDPOINT: &str = "127.0.0.1:3211";
    let mut exchange = Exchange::new(800, 2500);
    let path = direct_path(ENDPOINT, KEY.generation);
    exchange.path = Some(path.clone());
    exchange.ingress = direct_ingress(ENDPOINT);
    assert!(exchange.ingress.matches_downstream(&path));
    exchange.send_range(0..8).await;
    exchange.link.phase = LossModel::RandomPercent(10);
    exchange.send_range(8..420).await;
    assert!(exchange.parity > 0);
    let (seen_path, loss_bp, through) = exchange
        .last_path_loss
        .clone()
        .expect("production feedback must carry the current path loss report");
    assert_eq!(seen_path, path);
    assert!(loss_bp > 500);
    let base = std::time::Instant::now();
    let mut delay = DelayEvidence::new(Duration::from_millis(6), base);
    delay.observe(Duration::from_millis(95), base + Duration::from_millis(10));
    assert!(delay.congested(loss_bp, base + Duration::from_millis(15)));
    assert!(!delay.congested(500, base + Duration::from_millis(20)));
    exchange
        .tx
        .hold_downstream(PEER, exchange.key, &path, through, FecMode::Auto);
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "congestion_suppressed"
    );
    let suppressed_before = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed);
    let parity_before_hold = exchange.parity;
    exchange.send_range(420..720).await;
    let suppressed_during = exchange
        .tx
        .fec_auto_suppressed_originals
        .load(Ordering::Relaxed)
        .saturating_sub(suppressed_before);
    assert_eq!(
        suppressed_during, 300,
        "all 300ms of originals under the downstream hold must suppress Auto FEC"
    );
    assert_eq!(
        exchange.parity, parity_before_hold,
        "downstream hold must suppress new Auto FEC parity"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "congestion_suppressed",
        "downstream hold must remain active before its 600ms expiry"
    );
    let parity_before_recovery = exchange.parity;
    exchange.send_range(720..1100).await;
    assert!(
        exchange.parity > parity_before_recovery,
        "Auto FEC must recover after the 600ms downstream hold"
    );
    assert_eq!(
        exchange
            .tx
            .peer_metrics(PEER, KEY.generation, FecMode::Auto)
            .1,
        "strong",
        "Auto FEC must recover to strong after the 600ms downstream hold"
    );
    eprintln!(
        "FEC_DOWNSTREAM original_submitted={} original_wire_bytes={} parity_frames={} parity_plain_bytes={} parity_wire_bytes={} parity_overhead_bp={} raw_received={} recovered_originals={} suppressed_during_hold={} suppressed_total={} hold_loss_bp={} feedback_through={}",
        exchange.original_submitted,
        exchange.original_wire_bytes,
        exchange.parity,
        exchange.parity_plain_bytes,
        exchange.parity_wire_bytes,
        exchange.parity_wire_bytes.saturating_mul(10_000) / exchange.original_wire_bytes.max(1),
        exchange.raw_received,
        exchange.fec_received,
        suppressed_during,
        exchange
            .tx
            .fec_auto_suppressed_originals
            .load(Ordering::Relaxed),
        loss_bp,
        through,
    );
    assert_eq!(
        exchange.original_submitted,
        exchange.link.arrived_originals + exchange.link.dropped_originals
    );
    assert!(exchange.raw_received <= exchange.link.arrived_originals);
    assert!(exchange.raw_received + exchange.fec_received >= exchange.link.arrived_originals);
    assert!(exchange.raw_received + exchange.fec_received <= exchange.original_submitted);
    assert!(exchange.fec_received > 0);
}

mod return_socket {
    use super::*;
    include!("return_socket_tests.rs");
}
