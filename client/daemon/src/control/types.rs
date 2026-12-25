// ============================================================
// Control Plane Messages
// ============================================================

/// A message sent to or received from the control server.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type")]
pub enum ControlMessage {
    /// Register this node with the control server.
    #[serde(rename = "register")]
    Register {
        node_id: String,
        public_key: String,
        device_name: String,
        platform: String,
        network_id: String,
    },

    /// Server confirms registration.
    #[serde(rename = "registered")]
    Registered {
        virtual_ip: String,
        relay_servers: Vec<String>,
    },

    /// A new peer has joined the network.
    #[serde(rename = "peer_join")]
    PeerJoin {
        node_id: String,
        public_key: String,
        endpoint: String,
        nat_type: String,
        virtual_ip: String,
    },

    /// A peer has left the network.
    #[serde(rename = "peer_leave")]
    PeerLeave { node_id: String },

    /// Update our endpoint after NAT detection.
    #[serde(rename = "endpoint_update")]
    EndpointUpdate {
        node_id: String,
        endpoint: String,
        nat_type: String,
    },

    /// Offer to establish a P2P connection.
    #[serde(rename = "peer_offer")]
    PeerOffer {
        from_node_id: String,
        to_node_id: String,
        candidates: Vec<String>,
        #[serde(default)]
        session_id: Option<String>,
        #[serde(default)]
        probe_ephemeral_public_key: Option<String>,
        #[serde(default)]
        probe_ephemeral_signature: Option<String>,
        #[serde(default)]
        candidate_sources: HashMap<String, String>,
        #[serde(default)]
        candidate_generation: u64,
        #[serde(default)]
        candidates_expires_at_ms: Option<u64>,
        #[serde(default)]
        handshake_init: Vec<u8>,
        #[serde(default)]
        punch_at_ms: Option<u64>,
    },

    /// Answer to a peer offer.
    #[serde(rename = "peer_answer")]
    PeerAnswer {
        from_node_id: String,
        to_node_id: String,
        candidates: Vec<String>,
        #[serde(default)]
        session_id: Option<String>,
        #[serde(default)]
        probe_ephemeral_public_key: Option<String>,
        #[serde(default)]
        probe_ephemeral_signature: Option<String>,
        #[serde(default)]
        candidate_sources: HashMap<String, String>,
        #[serde(default)]
        candidate_generation: u64,
        #[serde(default)]
        candidates_expires_at_ms: Option<u64>,
        #[serde(default)]
        handshake_response: Vec<u8>,
        #[serde(default)]
        punch_at_ms: Option<u64>,
    },

    /// Relay-assisted peer-reflexive candidate observation.
    ///
    /// Semantics: `from_node_id` observed `to_node_id`'s UDP source as
    /// `observed_endpoint`. The receiver must treat it as a local candidate,
    /// not as the sender's remote endpoint.
    #[serde(rename = "peer_reflexive")]
    PeerReflexive {
        from_node_id: String,
        to_node_id: String,
        observed_endpoint: String,
        #[serde(default)]
        punch_at_ms: Option<u64>,
    },

    /// Reject a peer connection.
    #[serde(rename = "peer_reject")]
    PeerReject {
        from_node_id: String,
        to_node_id: String,
        reason: String,
    },

    /// Heartbeat (keep-alive).
    #[serde(rename = "heartbeat")]
    Heartbeat { node_id: String, timestamp: u64 },

    /// Heartbeat ack.
    #[serde(rename = "heartbeat_ack")]
    HeartbeatAck { timestamp: u64 },

    /// Port mapping request.
    #[serde(rename = "create_tunnel")]
    CreateTunnel {
        protocol: String,
        local_port: u16,
        remote_port: u16,
    },

    /// Port mapping response.
    #[serde(rename = "tunnel_created")]
    TunnelCreated {
        tunnel_id: String,
        public_endpoint: String,
    },

    /// Delete tunnel request.
    #[serde(rename = "delete_tunnel")]
    DeleteTunnel { tunnel_id: String },

    /// Error from server.
    #[serde(rename = "error")]
    Error { code: u16, message: String },
}

// ============================================================
// Peer Info
// ============================================================

/// Explicit wire capabilities, scoped to the authenticated registration lifecycle.
/// Missing fields identify legacy clients; application versions are not capabilities.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default, PartialEq, Eq)]
pub struct PeerCapabilities {
    #[serde(default)]
    pub hh2_pair_nomination: bool,
    #[serde(default)]
    pub hh2_plan_v2: bool,
    #[serde(default)]
    pub probe_opaque_ids_v1: bool,
}

impl PeerCapabilities {
    pub const fn current() -> Self {
        Self {
            hh2_pair_nomination: true,
            hh2_plan_v2: true,
            probe_opaque_ids_v1: true,
        }
    }

    pub const fn supports_hh2(self) -> bool {
        self.hh2_pair_nomination && self.hh2_plan_v2
    }
}

/// Information about a known peer.
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct PeerInfo {
    /// Peer node ID.
    pub node_id: String,
    /// Human-readable device name from the control plane.
    #[serde(default)]
    pub device_name: String,
    /// Peer application/daemon version reported by the control plane.
    #[serde(default)]
    pub app_version: String,
    #[serde(default)]
    pub capabilities: PeerCapabilities,
    /// Server-issued lifecycle for this capability snapshot; zero is legacy.
    #[serde(default)]
    pub registration_seq: u64,
    /// Peer public key (hex).
    pub public_key: String,
    /// Peer public endpoint (ip:port).
    pub endpoint: String,
    /// Peer NAT type.
    pub nat_type: String,
    /// Peer virtual IP.
    pub virtual_ip: String,
    /// Whether the peer is currently online.
    pub online: bool,
    /// Last seen timestamp.
    pub last_seen: u64,
    /// Peer-reported RTT to its selected relay server, in milliseconds.
    #[serde(default)]
    pub relay_rtt_ms: Option<u64>,
}

// ============================================================
// Control Plane Client
// ============================================================

/// Terminal disposition of one leased REST signal after the daemon state
/// machine has consumed it.  The control client ACKs the server row only for
/// [`Applied`](SignalApplyOutcome::Applied) or
/// [`TerminalRejected`](SignalApplyOutcome::TerminalRejected); a transient
/// failure deliberately leaves the row leased so it can be redelivered.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignalApplyOutcome {
    Pending,
    Applied,
    TerminalRejected,
    Retry,
}

