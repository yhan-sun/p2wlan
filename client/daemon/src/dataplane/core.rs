/// A raw IP packet routed to a specific virtual-network peer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutboundPacket {
    /// Authorization captured before queueing; checked again at the socket writer.
    pub room_authorization: Option<crate::rooms::RoomSendPermit>,
    /// Destination peer node ID.
    pub peer_id: String,
    /// Destination virtual IP.
    pub dst_ip: String,
    /// Raw IP packet bytes read from TUN.
    pub packet: Vec<u8>,
    /// Low-frequency userspace latency context. It is never used for routing
    /// or path selection and is absent for synthetic/control packets.
    pub(crate) trace: Option<DataplaneTxTrace>,
}

/// A raw IP packet decrypted from a peer and ready to write into TUN.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InboundPacket {
    /// Source peer node ID.
    pub peer_id: String,
    /// Raw IP packet bytes decrypted from the peer transport session.
    pub packet: Vec<u8>,
    /// Opaque local transport-session instance that authenticated this
    /// packet. Synthetic/unit-test dataplane packets leave this unset. The
    /// inbound worker uses it to reject a packet that was decrypted just as
    /// the session was removed or replaced.
    pub session_instance: Option<u64>,
    /// True when the packet authenticated with the receive-only overlap key
    /// from the previous session. Such packets may still be delivered during
    /// the bounded WireGuard overlap window, but they are never path or
    /// first-usable evidence for the current session.
    pub from_previous_session: bool,
    /// Original opt-in auth facts; default None is one pointer wide.
    pub(crate) authenticated_ingress: Option<Arc<PacketIngressEvidence>>,
    /// Low-frequency userspace latency context, attached only by the live
    /// decrypt worker before the packet is written to TUN.
    pub(crate) trace: Option<DataplaneRxTrace>,
}

#[cfg(test)]
pub(crate) struct RequestRouteTestGate {
    pub(crate) reached: tokio::sync::Notify,
    pub(crate) release: tokio::sync::Notify,
}

#[cfg(test)]
impl RequestRouteTestGate {
    pub(crate) fn new() -> Self {
        Self {
            reached: tokio::sync::Notify::new(),
            release: tokio::sync::Notify::new(),
        }
    }
}

enum TunPacket<'a> {
    #[cfg(test)]
    Borrowed(&'a [u8]),
    Owned(std::borrow::Cow<'a, [u8]>),
    Pooled(p2pnet_crypto::packet_buf::PacketBuf),
}

impl std::ops::Deref for TunPacket<'_> {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        match self {
            #[cfg(test)]
            Self::Borrowed(bytes) => bytes,
            Self::Owned(bytes) => bytes,
            Self::Pooled(bytes) => bytes.bytes(),
        }
    }
}

impl TunPacket<'_> {
    fn into_owned(self, length: usize) -> Self {
        match self {
            Self::Pooled(mut bytes) => {
                let _ = bytes.trim(0, bytes.len() - length);
                Self::Pooled(bytes)
            }
            Self::Owned(bytes) => {
                let mut bytes = bytes.into_owned();
                bytes.truncate(length);
                Self::Owned(std::borrow::Cow::Owned(bytes))
            }
            #[cfg(test)]
            Self::Borrowed(bytes) => Self::Owned(std::borrow::Cow::Owned(bytes[..length].to_vec())),
        }
    }

    fn bytes_mut(&mut self) -> &mut [u8] {
        match self {
            #[cfg(test)]
            Self::Borrowed(_) => {
                unreachable!("outbound routing owns its packet before modifying it")
            }
            Self::Owned(bytes) => bytes.to_mut(),
            Self::Pooled(bytes) => bytes.bytes_mut(),
        }
    }
}

/// Reads packets from a virtual interface and routes them by destination IP.
pub struct DataPlane<T> {
    resource_capture: Option<Arc<crate::dataplane_resources::ResourceCapture>>,
    /// Default-disabled evidence scope; never packet acceptance authority.
    #[allow(dead_code)]
    rx_business_capture: Option<Arc<crate::business_evidence::CaptureOwner>>,
    #[allow(dead_code)]
    tun_evidence_identity: Option<crate::business_evidence::TunEvidenceIdentity>,
    tun: T,
    tx_pool: Option<p2pnet_crypto::packet_buf::BufPool>,
    #[cfg(test)]
    request_route_test_gate: Option<Arc<RequestRouteTestGate>>,
    peers: Arc<PeerManager>,
    outbound_tx: RawOutboundSink,
    inbound_rx: Option<crate::dataplane_resources::PlaintextRxReceiver>,
    local_feedback_rx: Option<tokio::sync::broadcast::Receiver<Vec<u8>>>,
    acl: Option<Arc<RwLock<AclEngine>>>,
    local_node_id: Option<String>,
    overlay_v4: Option<Ipv4Cidr>,
    subnet_policy: Option<Arc<SubnetPolicy>>,
    room_authorization: Option<Arc<crate::rooms::RoomAuthorization>>,
    local_source_addresses: std::collections::HashSet<Ipv4Addr>,
    #[cfg(target_os = "android")]
    tun_turnaround: TunTurnaroundCorrelator,
}

