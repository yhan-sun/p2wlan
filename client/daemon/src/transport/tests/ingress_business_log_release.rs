// The production inbound worker decrypts a real handshake peer's packet.
// Synthetic ingress envelopes grant no original read, Full or native credit.
use tracing::instrument::WithSubscriber;

struct BusinessLogProbe {
    // Retain the exact original gate so callback reentry cannot create a
    // replacement mutex after its registry's weak entry expires.
    gate: Arc<crate::transport::emit_gate::EmitGate>,
    observations: Arc<std::sync::Mutex<Vec<(String, bool)>>>,
}

impl<S: tracing::Subscriber> tracing_subscriber::Layer<S> for BusinessLogProbe {
    fn on_event(&self, event: &tracing::Event<'_>, _: tracing_subscriber::layer::Context<'_, S>) {
        #[derive(Default)]
        struct Name(String);
        impl tracing::field::Visit for Name {
            fn record_str(&mut self, field: &tracing::field::Field, value: &str) {
                if field.name() == "event" {
                    self.0 = value.to_owned();
                }
            }
            fn record_debug(&mut self, _: &tracing::field::Field, _: &dyn std::fmt::Debug) {}
        }
        let mut name = Name::default();
        event.record(&mut name);
        if matches!(
            name.0.as_str(),
            "business_ingress_observed" | "first_real_business_ingress"
        ) {
            let released = self.gate.clone().try_lock_owned().is_ok();
            self.observations.lock().unwrap().push((name.0, released));
        }
    }
}