/// Cloneable completion shared by the REST poller and the daemon event
/// consumer.  This closes the old crash window where a signal was ACKed after
/// merely entering an in-memory channel but before the state machine applied
/// it.
#[derive(Debug, Clone)]
pub struct SignalDeliveryReceipt {
    outcome: watch::Sender<SignalApplyOutcome>,
    context: Option<Arc<SignalDeliveryContext>>,
}

#[derive(Debug)]
struct SignalDeliveryContext {
    signal_id: String,
    signal_seq: Option<u64>,
    signal_type: String,
    from_node_id: String,
}

/// Keep control-signal correlation fields useful in logs without allowing a
/// malformed server value to create unbounded or multiline log records.
pub(crate) fn bounded_signal_log_value(value: &str) -> String {
    value
        .chars()
        .take(96)
        .map(|character| {
            if character.is_ascii_alphanumeric() || "-_.:".contains(character) {
                character
            } else {
                '_'
            }
        })
        .collect()
}

/// Receive-only side retained by the control delivery lane. Keeping this
/// separate from [`SignalDeliveryReceipt`] means dropping every state-machine
/// owner closes the channel and turns an abandoned application into `Retry`
/// instead of leaking a permanently pending delivery task.
#[derive(Debug, Clone)]
pub(crate) struct SignalDeliveryWaiter {
    outcome: watch::Receiver<SignalApplyOutcome>,
}

impl SignalDeliveryReceipt {
    pub fn pending() -> Self {
        let (outcome, _receiver) = watch::channel(SignalApplyOutcome::Pending);
        Self {
            outcome,
            context: None,
        }
    }

    pub(crate) fn pending_for_signal(
        signal_id: String,
        signal_seq: Option<u64>,
        signal_type: String,
        from_node_id: String,
    ) -> Self {
        let (outcome, _receiver) = watch::channel(SignalApplyOutcome::Pending);
        Self {
            outcome,
            context: Some(Arc::new(SignalDeliveryContext {
                signal_id,
                signal_seq,
                signal_type,
                from_node_id,
            })),
        }
    }

    pub(crate) fn record_phase(&self, phase: &str, stage: &str) {
        if let Some(context) = self.context.as_ref() {
            tracing::info!(
                "Control signal phase={} id={} from={} type={} seq={:?} stage={}",
                phase,
                bounded_signal_log_value(&context.signal_id),
                bounded_signal_log_value(&context.from_node_id),
                bounded_signal_log_value(&context.signal_type),
                context.signal_seq,
                stage
            );
        }
    }

    pub fn complete(&self, outcome: SignalApplyOutcome) {
        debug_assert!(outcome != SignalApplyOutcome::Pending);
        // Delivery has exactly one terminal disposition. Multiple cleanup
        // paths may retain a clone of the receipt, so a late cancellation must
        // never overwrite an earlier successful commit (or vice versa).
        let committed = self.outcome.send_if_modified(|current| {
            if *current != SignalApplyOutcome::Pending {
                return false;
            }
            *current = outcome;
            true
        });
        if committed {
            let phase = match outcome {
                SignalApplyOutcome::Applied => "state_committed",
                SignalApplyOutcome::TerminalRejected => "terminal_rejected",
                SignalApplyOutcome::Retry => "retry_decided",
                SignalApplyOutcome::Pending => unreachable!("pending is not a terminal outcome"),
            };
            self.record_phase(phase, "application_receipt");
            if let Some(context) = self.context.as_ref() {
                tracing::info!(
                    "Control signal phase=application_result id={} from={} type={} seq={:?} outcome={:?}",
                    bounded_signal_log_value(&context.signal_id),
                    bounded_signal_log_value(&context.from_node_id),
                    bounded_signal_log_value(&context.signal_type),
                    context.signal_seq,
                    outcome
                );
            }
        }
    }

    pub fn current(&self) -> SignalApplyOutcome {
        *self.outcome.borrow()
    }

    pub(crate) fn waiter(&self) -> SignalDeliveryWaiter {
        SignalDeliveryWaiter {
            outcome: self.outcome.subscribe(),
        }
    }

    pub async fn wait(&self) -> SignalApplyOutcome {
        self.waiter().wait().await
    }
}

impl SignalDeliveryWaiter {
    pub(crate) fn same_delivery(&self, other: &Self) -> bool {
        self.outcome.same_channel(&other.outcome)
    }

    pub(crate) async fn wait(mut self) -> SignalApplyOutcome {
        loop {
            let current = *self.outcome.borrow_and_update();
            if current != SignalApplyOutcome::Pending {
                return current;
            }
            if self.outcome.changed().await.is_err() {
                return SignalApplyOutcome::Retry;
            }
        }
    }
}