impl<T> DataPlane<T>
where
    T: VirtualInterface + Send + 'static,
{
    /// Construct the daemon's channel once, retaining the legacy default and
    /// its capacity. Observer-only envelopes do not gain a request binding.
    pub(crate) fn new_bidirectional_for_daemon(
        tun: T,
        peers: Arc<PeerManager>,
        track_requests: bool,
        capture: Option<Arc<crate::dataplane_resources::ResourceCapture>>,
    ) -> (
        Self,
        crate::request_carriage::RawOutboundReceiver,
        crate::dataplane_resources::PlaintextRxSink,
    ) {
        let (mut plane, receiver) = Self::new_with_request_carriage(tun, peers);
        if !track_requests && capture.is_none() {
            plane.tx_pool = Some(Default::default());
        }
        let (inbound, inbound_rx) =
            crate::dataplane_resources::PlaintextRxSink::channel_with_pool(1024, capture.clone());
        plane.inbound_rx = Some(inbound_rx);
        if let Some(capture) = capture {
            plane.outbound_tx = plane.outbound_tx.with_resource_capture(capture.clone());
            plane.resource_capture = Some(capture);
        }
        (plane, receiver.into(), inbound)
    }

    /// Install aggregate diagnostics before starting the worker. The owner
    /// does not authorize delivery and is absent from default instances.
    #[allow(dead_code)]
    pub(crate) fn with_resource_capture(
        mut self,
        capture: Arc<crate::dataplane_resources::ResourceCapture>,
    ) -> std::result::Result<Self, crate::dataplane_resources::EnableError> {
        if self.resource_capture.is_some() {
            return Err(crate::dataplane_resources::EnableError::AlreadyEnabled);
        }
        if capture.is_finished() {
            return Err(crate::dataplane_resources::EnableError::CaptureFinished);
        }
        self.outbound_tx = self
            .outbound_tx
            .clone()
            .with_resource_capture(capture.clone());
        self.resource_capture = Some(capture);
        Ok(self)
    }

    #[allow(dead_code)]
    pub(crate) fn resource_capture(
        &self,
    ) -> Option<&Arc<crate::dataplane_resources::ResourceCapture>> {
        self.resource_capture.as_ref()
    }

    /// Opt in with an explicit backend before starting the packet worker.
    /// Historical receipts never decide packet acceptance.
    #[allow(dead_code)]
    pub(crate) fn with_rx_business_capture(
        mut self,
        capture: Arc<crate::business_evidence::CaptureOwner>,
        target: crate::business_evidence::TunEvidenceIdentity,
    ) -> std::result::Result<Self, crate::business_evidence::EnableError> {
        if self.rx_business_capture.is_some() {
            return Err(crate::business_evidence::EnableError::AlreadyEnabled);
        }
        self.rx_business_capture = Some(capture);
        self.tun_evidence_identity = Some(target);
        Ok(self)
    }

    /// Create a data plane and a receiver for routed outbound packets.
    pub fn new(tun: T, peers: Arc<PeerManager>) -> (Self, mpsc::Receiver<OutboundPacket>) {
        let (outbound_tx, outbound_rx) = mpsc::channel(1024);
        (
            Self::with_outbound_sink(tun, peers, RawOutboundSink::Legacy(outbound_tx), None),
            outbound_rx,
        )
    }

    /// Create a bidirectional data plane.
    ///
    /// Returns the data plane, outbound routed-packet receiver, and an inbound
    /// packet sender used by the decrypting transport layer.
    pub fn new_bidirectional(
        tun: T,
        peers: Arc<PeerManager>,
    ) -> (
        Self,
        mpsc::Receiver<OutboundPacket>,
        mpsc::Sender<InboundPacket>,
    ) {
        let (outbound_tx, outbound_rx) = mpsc::channel(1024);
        let (inbound_tx, inbound_rx) = mpsc::channel(1024);
        (
            Self::with_outbound_sink(
                tun,
                peers,
                RawOutboundSink::Legacy(outbound_tx),
                Some(inbound_rx.into()),
            ),
            outbound_rx,
            inbound_tx,
        )
    }

    #[allow(dead_code)] // Outbound-only tracked entry is exercised by bounded controls.
    pub(crate) fn new_with_request_carriage(
        tun: T,
        peers: Arc<PeerManager>,
    ) -> (Self, mpsc::Receiver<RawRequestDelivery>) {
        let (outbound_tx, outbound_rx) = mpsc::channel(1024);
        (
            Self::with_outbound_sink(tun, peers, RawOutboundSink::Tracked(outbound_tx), None),
            outbound_rx,
        )
    }

    #[cfg(test)] // Original tracked fixture API; runtime selects one RX channel above.
    pub(crate) fn new_bidirectional_with_request_carriage(
        tun: T,
        peers: Arc<PeerManager>,
    ) -> (
        Self,
        mpsc::Receiver<RawRequestDelivery>,
        mpsc::Sender<InboundPacket>,
    ) {
        let (outbound_tx, outbound_rx) = mpsc::channel(1024);
        let (inbound_tx, inbound_rx) = mpsc::channel(1024);
        (
            Self::with_outbound_sink(
                tun,
                peers,
                RawOutboundSink::Tracked(outbound_tx),
                Some(inbound_rx.into()),
            ),
            outbound_rx,
            inbound_tx,
        )
    }

    fn with_outbound_sink(
        tun: T,
        peers: Arc<PeerManager>,
        outbound_tx: RawOutboundSink,
        inbound_rx: Option<crate::dataplane_resources::PlaintextRxReceiver>,
    ) -> Self {
        let local_feedback_rx = peers.subscribe_local_mtu_feedback();
        Self {
            resource_capture: None,
            rx_business_capture: None,
            tun_evidence_identity: None,
            tun,
            tx_pool: None,
            #[cfg(test)]
            request_route_test_gate: None,
            peers,
            outbound_tx,
            inbound_rx,
            local_feedback_rx: Some(local_feedback_rx),
            acl: None,
            local_node_id: None,
            overlay_v4: None,
            subnet_policy: None,
            room_authorization: None,
            local_source_addresses: std::collections::HashSet::new(),
            #[cfg(target_os = "android")]
            tun_turnaround: TunTurnaroundCorrelator::default(),
        }
    }

    #[cfg(test)]
    pub(crate) fn with_request_route_test_gate(mut self, gate: Arc<RequestRouteTestGate>) -> Self {
        self.request_route_test_gate = Some(gate);
        self
    }

    pub fn with_room_authorization(
        mut self,
        authorization: Arc<crate::rooms::RoomAuthorization>,
    ) -> Self {
        self.room_authorization = Some(authorization);
        self
    }

    pub fn with_local_source_addresses(
        mut self,
        addresses: impl IntoIterator<Item = Ipv4Addr>,
    ) -> Self {
        self.local_source_addresses = addresses.into_iter().collect();
        self
    }

    fn record_room_drop(
        &self,
        reason: crate::rooms::RoomDropReason,
        direction: &str,
        peer_id: &str,
        src: &str,
        dst: &str,
    ) {
        if let Some(auth) = self.room_authorization.as_ref() {
            auth.record_drop(reason, direction, peer_id, src, dst);
        }
    }

    fn room_allows(&self, peer_id: &str, peer_ip: &str, local_ip: &str) -> bool {
        let Some(auth) = self.room_authorization.as_ref() else {
            return true;
        };
        if let Some(reason) = auth.denial_reason(peer_id, peer_ip, local_ip) {
            auth.record_drop(reason, "rx", peer_id, peer_ip, local_ip);
            return false;
        }
        true
    }

    /// Attach the live ACL used for both outbound and inbound overlay traffic.
    pub fn with_acl(
        mut self,
        acl: Arc<RwLock<AclEngine>>,
        local_node_id: impl Into<String>,
    ) -> Self {
        self.acl = Some(acl);
        self.local_node_id = Some(local_node_id.into());
        self
    }

    /// Attach the overlay IPv4 CIDR used to distinguish harmless OS source-address
    /// pollution from an actual attempt to impersonate another overlay node.
    pub fn with_overlay_cidr(mut self, cidr: &str) -> Self {
        self.overlay_v4 = Ipv4Cidr::parse(cidr);
        if self.overlay_v4.is_none() {
            warn!("Invalid or unsupported overlay CIDR {cidr}; strict source validation remains enabled");
        }
        self
    }

    /// Run the packet pump until the TUN device closes or an unrecoverable error occurs.
    pub async fn run(&mut self) -> Result<()> {
        self.run_inner(None).await
    }

    /// Run the packet pump and report when its first TUN read is registered
    /// with the async runtime or completes with data. This is startup
    /// readiness for the supplied TUN worker, not proof of peer connectivity
    /// or successful business traffic.
    pub async fn run_with_tun_worker_ready(
        &mut self,
        ready: tokio::sync::oneshot::Sender<()>,
    ) -> Result<()> {
        self.run_inner(Some(ready)).await
    }

    async fn run_inner(
        &mut self,
        mut tun_worker_ready: Option<tokio::sync::oneshot::Sender<()>>,
    ) -> Result<()> {
        let mut buf = crate::dataplane_resources::FixedReadBuffer::tun(self.resource_capture());
        let resource_capture = self.resource_capture().cloned();
        let mut local_feedback_rx = self
            .local_feedback_rx
            .take()
            .expect("DataPlane::run may only be called once");
        let mut local_feedback_open = true;

        if let Some(mut inbound_rx) = self.inbound_rx.take() {
            loop {
                tokio::select! {
                    result = self.read_packet(&mut buf, &mut tun_worker_ready) => {
                        let (packet, tun_read_started, tun_read_completed, binding) = result?;
                        if !packet.is_empty() {
                            // The TUN read has completed.  Route outside the
                            // select future so a competing inbound packet
                            // cannot cancel after bytes were consumed.
                            self.route_outbound_packet_with_binding(
                                packet,
                                tun_read_started,
                                tun_read_completed,
                                binding,
                            )
                            .await?;
                        }
                    }
                    inbound = inbound_rx.recv(resource_capture.as_ref()) => {
                        let Some(packet) = inbound else {
                            warn!("Inbound data plane channel closed; continuing outbound-only");
                            break;
                        };
                        let profiler = global_dataplane_profiler();
                        let (resources, mut packet, pool) = packet.into_parts_with_pool();
                        if let Some(trace) = packet.trace.as_mut() {
                            trace.inbound_queue_dequeued = Some(std::time::Instant::now());
                            profiler.record_value(
                                trace.sampled,
                                "rx_dataplane_inbound_queue_depth",
                                inbound_rx.len() as u64,
                            );
                            if let Some(enqueued) = trace.inbound_queue_send_started {
                                let queue_wait = trace
                                    .inbound_queue_dequeued
                                    .expect("inbound dequeue timestamp was just set")
                                    .duration_since(enqueued);
                                profiler.record(
                                    trace.sampled,
                                    "rx_inbound_queue_wait_us",
                                    queue_wait,
                                );
                                // Preserve the Phase 4 diagnostic name for
                                // existing log consumers.
                                profiler.record(
                                    trace.sampled,
                                    "rx_dataplane_inbound_queue_wait_us",
                                    queue_wait,
                                );
                            }
                        }
                        self.write_inbound(crate::dataplane_resources::RxOwned::from_parts(packet, resources).with_pool(pool)).await?;
                    }
                    feedback = local_feedback_rx.recv(), if local_feedback_open => {
                        match feedback {
                            Ok(packet) => self.write_local_feedback(&packet).await?,
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(skipped)) => {
                                warn!(
                                    event = "local_mtu_feedback_lagged",
                                    skipped,
                                    "local PMTU feedback receiver dropped a bounded backlog"
                                );
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                                // Feedback closure must neither discard the
                                // inbound receiver nor leave a ready branch
                                // spinning in the outbound-only fallback.
                                local_feedback_open = false;
                            }
                        }
                    }
                }
            }
        }

        loop {
            tokio::select! {
                result = self.read_packet(&mut buf, &mut tun_worker_ready) => {
                    let (packet, tun_read_started, tun_read_completed, binding) = result?;
                    if !packet.is_empty() {
                        // Match the bidirectional loop: once read consumed a
                        // packet, feedback cannot cancel its routing awaits.
                        self.route_outbound_packet_with_binding(
                            packet,
                            tun_read_started,
                            tun_read_completed,
                            binding,
                        )
                        .await?;
                    }
                }
                feedback = local_feedback_rx.recv(), if local_feedback_open => {
                    match feedback {
                        Ok(packet) => self.write_local_feedback(&packet).await?,
                        Err(tokio::sync::broadcast::error::RecvError::Lagged(skipped)) => {
                            warn!(
                                event = "local_mtu_feedback_lagged",
                                skipped,
                                "local PMTU feedback receiver dropped a bounded backlog"
                            );
                        }
                        Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                            local_feedback_open = false;
                        }
                    }
                }
            }
        }
    }

    async fn write_local_feedback(&mut self, packet: &[u8]) -> Result<()> {
        IpPacket::new(packet).map_err(|error| {
            DaemonError::Network(format!("invalid locally generated MTU feedback: {error}"))
        })?;
        let written = self.tun.write(packet).await.map_err(|error| {
            DaemonError::Network(format!("local MTU feedback TUN write failed: {error}"))
        })?;
        if written != packet.len() {
            return Err(DaemonError::Network(format!(
                "short local MTU feedback TUN write: wrote {written} of {} bytes",
                packet.len()
            )));
        }
        debug!(
            event = "local_mtu_feedback_injected",
            bytes = packet.len(),
            "injected locally generated PMTU feedback into TUN"
        );
        Ok(())
    }

    #[cfg(test)]
    pub(crate) async fn read_and_route_once(&mut self, buf: &mut [u8]) -> Result<()> {
        let mut tun_worker_ready = None;
        let (packet, tun_read_started, tun_read_completed, binding) =
            self.read_packet(buf, &mut tun_worker_ready).await?;
        if packet.is_empty() {
            return Ok(());
        }
        self.route_outbound_packet_with_binding(
            packet,
            tun_read_started,
            tun_read_completed,
            binding,
        )
        .await
    }

    /// Read exactly one TUN packet without doing any further asynchronous
    /// work.  `run` deliberately completes this future before entering the
    /// peer-resolution/routing phase: cancelling a future after it has
    /// consumed a packet from a TUN implementation is a silent packet loss.
    async fn read_packet(
        &mut self,
        buf: &mut [u8],
        tun_worker_ready: &mut Option<tokio::sync::oneshot::Sender<()>>,
    ) -> Result<(
        TunPacket<'static>,
        std::time::Instant,
        std::time::Instant,
        Option<RequestBinding>,
    )> {
        use std::future::Future;

        let capacity = self.tun.mtu() as usize;
        let mut pooled = self
            .tx_pool
            .as_ref()
            .filter(|_| self.resource_capture.is_none() && capacity <= 4096)
            .and_then(|pool| pool.acquire(capacity.max(2048)));
        let read_space = match pooled.as_mut() {
            Some(buffer) => buffer.read_space(),
            None => &mut *buf,
        };
        let started = std::time::Instant::now();
        let n = if tun_worker_ready.is_some() {
            let mut read = std::pin::pin!(self.tun.read(read_space));
            std::future::poll_fn(|context| {
                let polled = read.as_mut().poll(context);
                let worker_entered = match &polled {
                    std::task::Poll::Pending => true,
                    std::task::Poll::Ready(Ok(bytes_read)) => *bytes_read > 0,
                    std::task::Poll::Ready(Err(_)) => false,
                };
                if worker_entered {
                    if let Some(ready) = tun_worker_ready.take() {
                        let _ = ready.send(());
                    }
                }
                polled
            })
            .await
        } else {
            self.tun.read(read_space).await
        }
        .map_err(|e| DaemonError::Network(format!("TUN read failed: {e}")))?;

        // Take this exact completed read before any resolve/ACL/route await.
        let context = if n == 0 {
            None
        } else {
            self.tun.take_last_read_context()
        };
        let completed = std::time::Instant::now();
        let binding = if self.outbound_tx.is_tracked() {
            RequestBinding::from_read_context(context, &read_space[..n], &self.peers, completed)
        } else {
            None
        };
        let packet = match pooled {
            Some(mut pool) if binding.is_none() => {
                debug_assert!(n <= capacity.max(2048));
                let _ = pool.set_read_len(n);
                TunPacket::Pooled(pool)
            }
            Some(mut pool) => {
                let _ = pool.set_read_len(n);
                TunPacket::Owned(std::borrow::Cow::Owned(pool.into_vec()))
            }
            None => {
                let packet = buf[..n].to_vec();
                if let Some(capture) = self.resource_capture() {
                    let _ = capture.observe_vec(
                        crate::dataplane_resources::VecSite::TxTunReadCopy,
                        crate::dataplane_resources::VecOperation::SliceCopy,
                        Some(packet.len()),
                        &packet,
                    );
                }
                TunPacket::Owned(std::borrow::Cow::Owned(packet))
            }
        };
        Ok((packet, started, completed, binding))
    }

    /// Route a packet that has already been removed from the TUN read queue.
    /// This method may await peer state and ACL locks, but it is never placed
    /// directly in the `select!` that owns the TUN read operation.
    #[cfg(test)]
    async fn route_outbound_packet(
        &mut self,
        packet: &[u8],
        tun_read_started: std::time::Instant,
        tun_read_completed: std::time::Instant,
    ) -> Result<()> {
        self.route_outbound_packet_with_binding(
            TunPacket::Borrowed(packet),
            tun_read_started,
            tun_read_completed,
            None,
        )
        .await
    }

    async fn route_outbound_packet_with_binding(
        &mut self,
        packet: TunPacket<'_>,
        tun_read_started: std::time::Instant,
        tun_read_completed: std::time::Instant,
        mut binding: Option<RequestBinding>,
    ) -> Result<()> {
        let profiler = global_dataplane_profiler();
        let sampled = profiler.sample_next_packet();
        #[cfg(target_os = "android")]
        if let Some(turnaround) = self
            .tun_turnaround
            .observe_reply(&packet, tun_read_completed)
        {
            profiler.record(true, "android_tun_kernel_turnaround_us", turnaround);
        }
        // The read future can legitimately wait for the next packet. Keep that
        // idle wait diagnostic-only; TX latency starts at the completed packet.
        profiler.record(
            sampled,
            "tun_read_idle_wait_us",
            tun_read_completed.duration_since(tun_read_started),
        );
        let parsed = match IpPacket::new(&packet) {
            Ok(parsed) => parsed,
            Err(err) => {
                warn!("Dropping invalid IP packet from TUN: {err}");
                return Ok(());
            }
        };

        let total_len = parsed.total_len().min(packet.len());
        let protocol = parsed.protocol();
        let dst_ip = parsed.dst_addr_string();
        let src_ip = parsed.src_addr_string();

        // Test-only boundary observation; resolve itself uses a watch snapshot.
        #[cfg(test)]
        if let Some(gate) = self.request_route_test_gate.take() {
            gate.reached.notify_one();
            gate.release.notified().await;
        }
        let Some((peer_id, subnet_permit, next_hop)) =
            self.resolve_outbound(&src_ip, &dst_ip).await
        else {
            trace!("Dropping packet for unknown virtual IP {dst_ip} ({protocol})");
            self.record_room_drop(
                crate::rooms::RoomDropReason::UnknownVirtualIp,
                "tx",
                "",
                &src_ip,
                &dst_ip,
            );
            return Ok(());
        };

        let mut routed_packet = if src_ip == self.tun.address() || subnet_permit.is_some() {
            if let Some(capture) = self.resource_capture() {
                let routed = packet[..total_len].to_vec();
                let _ = capture.observe_vec(
                    crate::dataplane_resources::VecSite::TxRoutedPacketCopy,
                    crate::dataplane_resources::VecOperation::SliceCopy,
                    Some(routed.len()),
                    &routed,
                );
                TunPacket::Owned(std::borrow::Cow::Owned(routed))
            } else {
                packet.into_owned(total_len)
            }
        } else {
            match self.normalize_outbound_source(&packet[..total_len], &src_ip, &dst_ip, protocol) {
                Some(normalized) => TunPacket::Owned(std::borrow::Cow::Owned(normalized)),
                None => return Ok(()),
            }
        };

        let parsed = match IpPacket::new(&routed_packet) {
            Ok(parsed) => parsed,
            Err(err) => {
                warn!("Dropping normalized outbound packet that no longer parses: {err}");
                return Ok(());
            }
        };

        let normalized_src_ip = parsed.src_addr_string();
        let original_room = binding.as_ref().and_then(|binding| {
            if let Some(kernel) = binding.token().kernel() {
                kernel.original_room_for_route(
                    self.room_authorization.as_ref(),
                    &peer_id,
                    &dst_ip,
                    &normalized_src_ip,
                )
            } else {
                binding.token().echo().map(|echo| {
                    echo.original_room_permit_for_route(
                        self.room_authorization.as_ref(),
                        &peer_id,
                        &dst_ip,
                        &normalized_src_ip,
                    )
                })
            }
        });
        let room_authorization = if subnet_permit.is_some() {
            subnet_permit
        } else if let Some(original) = original_room {
            match original {
                Ok(permit) => permit,
                Err(_) => {
                    self.record_room_drop(
                        crate::rooms::RoomDropReason::AuthorizationChanged,
                        "tx",
                        &peer_id,
                        &normalized_src_ip,
                        &dst_ip,
                    );
                    return Ok(());
                }
            }
        } else {
            match self
                .room_authorization
                .as_ref()
                .filter(|auth| auth.enabled())
            {
                Some(auth) => match auth.send_permit(&peer_id, &dst_ip, &normalized_src_ip) {
                    Some(permit) => Some(permit),
                    None => {
                        let reason = auth
                            .denial_reason(&peer_id, &dst_ip, &normalized_src_ip)
                            .unwrap_or(crate::rooms::RoomDropReason::AuthorizationChanged);
                        auth.record_drop(reason, "tx", &peer_id, &normalized_src_ip, &dst_ip);
                        return Ok(());
                    }
                },
                None => None,
            }
        };

        if !self
            .acl_allows(
                self.local_node_id.as_deref().unwrap_or("local"),
                &peer_id,
                &parsed,
            )
            .await
        {
            warn!("ACL denied outbound {protocol} packet to peer {peer_id}");
            self.record_room_drop(
                crate::rooms::RoomDropReason::AclDenied,
                "tx",
                &peer_id,
                &normalized_src_ip,
                &dst_ip,
            );
            return Ok(());
        }

        if self.peers.transport_config().enable_mss_clamping
            && p2pnet_tun::packet::is_tcp_syn(&routed_packet)
        {
            let mtu = self.peers.inner_mtu_for_syn(&peer_id).await;
            if p2pnet_tun::packet::clamp_tcp_mss(routed_packet.bytes_mut(), mtu) {
                self.peers.count_mss_clamp();
            }
        }

        let route_ready = std::time::Instant::now();
        profiler.record(
            sampled,
            "tx_tun_to_route_ready_us",
            route_ready.duration_since(tun_read_completed),
        );
        if room_authorization
            .as_ref()
            .is_some_and(|permit| !permit.is_valid())
        {
            self.record_room_drop(
                crate::rooms::RoomDropReason::AuthorizationChanged,
                "tx",
                &peer_id,
                &normalized_src_ip,
                &dst_ip,
            );
            return Ok(());
        }
        let (packet, pool) = match routed_packet {
            TunPacket::Pooled(buffer) => (Vec::new(), Some(buffer)),
            TunPacket::Owned(packet) => (packet.into_owned(), None),
            #[cfg(test)]
            TunPacket::Borrowed(_) => unreachable!("routed packet must own its bytes"),
        };
        let mut routed = OutboundPacket {
            room_authorization,
            peer_id: peer_id.clone(),
            dst_ip: next_hop.unwrap_or_else(|| dst_ip.clone()),
            packet,
            trace: Some(DataplaneTxTrace {
                sampled,
                tun_read_started,
                tun_read_completed,
                route_ready: Some(route_ready),
                dataplane_queue_send_started: None,
                transport_queue_dequeued: None,
                transport_queue_send_started: None,
                network_queue_dequeued: None,
            }),
        };

        if let Some(binding) = binding.as_mut() {
            binding.recheck_routed(&routed, &self.peers, route_ready);
        }
        let queue_started = std::time::Instant::now();
        if let Some(trace) = routed.trace.as_mut() {
            trace.dataplane_queue_send_started = Some(queue_started);
        }
        profiler.record_value(
            sampled,
            "tx_outbound_queue_depth",
            self.outbound_tx
                .max_capacity()
                .saturating_sub(self.outbound_tx.capacity()) as u64,
        );
        // The routed Vec remains this future's local owner while reserve
        // waits. This observation ends before synchronous channel handoff;
        // it does not cover queued packets or change admission/deadlines.
        let mut delivery = match pool {
            Some(buffer) => RawRequestDelivery::pooled(routed, buffer),
            None => RawRequestDelivery::routed(routed, binding),
        }
        .mark_tun_read();
        delivery.observe_resources(
            self.resource_capture(),
            crate::dataplane_resources::ResidencyStage::ChannelReserve,
        );
        let admission_wait_lease = crate::dataplane_resources::OwnedBufferLease::observe(
            self.resource_capture(),
            crate::dataplane_resources::BufferStage::DataplaneAdmissionWait,
            &delivery.packet,
        );
        let slot = self
            .outbound_tx
            .reserve()
            .await
            .map_err(|_| DaemonError::Network("outbound packet channel closed".to_string()))?;
        if delivery
            .room_authorization
            .as_ref()
            .is_some_and(|permit| !permit.is_valid())
        {
            self.record_room_drop(
                crate::rooms::RoomDropReason::AuthorizationChanged,
                "tx",
                &peer_id,
                &normalized_src_ip,
                &dst_ip,
            );
            return Ok(());
        }
        drop(admission_wait_lease);
        slot.send(delivery)
            .map_err(|_| DaemonError::Network("tracked outbound sink mismatch".to_string()))?;
        if let Some(auth) = self.room_authorization.as_ref() {
            auth.record_packet(&peer_id, false);
        }
        let queue_wait = queue_started.elapsed();
        profiler.record(sampled, "tx_outbound_queue_wait_us", queue_wait);
        // Preserve the Phase 4 name for existing log consumers while the new
        // name makes the measured boundary explicit.
        profiler.record(sampled, "udp_send_queue_us", queue_wait);
        profiler.record(
            sampled,
            "tx_route_to_queue_send_us",
            queue_started.duration_since(tun_read_completed),
        );
        profiler.record(
            sampled,
            "tun_read_to_route_us",
            queue_started.duration_since(tun_read_completed),
        );
        if queue_wait >= DATAPLANE_STALL_THRESHOLD {
            tracing::debug!(
                event = "dataplane_stall",
                peer_id = %peer_id,
                active_path = if self.peers.is_direct_sync(&peer_id) { "direct" } else { "relay_or_unknown" },
                tun_to_send_us = queue_started
                    .duration_since(tun_read_started)
                    .as_micros() as u64,
                receive_to_tun_us = 0u64,
                candidate_gather_active = profiler.candidate_gather_active(),
                network_generation = self.peers.current_network_generation_sync(),
                queue_wait_us = queue_wait.as_micros() as u64,
                "outbound dataplane packet waited beyond the diagnostic stall threshold"
            );
        }
        self.peers.record_sent(&peer_id, total_len as u64).await;

        debug!("Routed {total_len} byte {protocol} packet to {peer_id} ({dst_ip})");
        Ok(())
    }

    async fn write_inbound(
        &mut self,
        packet: impl Into<crate::dataplane_resources::RxOwned<InboundPacket>>,
    ) -> Result<()> {
        use crate::dataplane_resources::{VecOperation, VecSite};

        let mut owned = packet.into();
        owned.align(
            self.resource_capture(),
            crate::dataplane_resources::ResidencyStage::RxPlaintextActive,
            true,
        );
        let (_plaintext_resources, mut packet, pool) = owned.into_parts_with_pool();
        let bytes = pool
            .as_ref()
            .map_or(packet.packet.as_slice(), |buffer| buffer.bytes());
        let trace = packet.trace.clone();
        let validation_started = std::time::Instant::now();
        let parsed = match IpPacket::new(bytes) {
            Ok(parsed) => parsed,
            Err(err) => {
                warn!(
                    "Dropping invalid inbound IP packet from peer {}: {err}",
                    packet.peer_id
                );
                return Ok(());
            }
        };

        let protocol = parsed.protocol();
        let total_len = parsed.total_len().min(bytes.len());
        let src_ip = parsed.src_addr_string();
        let dst_ip = parsed.dst_addr_string();
        let mut inbound_packet = if let Some(mut buffer) = pool {
            let _ = buffer.trim(0, buffer.len() - total_len);
            crate::dataplane_resources::RxOwned::from(Vec::new()).with_pool(Some(buffer))
        } else if let Some(capture) = self.resource_capture() {
            let bytes = packet.packet[..total_len].to_vec();
            capture.observe_vec(
                VecSite::RxTunPacketCopy,
                VecOperation::SliceCopy,
                Some(bytes.len()),
                &bytes,
            );
            crate::dataplane_resources::RxOwned::observe(
                bytes,
                Some(capture),
                crate::dataplane_resources::ResidencyStage::RxTunPacket,
            )
        } else {
            packet.packet.truncate(total_len);
            crate::dataplane_resources::RxOwned::from(std::mem::take(&mut packet.packet))
        };

        let Some(peer) = self.peers.packet_peer_address(&packet.peer_id).await else {
            warn!(
                "Dropping inbound packet from unknown peer {}",
                packet.peer_id
            );
            return Ok(());
        };
        if !self.room_allows(&packet.peer_id, &src_ip, &dst_ip) {
            return Ok(());
        }
        let subnet_permit = match self.classify_subnet_inbound(&src_ip, &dst_ip, &packet, &peer) {
            SubnetInbound::Overlay => None,
            SubnetInbound::Routed(permit) => Some(permit),
            SubnetInbound::Deny => return Ok(()),
        };
        if subnet_permit.is_none() && dst_ip != self.tun.address() {
            self.record_room_drop(
                crate::rooms::RoomDropReason::UnexpectedDestination,
                "rx",
                &packet.peer_id,
                &src_ip,
                &dst_ip,
            );
            warn!(
                "Dropping inbound packet from peer {} for unexpected destination {}; local TUN address is {}",
                packet.peer_id,
                dst_ip,
                self.tun.address()
            );
            return Ok(());
        }

        let source_was_normalized = src_ip != peer.virtual_ip && subnet_permit.is_none();
        if source_was_normalized {
            match self.normalize_inbound_source(
                inbound_packet.bytes(),
                &packet.peer_id,
                &src_ip,
                &peer.virtual_ip,
                &dst_ip,
                protocol,
            ) {
                Some(normalized) => {
                    inbound_packet = crate::dataplane_resources::RxOwned::observe(
                        normalized,
                        self.resource_capture(),
                        crate::dataplane_resources::ResidencyStage::RxTunNormalized,
                    )
                }
                None => return Ok(()),
            }
        }
        if self.peers.transport_config().enable_mss_clamping
            && p2pnet_tun::packet::is_tcp_syn(inbound_packet.bytes())
        {
            let mtu = self.peers.inner_mtu_for_syn(&packet.peer_id).await;
            if p2pnet_tun::packet::clamp_tcp_mss(inbound_packet.bytes_mut(), mtu) {
                self.peers.count_mss_clamp();
            }
        }

        let parsed = match IpPacket::new(inbound_packet.bytes()) {
            Ok(parsed) => parsed,
            Err(err) => {
                warn!(
                    "Dropping normalized inbound packet from peer {} that no longer parses: {err}",
                    packet.peer_id
                );
                return Ok(());
            }
        };

        if !self
            .acl_allows(
                &packet.peer_id,
                self.local_node_id.as_deref().unwrap_or("local"),
                &parsed,
            )
            .await
        {
            self.record_room_drop(
                crate::rooms::RoomDropReason::AclDenied,
                "rx",
                &packet.peer_id,
                &src_ip,
                &dst_ip,
            );
            warn!(
                "ACL denied inbound {protocol} packet from peer {}",
                packet.peer_id
            );
            return Ok(());
        }

        if !self.room_allows(&packet.peer_id, &src_ip, &dst_ip) {
            return Ok(());
        }
        let tun_write_started = std::time::Instant::now();
        if let Some(trace) = trace.as_ref() {
            global_dataplane_profiler().record(
                trace.sampled,
                "rx_dataplane_validation_us",
                tun_write_started.duration_since(validation_started),
            );
        }
        // Bind the original auth carrier and this actual TUN target before
        // write awaits. Current session/path/runtime is never substituted.
        let tun_evidence = self.rx_business_capture.as_ref().map(|capture| {
            (
                capture.clone(),
                packet
                    .authenticated_ingress
                    .as_deref()
                    .and_then(PacketIngressEvidence::legacy)
                    .cloned(),
                self.tun_evidence_identity,
                if source_was_normalized {
                    peer.virtual_ip.parse::<Ipv4Addr>().ok()
                } else {
                    None
                },
            )
        });
        let kernel_write = packet
            .authenticated_ingress
            .as_deref()
            .and_then(PacketIngressEvidence::kernel)
            .and_then(|original| original.write_context(&self.peers, inbound_packet.bytes()));
        let written = if let Some(permit) = &subnet_permit {
            let Some(count) = self
                .write_subnet_checked(inbound_packet.bytes(), permit)
                .await?
            else {
                return Ok(());
            };
            count
        } else {
            match kernel_write {
                Some(context) => {
                    self.tun
                        .write_with_context(inbound_packet.bytes(), context)
                        .await
                }
                None => self.tun.write(inbound_packet.bytes()).await,
            }
            .map_err(|e| DaemonError::Network(format!("TUN write failed: {e}")))?
        };
        let tun_write_completed = std::time::Instant::now();

        if written != inbound_packet.bytes().len() {
            return Err(DaemonError::Network(format!(
                "short TUN write for inbound packet from peer {}: wrote {} of {} bytes",
                packet.peer_id,
                written,
                inbound_packet.bytes().len()
            )));
        }

        if let Some((capture, authenticated, target, allowed_source)) = tun_evidence {
            match (authenticated.as_deref(), target) {
                (Some(authenticated), Some(target)) if written != 0 => {
                    capture.capture_tun_full(
                        authenticated,
                        target,
                        inbound_packet.bytes(),
                        written,
                        allowed_source,
                        tun_write_completed,
                    );
                }
                _ => {
                    capture.note_gap(crate::business_evidence::EvidenceGap::IdentityMissing);
                }
            }
        }

        #[cfg(target_os = "android")]
        if let Some(trace) = trace.as_ref() {
            self.tun_turnaround.record_request(
                inbound_packet.bytes(),
                tun_write_completed,
                trace.sampled,
            );
        }

        if let Some(trace) = trace {
            let profiler = global_dataplane_profiler();
            let rx_start = trace.udp_received.unwrap_or(trace.transport_dequeued);
            let receive_to_tun = tun_write_completed.duration_since(rx_start);
            let tun_write = tun_write_completed.duration_since(tun_write_started);
            profiler.record(trace.sampled, "rx_tun_write_us", tun_write);
            profiler.record(
                trace.sampled,
                "rx_decrypt_queue_to_tun_us",
                tun_write_completed.duration_since(trace.transport_dequeued),
            );
            profiler.record(
                trace.sampled,
                "rx_decrypt_to_tun_write_us",
                tun_write_started.duration_since(trace.decrypt_completed),
            );
            profiler.record(
                trace.sampled,
                "decrypt_to_tun_write_us",
                tun_write_started.duration_since(trace.decrypt_completed),
            );
            profiler.record(trace.sampled, "total_userspace_rx_us", receive_to_tun);
            profiler.record(
                trace.sampled,
                if trace.udp_received.is_some() {
                    "rx_udp_total_userspace_us"
                } else {
                    "rx_relay_total_userspace_us"
                },
                receive_to_tun,
            );
            profiler.record_tail_event(
                "rx",
                &packet.peer_id,
                "inbound",
                receive_to_tun,
                DataplaneTailMetrics {
                    queue_wait_us: trace
                        .inbound_queue_send_started
                        .zip(trace.inbound_queue_dequeued)
                        .map(|(start, end)| end.duration_since(start).as_micros() as u64)
                        .unwrap_or_default(),
                    crypto_us: trace
                        .decrypt_completed
                        .duration_since(trace.decrypt_started)
                        .as_micros() as u64,
                    tun_write_us: tun_write.as_micros() as u64,
                    ..DataplaneTailMetrics::default()
                },
                profiler.candidate_gather_active(),
                self.peers.current_network_generation_sync(),
            );
            if receive_to_tun >= DATAPLANE_STALL_THRESHOLD {
                tracing::debug!(
                    event = "dataplane_stall",
                    peer_id = %packet.peer_id,
                    active_path = if self.peers.is_direct_sync(&packet.peer_id) { "direct" } else { "relay_or_unknown" },
                    tun_to_send_us = 0u64,
                    receive_to_tun_us = receive_to_tun.as_micros() as u64,
                    candidate_gather_active = profiler.candidate_gather_active(),
                    network_generation = self.peers.current_network_generation_sync(),
                    "inbound dataplane packet exceeded the diagnostic stall threshold"
                );
            }
        }

        if let Some(auth) = self.room_authorization.as_ref() {
            auth.record_packet(&packet.peer_id, true);
        }
        self.peers
            .record_received(&packet.peer_id, inbound_packet.bytes().len() as u64)
            .await;

        debug!(
            "Wrote {} byte {protocol} packet from peer {} to TUN ({} -> {dst_ip})",
            inbound_packet.bytes().len(),
            packet.peer_id,
            IpPacket::new(inbound_packet.bytes())
                .map(|packet| packet.src_addr_string())
                .unwrap_or(src_ip)
        );
        Ok(())
    }

    async fn acl_allows(&self, src_node: &str, dst_node: &str, packet: &IpPacket<'_>) -> bool {
        let Some(acl) = self.acl.as_ref() else {
            return true;
        };
        let protocol = packet.protocol().to_string().to_ascii_lowercase();
        let port = match protocol.as_str() {
            "tcp" | "udp" if packet.payload().len() >= 4 => {
                u16::from_be_bytes([packet.payload()[2], packet.payload()[3]])
            }
            _ => 0,
        };
        acl.read().await.check(src_node, dst_node, &protocol, port)
    }

    fn normalize_outbound_source(
        &self,
        packet: &[u8],
        src_ip: &str,
        dst_ip: &str,
        protocol: impl std::fmt::Display,
    ) -> Option<Vec<u8>> {
        let local_ip = self.tun.address();
        if self
            .room_authorization
            .as_ref()
            .is_some_and(|auth| auth.enabled())
        {
            let address = src_ip.parse::<Ipv4Addr>().ok();
            let overlay_source = address.is_some_and(|ip| {
                let octets = ip.octets();
                (octets[0] == 10 && matches!(octets[1], 20 | 21))
                    || self.overlay_v4.is_some_and(|cidr| cidr.contains(ip))
            });
            let reason = if overlay_source {
                Some(crate::rooms::RoomDropReason::OverlaySourceRejected)
            } else if address.is_none_or(|ip| !self.local_source_addresses.contains(&ip)) {
                Some(crate::rooms::RoomDropReason::SourceNotLocal)
            } else {
                None
            };
            if let Some(reason) = reason {
                self.record_room_drop(reason, "tx", "", src_ip, dst_ip);
                return None;
            }
        }
        match normalize_overlay_source(packet, src_ip, local_ip, self.overlay_v4) {
            SourceNormalization::Normalized(normalized) => {
                if let Some(capture) = self.resource_capture() {
                    let _ = capture.observe_vec(
                        crate::dataplane_resources::VecSite::TxNormalizedPacketCopy,
                        crate::dataplane_resources::VecOperation::SliceCopy,
                        Some(normalized.len()),
                        &normalized,
                    );
                }
                debug!(
                    "Normalized outbound {protocol} source IP {src_ip} -> {local_ip} for {dst_ip}"
                );
                Some(normalized)
            }
            SourceNormalization::BlockedOverlaySpoof => {
                warn!(
                    "Dropping outbound {protocol} packet with overlay-spoofed source IP {src_ip}; local TUN address is {local_ip}, destination is {dst_ip}"
                );
                None
            }
            SourceNormalization::Unsupported => {
                self.record_room_drop(
                    crate::rooms::RoomDropReason::SourceNormalizationFailed,
                    "tx",
                    "",
                    src_ip,
                    dst_ip,
                );
                warn!(
                    "Dropping outbound {protocol} packet with unexpected source IP {src_ip}; local TUN address is {local_ip}"
                );
                None
            }
        }
    }

    fn normalize_inbound_source(
        &self,
        packet: &[u8],
        peer_id: &str,
        src_ip: &str,
        peer_virtual_ip: &str,
        dst_ip: &str,
        protocol: impl std::fmt::Display,
    ) -> Option<Vec<u8>> {
        match normalize_overlay_source(packet, src_ip, peer_virtual_ip, self.overlay_v4) {
            SourceNormalization::Normalized(normalized) => {
                if let Some(capture) = self.resource_capture() {
                    let _ = capture.observe_vec(
                        crate::dataplane_resources::VecSite::RxNormalizedPacketCopy,
                        crate::dataplane_resources::VecOperation::SliceCopy,
                        Some(normalized.len()),
                        &normalized,
                    );
                }
                debug!(
                    "Normalized inbound {protocol} source IP {src_ip} -> {peer_virtual_ip} for peer {peer_id} ({dst_ip})"
                );
                Some(normalized)
            }
            SourceNormalization::BlockedOverlaySpoof => {
                warn!(
                    "Dropping inbound {protocol} packet from peer {peer_id} with overlay-spoofed source IP {src_ip}; expected {peer_virtual_ip}"
                );
                None
            }
            SourceNormalization::Unsupported => {
                warn!(
                    "Dropping inbound {protocol} packet from peer {peer_id} with spoofed source IP {src_ip}; expected {peer_virtual_ip}"
                );
                None
            }
        }
    }
}