async fn actual_ingress(relay_ingress: bool) {
    let (mut remote, local) = establish_sessions();
    let (transport, _outbound_rx) = WireGuardTransport::new();
    transport.add_session("peer-a", local).await;
    let original_gate = transport.outbound_emit_lock("peer-a").await;
    let mut config = Config::generate_default("https://ctrl.test", "net1").unwrap();
    if relay_ingress {
        config.relay.path_policy = crate::config::PathPolicy::RelayOnly;
    }
    let peers = Arc::new(PeerManager::new(config));
    peers
        .add_peer(&PeerInfo {
            node_id: "peer-a".into(),
            virtual_ip: "10.20.0.1".into(),
            endpoint: "198.51.100.10:51820".into(),
            online: true,
            ..PeerInfo::default()
        })
        .await;
    let relay_endpoint = "tls://relay.test:443";
    let relay =
        crate::relay::RelayTransport::connect_for_test("test", relay_endpoint, peers.clone());
    let relay_id = relay.connection_id();
    peers
        .mark_relay_transport_ready_with_transport("peer-a", relay_endpoint, 0, Some(relay_id))
        .await;
    assert!(
        peers
            .confirm_relay_peer_with_transport("peer-a", relay_endpoint, 0, Some(relay_id))
            .await
    );
    let timeline = crate::connection_timeline::ConnectionTimeline::new("node-a", 1);
    peers.set_timeline(timeline.clone());
    let evidence = InboundEvidenceFeed {
        relay_transport: Arc::new(RwLock::new(Some(relay))),
        timeline: Some(timeline.clone()),
        overlay_ingress_tx: None,
    };
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap();
    udp.set_inbound_publication_owner(1);
    let local_endpoint = udp.local_addr().unwrap();
    let (_updates_tx, udp_updates) = watch::channel(Some(udp));
    let observations = Arc::new(std::sync::Mutex::new(Vec::new()));
    let subscriber = tracing_subscriber::registry().with(BusinessLogProbe {
        gate: original_gate.clone(),
        observations: observations.clone(),
    });
    let payload = [0x42; 1300];
    let packet = Ipv4Packet::build_icmp_echo_request(
        Ipv4Addr::new(10, 20, 0, 1),
        Ipv4Addr::new(10, 20, 0, 2),
        7,
        1,
        &payload,
    );
    let detail_calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let first_wire = remote.encrypt_to_bytes(&packet).unwrap();
    let first_counter = wire_counter(&first_wire).unwrap();
    let first_fp = wire_fingerprint(&packet);
    let (encrypted_tx, encrypted_rx) = mpsc::channel(1);
    let (inbound_tx, mut inbound_rx) = mpsc::channel(1);
    let worker = tokio::spawn({
        let transport = transport.clone();
        let peers = peers.clone();
        crate::transport::inbound::FIRST_BUSINESS_DETAIL_CALLS
            .scope(detail_calls.clone(), async move {
                transport
                    .run_inbound_with_peers_live_udp_and_relay(
                        encrypted_rx,
                        inbound_tx,
                        Some(peers),
                        udp_updates,
                        Some(evidence),
                    )
                    .await
            })
            .with_subscriber(subscriber)
    });
    let mut first_wire = Some(first_wire);
    for sequence in 0..8 {
        let expected = Ipv4Packet::build_icmp_echo_request(
            Ipv4Addr::new(10, 20, 0, 1),
            Ipv4Addr::new(10, 20, 0, 2),
            7,
            1 + sequence,
            &payload,
        );
        let wire_bytes = first_wire
            .take()
            .unwrap_or_else(|| remote.encrypt_to_bytes(&expected).unwrap());
        encrypted_tx
            .send(ReceivedEncryptedPacket {
                physical_ingress: None,
                original_relay_read: None,
                original_udp_read: None,
                source: (!relay_ingress).then(|| "198.51.100.10:51820".parse().unwrap()),
                local_endpoint: (!relay_ingress).then_some(local_endpoint),
                relay_endpoint: relay_ingress.then(|| relay_endpoint.to_string()),
                relay_connection_id: relay_ingress.then_some(relay_id),
                relay_peer_id: relay_ingress.then(|| "peer-a".into()),
                socket_index: (!relay_ingress).then_some(0),
                direct_socket: None,
                udp_transport_owner: (!relay_ingress).then_some(1),
                network_generation: Some(0),
                profile_sampled: false,
                udp_received: None,
                transport_queue_send_started: None,
                wire_bytes,
            })
            .await
            .unwrap();
        let inbound = timeout(Duration::from_secs(2), inbound_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(inbound.packet, expected);
    }
    drop(encrypted_tx);
    worker.await.unwrap().unwrap(); // Join the real worker before any expected preimage failure.
    assert_eq!(
        detail_calls.load(std::sync::atomic::Ordering::Relaxed),
        1,
        "repeated real business packets must not rescan payloads for already-published milestones"
    );
    let connection = peers.get_connection("peer-a").await.unwrap();
    let path = if relay_ingress { "relay" } else { "direct" };
    if relay_ingress {
        assert_eq!(connection.first_usable_path, Some(NetworkPath::Relay));
        assert_eq!(connection.first_usable_generation, Some(0));
    } else {
        assert_eq!(
            connection.first_usable_path, None,
            "DirectFirst gate is still authoritative"
        );
    }
    let events = timeline.snapshot().events;
    assert!(events.iter().any(|e| e.event == "business_ingress_observed"
        && e.path.as_deref() == Some(path)
        && e.reason_code.as_deref()
            == Some(if relay_ingress {
                "first_usable_recorded"
            } else {
                "first_usable_not_recorded"
            })));
    let details: Vec<_> = events
        .iter()
        .filter(|event| {
            matches!(
                event.event.as_str(),
                "business_ingress_observed" | "first_real_business_ingress"
            )
        })
        .collect();
    assert_eq!(details.len(), 2);
    let path_id = if relay_ingress {
        format!("relay:{relay_endpoint}")
    } else {
        "direct".to_owned()
    };
    let link_id = if relay_ingress {
        relay_id.to_string()
    } else {
        "none".to_owned()
    };
    let label = if relay_ingress {
        relay_endpoint
    } else {
        "none"
    };
    let proto = Ipv4Packet::new(&packet).unwrap().protocol();
    let original = format!("peer=peer-a generation=0 path_id={path_id} relay_id={label} relay_connection_id={link_id} counter={first_counter} bytes={} protocol={proto} src=10.20.0.1 dst=10.20.0.2 overlay_fp={first_fp:016x} usable_recorded={relay_ingress}", packet.len());
    for event in details {
        assert_eq!(event.detail.as_deref(), Some(original.as_str()));
    }
    let rows = observations.lock().unwrap();
    assert_eq!(
        rows.len(),
        2,
        "both original business milestones remain visible: {rows:?}"
    );
    assert!(
        rows.iter().all(|(_, released)| *released),
        "business logger still owns the exact emit mutex: {rows:?}"
    );
}

#[tokio::test]
async fn relay_business_logs_release_emit_after_canonical_first_usable() {
    actual_ingress(true).await;
}

#[tokio::test]
async fn gated_direct_business_logs_release_emit_without_first_usable_credit() {
    actual_ingress(false).await;
}