/// Events emitted by the control plane client.
#[derive(Debug, Clone)]
pub enum ControlEvent {
    /// A durable REST signal coupled to an application receipt.  Non-REST
    /// producers continue to emit the inner event directly; the daemon event
    /// loop unwraps this envelope and completes the receipt only at the real
    /// state-machine commit/rejection boundary.
    DeliveredSignal {
        signal_id: String,
        signal_seq: Option<u64>,
        signal_type: String,
        event: Box<ControlEvent>,
        receipt: SignalDeliveryReceipt,
    },
    /// Registration confirmed. Contains assigned virtual IP and relay servers.
    Registered {
        /// Server-assigned node ID when registration used the REST control plane.
        node_id: Option<String>,
        virtual_ip: String,
        cidr: Option<String>,
        relay_servers: Vec<String>,
        /// A2: structured relay catalog from control plane.
        relay_catalog: Vec<RelayCatalogEntry>,
    },
    /// A new peer has joined.
    PeerJoined(PeerInfo),
    /// Existing peer metadata changed without changing connection presence.
    PeerUpdated(PeerInfo),
    /// A peer has left.
    PeerLeft(String),
    /// Received a peer offer (ICE candidates for hole punching).
    PeerOffer {
        from_node_id: String,
        candidates: Vec<String>,
        session_id: Option<String>,
        probe_ephemeral_public_key: Option<String>,
        candidate_sources: HashMap<String, String>,
        nat_profile: Option<p2pnet_nat::engine::PunchProfile>,
        candidate_generation: u64,
        candidates_expires_at_ms: Option<u64>,
        handshake_init: Vec<u8>,
        punch_at_ms: Option<u64>,
        /// Server-clock deadline backing `punch_at_ms`, when supplied by the
        /// REST signaling endpoint. This keeps offer and answer on one window.
        punch_at_server_ms: Option<u64>,
        /// Sender identity fingerprint (public key) bound to the signal at
        /// send time by the control server.  A signal sent by an OLD identity
        /// must never enter a NEW identity's fresh-prediction high-water.
        sender_public_key: Option<String>,
    },
    /// Received a peer answer.
    PeerAnswer {
        from_node_id: String,
        candidates: Vec<String>,
        session_id: Option<String>,
        probe_ephemeral_public_key: Option<String>,
        candidate_sources: HashMap<String, String>,
        nat_profile: Option<p2pnet_nat::engine::PunchProfile>,
        candidate_generation: u64,
        candidates_expires_at_ms: Option<u64>,
        handshake_response: Vec<u8>,
        punch_at_ms: Option<u64>,
        punch_at_server_ms: Option<u64>,
        /// Sender identity fingerprint bound to the signal at send time.
        sender_public_key: Option<String>,
    },
    /// A peer relayed back the UDP source endpoint it observed for us.
    PeerReflexive {
        from_node_id: String,
        observed_endpoint: String,
        punch_at_ms: Option<u64>,
    },
    /// Received a peer reject.
    PeerRejected {
        from_node_id: String,
        reason: String,
    },
    /// Tunnel created.
    TunnelCreated {
        tunnel_id: String,
        public_endpoint: String,
    },
    /// Server error.
    ServerError { code: u16, message: String },
    /// Disconnected from control server.
    Disconnected,
    /// Permanent authentication failure — re-authentication required.
    ReauthRequired { message: String },
    /// Control plane recovered after a disconnect / re-registration.
    ControlRecovered {
        node_id: Option<String>,
        virtual_ip: String,
        cidr: Option<String>,
    },
    /// A lightweight control-plane request succeeded.
    ControlHealthy,
}

/// Control plane client state.
#[derive(Debug)]
struct ClientState {
    server_clock: Arc<ServerClockEstimate>,
    room_authorization: Arc<crate::rooms::RoomAuthorization>,
    /// Whether we are registered.
    registered: bool,
    /// Known peers.
    peers: HashMap<String, PeerInfo>,
    /// Assigned virtual IP.
    virtual_ip: Option<String>,
    /// Available relay servers.
    _relay_servers: Vec<String>,
}

/// Relay catalog entry from control plane.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct RelayCatalogEntry {
    pub region: String,
    pub audience: String,
    pub endpoint: String,
    #[serde(default)]
    pub udp_observer_endpoint: Option<String>,
    #[serde(default)]
    pub udp_observer_change_ip: bool,
    #[serde(default)]
    pub udp_observer_endpoints: Vec<String>,
}

#[derive(Debug, Default, Deserialize)]
struct AcceptedRegistrationCapabilities {
    #[serde(flatten)]
    peer: PeerCapabilities,
    #[serde(default)]
    wake_proxy_v1: bool,
}

#[derive(Debug, Deserialize)]
struct RegisterDeviceResponse {
    /// Echo of this daemon registration, independent of server feature flags.
    #[serde(default)]
    accepted_peer_capabilities: AcceptedRegistrationCapabilities,
    success: bool,
    node_id: Option<String>,
    virtual_ip: Option<String>,
    cidr: Option<String>,
    /// Server-issued lifecycle for endpoint publications. Older servers omit
    /// it, so the client keeps the protocol additive during a rolling update.
    #[serde(default)]
    registration_seq: Option<u64>,
    /// Echo of the daemon's persisted boot incarnation. It lets the client
    /// reject a malformed success response rather than publishing endpoint
    /// metadata for a different process.
    #[serde(default)]
    registration_incarnation: Option<u64>,
    #[serde(default)]
    relay_servers: Vec<String>,
    #[serde(default)]
    relay_catalog: Vec<RelayCatalogEntry>,
    error: Option<String>,
}

#[derive(Debug, Deserialize)]
struct ControlErrorResponse {
    error: Option<String>,
    #[serde(default)]
    error_code: Option<String>,
    #[serde(default)]
    registration_seq: Option<u64>,
}

#[derive(Debug, Deserialize)]
struct ListNodesResponse {
    #[serde(default)]
    server_time_ms: Option<u64>,
    #[serde(default)]
    authorization_lease_seconds: u64,
    #[serde(default)]
    nodes: Vec<DeviceResponse>,
}

#[derive(Debug, Deserialize)]
struct DeviceResponse {
    #[serde(default)]
    registration_seq: u64,
    #[serde(default)]
    capabilities: PeerCapabilities,
    id: String,
    #[serde(default)]
    device_name: String,
    #[serde(default)]
    app_version: String,
    public_key: String,
    #[serde(default)]
    endpoint: String,
    #[serde(default)]
    nat_type: String,
    virtual_ip: String,
    #[serde(default)]
    online: bool,
    #[serde(default)]
    last_seen: u64,
    #[serde(default)]
    relay_rtt_ms: Option<u64>,
}

#[derive(Debug, Deserialize)]
struct CreateTunnelResponse {
    success: bool,
    tunnel_id: Option<String>,
    public_endpoint: Option<String>,
    error: Option<String>,
}

#[derive(Debug, Deserialize)]
struct EndpointUpdateResponse {
    success: bool,
    error: Option<String>,
}

#[derive(Debug, Deserialize)]
struct SignalCreateResponse {
    success: bool,
    #[serde(default)]
    protocol_version: Option<u8>,
    /// The durable control-plane receipt.  A successful HTTP response is not
    /// itself a receiver receipt, but this row identity lets both ends prove
    /// which queued signal was created when correlating a later delivery.
    #[serde(default)]
    signal: Option<SignalCreateReceipt>,
    error: Option<String>,
}

#[derive(Debug, Deserialize)]
struct SignalCreateReceipt {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    from_node_id: Option<String>,
    #[serde(default)]
    to_node_id: Option<String>,
    #[serde(rename = "type", default)]
    signal_type: Option<String>,
    #[serde(default)]
    signal_seq: Option<u64>,
}

