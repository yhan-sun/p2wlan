// One authenticated sender and two real local pool sockets, on the same
// network/session and remote address. Do not manufacture ingress envelopes.
#[tokio::test]
async fn auto_fec_feedback_on_other_live_socket_keeps_parity_but_selected_socket_holds() {
    use crate::{
        config::{Config, FecMode},
        control::PeerInfo,
        peer::{DirectValidationIdentity, PathEpoch, PeerManager},
        transport::WireGuardTransport,
        udp::UdpTransport,
    };
    use std::sync::Arc;
    use tokio::{
        net::UdpSocket,
        sync::{mpsc, watch},
        time::timeout,
    };

    let peers = Arc::new(PeerManager::new(
        Config::generate_default("https://control.invalid", "test").unwrap(),
    ));
    let udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), peers.clone())
        .await
        .unwrap()
        .with_socket_pool(2)
        .await
        .unwrap();
    udp.set_inbound_publication_owner(71);
    let selected = udp.local_addr().unwrap();
    let sender = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let target = sender.local_addr().unwrap();
    peers
        .add_peer(&PeerInfo {
            node_id: PEER.to_owned(),
            virtual_ip: "10.20.0.2".to_owned(),
            endpoint: target.to_string(),
            online: true,
            ..Default::default()
        })
        .await;
    let epoch = PathEpoch::new(
        peers.current_network_generation_sync(),
        peers.peer_session_generation_sync(PEER).unwrap(),
        peers.current_remote_candidate_epoch(PEER).await.unwrap(),
    );
    let owner = 81;
    let request = 11;
    let validation = DirectValidationIdentity::owned(epoch, owner, Some(request), Some(target));
    assert!(peers.mark_direct_validation_started(PEER, validation).await);
    let accepted =
        DirectValidationIdentity::authenticated_ack(epoch, owner, request, Some(target), target);
    {
        let gate = peers.network_epoch_gate();
        let guard = gate.lock().await;
        assert!(peers.record_direct_success_for_generation_with_local_endpoint_and_latency_in_epoch_for_remote_epoch(
            &guard, PEER, Some(target), epoch.network_generation, Some(selected),
            Some(Duration::from_millis(6)), Some(epoch.remote_candidate_epoch), Some(accepted)
        ).await);
    }
    // The selected source has a known low baseline and then a high RTT.
    peers
        .record_direct_probe_success_with_latency_and_local_endpoint(
            PEER,
            target,
            Some(Duration::from_millis(95)),
            Some(selected),
        )
        .await;
    let route = peers
        .committed_business_path_snapshot_sync(PEER)
        .unwrap()
        .active;
    let (mut remote, local) = sessions();
    let (transport, _out) = WireGuardTransport::new();
    assert!(
        !transport.add_session(PEER, local).await,
        "first session is not a replacement"
    );
    let key = SessionKey {
        generation: epoch.network_generation,
        instance: transport.current_send_instance(PEER).await.unwrap(),
    };
    let cfg = peers.transport_config();
    assert_eq!(cfg.fec_mode, FecMode::Auto);
    // Seed negotiated capability and a known sent-counter window. The
    // feedback itself must traverse both real UDP and the production decoder.
    peers.tuning().input(
        PEER,
        key,
        PATH,
        Some(Message::Hello {
            acknowledgement: true,
            fixed_fec: false,
            accept_fec: true,
        }),
        0,
        None,
        cfg,
    );
    peers
        .tuning()
        .sent_unmodified(PEER, key, Some(route.clone()), 0);
    peers.tuning().sent_unmodified(PEER, key, Some(route), 100);

    let (_live, live_udp) = watch::channel(Some(udp.clone()));
    for (index, through, expected) in [(1, 96, "strong"), (0, 97, "congestion_suppressed")] {
        let destination = udp
            .socket_for_inbound_peer_index(PEER, index)
            .await
            .unwrap()
            .local_addr()
            .unwrap();
        assert_eq!(destination == selected, index == 0);
        let (stop, stopped) = watch::channel(false);
        let (capture, mut captured) = mpsc::channel(1);
        let reader = tokio::spawn(
            udp.clone()
                .run_original_indexed_reader_until_for_test(index, capture, stopped),
        );
        let feedback = remote
            .encrypt_to_bytes(&wire::encode_feedback(1200, through))
            .unwrap();
        sender.send_to(&feedback, destination).await.unwrap();
        let packet = timeout(Duration::from_secs(2), captured.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            (
                packet.source,
                packet.local_endpoint,
                packet.socket_index,
                packet.udp_transport_owner
            ),
            (Some(target), Some(destination), Some(index), Some(71))
        );
        assert_eq!(packet.wire_bytes, feedback);
        stop.send(true).unwrap();
        reader.await.unwrap().unwrap();
        let (net_tx, net_rx) = mpsc::channel(1);
        net_tx.send(packet).await.unwrap();
        drop(net_tx);
        let (tun_tx, mut tun_rx) = mpsc::channel(1);
        transport
            .run_inbound_with_peers_live_udp(net_rx, tun_tx, Some(peers.clone()), live_udp.clone())
            .await
            .unwrap();
        assert!(
            tun_rx.recv().await.is_none(),
            "private feedback reached TUN"
        );
        assert_eq!(
            peers
                .tuning()
                .peer_metrics(PEER, key.generation, FecMode::Auto)
                .1,
            expected,
            "wrong handling of authenticated feedback from UDP pool socket {index}"
        );
    }
}
