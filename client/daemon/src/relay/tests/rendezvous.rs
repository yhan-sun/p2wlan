async fn wait_for_rendezvous(transport: &RelayTransport, count: usize) {
    timeout(Duration::from_secs(2), async {
        loop {
            let ready = transport
                .rendezvous
                .as_ref()
                .is_some_and(|pool| pool.routes.lock().unwrap().clients.len() >= count);
            if ready {
                return;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .expect("auxiliary registrations must become ready");
}

async fn receive_rendezvous_data(rx: &mut mpsc::Receiver<RelayMessage>) -> Vec<u8> {
    timeout(Duration::from_secs(2), async {
        loop {
            match rx.recv().await {
                Some(RelayMessage::Data { data, .. }) => return data,
                Some(RelayMessage::Pong { .. }) => {}
                message => panic!("unexpected rendezvous message: {message:?}"),
            }
        }
    })
    .await
    .expect("peer ciphertext must arrive")
}

#[tokio::test]
async fn rendezvous_common_hub_carries_encrypted_round_trip_and_survives_handoff() {
    use p2pnet_crypto::NodeIdentity;
    use p2pnet_wireguard::{HandshakeInitiator, HandshakeResponder, TransportSession};

    let one = RelayServer::start_random().await.unwrap();
    let two = RelayServer::start_random().await.unwrap();
    let common = RelayServer::start_random().await.unwrap();
    let common_endpoint = format!("tcp://{}", common.addr);
    let specs_a = [
        RelayCandidateConfig::legacy(format!("one@tcp://{}", one.addr)),
        RelayCandidateConfig::legacy(format!("common@{common_endpoint}")),
    ];
    let specs_b = [
        RelayCandidateConfig::legacy(format!("two@tcp://{}", two.addr)),
        specs_a[1].clone(),
    ];
    let a = select_relay(
        &specs_a,
        &["one".into()],
        Duration::from_secs(1),
        "a",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    let b = select_relay(
        &specs_b,
        &["two".into()],
        Duration::from_secs(1),
        "b",
        peer_manager(),
        None,
        None,
        true,
        None,
    )
    .await;
    let ta = a.transport.unwrap();
    let tb = b.transport.unwrap();
    let mut ra = a.relay_rx.unwrap();
    let mut rb = b.relay_rx.unwrap();
    assert_ne!(ta.endpoint(), tb.endpoint());
    wait_for_rendezvous(&ta, 2).await;
    wait_for_rendezvous(&tb, 2).await;

    let identity_a = NodeIdentity::generate();
    let identity_b = NodeIdentity::generate();
    let mut initiator = HandshakeInitiator::new(identity_a, identity_b.public_key(), None);
    let mut responder = HandshakeResponder::new(identity_b, None);
    let init = initiator.create_initiation().unwrap();
    let (response, keys_b) = responder.consume_initiation_and_respond(&init).unwrap();
    let mut crypto_a = TransportSession::new(initiator.consume_response(&response).unwrap());
    let mut crypto_b = TransportSession::new(keys_b);
    let writes = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let calls = writes.clone();
    let request = b"encrypted request through the shared third relay";
    ta.send_packet_with_write_boundary(
        &EncryptedPeerPacket {
            room_authorization: None,
            peer_id: "b".into(),
            dst_ip: "10.20.0.2".into(),
            wire_bytes: crypto_a.encrypt_to_bytes(request).unwrap(),
            is_business: false,
        },
        move |_| {
            calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            true
        },
    )
    .await
    .unwrap();
    let plaintext = crypto_b
        .decrypt_from_bytes(&receive_rendezvous_data(&mut rb).await)
        .unwrap();
    assert_eq!(&plaintext[..request.len()], request);
    assert_eq!(
        writes.load(std::sync::atomic::Ordering::SeqCst),
        1,
        "fanout must install one expectation"
    );

    let reply = b"encrypted reply";
    tb.send_packet(&EncryptedPeerPacket {
        room_authorization: None,
        peer_id: "a".into(),
        dst_ip: "10.20.0.1".into(),
        wire_bytes: crypto_b.encrypt_to_bytes(reply).unwrap(),
        is_business: false,
    })
    .await
    .unwrap();
    let plaintext = crypto_a
        .decrypt_from_bytes(&receive_rendezvous_data(&mut ra).await)
        .unwrap();
    assert_eq!(&plaintext[..reply.len()], reply);
    assert_eq!(
        ta.rendezvous
            .as_ref()
            .unwrap()
            .routes
            .lock()
            .unwrap()
            .peers
            .get("b"),
        Some(&common_endpoint)
    );
    assert_eq!(
        tb.rendezvous
            .as_ref()
            .unwrap()
            .routes
            .lock()
            .unwrap()
            .peers
            .get("a"),
        Some(&common_endpoint)
    );

    // Exercise the exact pool handoff used by primary ticket renewal.
    let retired = Arc::downgrade(ta.rendezvous.as_ref().unwrap());
    let (replacement, rx) = RelayTransport::connect_secure(
        ta.endpoint(),
        ta.region(),
        "a",
        peer_manager(),
        None,
        true,
        None,
    )
    .await
    .unwrap();
    let (replacement, _rx) = ta.handoff_rendezvous(replacement, rx).await;
    drop(ta);
    drop(ra);
    assert!(
        retired.upgrade().is_none(),
        "retired workers must not retain the old pool"
    );
    wait_for_rendezvous(&replacement, 2).await;
    replacement
        .send_packet(&EncryptedPeerPacket {
            room_authorization: None,
            peer_id: "b".into(),
            dst_ip: "10.20.0.2".into(),
            wire_bytes: crypto_a.encrypt_to_bytes(request).unwrap(),
            is_business: true,
        })
        .await
        .unwrap();
    let plaintext = crypto_b
        .decrypt_from_bytes(&receive_rendezvous_data(&mut rb).await)
        .unwrap();
    assert_eq!(&plaintext[..request.len()], request);
    let weak = Arc::downgrade(replacement.rendezvous.as_ref().unwrap());
    drop(replacement);
    assert!(
        weak.upgrade().is_none(),
        "pool ownership must not form a task cycle"
    );
    tb.abort_writer();
    one.shutdown().await;
    two.shutdown().await;
    common.shutdown().await;
}

#[tokio::test]
async fn registered_standby_survives_closed_primary_forwarding_window() {
    use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
    use p2pnet_crypto::Ed25519KeyPair;
    use p2pnet_relay::RelayServerConfig;

    let warm_peer_manager = || {
        let mut config = Config::generate_default("http://ctrl.test", "default").unwrap();
        config.relay.warm_failover = true;
        Arc::new(PeerManager::new(config))
    };
    let issuer = Ed25519KeyPair::generate();
    let keyring = serde_json::json!({"kid": hex::encode(issuer.public_key())}).to_string();
    let start_server = |audience: &str, region: &str, keyring: String| {
        RelayServer::start_with_config(
            "127.0.0.1:0",
            RelayServerConfig {
                require_authentication: true,
                allow_legacy_unauthenticated: false,
                allow_insecure_plaintext: true,
                ticket_keyring_json: Some(keyring),
                ticket_audience: Some(audience.into()),
                ticket_region: Some(region.into()),
                ..Default::default()
            },
        )
    };
    let one = start_server("kernel-relay", "one", keyring.clone())
        .await
        .unwrap();
    let two = start_server("kernel-standby", "two", keyring)
        .await
        .unwrap();
    let primary_endpoint = format!("tcp://{}", one.addr);
    let backup_endpoint = format!("tcp://{}", two.addr);
    let ticket = |node: &str, audience: &str, region: &str| {
        let now = now_unix();
        let header = serde_json::json!({"alg":"EdDSA","kid":"kid","typ":"p2wlan-relay+jwt"});
        let claims = serde_json::json!({"iss":"p2wlan-control","aud":audience,"sub":node,
            "device_id":node,"node_id":node,"network_id":"default","relay_region":region,
            "relay_protocol":p2pnet_relay::RELAY_PROTOCOL_VERSION,"iat":now,"nbf":now,"exp":now+300});
        let signed = format!(
            "{}.{}",
            URL_SAFE_NO_PAD.encode(header.to_string()),
            URL_SAFE_NO_PAD.encode(claims.to_string())
        );
        format!(
            "{signed}.{}",
            URL_SAFE_NO_PAD.encode(issuer.sign(signed.as_bytes()))
        )
    };
    let expiry = now_unix() + 300;
    let cache_a = Arc::new(RelayTicketCache::new(
        crate::control::ControlClient::disabled_for_test(),
    ));
    cache_a
        .cache_ticket(
            RelayTicketKey::checked("kernel-relay", "one").unwrap(),
            &ticket("a", "kernel-relay", "one"),
            expiry,
        )
        .await
        .unwrap();
    cache_a
        .cache_ticket(
            RelayTicketKey::checked("kernel-standby", "two").unwrap(),
            &ticket("a", "kernel-standby", "two"),
            expiry,
        )
        .await
        .unwrap();
    let cache_b = Arc::new(RelayTicketCache::new(
        crate::control::ControlClient::disabled_for_test(),
    ));
    cache_b
        .cache_ticket(
            RelayTicketKey::checked("kernel-standby", "two").unwrap(),
            &ticket("b", "kernel-standby", "two"),
            expiry,
        )
        .await
        .unwrap();

    let specs_a = [
        RelayCandidateConfig::catalog("one", "kernel-relay", primary_endpoint.clone()),
        RelayCandidateConfig::catalog("two", "kernel-standby", backup_endpoint.clone()),
    ];
    let a = select_relay_with_cooldowns_for_read::<OriginalRelayDelivery>(
        &specs_a,
        &["one".into()],
        Duration::from_secs(1),
        "a",
        warm_peer_manager(),
        Some(cache_a),
        None,
        true,
        None,
        &std::collections::HashMap::new(),
    )
    .await;
    let ta = a.transport.unwrap();
    let mut ra = a.relay_rx.unwrap();
    assert_eq!(ta.endpoint(), primary_endpoint);
    wait_for_rendezvous(&ta, 2).await;
    let pool = ta.rendezvous.as_ref().unwrap().clone();
    timeout(Duration::from_secs(2), async {
        loop {
            if pool
                .routes
                .lock()
                .unwrap()
                .standbys
                .contains_key(&backup_endpoint)
            {
                return;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("auxiliary standby must register before failover");
    let registered_connection_id = {
        let routes = pool.routes.lock().unwrap();
        routes
            .standbys
            .get(&backup_endpoint)
            .expect("registered standby entry")
            .connection_id
    };
    let mut forward_failures = pool.forward_failure_count.subscribe();

    let specs_b = [RelayCandidateConfig::catalog(
        "two",
        "kernel-standby",
        backup_endpoint.clone(),
    )];
    let b = select_relay_with_cooldowns_for_read::<OriginalRelayDelivery>(
        &specs_b,
        &["two".into()],
        Duration::from_secs(1),
        "b",
        warm_peer_manager(),
        Some(cache_b),
        None,
        true,
        None,
        &std::collections::HashMap::new(),
    )
    .await;
    let tb = b.transport.unwrap();
    let _rb = b.relay_rx.unwrap();

    one.shutdown().await;
    timeout(Duration::from_secs(2), async {
        while let Some(delivery) = ra.recv().await {
            if matches!(delivery.into_parts().0, RelayMessage::Closed { .. }) {
                break;
            }
        }
    })
    .await
    .expect("primary shutdown must surface a Closed message");
    // The supervisor's merged receiver is dropped when its primary inbound
    // task exits, before the supervisor can take the registered standby.
    drop(ra);

    let mut packet = EncryptedPeerPacket {
        room_authorization: None,
        peer_id: "a".into(),
        dst_ip: "10.20.0.1".into(),
        wire_bytes: vec![1, 2, 3, 4],
        is_business: false,
    };
    for _ in 0..3 {
        let _ = tb.send_packet(&packet).await;
        packet.wire_bytes[0] = packet.wire_bytes[0].wrapping_add(1);
    }
    timeout(Duration::from_secs(2), async {
        while *forward_failures.borrow() < 3 {
            forward_failures
                .changed()
                .await
                .expect("standby forward-failure event channel");
        }
    })
    .await
    .expect("standby must handle consecutive forwarded messages before promotion");
    assert!(
        pool.routes
            .lock()
            .unwrap()
            .standbys
            .contains_key(&backup_endpoint),
        "hot standby must remain registered after forward failures"
    );

    let standby = timeout(Duration::from_secs(2), ta.take_registered_standby())
        .await
        .expect("standby promotion must not hang");
    let (standby, _rx) = standby.expect(
        "a registered standby must not die when the old primary receiver is already closed",
    );
    assert_eq!(standby.endpoint(), backup_endpoint);
    assert_eq!(standby.region(), "two");
    assert_eq!(standby.connection_id(), registered_connection_id);
    assert!(
        pool.routes.lock().unwrap().clients.is_empty(),
        "promotion must release the rendezvous client and standby registration"
    );
    drop(standby);
    two.shutdown().await;
}

#[tokio::test]
async fn non_standby_auxiliary_exits_when_merged_receiver_closes() {
    let one = RelayServer::start_random().await.unwrap();
    let two = RelayServer::start_random().await.unwrap();
    let primary_endpoint = format!("tcp://{}", one.addr);
    let backup_endpoint = format!("tcp://{}", two.addr);
    let specs_a = [
        RelayCandidateConfig::legacy(format!("one@{primary_endpoint}")),
        RelayCandidateConfig::legacy(format!("two@{backup_endpoint}")),
    ];
    let a = select_relay_with_cooldowns_for_read::<OriginalRelayDelivery>(
        &specs_a,
        &["one".into()],
        Duration::from_secs(1),
        "a",
        peer_manager(),
        None,
        None,
        true,
        None,
        &std::collections::HashMap::new(),
    )
    .await;
    let ta = a.transport.unwrap();
    let ra = a.relay_rx.unwrap();
    wait_for_rendezvous(&ta, 2).await;
    let pool = ta.rendezvous.as_ref().unwrap().clone();
    let mut forward_failures = pool.forward_failure_count.subscribe();

    let specs_b = [RelayCandidateConfig::legacy(format!(
        "two@{backup_endpoint}"
    ))];
    let b = select_relay_with_cooldowns_for_read::<OriginalRelayDelivery>(
        &specs_b,
        &["two".into()],
        Duration::from_secs(1),
        "b",
        peer_manager(),
        None,
        None,
        true,
        None,
        &std::collections::HashMap::new(),
    )
    .await;
    let tb = b.transport.unwrap();
    let _rb = b.relay_rx.unwrap();

    // Simulate the merged receiver closing while the primary transport is
    // still present; non-hot auxiliary connections must retain the original
    // exit-on-forward-failure behavior instead of staying registered.
    drop(ra);

    let packet = EncryptedPeerPacket {
        room_authorization: None,
        peer_id: "a".into(),
        dst_ip: "10.20.0.1".into(),
        wire_bytes: vec![5, 6, 7, 8],
        is_business: false,
    };
    let _ = tb.send_packet(&packet).await;
    timeout(Duration::from_secs(2), async {
        while *forward_failures.borrow() < 1 {
            forward_failures
                .changed()
                .await
                .expect("auxiliary forward-failure event channel");
        }
    })
    .await
    .expect("auxiliary must attempt the closed merged receiver");
    timeout(Duration::from_secs(2), async {
        loop {
            let finished = pool
                .tasks
                .lock()
                .unwrap()
                .last()
                .is_some_and(|task| task.is_finished());
            if finished {
                return;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("non-standby auxiliary must keep the original exit behavior on forward failure");
    assert!(
        !pool
            .routes
            .lock()
            .unwrap()
            .clients
            .contains_key(&backup_endpoint),
        "non-standby exit must release the auxiliary route"
    );
    drop(tb);
    drop(ta);
    two.shutdown().await;
    one.shutdown().await;
}