#[derive(Debug, Deserialize)]
struct ListSignalsResponse {
    #[serde(default)]
    signals: Vec<SignalResponse>,
    #[serde(default)]
    protocol_version: Option<u8>,
    #[serde(default)]
    server_time_ms: Option<u64>,
    /// Present only in ACK mode: the delivery lease metadata of this batch.
    #[serde(default)]
    delivery: Option<SignalDelivery>,
}

#[derive(Debug, Deserialize)]
struct SignalDelivery {
    #[serde(default)]
    lease_expires_at_ms: Option<u64>,
}

fn default_signal_rest_protocol_version() -> u8 {
    SIGNAL_REST_PROTOCOL_VERSION
}

#[derive(Debug, Deserialize)]
struct SignalResponse {
    #[serde(default)]
    id: Option<String>,
    from_node_id: String,
    /// Older control servers did not expose the target/sequence in their
    /// response.  When present, the receiver validates the target before it
    /// acknowledges a lease; this prevents a server-side routing regression
    /// from being silently turned into a successful delivery.
    #[serde(default)]
    to_node_id: Option<String>,
    #[serde(default)]
    signal_seq: Option<u64>,
    #[serde(rename = "type")]
    signal_type: String,
    #[serde(default = "default_signal_rest_protocol_version")]
    protocol_version: u8,
    #[serde(default)]
    candidates: Vec<String>,
    #[serde(default)]
    session_id: Option<String>,
    #[serde(default)]
    probe_ephemeral_public_key: Option<String>,
    #[serde(default, deserialize_with = "read_punch_profile")]
    nat_profile: Option<p2pnet_nat::engine::PunchProfile>,
    #[serde(default)]
    candidate_sources: HashMap<String, String>,
    #[serde(default)]
    candidate_generation: u64,
    #[serde(default)]
    candidates_expires_at_ms: Option<u64>,
    #[serde(default)]
    handshake: String,
    #[serde(default)]
    punch_at_ms: Option<u64>,
    #[serde(default)]
    sender_public_key: Option<String>,
    #[serde(default)]
    delivery_token: Option<String>,
}

fn read_punch_profile<'de, D: serde::Deserializer<'de>>(
    input: D,
) -> std::result::Result<Option<p2pnet_nat::engine::PunchProfile>, D::Error> {
    let value = Option::<serde_json::Value>::deserialize(input)?;
    Ok(value
        .and_then(|value| serde_json::from_value::<p2pnet_nat::engine::PunchProfile>(value).ok())
        .filter(|profile| profile.valid()))
}

/// Control plane client.
///
/// Connects to the Go control server via WebSocket and handles
/// signaling, peer discovery, and configuration updates.
#[derive(Clone)]
pub struct ControlClient {
    wake_status: Arc<remote_wake::WakeStatus>,
    /// Existing registration owner; new-mode eligibility is never inferred locally.
    registration_rx: watch::Receiver<Option<CriticalControlAuth>>,
    #[cfg(test)]
    test_registration_tx: Option<watch::Sender<Option<CriticalControlAuth>>>,
    shutdown_lifecycle: Option<Arc<ControlShutdown>>,
    /// Set by the daemon after its main control-event consumer is ready.
    ///
    /// Registration and peer-roster polling may run during daemon startup,
    /// but signal polling must wait for this edge.  Otherwise the first
    /// leased offer/answer can be delivered while `Daemon::run` is still
    /// waiting for `Registered` or bringing up the dataplane.  The server's
    /// ordered lease then fences later signals until it expires, adding a
    /// multi-second delay to an otherwise healthy relay handshake.
    event_loop_ready: Arc<AtomicBool>,
    /// Channel to send events to the daemon.
    event_tx: mpsc::UnboundedSender<ControlEvent>,
    /// Channel to send commands to the background task.
    cmd_tx: mpsc::UnboundedSender<ControlCommand>,
    network_changes: Arc<ControlNetworkChanges>,
    /// Bounded lane for initiator offers that carry real WireGuard handshake
    /// bytes.  It is serviced by a separate worker so a slow
    /// candidate-only/peer-reflexive POST can never hold an offer behind the
    /// ordinary FIFO.
    critical_offer_tx: mpsc::Sender<CriticalOfferCommand>,
    /// Bounded, answer-priority lane for responder answers.  Answers have
    /// their own concurrency budget and are dispatched ahead of offers, so a
    /// slow offer or its retries can never delay a later answer.
    critical_answer_tx: mpsc::Sender<CriticalAnswerCommand>,
    /// Bounded lane for the short control transactions a handshake depends on
    /// (endpoint publish) plus worker shutdown.
    critical_ctrl_tx: mpsc::Sender<CriticalControlCommand>,
    /// Bounded lane for candidate-only and fresh-mapping advertisements.
    /// Each target peer gets its own FIFO worker in the independent control
    /// runtime, so a slow candidate POST cannot block roster polling or other
    /// peers.
    candidate_offer_tx: mpsc::Sender<CandidateOfferCommand>,
    /// Shared server/local wall-clock translation refreshed by signal polls.
    server_clock: Arc<ServerClockEstimate>,
    /// Shared state.
    state: Arc<RwLock<ClientState>>,
    /// Test-only in-process signaling adapter. It preserves the same
    /// candidate-send API while delivering the resulting control event to a
    /// second real daemon in an end-to-end harness instead of making HTTP.
    #[cfg(test)]
    test_signal_forwarder: Option<Arc<dyn Fn(TestControlSignal) + Send + Sync>>,
    /// Test-only sender identity and monotonic candidate generation used by
    /// the in-process signaling adapter. The production HTTP server owns
    /// these values on the real signaling path.
    #[cfg(test)]
    test_signal_from_node_id: String,
    #[cfg(test)]
    test_signal_public_key: String,
    #[cfg(test)]
    test_signal_generation: Arc<AtomicU64>,
}

/// One signal delivered by the test-only control-plane adapter.
///
/// This is deliberately shaped like the normalized `ControlEvent::PeerOffer`
/// ingress rather than a direct runtime command: two-peer tests still cross
/// the same daemon control-event boundary as a real server delivery.
#[cfg(test)]
#[derive(Debug, Clone)]
pub(crate) struct TestControlSignal {
    pub(crate) from_node_id: String,
    pub(crate) sender_public_key: String,
    pub(crate) to_node_id: String,
    pub(crate) candidates: Vec<String>,
    pub(crate) session_id: Option<String>,
    pub(crate) candidate_sources: HashMap<String, String>,
    pub(crate) candidate_generation: u64,
    pub(crate) candidates_expires_at_ms: Option<u64>,
    pub(crate) punch_at_ms: Option<u64>,
    pub(crate) handshake_init: Vec<u8>,
}

