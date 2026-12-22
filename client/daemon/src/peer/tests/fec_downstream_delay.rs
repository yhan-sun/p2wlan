use super::*;

#[tokio::test(start_paused = true)]
async fn downstream_fec_uses_only_current_owned_endpoint_and_socket() {
    let mut peer = PeerConnection::new("remote", "192.0.2.10");
    let epoch = PathEpoch::new(9, PeerSessionGeneration::for_test(7), 13);
    let target: SocketAddr = "127.0.0.1:4000".parse().unwrap();
    let socket_a = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
    let socket_b = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
    let local = socket_a.local_addr().unwrap();
    let other = socket_b.local_addr().unwrap();
    assert_ne!(local, other);
    let fast = Duration::from_millis(6);
    let slow = Duration::from_millis(95);
    assert!(peer
        .commit_path_transition(PathEvent::PeerOnline { epoch }, |_| {})
        .accepted());
    let activate = |peer: &mut PeerConnection, owner| {
        let validation = DirectValidationIdentity::owned(epoch, owner, Some(11), Some(target));
        assert!(peer
            .commit_path_transition(PathEvent::DirectValidationStarted { validation }, |_| {})
            .accepted());
        let ack =
            DirectValidationIdentity::authenticated_ack(epoch, owner, 11, Some(target), target);
        assert!(peer
            .commit_path_transition(PathEvent::DirectCommitted { validation: ack }, |_| {})
            .accepted());
        ActiveBusinessPath::Direct(peer.path_state_machine.active_direct_validation().unwrap())
    };
    let first = activate(&mut peer, 81);
    peer.observe_fec_direct_rtt(target, Some(local), fast, true);
    peer.observe_fec_direct_rtt(target, None, slow, false);
    peer.observe_fec_direct_rtt(other, Some(local), slow, false);
    peer.observe_fec_direct_rtt(target, Some(other), slow, false);
    assert!(!peer.fec_downstream_pressure(&first, 1200, Some(local)));
    peer.observe_fec_direct_rtt(target, Some(local), slow, false);
    // The remote endpoint, validation owner, loss and RTT are all current.
    // Feedback on a different real socket (or without a destination) cannot
    // borrow A's RTT trend. The same report on A can corroborate congestion.
    assert!(!peer.fec_downstream_pressure(&first, 1200, Some(other)));
    assert!(!peer.fec_downstream_pressure(&first, 1200, None));
    assert!(peer.fec_downstream_pressure(&first, 1200, Some(local)));
    assert!(!peer.fec_downstream_pressure(&ActiveBusinessPath::Unavailable, 1200, Some(local)));
    assert!(peer
        .commit_path_transition(PathEvent::DirectPathFailed { epoch }, |_| {})
        .accepted());
    let second = activate(&mut peer, 82);
    assert_ne!(first, second);
    assert!(!peer.fec_downstream_pressure(&first, 1200, Some(local)));
    peer.observe_fec_direct_rtt(target, Some(local), slow, false);
    assert!(!peer.fec_downstream_pressure(&second, 1200, Some(local)));
    peer.observe_fec_direct_rtt(target, Some(local), fast, true);
    peer.observe_fec_direct_rtt(target, Some(local), slow, false);
    assert!(peer.fec_downstream_pressure(&second, 1200, Some(local)));
    peer.observe_fec_direct_rtt(target, Some(local), fast, false);
    assert!(!peer.fec_downstream_pressure(&second, 1200, Some(local)));
    peer.observe_fec_direct_rtt(target, Some(local), slow, false);
    tokio::time::advance(Duration::from_secs(3)).await;
    assert!(!peer.fec_downstream_pressure(&second, 1200, Some(local)));
}
