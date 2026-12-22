use super::{
    compression::Compression,
    erasure::{Encoder, Recovery},
    loss::Loss,
    wire::{self, Message},
};
use crate::{
    config::{CompressionMode, FecMode, TransportConfig},
    peer::ActiveBusinessPath,
    rooms::RoomSendPermit,
};
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{atomic::AtomicU64, Arc, Mutex},
    time::Duration,
};
use tokio::time::Instant;

const MAX_PEERS: usize = 128;
const HELLO_INTERVAL: Duration = Duration::from_secs(2);
const AUTO_FEC_PRESSURE_HOLD: Duration = Duration::from_millis(250);

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct SessionKey {
    pub(crate) generation: u64,
    pub(crate) instance: u64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct IngressKey {
    pub(crate) relay: Option<u64>,
    pub(crate) socket_owner: Option<u64>,
    pub(crate) socket_index: Option<usize>,
    pub(crate) address: Option<SocketAddr>,
}

impl IngressKey {
    /// Do not use a relay, unknown socket, or an alternate Direct endpoint to
    /// corroborate congestion on the selected outbound route.
    pub(crate) fn matches_downstream(&self, path: &ActiveBusinessPath) -> bool {
        let ActiveBusinessPath::Direct(identity) = path else {
            return false;
        };
        self.relay.is_none()
            && self.socket_owner.is_some()
            && self.socket_index.is_some()
            && identity.owner_token.is_some()
            && self.address.is_some()
            && self.address == identity.commit_endpoint()
    }
}

struct Peer {
    key: SessionKey,
    touched: Instant,
    supports: bool,
    sent_hello: Option<Instant>,
    hello_attempts: u8,
    fixed_receive: bool,
    peer_accepts_fec: bool,
    tx_loss: Loss,
    rx_loss: Loss,
    rx_loss_window: Arc<()>,
    encoding_path: Option<ActiveBusinessPath>,
    encoding_start: u64,
    encoder_last_counter: u64,
    auto_fec_suppressed_until: Option<Instant>,
    last_feedback_counter: Option<u64>,
    encoding_room: Option<RoomSendPermit>,
    ingress: Option<IngressKey>,
    compression: Compression,
    encoder: Encoder,
    recovery: Recovery,
}

impl Peer {
    fn new(key: SessionKey, now: Instant) -> Self {
        Self {
            key,
            touched: now,
            supports: false,
            sent_hello: None,
            hello_attempts: 0,
            fixed_receive: false,
            peer_accepts_fec: false,
            tx_loss: Loss::default(),
            rx_loss: Loss::default(),
            rx_loss_window: Arc::new(()),
            encoding_path: None,
            encoding_start: 0,
            encoder_last_counter: 0,
            auto_fec_suppressed_until: None,
            last_feedback_counter: None,
            encoding_room: None,
            ingress: None,
            compression: Compression::default(),
            encoder: Encoder::default(),
            recovery: Recovery::default(),
        }
    }
}

/// The existing local queue-drop aggregate counts exactly these two classes
/// of discard. Other lifecycle or terminal send failures are not included.
#[derive(Clone, Copy)]
pub(crate) enum LocalQueueDropReason {
    Capacity,
    Expiry,
}

impl LocalQueueDropReason {
    fn index(self) -> usize {
        match self {
            Self::Capacity => 0,
            Self::Expiry => 1,
        }
    }
}

#[derive(Default)]
pub(crate) struct Tuning {
    peers: Mutex<HashMap<String, Peer>>,
    pub(crate) pooled_tx_packets: AtomicU64,
    pub(crate) pooled_rx_packets: AtomicU64,
    pub(crate) compressed_saved_bytes: AtomicU64,
    pub(crate) compressed_original_bytes: AtomicU64,
    rates: Mutex<HashMap<String, RateSample>>,
    pub(crate) fec_recovered: AtomicU64,
    pub(crate) fec_parity_queued: AtomicU64,
    pub(crate) fec_auto_suppressed_originals: AtomicU64,
    pub(crate) local_original_queue_drops: AtomicU64,
    // [reason][validated protocol][intrinsic traffic class], fixed 18 cells.
    local_original_queue_drop_breakdown: [[[AtomicU64; 3]; 3]; 2],
    pub(crate) local_parity_queue_drops: AtomicU64,
    pub(crate) replay_rejected: AtomicU64,
}

/// The marker changes on ingress migration, session change or peer eviction.
pub(crate) struct ReceiveLossCheckpoint {
    window: Arc<()>,
    expected: u64,
    missing: u64,
}

impl ReceiveLossCheckpoint {
    pub(crate) fn since(&self, before: &Self) -> Option<(u64, u64)> {
        if !Arc::ptr_eq(&self.window, &before.window) {
            return None;
        }
        let expected = self.expected.checked_sub(before.expected)?;
        let missing = self.missing.checked_sub(before.missing)?;
        (expected >= u64::from(super::loss::SAMPLE) && missing <= expected)
            .then_some((expected, missing))
    }
}

struct RateSample {
    at: Instant,
    tx: u64,
    rx: u64,
    tx_bps: u64,
    rx_bps: u64,
}

#[derive(Default)]
pub(crate) struct Input {
    pub(crate) record: Option<Vec<u8>>,
    pub(crate) path_loss: Option<(ActiveBusinessPath, u16, u64)>,
    pub(crate) recovered: Vec<Vec<u8>>,
}

impl Tuning {
    pub(crate) fn record_local_original_queue_drop(
        &self,
        reason: LocalQueueDropReason,
        packet: &[u8],
    ) {
        use p2pnet_tun::packet::{
            drop_transport_protocol, traffic_class, DropTransportProtocol, TrafficClass,
        };
        use std::sync::atomic::Ordering::Relaxed;

        let protocol = match drop_transport_protocol(packet) {
            DropTransportProtocol::Tcp => 0,
            DropTransportProtocol::Udp => 1,
            DropTransportProtocol::OtherOrUnparsed => 2,
        };
        let class = match traffic_class(packet) {
            TrafficClass::Control => 0,
            TrafficClass::Interactive => 1,
            TrafficClass::Bulk => 2,
        };
        // No address, port, payload or flow key is retained. This work is paid
        // only on the same actual drop path as the preexisting total.
        self.local_original_queue_drops.fetch_add(1, Relaxed);
        self.local_original_queue_drop_breakdown[reason.index()][protocol][class]
            .fetch_add(1, Relaxed);
    }

    pub(crate) fn local_original_queue_drop_breakdown(&self) -> [[[u64; 3]; 3]; 2] {
        std::array::from_fn(|reason| {
            std::array::from_fn(|protocol| {
                std::array::from_fn(|class| {
                    self.local_original_queue_drop_breakdown[reason][protocol][class]
                        .load(std::sync::atomic::Ordering::Relaxed)
                })
            })
        })
    }

    fn with_peer<R>(
        &self,
        id: &str,
        key: SessionKey,
        now: Instant,
        operation: impl FnOnce(&mut Peer) -> R,
    ) -> Option<R> {
        let mut peers = self.peers.lock().unwrap_or_else(|error| error.into_inner());
        if !peers.contains_key(id) {
            if peers.len() >= MAX_PEERS {
                let oldest = peers
                    .iter()
                    .min_by_key(|(_, peer)| peer.touched)
                    .map(|(id, _)| id.clone())?;
                peers.remove(&oldest);
            }
            peers.insert(id.to_owned(), Peer::new(key, now));
        }
        let peer = peers.get_mut(id)?;
        if peer.key != key {
            if key.generation < peer.key.generation
                || (key.generation == peer.key.generation && key.instance < peer.key.instance)
            {
                return None;
            }
            *peer = Peer::new(key, now);
        }
        peer.touched = now;
        Some(operation(peer))
    }

    pub(crate) fn needs_tuning(
        &self,
        id: &str,
        key: SessionKey,
        length: usize,
        config: &TransportConfig,
    ) -> bool {
        if config.fec_mode == FecMode::Off && config.compression == CompressionMode::Off {
            return false;
        }
        let now = Instant::now();
        let peers = self.peers.lock().unwrap_or_else(|error| error.into_inner());
        let Some(peer) = peers.get(id).filter(|peer| peer.key == key) else {
            return true;
        };
        if !peer.supports {
            return hello_due(peer, now);
        }
        (peer.peer_accepts_fec && peer.tx_loss.rows(config.fec_mode, now) != 0)
            || (config.compression == CompressionMode::Auto
                && peer.compression.should_try(length, now))
    }

    pub(crate) fn compress(&self, id: &str, key: SessionKey, packet: &[u8]) -> Option<Vec<u8>> {
        let mut peers = self.peers.lock().unwrap_or_else(|error| error.into_inner());
        let peer = peers.get_mut(id)?;
        if peer.key != key || !peer.supports {
            return None;
        }
        peer.compression.encode(packet, Instant::now())
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn sent(
        &self,
        id: &str,
        key: SessionKey,
        path: Option<ActiveBusinessPath>,
        room: Option<RoomSendPermit>,
        counter: u64,
        wire: &[u8],
        config: &TransportConfig,
        local_queue_pressure: bool,
    ) -> Vec<Vec<u8>> {
        if config.fec_mode == FecMode::Off && config.compression == CompressionMode::Off {
            return Vec::new();
        }
        let now = Instant::now();
        self.with_peer(id, key, now, |peer| {
            mark_send_path(peer, path, counter);
            if peer.encoding_room != room {
                peer.encoder = Encoder::default();
                peer.encoding_room = room;
            }
            if !peer.supports {
                if hello_due(peer, now) {
                    peer.hello_attempts = peer.hello_attempts.saturating_add(1);
                    peer.sent_hello = Some(now);
                    return vec![wire::hello(
                        false,
                        fixed(config.fec_mode),
                        config.fec_mode != FecMode::Off,
                    )];
                }
                return Vec::new();
            }
            let wanted = if peer.peer_accepts_fec {
                peer.tx_loss.rows(config.fec_mode, now)
            } else {
                0
            };
            if config.fec_mode == FecMode::Auto && local_queue_pressure {
                hold_auto_fec(peer, now + AUTO_FEC_PRESSURE_HOLD);
            }
            let rows = if wanted > 0 && auto_fec_suppressed(peer, config.fec_mode, now) {
                self.fec_auto_suppressed_originals
                    .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                0
            } else {
                wanted
            };
            // Changing rows to zero also retires any incomplete parity block.
            // Keep remote feedback intact so Auto can recover after the hold.
            peer.encoder.add(counter, wire, rows, now)
        })
        .unwrap_or_default()
    }

    pub(crate) fn sent_unmodified(
        &self,
        id: &str,
        key: SessionKey,
        current_path: Option<ActiveBusinessPath>,
        counter: u64,
    ) {
        self.with_peer(id, key, Instant::now(), |peer| {
            mark_send_path(peer, current_path, counter)
        });
    }

    /// Advisory only. Never wait, create a peer, or transfer pressure to a
    /// replacement session/path or to a newer, clean feedback observation.
    pub(crate) fn hold_downstream(
        &self,
        id: &str,
        key: SessionKey,
        path: &ActiveBusinessPath,
        through: u64,
        mode: FecMode,
    ) {
        if mode != FecMode::Auto {
            return;
        }
        let Ok(mut peers) = self.peers.try_lock() else {
            return;
        };
        if let Some(peer) = peers.get_mut(id).filter(|peer| {
            peer.key == key
                && peer.encoding_path.as_ref() == Some(path)
                && peer.last_feedback_counter == Some(through)
        }) {
            hold_auto_fec(
                peer,
                Instant::now() + super::downstream_delay::DOWNSTREAM_HOLD,
            );
        }
    }

    pub(crate) fn needs_wire_copy(
        &self,
        id: &str,
        key: SessionKey,
        config: &TransportConfig,
    ) -> bool {
        config.fec_mode != FecMode::Off
            && self
                .peers
                .lock()
                .unwrap_or_else(|error| error.into_inner())
                .get(id)
                .is_some_and(|peer| {
                    peer.key == key
                        && peer.supports
                        && (peer.fixed_receive || peer.rx_loss.estimate() >= 0.007)
                })
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn input(
        &self,
        id: &str,
        key: SessionKey,
        path: IngressKey,
        message: Option<Message<'_>>,
        counter: u64,
        wire: Option<&[u8]>,
        config: &TransportConfig,
    ) -> Input {
        let now = Instant::now();
        self.with_peer(id, key, now, |peer| {
            let mut input = Input::default();
            if let Some(Message::Hello {
                acknowledgement,
                fixed_fec,
                accept_fec,
            }) = message
            {
                peer.supports = true;
                peer.fixed_receive = fixed_fec;
                peer.peer_accepts_fec = accept_fec;
                if !acknowledgement {
                    input.record = Some(wire::hello(
                        true,
                        fixed(config.fec_mode),
                        config.fec_mode != FecMode::Off,
                    ));
                }
                return input;
            }
            if !peer.supports {
                return input;
            }
            if peer.ingress != Some(path) {
                peer.rx_loss = Loss::default();
                peer.rx_loss_window = Arc::new(());
                peer.recovery = Recovery::default();
                peer.ingress = Some(path);
            }
            if let Some(Message::Feedback {
                loss_bp,
                through_counter,
            }) = message
            {
                if through_counter >= peer.encoding_start.saturating_add(32)
                    && through_counter <= peer.encoder_last_counter.saturating_add(64)
                    && peer
                        .last_feedback_counter
                        .is_none_or(|last| through_counter > last)
                {
                    peer.last_feedback_counter = Some(through_counter);
                    peer.tx_loss.receive_feedback(loss_bp, now);
                    input.path_loss = peer
                        .encoding_path
                        .clone()
                        .map(|path| (path, loss_bp, through_counter));
                }
            }
            if config.fec_mode != FecMode::Off {
                if let Some(loss) = peer.rx_loss.observe(counter, now) {
                    input.record = Some(wire::encode_feedback(loss, counter));
                }
            }
            match message {
                Some(Message::Parity(share)) if config.fec_mode != FecMode::Off => {
                    input.recovered = peer.recovery.parity(share, now);
                }
                None | Some(Message::Compressed { .. })
                    if config.fec_mode != FecMode::Off
                        && (peer.fixed_receive || peer.rx_loss.estimate() >= 0.007) =>
                {
                    if let Some(wire) = wire {
                        input.recovered = peer.recovery.add(counter, wire.to_vec(), now);
                    }
                }
                _ => {}
            }
            input
        })
        .unwrap_or_default()
    }

    pub(crate) fn authenticated_recovery(
        &self,
        id: &str,
        key: SessionKey,
        counter: u64,
        wire: &[u8],
    ) {
        let mut peers = self.peers.lock().unwrap_or_else(|error| error.into_inner());
        if let Some(peer) = peers.get_mut(id).filter(|peer| peer.key == key) {
            peer.recovery.authenticated_recovery(counter, wire);
        }
    }

    /// A delayed original can name a previously reconstructed counter. Match
    /// its complete authenticated wire bytes before using it as a loss sample.
    pub(crate) fn late_original(
        &self,
        generation: u64,
        path: IngressKey,
        counter: u64,
        wire: &[u8],
    ) -> Option<(String, SessionKey, Vec<u8>)> {
        let mut peers = self.peers.lock().unwrap_or_else(|error| error.into_inner());
        for (id, peer) in peers.iter_mut() {
            if peer.key.generation == generation
                && peer.ingress == Some(path)
                && peer.recovery.late_original(counter, wire)
            {
                return peer
                    .rx_loss
                    .observe(counter, Instant::now())
                    .map(|loss| (id.clone(), peer.key, wire::encode_feedback(loss, counter)));
            }
        }
        None
    }

    pub(crate) fn rate(&self, id: &str, tx: u64, rx: u64) -> (u64, u64) {
        let now = Instant::now();
        let mut rates = self.rates.lock().unwrap_or_else(|error| error.into_inner());
        if rates.len() >= MAX_PEERS && !rates.contains_key(id) {
            if let Some(oldest) = rates
                .iter()
                .min_by_key(|(_, sample)| sample.at)
                .map(|(id, _)| id.clone())
            {
                rates.remove(&oldest);
            }
        }
        let sample = rates.entry(id.to_owned()).or_insert(RateSample {
            at: now,
            tx,
            rx,
            tx_bps: 0,
            rx_bps: 0,
        });
        let elapsed = now.duration_since(sample.at);
        if elapsed >= Duration::from_secs(1) {
            let bps = |new: u64, old: u64| {
                let bits = f64::from(8) * new.saturating_sub(old) as f64;
                (bits / elapsed.as_secs_f64()) as u64
            };
            *sample = RateSample {
                at: now,
                tx,
                rx,
                tx_bps: bps(tx, sample.tx),
                rx_bps: bps(rx, sample.rx),
            };
        }
        (sample.tx_bps, sample.rx_bps)
    }

    /// Take a read-only snapshot of the authenticated UDP receive estimator.
    /// This does not alter FEC or trigger traffic or feedback.
    pub(crate) fn receive_loss_checkpoint(
        &self,
        peer_id: &str,
        generation: u64,
        expected_endpoint: SocketAddr,
    ) -> Option<ReceiveLossCheckpoint> {
        let peers = self.peers.lock().unwrap_or_else(|error| error.into_inner());
        let peer = peers.get(peer_id)?;
        let path = peer.ingress?;
        if !peer.supports
            || peer.key.generation != generation
            || path.relay.is_some()
            || path.socket_owner.is_none()
            || path.address != Some(expected_endpoint)
        {
            return None;
        }
        let (expected, missing) = peer.rx_loss.totals();
        Some(ReceiveLossCheckpoint {
            window: peer.rx_loss_window.clone(),
            expected,
            missing,
        })
    }

    pub(crate) fn peer_metrics(
        &self,
        id: &str,
        generation: u64,
        configured: FecMode,
    ) -> (f64, &'static str) {
        let peers = self.peers.lock().unwrap_or_else(|error| error.into_inner());
        peers
            .get(id)
            .filter(|peer| peer.supports && peer.key.generation == generation)
            .map_or((0.0, "off"), |peer| {
                let now = Instant::now();
                let rows = if peer.peer_accepts_fec {
                    peer.tx_loss.rows(configured, now)
                } else {
                    0
                };
                let state = if rows > 0 && auto_fec_suppressed(peer, configured, now) {
                    "congestion_suppressed"
                } else {
                    match rows {
                        1 => "light",
                        3 => "strong",
                        _ => "off",
                    }
                };
                (peer.rx_loss.estimate(), state)
            })
    }
}

fn mark_send_path(peer: &mut Peer, path: Option<ActiveBusinessPath>, counter: u64) {
    if peer.encoding_path != path {
        peer.tx_loss = Loss::default();
        peer.encoding_start = counter;
        peer.last_feedback_counter = None;
        peer.encoder = Encoder::default();
        peer.auto_fec_suppressed_until = None;
        peer.encoding_path = path;
    }
    peer.encoder_last_counter = counter;
}

fn hold_auto_fec(peer: &mut Peer, until: Instant) {
    peer.auto_fec_suppressed_until = Some(
        peer.auto_fec_suppressed_until
            .map_or(until, |old| old.max(until)),
    );
}

fn auto_fec_suppressed(peer: &Peer, mode: FecMode, now: Instant) -> bool {
    mode == FecMode::Auto
        && peer
            .auto_fec_suppressed_until
            .is_some_and(|until| now < until)
}

fn hello_due(peer: &Peer, now: Instant) -> bool {
    let interval = if peer.hello_attempts < 3 {
        HELLO_INTERVAL
    } else {
        Duration::from_secs(60)
    };
    peer.sent_hello
        .is_none_or(|when| now.duration_since(when) >= interval)
}

fn fixed(mode: FecMode) -> bool {
    matches!(mode, FecMode::Light | FecMode::Strong)
}

#[cfg(test)]
mod receive_loss_tests {
    use super::*;

    const TEST_PATH: IngressKey = IngressKey {
        relay: None,
        socket_owner: Some(1),
        socket_index: Some(1),
        address: None,
    };

    fn ready_tuning(tuning: &Tuning, key: SessionKey, config: &TransportConfig) {
        tuning.input(
            "peer",
            key,
            TEST_PATH,
            Some(Message::Hello {
                acknowledgement: true,
                fixed_fec: false,
                accept_fec: true,
            }),
            0,
            None,
            config,
        );
        for counter in 1..=64 {
            tuning.sent("peer", key, None, None, counter, &[0; 1432], config, false);
        }
        tuning.input(
            "peer",
            key,
            TEST_PATH,
            Some(Message::Feedback {
                loss_bp: 1000,
                through_counter: 64,
            }),
            1,
            None,
            config,
        );
    }

    #[test]
    fn downstream_feedback_requires_current_direct_source() {
        let remote = "127.0.0.1:3201".parse().unwrap();
        let other = "127.0.0.1:3202".parse().unwrap();
        let epoch = crate::peer::PathEpoch::unbound(7, 11);
        let current =
            ActiveBusinessPath::Direct(crate::peer::DirectValidationIdentity::authenticated_ack(
                epoch,
                13,
                42,
                Some(remote),
                remote,
            ));
        let source = IngressKey {
            address: Some(remote),
            ..TEST_PATH
        };
        assert!(source.matches_downstream(&current));
        for alternate in [
            IngressKey {
                relay: Some(4),
                ..source
            },
            IngressKey {
                socket_owner: None,
                ..source
            },
            IngressKey {
                socket_index: None,
                ..source
            },
            IngressKey {
                address: None,
                ..source
            },
            IngressKey {
                address: Some(other),
                ..source
            },
        ] {
            assert!(!alternate.matches_downstream(&current));
        }
        assert!(!source.matches_downstream(&ActiveBusinessPath::Unavailable));
        assert!(!source.matches_downstream(&ActiveBusinessPath::Direct(
            crate::peer::DirectValidationIdentity::compatibility(epoch, Some(remote))
        )));
    }

    #[tokio::test(start_paused = true)]
    async fn downstream_hold_fences_reports_and_paths_without_changing_manual_fec() {
        let config = TransportConfig::default();
        let tuning = Tuning::default();
        let key = SessionKey {
            generation: 7,
            instance: 9,
        };
        ready_tuning(&tuning, key, &config);
        let path =
            ActiveBusinessPath::Direct(crate::peer::DirectValidationIdentity::compatibility(
                crate::peer::PathEpoch::unbound(7, 11),
                Some("127.0.0.1:3201".parse().unwrap()),
            ));
        for counter in 65..=130 {
            tuning.sent(
                "peer",
                key,
                Some(path.clone()),
                None,
                counter,
                &[0; 1432],
                &config,
                false,
            );
        }
        let report = tuning.input(
            "peer",
            key,
            TEST_PATH,
            Some(Message::Feedback {
                loss_bp: 900,
                through_counter: 130,
            }),
            6,
            None,
            &config,
        );
        assert_eq!(report.path_loss, Some((path.clone(), 900, 130)));
        for mode in [FecMode::Off, FecMode::Light, FecMode::Strong] {
            tuning.hold_downstream("peer", key, &path, 130, mode);
        }
        tuning.hold_downstream("peer", key, &path, 129, FecMode::Auto);
        tuning.hold_downstream(
            "peer",
            SessionKey {
                generation: 6,
                instance: 9,
            },
            &path,
            130,
            FecMode::Auto,
        );
        tuning.hold_downstream(
            "peer",
            key,
            &ActiveBusinessPath::Unavailable,
            130,
            FecMode::Auto,
        );
        assert_eq!(tuning.peer_metrics("peer", 7, FecMode::Auto).1, "strong");
        tuning.hold_downstream("peer", key, &path, 130, FecMode::Auto);
        assert_eq!(
            tuning.peer_metrics("peer", 7, FecMode::Auto).1,
            "congestion_suppressed"
        );
        assert_eq!(tuning.peer_metrics("peer", 7, FecMode::Strong).1, "strong");
        tuning.sent(
            "peer",
            key,
            Some(path.clone()),
            None,
            131,
            &[0; 1432],
            &config,
            true,
        );
        tokio::time::advance(Duration::from_millis(351)).await;
        assert_eq!(
            tuning.peer_metrics("peer", 7, FecMode::Auto).1,
            "congestion_suppressed"
        );
        tokio::time::advance(Duration::from_millis(250)).await;
        assert_eq!(tuning.peer_metrics("peer", 7, FecMode::Auto).1, "strong");
        tuning.sent_unmodified("peer", key, Some(ActiveBusinessPath::Unavailable), 132);
        tuning.hold_downstream("peer", key, &path, 130, FecMode::Auto);
        assert_eq!(tuning.peer_metrics("peer", 7, FecMode::Auto).1, "off");
    }

    #[test]
    fn local_original_queue_drop_breakdown_counts_all_fixed_cells_and_total() {
        fn ipv4(protocol: u8, size: u16) -> Vec<u8> {
            let mut ip = vec![0; usize::from(size)];
            ip[0] = 0x45;
            ip[2..4].copy_from_slice(&size.to_be_bytes());
            ip[9] = protocol;
            if protocol == 6 {
                ip[20..24].copy_from_slice(&[48, 1, 48, 2]);
                ip[32] = 0x50;
                ip[33] = 0x18;
            } else if protocol == 17 {
                ip[20..24].copy_from_slice(&[48, 1, 48, 2]);
                ip[24..26].copy_from_slice(&(size - 20).to_be_bytes());
            }
            ip
        }
        let tuning = Tuning::default();
        let tcp_control = ipv4(6, 40);
        let tcp_interactive = ipv4(6, 64);
        let tcp_bulk = ipv4(6, 1415);
        let mut udp_control = ipv4(17, 64);
        udp_control[22..24].copy_from_slice(&53u16.to_be_bytes());
        let udp_interactive = ipv4(17, 64);
        let udp_bulk = ipv4(17, 1415);
        let other_control = ipv4(1, 64);
        // Intrinsic QoS still sees small transport-shaped UDP. Its invalid
        // length must prevent attribution to the validated UDP bucket.
        let mut other_interactive = ipv4(17, 64);
        other_interactive[24..26].copy_from_slice(&7u16.to_be_bytes());
        let mut other_bulk = ipv4(6, 1415);
        other_bulk[6] = 0x20; // fragmented, not a validated TCP segment
        let packets = [
            tcp_control,
            tcp_interactive,
            tcp_bulk,
            udp_control,
            udp_interactive,
            udp_bulk,
            other_control,
            other_interactive,
            other_bulk,
        ];
        for reason in [LocalQueueDropReason::Capacity, LocalQueueDropReason::Expiry] {
            for packet in &packets {
                tuning.record_local_original_queue_drop(reason, packet);
            }
        }
        assert_eq!(
            tuning.local_original_queue_drop_breakdown(),
            [[[1; 3]; 3]; 2]
        );
        assert_eq!(
            tuning
                .local_original_queue_drops
                .load(std::sync::atomic::Ordering::Relaxed),
            18
        );
        tuning.record_local_original_queue_drop(LocalQueueDropReason::Capacity, &packets[5]);
        let counts = tuning.local_original_queue_drop_breakdown();
        assert_eq!(counts[0][1][2], 2);
        assert_eq!(counts.iter().flatten().flatten().sum::<u64>(), 19);
        assert_eq!(
            tuning
                .local_original_queue_drops
                .load(std::sync::atomic::Ordering::Relaxed),
            19
        );
    }

    #[tokio::test(start_paused = true)]
    async fn adaptive_redundancy_suspends_on_pressure_recovers_and_fences_generation() {
        use std::sync::atomic::Ordering;
        let tuning = Tuning::default();
        let config = TransportConfig::default();
        let key = SessionKey {
            generation: 1,
            instance: 1,
        };
        ready_tuning(&tuning, key, &config);
        assert_eq!(tuning.peer_metrics("peer", 1, config.fec_mode).1, "strong");

        for counter in 65..=70 {
            assert!(tuning
                .sent(
                    "peer",
                    key,
                    None,
                    None,
                    counter,
                    &[0; 1432],
                    &config,
                    counter == 65
                )
                .is_empty());
        }
        assert_eq!(
            tuning.fec_auto_suppressed_originals.load(Ordering::Relaxed),
            6
        );
        assert_eq!(
            tuning.peer_metrics("peer", 1, config.fec_mode).1,
            "congestion_suppressed"
        );
        tokio::time::advance(AUTO_FEC_PRESSURE_HOLD - Duration::from_millis(1)).await;
        assert!(tuning
            .sent("peer", key, None, None, 71, &[0; 1432], &config, false)
            .is_empty());
        tokio::time::advance(Duration::from_millis(2)).await;
        let records = (72..=77)
            .flat_map(|counter| {
                tuning.sent("peer", key, None, None, counter, &[0; 1432], &config, false)
            })
            .collect::<Vec<_>>();
        assert_eq!(records.len(), 6);
        assert_eq!(tuning.peer_metrics("peer", 1, config.fec_mode).1, "strong");

        // A real newer incarnation must not inherit the old hold or allow a
        // delayed old-generation send to mutate the new session.
        tuning.sent("peer", key, None, None, 78, &[0; 1432], &config, true);
        let next = SessionKey {
            generation: 2,
            instance: 1,
        };
        ready_tuning(&tuning, next, &config);
        assert!(tuning
            .sent("peer", key, None, None, 79, &[0; 1432], &config, true)
            .is_empty());
        assert_eq!(tuning.peer_metrics("peer", 2, config.fec_mode).1, "strong");
        let records = (65..=70)
            .flat_map(|counter| {
                tuning.sent(
                    "peer", next, None, None, counter, &[0; 1432], &config, false,
                )
            })
            .collect::<Vec<_>>();
        assert_eq!(records.len(), 6);
    }

    #[tokio::test(start_paused = true)]
    async fn pressure_does_not_survive_path_or_session_incarnation_change() {
        let tuning = Tuning::default();
        let config = TransportConfig::default();
        let key = SessionKey {
            generation: 1,
            instance: 1,
        };
        ready_tuning(&tuning, key, &config);
        tuning.sent("peer", key, None, None, 65, &[0; 1432], &config, true);
        assert_eq!(
            tuning.peer_metrics("peer", 1, config.fec_mode).1,
            "congestion_suppressed"
        );
        let path = Some(ActiveBusinessPath::Direct(
            crate::peer::DirectValidationIdentity::compatibility(
                crate::peer::PathEpoch::unbound(1, 2),
                Some("127.0.0.1:12000".parse().unwrap()),
            ),
        ));
        tuning.sent(
            "peer",
            key,
            path.clone(),
            None,
            66,
            &[0; 1432],
            &config,
            false,
        );
        tuning
            .with_peer("peer", key, Instant::now(), |peer| {
                assert_eq!(peer.encoding_path, path);
                assert!(peer.auto_fec_suppressed_until.is_none());
            })
            .unwrap();

        tuning.sent("peer", key, path, None, 67, &[0; 1432], &config, true);
        let next = SessionKey {
            generation: 1,
            instance: 2,
        };
        ready_tuning(&tuning, next, &config);
        assert!(tuning
            .sent("peer", key, None, None, 68, &[0; 1432], &config, true)
            .is_empty());
        assert_eq!(tuning.peer_metrics("peer", 1, config.fec_mode).1, "strong");
    }

    #[tokio::test(start_paused = true)]
    async fn fixed_redundancy_is_not_modified_by_local_pressure() {
        use std::sync::atomic::Ordering;
        for (mode, expected) in [(FecMode::Light, 2), (FecMode::Strong, 6)] {
            let tuning = Tuning::default();
            let config = TransportConfig {
                fec_mode: mode,
                ..TransportConfig::default()
            };
            let key = SessionKey {
                generation: 1,
                instance: 1,
            };
            tuning.input(
                "peer",
                key,
                TEST_PATH,
                Some(Message::Hello {
                    acknowledgement: true,
                    fixed_fec: true,
                    accept_fec: true,
                }),
                0,
                None,
                &config,
            );
            let records = (1..=6)
                .flat_map(|counter| {
                    tuning.sent("peer", key, None, None, counter, &[0; 1432], &config, true)
                })
                .collect::<Vec<_>>();
            assert_eq!(records.len(), expected);
            assert_eq!(
                tuning.fec_auto_suppressed_originals.load(Ordering::Relaxed),
                0
            );
        }
    }

    #[test]
    fn speedtest_checkpoint_reports_missing_sequences_and_an_explicit_zero() {
        let tuning = Tuning::default();
        let config = TransportConfig::default();
        let endpoint = "127.0.0.1:39278".parse().unwrap();
        let key = SessionKey {
            generation: 7,
            instance: 3,
        };
        let path = IngressKey {
            relay: None,
            socket_owner: Some(2),
            socket_index: Some(0),
            address: Some(endpoint),
        };
        tuning.input(
            "peer",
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
        let input = |key, path, counter| {
            tuning.input("peer", key, path, None, counter, None, &config);
        };
        let checkpoint = || tuning.receive_loss_checkpoint("peer", 7, endpoint).unwrap();
        input(key, path, 1);
        let start = checkpoint();
        for n in 2..=64 {
            if n != 4 && n != 7 {
                input(key, path, n);
            }
        }
        // Too few finalized observations, even though packets have arrived.
        assert_eq!(checkpoint().since(&start), None);
        for n in 65..=96 {
            input(key, path, n);
        }
        let first = checkpoint();
        assert_eq!(first.since(&start), Some((64, 2)));
        for n in 97..=160 {
            input(key, path, n);
        }
        let second = checkpoint();
        assert_eq!(second.since(&first), Some((64, 0)));
        assert!(tuning
            .receive_loss_checkpoint("peer", 8, endpoint)
            .is_none());

        // Switching away and back must not reuse a checkpoint from the old
        // path, even once the new estimator has enough traffic of its own.
        input(
            key,
            IngressKey {
                socket_index: Some(1),
                ..path
            },
            161,
        );
        for n in 162..=268 {
            input(key, path, n);
        }
        assert_eq!(checkpoint().since(&second), None);
        input(SessionKey { instance: 4, ..key }, path, 269);
        assert!(tuning
            .receive_loss_checkpoint("peer", 7, endpoint)
            .is_none());
    }
}