/// Hard cap for handshake work admitted to the independent control lanes.
/// Bounded queues are intentional: cancellation must release a reservation
/// rather than allowing stale answers to accumulate without limit.
const CRITICAL_OFFER_QUEUE_CAPACITY: usize = 32;
const CRITICAL_ANSWER_QUEUE_CAPACITY: usize = 32;
const CRITICAL_CTRL_QUEUE_CAPACITY: usize = 8;
const CANDIDATE_OFFER_QUEUE_CAPACITY: usize = 32;
/// One serial HTTP request per lane also caps candidate HTTP concurrency at 32.
const CANDIDATE_OFFER_MAX_LANES: usize = 32;
const CANDIDATE_OFFER_IDLE_TIMEOUT: Duration = Duration::from_secs(1);
/// Final HH2 ACK retries are prepaid from the existing recovery HTTP quota.
pub(crate) const HARD_HARD_START_ACK_MAX_ATTEMPTS: u8 = 3;
/// In-flight ceilings per lane.  The answer lane gets a dedicated budget so
/// it is never blocked behind offer traffic; the two lane ceilings together
/// are the global handshake hard cap.
const CRITICAL_ANSWER_MAX_INFLIGHT: usize = 4;
const CRITICAL_OFFER_MAX_INFLIGHT: usize = 4;
const CRITICAL_CTRL_MAX_INFLIGHT: usize = 2;

/// A failed handshake signal is delivery-ambiguous.  Retry a small, fixed
/// number of times with the exact same prepared payload, then return the
/// error to the owner.  This keeps a transient control-plane hiccup from
/// losing the only responder answer without creating an unbounded storm.
const CRITICAL_SIGNAL_MAX_ATTEMPTS: usize = 3;
const CRITICAL_SIGNAL_RETRY_DELAYS: [std::time::Duration; 2] = [
    std::time::Duration::from_millis(100),
    std::time::Duration::from_millis(250),
];
/// Hard wall-clock deadline for the whole critical send including its
/// retries.  A successful round must never become a 3 x 5 s retry sequence:
/// the overall deadline is the binding constraint, per-attempt timeouts are
/// only incidental.
const CRITICAL_SIGNAL_OVERALL_DEADLINE: std::time::Duration = std::time::Duration::from_secs(8);

/// Authentication identity published by the registration loop to the
/// latency-sensitive worker.  The server-assigned node id is authoritative;
/// the configured local id is deliberately not used for signal sends.
#[derive(Clone)]
struct CriticalControlAuth {
    wake_device_credential: bool,
    wake_proxy_v1: bool,
    accepted_peer_capabilities: PeerCapabilities,
    base_url: String,
    token: String,
    self_node_id: String,
    /// Server-issued lifecycle used to fence endpoint publications from a
    /// daemon process that was superseded while its request was in flight.
    registration_seq: Option<u64>,
    signal_signing_identity: Option<SignalSigningIdentity>,
}

impl CriticalControlAuth {
    /// Whether this identity is still the one the registration loop last
    /// published.  A re-registration replaces the auth atomically; stale
    /// owners must never send a new session's signal with an old node id.
    fn same_identity_as(&self, other: &CriticalControlAuth) -> bool {
        self.base_url == other.base_url
            && self.token == other.token
            && self.self_node_id == other.self_node_id
            && self.registration_seq == other.registration_seq
            && self.accepted_peer_capabilities == other.accepted_peer_capabilities
    }
}

/// An initiator offer that carries actual WireGuard handshake bytes.  These
/// bypass the ordinary candidate-only FIFO.
struct CriticalOfferCommand {
    to_node_id: String,
    candidates: Vec<String>,
    session_id: Option<String>,
    probe_ephemeral_public_key: Option<String>,
    candidate_sources: HashMap<String, String>,
    handshake_init: Vec<u8>,
    punch_at_ms: Option<u64>,
    response_tx: oneshot::Sender<PeerOfferSendOutcome>,
}

/// A responder answer carrying actual WireGuard handshake bytes.  The
/// answer-priority lane guarantees a later answer never waits behind an
/// earlier offer or answer; dropping the response receiver (owner cancelled
/// or replaced) aborts queued and in-flight work without affecting a newer
/// owner.
struct CriticalAnswerCommand {
    to_node_id: String,
    candidates: Vec<String>,
    session_id: Option<String>,
    probe_ephemeral_public_key: Option<String>,
    candidate_sources: HashMap<String, String>,
    handshake_response: Vec<u8>,
    punch_at_ms: Option<u64>,
    punch_at_server_ms: Option<u64>,
    response_tx: oneshot::Sender<Result<()>>,
}

/// Short control transactions used by handshake work, plus shutdown.
enum CriticalControlCommand {
    /// Publish the endpoint needed after a responder answer was issued.
    UpdateEndpoint {
        endpoint: String,
        nat_type: String,
        publication_fence: Option<crate::control::EndpointPublicationFence>,
        response_tx: oneshot::Sender<Result<()>>,
    },
    /// Stop the worker during daemon shutdown.
    Shutdown,
}

/// Response for a relay ticket fetch.
struct FetchRelayTicketResponse {
    ticket: String,
    expires_at: i64,
}

/// Outcome of one peer-offer send attempt through the control plane.
///
/// The HTTP worker distinguishes an ownership cancellation from a real
/// failure. Cancellation drops queued or in-flight I/O (which may already
/// have reached the server before the local future is dropped), and the
/// caller must never finalize the retired socket's durable handoff or treat
/// that publication as accepted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PeerOfferSendOutcome {
    /// The HTTP request completed and the control server accepted the signal.
    Sent,
    /// The fresh-mapping ownership was revoked while queued or in flight: the
    /// request was cancelled and nothing must be finalized.
    Cancelled,
    /// The request was attempted but failed (HTTP error, decode failure).
    Failed,
}

/// One candidate-only offer queued in the per-peer ordinary signaling lane.
///
/// Candidate refresh and fresh-mapping advertisements must preserve their
/// order for one peer, but they must not make a slow peer hold up signaling
/// for every other peer.  The registration-scoped worker owns the HTTP
/// context; this value contains only the immutable request data and the
/// caller's completion channel.
struct CandidateOfferCommand {
    /// HH2 transcript registration, captured before bounded queue admission.
    expected_registration_seq: Option<u64>,
    not_after: Option<Instant>,
    /// Starts only when the worker is ready to execute HTTP, never in either
    /// candidate queue. The immutable `not_after` still caps the whole phase.
    attempt_timeout: Option<Duration>,
    prepaid_attempts: u8,
    to_node_id: String,
    candidates: Vec<String>,
    session_id: Option<String>,
    probe_ephemeral_public_key: Option<String>,
    candidate_sources: HashMap<String, String>,
    handshake_init: Vec<u8>,
    punch_at_ms: Option<u64>,
    /// Preserve an already-normalized server deadline on a reciprocal
    /// candidate-only response. Initial offers leave this empty.
    punch_at_server_ms: Option<u64>,
    fresh_ownership: Option<Arc<crate::PunchSessionCancellation>>,
    /// Candidate refreshes re-check their source network, peer lifecycle and
    /// committed candidate set in the per-peer worker immediately before HTTP.
    /// HH transcript commands use their separate registration/owner fences.
    publication_fence: Option<Arc<CandidatePublicationFence>>,
    response_tx: oneshot::Sender<PeerOfferSendOutcome>,
}

/// A snapshot of the existing UDP publication owner, network generation, and
/// committed candidate snapshot version. Control queues carry it to their
/// request/response boundaries; it owns no independently evolving state and
/// cannot revoke an already-sent HTTP.
#[derive(Clone, Debug)]
pub(crate) struct EndpointPublicationFence {
    publication_owner: std::sync::Weak<std::sync::atomic::AtomicU64>,
    peers: std::sync::Weak<crate::peer::PeerManager>,
    snapshot_store: Option<std::sync::Weak<RwLock<Option<crate::CandidateSnapshotLease>>>>,
    owner: u64,
    generation: u64,
    snapshot_version: Option<u64>,
}

impl EndpointPublicationFence {
    #[cfg(test)]
    pub(crate) fn new(udp: &crate::UdpTransport, peers: &Arc<crate::peer::PeerManager>) -> Self {
        Self::from_identity(
            udp,
            peers,
            udp.inbound_publication_owner(),
            peers.current_network_generation_sync(),
        )
    }

    #[cfg(test)]
    pub(crate) fn from_identity(
        udp: &crate::UdpTransport,
        peers: &Arc<crate::peer::PeerManager>,
        owner: u64,
        generation: u64,
    ) -> Self {
        Self {
            publication_owner: udp.inbound_publication_owner_weak(),
            peers: Arc::downgrade(peers),
            snapshot_store: None,
            owner,
            generation,
            snapshot_version: None,
        }
    }

    /// Bind the publication to the exact committed snapshot version as well as
    /// the owner/generation. A same-hash newer snapshot is a distinct commit.
    pub(crate) fn with_snapshot(
        udp: &crate::UdpTransport,
        peers: &Arc<crate::peer::PeerManager>,
        snapshot_store: &Arc<RwLock<Option<crate::CandidateSnapshotLease>>>,
        snapshot_version: Option<u64>,
    ) -> Self {
        Self::from_identity_with_snapshot(
            udp,
            peers,
            udp.inbound_publication_owner(),
            peers.current_network_generation_sync(),
            snapshot_store,
            snapshot_version,
        )
    }

    pub(crate) fn from_identity_with_snapshot(
        udp: &crate::UdpTransport,
        peers: &Arc<crate::peer::PeerManager>,
        owner: u64,
        generation: u64,
        snapshot_store: &Arc<RwLock<Option<crate::CandidateSnapshotLease>>>,
        snapshot_version: Option<u64>,
    ) -> Self {
        Self {
            publication_owner: udp.inbound_publication_owner_weak(),
            peers: Arc::downgrade(peers),
            snapshot_store: Some(Arc::downgrade(snapshot_store)),
            owner,
            generation,
            snapshot_version,
        }
    }

    pub(crate) fn owner(&self) -> u64 {
        self.owner
    }

    pub(crate) fn generation(&self) -> u64 {
        self.generation
    }

    fn publication_identity_is_current(&self) -> bool {
        let (Some(owner), Some(peers)) = (self.publication_owner.upgrade(), self.peers.upgrade())
        else {
            return false;
        };
        self.owner != 0
            && owner.load(std::sync::atomic::Ordering::Acquire) == self.owner
            && peers.current_network_generation_sync() == self.generation
    }

    pub(crate) fn is_current(&self) -> bool {
        if !self.publication_identity_is_current() {
            return false;
        }
        if let Some(snapshot_store) = self.snapshot_store.as_ref() {
            let Some(snapshot_store) = snapshot_store.upgrade() else {
                return false;
            };
            // Never await while a control command is checked under another
            // synchronous lock: a busy candidate snapshot writer is treated
            // conservatively as "not current" and the publication is rejected.
            let Ok(snapshot) = snapshot_store.try_read() else {
                return false;
            };
            if snapshot.as_ref().map(|lease| lease.version) != self.snapshot_version {
                return false;
            }
        }
        true
    }

    /// Check the publication identity and committed snapshot version when the
    /// caller already holds the candidate snapshot writer guard. Re-acquiring
    /// the same store with `try_read` inside that guard would always fail and
    /// turn every snapshot-bound peer-reflexive observation into a Retry.
    pub(crate) fn is_current_with_snapshot_version(&self, snapshot_version: Option<u64>) -> bool {
        if !self.publication_identity_is_current() {
            return false;
        }
        if let Some(snapshot_store) = self.snapshot_store.as_ref() {
            if snapshot_store.upgrade().is_none() || self.snapshot_version != snapshot_version {
                return false;
            }
        }
        true
    }
}

pub(crate) struct CandidatePublicationFence {
    peers: Arc<crate::peer::PeerManager>,
    candidate_snapshot: Option<Arc<RwLock<Option<crate::CandidateSnapshotLease>>>>,
    peer_id: String,
    network_generation: u64,
    peer_session_generation: crate::peer::PeerSessionGeneration,
    candidate_hash: u64,
    /// Exact committed snapshot version observed at publication admission.
    /// Same-hash replacement is a distinct publication (C10).
    candidate_version: Option<u64>,
    /// Existing UDP publication owner and network generation at admission;
    /// checked at queue/HTTP boundaries without a second network owner (C10).
    endpoint: Option<EndpointPublicationFence>,
    /// Lifecycle replay may need to advertise while our previously selected
    /// Direct path still appears healthy; the actual punch remains separate.
    allow_healthy_direct: bool,
}

impl CandidatePublicationFence {
    pub(crate) fn lifecycle(&self) -> (u64, crate::peer::PeerSessionGeneration) {
        (self.network_generation, self.peer_session_generation)
    }

    pub(crate) fn new(
        peers: Arc<crate::peer::PeerManager>,
        candidate_snapshot: Option<Arc<RwLock<Option<crate::CandidateSnapshotLease>>>>,
        peer_id: String,
        network_generation: u64,
        peer_session_generation: crate::peer::PeerSessionGeneration,
        candidate_hash: u64,
    ) -> Arc<Self> {
        Self::with_policy(
            peers,
            candidate_snapshot,
            peer_id,
            network_generation,
            peer_session_generation,
            candidate_hash,
            false,
        )
    }

    pub(crate) fn new_lifecycle_replay(
        peers: Arc<crate::peer::PeerManager>,
        candidate_snapshot: Arc<RwLock<Option<crate::CandidateSnapshotLease>>>,
        peer_id: String,
        network_generation: u64,
        peer_session_generation: crate::peer::PeerSessionGeneration,
        candidate_hash: u64,
    ) -> Arc<Self> {
        Self::with_policy(
            peers,
            Some(candidate_snapshot),
            peer_id,
            network_generation,
            peer_session_generation,
            candidate_hash,
            true,
        )
    }

    fn with_policy(
        peers: Arc<crate::peer::PeerManager>,
        candidate_snapshot: Option<Arc<RwLock<Option<crate::CandidateSnapshotLease>>>>,
        peer_id: String,
        network_generation: u64,
        peer_session_generation: crate::peer::PeerSessionGeneration,
        candidate_hash: u64,
        allow_healthy_direct: bool,
    ) -> Arc<Self> {
        // Construction is synchronous. Capture the exact committed snapshot
        // version when the lease is immediately readable; a busy writer leaves
        // this None (hash-only legacy behavior) and callers can bind an exact
        // version through with_endpoint.
        let candidate_version = candidate_snapshot.as_ref().and_then(|store| {
            store
                .try_read()
                .ok()
                .and_then(|guard| guard.as_ref().map(|lease| lease.version))
        });
        Arc::new(Self {
            peers,
            candidate_snapshot,
            peer_id,
            network_generation,
            peer_session_generation,
            candidate_hash,
            candidate_version,
            endpoint: None,
            allow_healthy_direct,
        })
    }

    /// Bind the publication to the existing UDP endpoint owner/generation and
    /// exact snapshot version. Uses the single EndpointPublicationFence truth
    /// instead of introducing a second owner model.
    pub(crate) fn with_endpoint(
        self: Arc<Self>,
        endpoint: EndpointPublicationFence,
        candidate_version: Option<u64>,
    ) -> Arc<Self> {
        Arc::new(Self {
            peers: self.peers.clone(),
            candidate_snapshot: self.candidate_snapshot.clone(),
            peer_id: self.peer_id.clone(),
            network_generation: self.network_generation,
            peer_session_generation: self.peer_session_generation,
            candidate_hash: self.candidate_hash,
            candidate_version: candidate_version.or(self.candidate_version),
            endpoint: Some(endpoint),
            allow_healthy_direct: self.allow_healthy_direct,
        })
    }

    pub(crate) fn endpoint_publication_identity(&self) -> Option<(u64, u64)> {
        self.endpoint
            .as_ref()
            .map(|endpoint| (endpoint.owner, endpoint.generation))
    }

    pub(crate) fn lifecycle_is_current(&self) -> bool {
        self.endpoint
            .as_ref()
            .is_none_or(EndpointPublicationFence::is_current)
            && self.peers.current_network_generation_sync() == self.network_generation
            && self.peers.peer_session_generation_sync(&self.peer_id)
                == Some(self.peer_session_generation)
    }

    pub(crate) async fn is_current(&self) -> bool {
        if !self.lifecycle_is_current() {
            return false;
        }
        if !self.peers.peer_online(&self.peer_id).await
            || (!self.allow_healthy_direct
                && self
                    .peers
                    .should_defer_relay_assisted_punch(&self.peer_id)
                    .await)
        {
            return false;
        }
        // Read the coherent candidate lease after the peer-state awaits, so
        // a refresh that commits while those checks are blocked cannot leave
        // an old hash/version looking current at the final HTTP admission.
        if let Some(candidate_snapshot) = self.candidate_snapshot.as_ref() {
            if !candidate_snapshot
                .read()
                .await
                .as_ref()
                .is_some_and(|lease| {
                    lease.hash == self.candidate_hash
                        && self
                            .candidate_version
                            .is_none_or(|version| lease.version == version)
                })
            {
                return false;
            }
        }
        self.lifecycle_is_current()
    }
}

/// Why a peer-offer send did not obtain authoritative server acceptance.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PeerOfferSendFailure {
    /// The fresh-mapping ownership was revoked while queued or in flight: no
    /// durable handoff may be finalized.
    Cancelled,
    /// The HTTP attempt failed or its acceptance could not be confirmed.
    SendFailed,
    /// The command channel or response channel closed.
    ChannelClosed,
}

impl std::fmt::Display for PeerOfferSendFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Cancelled => write!(f, "peer offer cancelled with its owner"),
            Self::SendFailed => write!(f, "peer offer send failed"),
            Self::ChannelClosed => write!(f, "peer offer command channel closed"),
        }
    }
}

/// Commands sent to the control client background task.
enum ControlCommand {
    /// Update our endpoint (after NAT detection).
    UpdateEndpoint {
        endpoint: String,
        nat_type: String,
        publication_fence: Option<crate::control::EndpointPublicationFence>,
        response_tx: oneshot::Sender<Result<()>>,
    },
    /// Send a relay-assisted peer-reflexive observation.
    SendPeerReflexive {
        to_node_id: String,
        observed_endpoint: String,
        punch_at_ms: Option<u64>,
        response_tx: oneshot::Sender<Result<()>>,
    },
    /// Immediately refresh the peer list.
    ///
    /// Sent when a signal arrives from a peer that is not yet registered:
    /// the regular peer roster poll can be up to one second away,
    /// and a cold-start handshake must not wait out that cadence.
    PollPeersNow,
    /// Rebind the existing control HTTP/WebSocket lifecycle after an Android
    /// physical-network handoff.
    #[cfg_attr(not(target_os = "android"), allow(dead_code))]
    NetworkChanged(Arc<ControlNetworkChanges>),
    /// Create a tunnel.
    CreateTunnel {
        protocol: String,
        local_port: u16,
        remote_port: u16,
    },
    /// Delete a tunnel.
    DeleteTunnel { tunnel_id: String },
    /// Fetch a relay ticket.
    FetchRelayTicket {
        audience: String,
        region: String,
        response_tx: tokio::sync::oneshot::Sender<Result<FetchRelayTicketResponse>>,
    },
    /// A server-verified registration sequence rejected an in-flight action.
    /// The ordinary lifecycle owns the terminal transition so the critical
    /// handshake lane cannot continue publishing with a fenced identity.
    LifecycleConflict { message: String },
    /// Shutdown after best-effort release of the server-side presence lease.
    Shutdown {
        /// A bounded graceful-shutdown acknowledgement. The control loop
        /// sends this after the release request has completed or timed out.
        response_tx: tokio::sync::oneshot::Sender<()>,
    },
}

/// Unified, versioned snapshot of the advertised UDP endpoint and NAT profile.
/// Shared across the critical handshake lane, ordinary command lane, and periodic heartbeat
/// to prevent stale cached values from overwriting newer publications.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AdvertisedEndpointSnapshot {
    pub endpoint: String,
    pub nat_type: String,
    pub generation: Option<u64>,
    /// Server-issued registration lifecycle (`l=`) of the accepted
    /// publication. A newer lifecycle may restart `g`/`o`; an older one may
    /// not overwrite this process's latest endpoint.
    pub lifecycle: Option<u64>,
    /// Latest real NAT observation (`o=`) accepted for this generation and
    /// lifecycle. Heartbeats replay this value unchanged.
    pub observation: Option<u64>,
}

impl AdvertisedEndpointSnapshot {
    pub fn update(&mut self, endpoint: String, nat_type: String) {
        let incoming_gen = extract_nat_generation(&nat_type);
        let incoming_lifecycle = extract_nat_lifecycle(&nat_type);
        let incoming_observation = extract_nat_observation(&nat_type);
        let lifecycle_advanced = match (self.lifecycle, incoming_lifecycle) {
            (Some(current), Some(incoming)) if incoming < current => return,
            // Once a registration lifecycle is known, an unlabeled request
            // cannot replace it. This blocks an old command lane publication
            // from clobbering a newly registered process's snapshot.
            (Some(_), None) => return,
            (Some(current), Some(incoming)) => incoming > current,
            (None, _) => false,
        };
        let accepts = if lifecycle_advanced {
            true
        } else {
            match (self.generation, incoming_gen) {
                (Some(current), Some(incoming)) => {
                    if incoming < current {
                        false
                    } else if incoming == current {
                        let current_hint = p2pnet_nat::parse_nat_hint(&self.nat_type);
                        let incoming_hint = p2pnet_nat::parse_nat_hint(&nat_type);
                        if current_hint.parsed && incoming_hint.parsed {
                            if current_hint.mapping != p2pnet_nat::MappingBehavior::Unknown
                                && incoming_hint.mapping != p2pnet_nat::MappingBehavior::Unknown
                                && current_hint.mapping != incoming_hint.mapping
                            {
                                return;
                            }
                            if current_hint.filtering != p2pnet_nat::FilteringBehavior::Unknown
                                && incoming_hint.filtering != p2pnet_nat::FilteringBehavior::Unknown
                                && current_hint.filtering != incoming_hint.filtering
                            {
                                return;
                            }
                            if current_hint.allocation != p2pnet_nat::NatAllocation::Unknown
                                && incoming_hint.allocation != p2pnet_nat::NatAllocation::Unknown
                                && current_hint.allocation != incoming_hint.allocation
                            {
                                return;
                            }
                        }
                        match (self.observation, incoming_observation) {
                            (Some(current), Some(incoming)) if incoming < current => return,
                            // Do not let an older cached label lose its real
                            // observation fence and turn later heartbeats into a
                            // pseudo-freshness source.
                            (Some(_), None) => return,
                            _ => {}
                        }
                        if endpoint.trim().is_empty() && !self.endpoint.trim().is_empty() {
                            return;
                        }
                        true
                    } else {
                        true
                    }
                }
                (Some(_), None) => false,
                (None, _) => true,
            }
        };
        if accepts {
            self.endpoint = endpoint;
            self.nat_type = nat_type;
            self.generation = incoming_gen;
            self.lifecycle = incoming_lifecycle;
            self.observation = incoming_observation;
        }
    }
}

pub fn extract_nat_generation(input: &str) -> Option<u64> {
    if let Some(hint) = p2pnet_nat::parse_nat_hint(input).profile_generation {
        return Some(hint);
    }
    for part in input.split([';', ' ', '(', ')']) {
        if let Some(val) = part.strip_prefix("g=") {
            if let Ok(gen) = val.parse::<u64>() {
                return Some(gen);
            }
        }
    }
    None
}

pub fn extract_nat_observation(input: &str) -> Option<u64> {
    if let Some(hint) = p2pnet_nat::parse_nat_hint(input).observation_sequence {
        return Some(hint);
    }
    extract_nat_label_u64(input, "o")
}

pub fn extract_nat_lifecycle(input: &str) -> Option<u64> {
    if let Some(hint) = p2pnet_nat::parse_nat_hint(input).registration_lifecycle {
        return Some(hint);
    }
    extract_nat_label_u64(input, "l")
}

fn extract_nat_label_u64(input: &str, key: &str) -> Option<u64> {
    for part in input.split([';', ' ', '(', ')']) {
        if let Some(value) = part.strip_prefix(&format!("{key}=")) {
            if let Ok(value) = value.parse::<u64>() {
                return Some(value);
            }
        }
    }
    None
}
