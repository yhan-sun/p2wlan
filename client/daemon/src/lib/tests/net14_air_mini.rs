use super::*;
use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use p2pnet_crypto::NodeIdentity;
use p2pnet_nat::{
    build_authenticated_punch_ack, decode_authenticated_punch_packet, FilteringBehavior,
    HairpinBehavior, MappingBehavior, MappingLifetime, NatProfile, PunchPacketKind,
};
use tokio::net::UdpSocket;
use tokio::sync::{mpsc, watch};
use tokio::time::timeout;

const AIR_ID: &str = "air";
const MINI_ID: &str = "mini";
const AIR_VIP: &str = "10.20.0.2";
const MINI_VIP: &str = "10.20.0.1";
const AIR_HINT: &str =
    "p2v2:m=address_or_port_dependent;a=random;d=?;c=90;f=address_or_port_dependent";
const MINI_HINT: &str = "p2v2:m=endpoint_independent;a=stable;d=0;c=85;f=address_or_port_dependent";

fn config_for(identity: &NodeIdentity, node_id: &str, socket_pool_size: usize) -> Config {
    let mut config = Config::generate_default("https://ctrl.test", "net14").unwrap();
    config.node.node_id = node_id.to_string();
    config.node.public_key = hex::encode(identity.public_key());
    config.node.private_key = hex::encode(identity.private_key());
    config.network.manual = true;
    config.network.socket_pool_enabled = socket_pool_size > 1;
    config.network.socket_pool_size = socket_pool_size;
    config.network.punch_interval_ms = 1;
    config.network.punch_attempts = 1;
    config.network.fresh_mapping_harness_loopback = true;
    config.relay.path_policy = crate::config::PathPolicy::Auto;
    config
}

fn peer_info(
    node_id: &str,
    virtual_ip: &str,
    endpoint: SocketAddr,
    public_key: &str,
    nat_type: &str,
) -> control::PeerInfo {
    control::PeerInfo {
        capabilities: crate::control::PeerCapabilities::default(),
        registration_seq: 0,
        node_id: node_id.to_string(),
        device_name: String::new(),
        app_version: "0.1.25".to_string(),
        public_key: public_key.to_string(),
        endpoint: endpoint.to_string(),
        nat_type: nat_type.to_string(),
        virtual_ip: virtual_ip.to_string(),
        online: true,
        last_seen: 0,
        relay_rtt_ms: None,
    }
}

fn air_profile() -> NatProfile {
    NatProfile {
        local_addr: "127.0.0.1:41000".to_string(),
        observations: Vec::new(),
        udp_blocked: false,
        public_endpoint: Some("93.184.216.34:41000".to_string()),
        public_ip_stable: Some(true),
        public_port_stable: Some(false),
        port_preserved: Some(false),
        port_delta: Some(2),
        likely_symmetric: Some(true),
        mapping_behavior: MappingBehavior::AddressOrPortDependent,
        filtering_behavior: FilteringBehavior::AddressOrPortDependent,
        hairpin_behavior: HairpinBehavior::Unknown,
        mapping_lifetime: MappingLifetime::Unknown,
        prediction_candidate: true,
        predicted_endpoints: vec!["93.184.216.34:41002".to_string()],
        birthday_candidate: false,
        confidence: 90,
    }
}

fn mini_stable_restricted_profile() -> NatProfile {
    NatProfile {
        local_addr: "127.0.0.1:42000".to_string(),
        observations: Vec::new(),
        udp_blocked: false,
        public_endpoint: Some("198.51.100.20:42000".to_string()),
        public_ip_stable: Some(true),
        public_port_stable: Some(true),
        port_preserved: Some(true),
        port_delta: Some(0),
        likely_symmetric: Some(false),
        // Mini mapping is stable, but filtering only admits the peer it has
        // already sent to (restricted filtering).
        mapping_behavior: MappingBehavior::EndpointIndependent,
        filtering_behavior: FilteringBehavior::AddressOrPortDependent,
        hairpin_behavior: HairpinBehavior::Unknown,
        mapping_lifetime: MappingLifetime::Unknown,
        prediction_candidate: false,
        predicted_endpoints: Vec::new(),
        birthday_candidate: false,
        confidence: 85,
    }
}

fn prepare_air_signal(
    previous_candidates: &[String],
    previous_sources: &HashMap<String, String>,
    mut candidates: Vec<String>,
    mut sources: HashMap<String, String>,
) -> (Vec<String>, HashMap<String, String>, Vec<String>) {
    let identity = prepare_signal_candidates_and_network_identity(
        previous_candidates,
        previous_sources,
        &mut candidates,
        &mut sources,
    );
    let (wire, wire_sources, contract) =
        crate::candidate_refresh::normalize_signal_candidates(&candidates, &sources);
    assert_eq!(contract.requested_candidate_count, candidates.len());
    assert_eq!(wire.len(), wire_sources.len());
    (wire, wire_sources, identity)
}

fn source_map(
    ipv4: &[SocketAddr],
    ipv6_hosts: &[SocketAddr],
    observed_v4: &[SocketAddr],
) -> (Vec<String>, HashMap<String, String>) {
    let mut candidates = Vec::new();
    let mut sources = HashMap::new();
    for endpoint in observed_v4 {
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "stun_observed".to_string());
    }
    for endpoint in ipv4 {
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "predicted".to_string());
    }
    for endpoint in ipv6_hosts {
        candidates.push(endpoint.to_string());
        sources.insert(endpoint.to_string(), "host".to_string());
    }
    (candidates, sources)
}

fn air_first_96_predicted() -> (Vec<String>, HashMap<String, String>) {
    (41000..41096u16)
        .map(|port| format!("93.184.216.34:{port}"))
        .map(|endpoint| (endpoint.clone(), endpoint))
        .fold(
            (Vec::new(), HashMap::new()),
            |(mut candidates, mut sources), (e, s)| {
                candidates.push(e.clone());
                sources.insert(e, "predicted".to_string());
                let _ = s;
                (candidates, sources)
            },
        )
}

async fn admit_scatter(manager: &PeerManager, peer_id: &str) {
    let admission = manager.recovery_epoch_admit(peer_id).await;
    assert!(
        matches!(admission, RecoveryAdmission::Accepted { .. }),
        "scatter peer must be admitted: {admission:?}"
    );
}

#[tokio::test]
async fn air_first_dual_stack_cap_identity_and_ipv6_recovery_with_mini_waiting() {
    // Air first starts with only the full 96-port IPv4 predicted window.
    let (mut first_candidates, mut first_sources) = air_first_96_predicted();
    let (first_wire, first_wire_sources, first_identity) = prepare_air_signal(
        &[],
        &HashMap::new(),
        std::mem::take(&mut first_candidates),
        std::mem::take(&mut first_sources),
    );
    assert_eq!(first_wire.len(), MAX_SIGNAL_CANDIDATES);
    assert!(first_wire_sources
        .values()
        .all(|source| source == "predicted"));
    assert!(!first_identity
        .iter()
        .any(|entry| entry.starts_with("physical-host-ip:")));

    // The first dual-stack collection then adds two global IPv6 host
    // candidates; only ordinary IPv4 predictions may be displaced.
    let ipv6_first: Vec<SocketAddr> = ["[2606:4700:4700::10]:51820", "[2606:4700:4700::20]:51820"]
        .into_iter()
        .map(|endpoint| endpoint.parse().unwrap())
        .collect();
    let mut dual_candidates = first_wire.clone();
    let mut dual_sources = first_wire_sources.clone();
    for endpoint in &ipv6_first {
        dual_candidates.push(endpoint.to_string());
        dual_sources.insert(endpoint.to_string(), "host".to_string());
    }
    let (dual_wire, dual_wire_sources, dual_identity) = prepare_air_signal(
        &first_wire,
        &first_wire_sources,
        dual_candidates,
        dual_sources,
    );
    assert_eq!(dual_wire.len(), MAX_SIGNAL_CANDIDATES);
    assert_eq!(
        dual_wire_sources
            .values()
            .filter(|source| *source == "host")
            .count(),
        2
    );
    assert_eq!(
        dual_wire_sources
            .values()
            .filter(|source| *source == "predicted")
            .count(),
        MAX_SIGNAL_CANDIDATES - 2
    );
    for endpoint in &ipv6_first {
        assert!(dual_wire.contains(&endpoint.to_string()));
    }
    assert!(dual_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::10"));
    assert!(dual_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::20"));

    // Subsequent ordinary collections settle on 6 IPv4 + 2 IPv6 hosts.
    let subsequent_ipv4: Vec<SocketAddr> = [
        "93.184.216.34:40000",
        "93.184.216.34:40001",
        "93.184.216.34:40002",
        "93.184.216.34:40003",
        "93.184.216.34:40004",
        "93.184.216.34:40005",
    ]
    .into_iter()
    .map(|endpoint| endpoint.parse().unwrap())
    .collect();
    let observed_v4 = &subsequent_ipv4[..2];
    let predicted_v4 = &subsequent_ipv4[2..];
    let ipv6_second: Vec<SocketAddr> = ["[2606:4700:4700::30]:51820", "[2606:4700:4700::40]:51820"]
        .into_iter()
        .map(|endpoint| endpoint.parse().unwrap())
        .collect();
    let (six_candidates, six_sources) = source_map(predicted_v4, &ipv6_second, observed_v4);
    let (six_wire, six_wire_sources, six_identity) = prepare_air_signal(
        &dual_wire,
        &dual_wire_sources,
        six_candidates,
        six_sources.clone(),
    );
    assert_eq!(
        six_wire.len(),
        8,
        "6v4+2v6 must all stay inside the wire cap"
    );
    assert_eq!(
        six_wire
            .iter()
            .filter(|endpoint| endpoint.parse::<SocketAddr>().unwrap().is_ipv4())
            .count(),
        6
    );
    assert_eq!(
        six_wire
            .iter()
            .filter(|endpoint| endpoint.parse::<SocketAddr>().unwrap().is_ipv6())
            .count(),
        2
    );
    for endpoint in &ipv6_second {
        assert_eq!(
            six_wire_sources
                .get(&endpoint.to_string())
                .map(String::as_str),
            Some("host")
        );
    }
    assert!(six_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::30"));
    assert!(six_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::40"));
    assert!(six_identity
        .iter()
        .any(|entry| entry == "public-ip:93.184.216.34"));

    // IPv6 becomes unavailable: the physical-host-ip category must be carried
    // forward for transient missing interface data, not treated as a fresh
    // network identity or an immediate identity loss.
    let ipv6_unavailable_candidates = subsequent_ipv4
        .iter()
        .map(ToString::to_string)
        .collect::<Vec<_>>();
    let ipv6_unavailable_sources = six_sources
        .iter()
        .filter(|(endpoint, _)| !endpoint.starts_with('['))
        .map(|(endpoint, source)| (endpoint.clone(), source.clone()))
        .collect::<HashMap<_, _>>();
    let (unavailable_wire, unavailable_sources, unavailable_identity) = prepare_air_signal(
        &six_wire,
        &six_wire_sources,
        ipv6_unavailable_candidates,
        ipv6_unavailable_sources,
    );
    assert_eq!(unavailable_wire.len(), 6);
    assert_eq!(unavailable_sources.len(), 6);
    assert!(unavailable_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::30"));
    assert!(!network_identity_changed(
        &six_identity,
        &unavailable_identity
    ));

    // IPv6 returns with a different global address; the restored current
    // category is authoritative and must classify as a network identity change.
    let ipv6_restored: Vec<SocketAddr> =
        ["[2606:4700:4700::50]:51820", "[2606:4700:4700::60]:51820"]
            .into_iter()
            .map(|endpoint| endpoint.parse().unwrap())
            .collect();
    let (restored_candidates, restored_sources) =
        source_map(predicted_v4, &ipv6_restored, observed_v4);
    let (restored_wire, _restored_wire_sources, restored_identity) = prepare_air_signal(
        &unavailable_wire,
        &unavailable_sources,
        restored_candidates,
        restored_sources,
    );
    assert_eq!(restored_wire.len(), 8);
    assert!(!restored_wire.contains(&"[2606:4700:4700::30]:51820".to_string()));
    for endpoint in &ipv6_restored {
        assert!(restored_wire.contains(&endpoint.to_string()));
    }
    assert!(restored_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::50"));
    assert!(restored_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::60"));
    assert!(!restored_identity
        .iter()
        .any(|entry| entry == "physical-host-ip:2606:4700:4700::30"));
    assert!(network_identity_changed(
        &unavailable_identity,
        &restored_identity
    ));

    // Mini has 3 IPv6 host candidates of its own and is waiting for Air's
    // first usable candidate update. With no remote candidate there must be no
    // probe target and no probe datagram from Mini.
    let mini_identity = NodeIdentity::generate();
    let mini_manager = Arc::new(PeerManager::new(config_for(&mini_identity, MINI_ID, 3)));
    mini_manager
        .update_nat_profile(mini_stable_restricted_profile())
        .await;
    let (mini_waiting_candidates, mini_waiting_sources) = source_map(
        &[],
        &[
            "[2606:4700:4700::70]:42000".parse().unwrap(),
            "[2606:4700:4700::80]:42000".parse().unwrap(),
            "[2606:4700:4700::90]:42000".parse().unwrap(),
        ],
        &[],
    );
    let (mini_signal, mini_signal_sources, mini_identity_signal) = prepare_air_signal(
        &[],
        &HashMap::new(),
        mini_waiting_candidates,
        mini_waiting_sources,
    );
    assert_eq!(mini_signal.len(), 3);
    assert_eq!(mini_signal_sources.len(), 3);
    assert_eq!(
        mini_identity_signal
            .iter()
            .filter(|entry| entry.starts_with("physical-host-ip:"))
            .count(),
        3
    );
    let mut air_peer = peer_info(
        AIR_ID,
        AIR_VIP,
        SocketAddr::from(([127, 0, 0, 1], 0)),
        "air-pk",
        AIR_HINT,
    );
    air_peer.endpoint.clear();
    mini_manager.add_peer(&air_peer).await;
    assert!(
        mini_manager.direct_probe_target_set_for(AIR_ID).await.is_none(),
        "Mini must have zero probe targets while it has only local IPv6 hosts and no remote candidates"
    );
    let mini_udp = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), mini_manager.clone())
        .await
        .unwrap()
        .with_local_node_id(MINI_ID);
    let witness = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let mut buf = [0u8; 256];
    assert!(
        timeout(Duration::from_millis(60), witness.recv_from(&mut buf))
            .await
            .is_err(),
        "waiting Mini must not emit probes before receiving a remote candidate"
    );
    drop(mini_udp);

    // Air's first usable signal arrives: Mini builds a bounded scatter plan
    // even though Air's mapping is destination-dependent/random.
    let _ = mini_manager
        .add_candidates_with_metadata(AIR_ID, &six_wire, &six_wire_sources, 10, None)
        .await;
    admit_scatter(&mini_manager, AIR_ID).await;
    let set = mini_manager
        .direct_probe_target_set_for(AIR_ID)
        .await
        .expect("Mini must plan probes after receiving Air's candidate update");
    assert!(set.remote_scatter_pool);
    assert!(set.stable_remote_scatter);
    assert!(set.birthday_plan.is_some());
    assert!(set
        .candidates
        .iter()
        .any(|endpoint| endpoint.ip() == "93.184.216.34".parse::<IpAddr>().unwrap()));
    assert_eq!(
        set.candidates.iter().collect::<HashSet<_>>().len(),
        set.candidates.len(),
        "planned targets must be unique"
    );

    // Replaying the exact candidate revision is idempotent.
    let _ = mini_manager
        .add_candidates_with_metadata(AIR_ID, &six_wire, &six_wire_sources, 10, None)
        .await;
    let replay = mini_manager
        .direct_probe_target_set_for(AIR_ID)
        .await
        .expect("replayed candidate update must remain usable");
    assert_eq!(replay.candidates, set.candidates);

    // A newer withdrawn/replaced set removes old signaled endpoints while the
    // stale replay of the previous generation cannot reintroduce them.
    let replacement = vec!["93.184.216.34:42000".to_string()];
    let replacement_sources = HashMap::from([(
        "93.184.216.34:42000".to_string(),
        "stun_observed".to_string(),
    )]);
    let _ = mini_manager
        .add_candidates_with_metadata(AIR_ID, &replacement, &replacement_sources, 11, None)
        .await;
    let withdrawn = mini_manager
        .direct_probe_target_set_for(AIR_ID)
        .await
        .expect("replacement candidate update must remain usable");
    assert!(!withdrawn.candidates.is_empty());
    assert_eq!(
        withdrawn.candidates.iter().collect::<HashSet<_>>().len(),
        withdrawn.candidates.len()
    );
    let withdrawn_connection = mini_manager
        .get_connection(AIR_ID)
        .await
        .expect("connection must remain present");
    assert!(withdrawn_connection
        .candidates
        .contains(&"93.184.216.34:42000".to_string()));
    assert!(!withdrawn_connection
        .candidates
        .contains(&"93.184.216.34:40000".to_string()));
    let current_candidates = withdrawn_connection.candidates.clone();
    let current_epoch = withdrawn_connection.remote_candidate_epoch();
    let _ = mini_manager
        .add_candidates_with_metadata(AIR_ID, &six_wire, &six_wire_sources, 10, None)
        .await;
    let after_stale_replay = mini_manager
        .direct_probe_target_set_for(AIR_ID)
        .await
        .expect("current candidate generation must remain active");
    assert!(!after_stale_replay.candidates.is_empty());
    let after_connection = mini_manager.get_connection(AIR_ID).await.unwrap();
    assert_eq!(after_connection.candidates, current_candidates);
    assert_eq!(after_connection.remote_candidate_epoch(), current_epoch);
}

async fn planner_pair(
    air_id: &str,
    mini_id: &str,
) -> (
    Arc<PeerManager>,
    Arc<PeerManager>,
    Vec<String>,
    HashMap<String, String>,
    Vec<String>,
    HashMap<String, String>,
) {
    let air_identity = NodeIdentity::generate();
    let mini_identity = NodeIdentity::generate();
    let air_manager = Arc::new(PeerManager::new(config_for(&air_identity, air_id, 1)));
    air_manager.update_nat_profile(air_profile()).await;
    let mini_manager = Arc::new(PeerManager::new(config_for(&mini_identity, mini_id, 3)));
    mini_manager
        .update_nat_profile(mini_stable_restricted_profile())
        .await;

    let mut mini_peer = peer_info(
        mini_id,
        MINI_VIP,
        SocketAddr::from(([127, 0, 0, 1], 0)),
        &hex::encode(mini_identity.public_key()),
        MINI_HINT,
    );
    mini_peer.endpoint.clear();
    air_manager.add_peer(&mini_peer).await;
    let mut air_peer = peer_info(
        air_id,
        AIR_VIP,
        SocketAddr::from(([127, 0, 0, 1], 0)),
        &hex::encode(air_identity.public_key()),
        AIR_HINT,
    );
    air_peer.endpoint.clear();
    mini_manager.add_peer(&air_peer).await;

    // Air's post-dual-stack signal: 6 public IPv4 + 2 global IPv6 hosts.
    let air_observed: Vec<SocketAddr> = ["93.184.216.34:40000", "93.184.216.34:40001"]
        .into_iter()
        .map(|e| e.parse().unwrap())
        .collect();
    let air_predicted: Vec<SocketAddr> = [
        "93.184.216.34:40002",
        "93.184.216.34:40003",
        "93.184.216.34:40004",
        "93.184.216.34:40005",
    ]
    .into_iter()
    .map(|e| e.parse().unwrap())
    .collect();
    let air_v6: Vec<SocketAddr> = ["[2606:4700:4700::30]:51820", "[2606:4700:4700::40]:51820"]
        .into_iter()
        .map(|e| e.parse().unwrap())
        .collect();
    let (air_candidates, air_sources) = source_map(&air_predicted, &air_v6, &air_observed);
    let (air_wire, air_wire_sources, _) =
        prepare_air_signal(&[], &HashMap::new(), air_candidates, air_sources);

    // Mini's signal: 6 stable public IPv4 mappings + 3 IPv6 hosts.
    let mini_v4: Vec<SocketAddr> = (42000..42006)
        .map(|port| SocketAddr::new("198.51.100.20".parse().unwrap(), port))
        .collect();
    let mini_v6: Vec<SocketAddr> = [
        "[2606:4700:4700::70]:42000",
        "[2606:4700:4700::80]:42000",
        "[2606:4700:4700::90]:42000",
    ]
    .into_iter()
    .map(|e| e.parse().unwrap())
    .collect();
    let mut mini_candidates = mini_v4.iter().map(ToString::to_string).collect::<Vec<_>>();
    let mut mini_sources = mini_v4
        .iter()
        .map(|endpoint| (endpoint.to_string(), "stun_observed".to_string()))
        .collect::<HashMap<_, _>>();
    for endpoint in &mini_v6 {
        mini_candidates.push(endpoint.to_string());
        mini_sources.insert(endpoint.to_string(), "host".to_string());
    }
    let (mini_wire, mini_wire_sources, _) =
        prepare_air_signal(&[], &HashMap::new(), mini_candidates, mini_sources);
    (
        air_manager,
        mini_manager,
        air_wire,
        air_wire_sources,
        mini_wire,
        mini_wire_sources,
    )
}

#[tokio::test(start_paused = true)]
async fn air_mini_orders_delayed_reregistration_sleep_budget_and_cursor() {
    // Air first: Mini receives Air's signal and builds its plan; Air remains
    // waiting until Mini's first signal arrives.
    let (air, first_mini, air_wire, air_sources, mini_wire, mini_sources) =
        planner_pair("air-order-first", "mini-order-first").await;
    assert!(first_mini
        .direct_probe_target_set_for("air-order-first")
        .await
        .is_none());
    assert!(air
        .direct_probe_target_set_for("mini-order-first")
        .await
        .is_none());
    let _ = first_mini
        .add_candidates_with_metadata("air-order-first", &air_wire, &air_sources, 10, None)
        .await;
    admit_scatter(&first_mini, "air-order-first").await;
    let mini_set = first_mini
        .direct_probe_target_set_for("air-order-first")
        .await
        .expect("Mini must plan against Air's dependent random mapping");
    assert!(mini_set.remote_scatter_pool);
    assert!(mini_set.stable_remote_scatter);
    assert!(mini_set.birthday_plan.is_some());
    assert_eq!(
        mini_set.candidates.iter().collect::<HashSet<_>>().len(),
        mini_set.candidates.len()
    );
    assert!(air
        .direct_probe_target_set_for("mini-order-first")
        .await
        .is_none());
    let _ = air
        .add_candidates_with_metadata("mini-order-first", &mini_wire, &mini_sources, 10, None)
        .await;
    let air_set = air
        .direct_probe_target_set_for("mini-order-first")
        .await
        .expect("Air must plan against Mini's stable public mappings");
    assert!(!air_set.candidates.is_empty());
    assert_eq!(
        air_set.candidates.iter().collect::<HashSet<_>>().len(),
        air_set.candidates.len()
    );

    // Mini first: Air receives Mini's signal and plans before Mini has any
    // target from Air.
    let (air, mini, air_wire, air_sources, mini_wire, mini_sources) =
        planner_pair("air-order-second", "mini-order-second").await;
    assert!(mini
        .direct_probe_target_set_for("air-order-second")
        .await
        .is_none());
    let _ = air
        .add_candidates_with_metadata("mini-order-second", &mini_wire, &mini_sources, 10, None)
        .await;
    let air_set = air
        .direct_probe_target_set_for("mini-order-second")
        .await
        .expect("Air must plan after Mini's signal in Mini-first order");
    assert!(!air_set.candidates.is_empty());
    assert!(mini
        .direct_probe_target_set_for("air-order-second")
        .await
        .is_none());
    let _ = mini
        .add_candidates_with_metadata("air-order-second", &air_wire, &air_sources, 10, None)
        .await;
    assert!(mini
        .direct_probe_target_set_for("air-order-second")
        .await
        .is_some());

    // Simultaneous candidate updates on both real state machines, released
    // together by a deterministic barrier rather than timing luck.
    let (air, mini, air_wire, air_sources, mini_wire, mini_sources) =
        planner_pair("air-order-join", "mini-order-join").await;
    let barrier = Arc::new(tokio::sync::Barrier::new(3));
    let air_task = tokio::spawn({
        let barrier = barrier.clone();
        let manager = air.clone();
        let candidates = mini_wire.clone();
        let sources = mini_sources.clone();
        async move {
            barrier.wait().await;
            manager
                .add_candidates_with_metadata("mini-order-join", &candidates, &sources, 10, None)
                .await
        }
    });
    let mini_task = tokio::spawn({
        let barrier = barrier.clone();
        let manager = mini.clone();
        let candidates = air_wire.clone();
        let sources = air_sources.clone();
        async move {
            barrier.wait().await;
            manager
                .add_candidates_with_metadata("air-order-join", &candidates, &sources, 10, None)
                .await
        }
    });
    barrier.wait().await;
    let _ = (air_task.await.unwrap(), mini_task.await.unwrap());
    admit_scatter(&mini, "air-order-join").await;
    assert!(air
        .direct_probe_target_set_for("mini-order-join")
        .await
        .is_some());
    assert!(mini
        .direct_probe_target_set_for("air-order-join")
        .await
        .is_some());

    // Delayed online beyond the first DirectFirst window still admits and
    // plans normally (no stale first-window rejection).
    let (air, mini, air_wire, air_sources, mini_wire, mini_sources) =
        planner_pair("air-order-late", "mini-order-late").await;
    tokio::time::advance(crate::peer::DIRECT_FIRST_WINDOW + Duration::from_secs(5)).await;
    assert!(mini
        .direct_probe_target_set_for("air-order-late")
        .await
        .is_none());
    let _ = mini
        .add_candidates_with_metadata("air-order-late", &air_wire, &air_sources, 10, None)
        .await;
    admit_scatter(&mini, "air-order-late").await;
    assert!(mini
        .direct_probe_target_set_for("air-order-late")
        .await
        .is_some());
    let _ = air
        .add_candidates_with_metadata("mini-order-late", &mini_wire, &mini_sources, 10, None)
        .await;
    assert!(air
        .direct_probe_target_set_for("mini-order-late")
        .await
        .is_some());

    // Re-registration rotates the peer session and fences the old signaled
    // candidate generation; the new signal is then accepted.
    let old_session = first_mini
        .peer_session_generation_sync("air-order-first")
        .expect("old session must exist");
    let existing_public_key = first_mini
        .get_connection("air-order-first")
        .await
        .unwrap()
        .public_key;
    let mut updated_air = peer_info(
        "air-order-first",
        AIR_VIP,
        "127.0.0.1:40000".parse().unwrap(),
        &existing_public_key,
        AIR_HINT,
    );
    updated_air.registration_seq = 2;
    let update = first_mini.add_peer(&updated_air).await;
    assert!(update.registration_changed);
    assert_ne!(
        first_mini.peer_session_generation_sync("air-order-first"),
        Some(old_session)
    );
    let replacement = vec!["93.184.216.34:43000".to_string()];
    let replacement_sources = HashMap::from([(
        "93.184.216.34:43000".to_string(),
        "stun_observed".to_string(),
    )]);
    let _ = first_mini
        .add_candidates_with_metadata(
            "air-order-first",
            &replacement,
            &replacement_sources,
            12,
            None,
        )
        .await;
    let after_rereg = first_mini
        .direct_probe_target_set_for("air-order-first")
        .await
        .expect("re-registered peer must plan");
    assert!(!after_rereg.candidates.is_empty());
    let conn = first_mini.get_connection("air-order-first").await.unwrap();
    assert!(conn.candidates.contains(&"93.184.216.34:43000".to_string()));
    assert!(!conn.candidates.contains(&"93.184.216.34:40000".to_string()));

    // Cursor advances on complete coverage and is fenced by generation.
    let plan_before = after_rereg
        .birthday_plan
        .clone()
        .expect("stable scatter plan must exist");
    assert!(
        first_mini
            .commit_birthday_probe_cursor("air-order-first", &plan_before, true)
            .await
    );
    let next_set = first_mini
        .direct_probe_target_set_for("air-order-first")
        .await
        .expect("cursor-advanced plan must exist");
    let next_plan = next_set.birthday_plan.expect("cursor plan must exist");
    assert_eq!(next_plan.start_rank, plan_before.end_rank);
    assert!(
        !first_mini
            .commit_birthday_probe_cursor("air-order-first", &plan_before, true)
            .await
    );

    // Exhaust the epoch probe budget, then sleep/network-generation switch:
    // the old plan cursor is rejected, a fresh epoch admits and the new
    // generation restarts credits/cursor from zero.
    let mut consumed = 0usize;
    while first_mini
        .try_consume_recovery_probe_credit("air-order-first")
        .await
    {
        consumed += 1;
        assert!(consumed < 4096, "recovery credit loop must be bounded");
    }
    assert!(consumed > 0);
    assert!(
        !first_mini
            .try_consume_recovery_probe_credit("air-order-first")
            .await
    );
    first_mini
        .advance_network_generation("sleep wake generation switch")
        .await;
    assert!(
        !first_mini
            .commit_birthday_probe_cursor("air-order-first", &plan_before, true)
            .await
    );
    let admission = first_mini.recovery_epoch_admit("air-order-first").await;
    assert!(matches!(admission, RecoveryAdmission::Accepted { .. }));
    assert!(
        mini.try_consume_recovery_probe_credit("air-order-first")
            .await
    );
    let recovered_set = first_mini
        .direct_probe_target_set_for("air-order-first")
        .await
        .expect("new generation must rebuild a plan");
    let recovered_plan = recovered_set.birthday_plan.expect("new generation plan");
    assert_eq!(
        recovered_plan.start_rank, plan_before.end_rank,
        "sleep/network generation switch fences the old plan but keeps the persistent scatter cursor"
    );
}

#[tokio::test]
async fn air_mini_real_loopback_probe_ack_bidirectional_business_without_lan_fast_path() {
    let air_identity = NodeIdentity::generate();
    let mini_identity = NodeIdentity::generate();
    let air_peers = Arc::new(PeerManager::new(config_for(&air_identity, AIR_ID, 3)));
    let mini_peers = Arc::new(PeerManager::new(config_for(&mini_identity, MINI_ID, 1)));
    let peer_socket = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
    let cluster_endpoint = peer_socket.local_addr().unwrap();
    let udp_a = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), air_peers.clone())
        .await
        .unwrap()
        .with_socket_pool(3)
        .await
        .unwrap()
        .with_local_node_id(AIR_ID);
    udp_a.set_socket_pool_active(true);
    let air_udp_addr = udp_a.local_addr().unwrap();
    let air_public_key = hex::encode(air_identity.public_key());
    let mini_public_key = hex::encode(mini_identity.public_key());
    air_peers
        .add_peer(&peer_info(
            MINI_ID,
            MINI_VIP,
            cluster_endpoint,
            &mini_public_key,
            MINI_HINT,
        ))
        .await;
    mini_peers
        .add_peer(&peer_info(
            AIR_ID,
            AIR_VIP,
            air_udp_addr,
            &air_public_key,
            AIR_HINT,
        ))
        .await;
    air_peers
        .add_candidates_with_sources(
            MINI_ID,
            &[cluster_endpoint.to_string()],
            &HashMap::from([(cluster_endpoint.to_string(), "stun_observed".to_string())]),
        )
        .await;
    mini_peers
        .add_candidates_with_sources(
            AIR_ID,
            &[air_udp_addr.to_string()],
            &HashMap::from([(air_udp_addr.to_string(), "stun_observed".to_string())]),
        )
        .await;
    let (inbound_tx, _inbound_rx) = mpsc::channel(64);
    let inbound_worker = tokio::spawn(udp_a.clone().run_inbound(inbound_tx));
    let key = mini_peers.probe_key_for_peer(AIR_ID).await.unwrap();
    let ack_generation = mini_peers.current_network_generation().await;
    let listener_socket = peer_socket.clone();
    let listener = tokio::spawn(async move {
        let mut seen_sources = HashSet::new();
        let mut seen_packets = 0usize;
        let mut buf = [0u8; 2048];
        while seen_packets < 3 {
            let Ok(Ok((len, source))) =
                timeout(Duration::from_secs(3), listener_socket.recv_from(&mut buf)).await
            else {
                break;
            };
            let data = buf[..len].to_vec();
            let Some(packet) = decode_authenticated_punch_packet(&data, &key) else {
                continue;
            };
            assert_eq!(packet.kind, PunchPacketKind::Punch);
            assert_eq!(packet.generation, Some(ack_generation));
            seen_packets += 1;
            seen_sources.insert(source);
            let ack =
                build_authenticated_punch_ack(packet.nonce, MINI_ID, AIR_ID, ack_generation, &key);
            listener_socket.send_to(&ack, source).await.unwrap();
        }
        (seen_packets, seen_sources)
    });

    let unbound_ports: Vec<SocketAddr> = (1..=3)
        .map(|offset| SocketAddr::from(([127, 0, 0, 1], 48000 + offset)))
        .collect();
    let mut candidates = vec![cluster_endpoint];
    candidates.extend(unbound_ports.iter().copied());
    let report = udp_a
        .punch_candidates_until_not_direct_report(MINI_ID, candidates, Duration::ZERO, 1)
        .await
        .expect("authenticated loopback sweep must complete");
    assert_eq!(report.packets_sent, 4 * 3);
    assert_eq!(report.unique_target_endpoints, 4);
    assert_eq!(report.per_socket_sent, vec![(0, 4), (1, 4), (2, 4)]);
    assert!(report.first_send_at_ms.is_some());
    let (seen_packets, seen_sources) = timeout(Duration::from_secs(3), listener)
        .await
        .expect("peer listener must observe the probe sweep")
        .expect("peer listener must not panic");
    assert_eq!(
        seen_packets, 3,
        "one probe per active local socket must hit the receiver"
    );
    assert_eq!(
        seen_sources.len(),
        3,
        "three distinct local sockets must be used"
    );
    assert!(
        timeout(Duration::from_secs(2), async {
            loop {
                if udp_a.probe_rx_snapshot().await.probe_acks_received >= 1 {
                    break;
                }
                tokio::task::yield_now().await;
            }
        })
        .await
        .is_ok(),
        "a valid authenticated ACK must be admitted and matched"
    );

    // The matched ACK alone does not promote; encrypted confirmation does.
    air_peers
        .record_direct_success(MINI_ID, Some(cluster_endpoint))
        .await;
    let air_generation = air_peers.current_network_generation().await;
    let air_connection = air_peers.get_connection(MINI_ID).await.unwrap();
    assert_eq!(air_connection.direct_generation, air_generation);
    assert!(
        !air_connection.is_on_link_direct_for_generation(air_generation),
        "the public/NAT-confirmed endpoint must not take the LAN fast path"
    );
    let direct_committed_at = tokio::time::Instant::now();

    // First usable business packet(s): real encrypted WireGuard ciphertext
    // through the production network-outbound queue and real loopback UDP.
    let (transport_a, outbound_rx_a, mut remote_session_a) =
        part03_outbound_transport(MINI_ID).await;
    let (dataplane_tx_a, dataplane_rx_a) = mpsc::channel(4);
    let forwarder_a = tokio::spawn({
        let transport = transport_a.clone();
        async move { transport.run_outbound(dataplane_rx_a).await }
    });
    let (_relay_available_tx, relay_available_rx) = watch::channel(false);
    let (probe_tx, _probe_rx) = watch::channel(0u64);
    let queue_worker_a = tokio::spawn(run_network_outbound(
        outbound_rx_a,
        transport_a,
        air_peers.clone(),
        true,
        Arc::new(tokio::sync::RwLock::new(Some(udp_a.clone()))),
        Arc::new(tokio::sync::RwLock::new(None)),
        relay_available_rx,
        RelayStartupWait {
            relay_expected: false,
            timeout: None,
        },
        probe_tx,
        ConnectionTimeline::new(AIR_ID, 0),
    ));
    let business_a_to_b = Ipv4Packet::build_icmp_echo_request(
        AIR_VIP.parse().unwrap(),
        MINI_VIP.parse().unwrap(),
        7,
        1,
        &[9, 8, 7, 6],
    );
    dataplane_tx_a
        .send(OutboundPacket {
            room_authorization: None,
            trace: None,
            peer_id: MINI_ID.to_string(),
            dst_ip: MINI_VIP.to_string(),
            packet: business_a_to_b.clone(),
        })
        .await
        .unwrap();
    let mut ciphertext = [0u8; 2048];
    let (received, _) = timeout(
        Duration::from_secs(2),
        peer_socket.recv_from(&mut ciphertext),
    )
    .await
    .expect("direct business packet must arrive on the real loopback socket")
    .unwrap();
    let first_business_at = tokio::time::Instant::now();
    assert!(
        first_business_at.duration_since(direct_committed_at) < Duration::from_secs(2),
        "first business must follow confirmed direct within a bounded local window"
    );
    assert_eq!(
        remote_session_a
            .decrypt_from_bytes(&ciphertext[..received])
            .unwrap(),
        business_a_to_b
    );

    // Reverse direction: Mini's production queue sends encrypted business to
    // Air over a real loopback UDP socket.
    let air_sink = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let air_sink_addr = air_sink.local_addr().unwrap();
    let udp_b = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), mini_peers.clone())
        .await
        .unwrap()
        .with_local_node_id(MINI_ID);
    mini_peers
        .add_candidates_with_sources(
            AIR_ID,
            &[air_sink_addr.to_string()],
            &HashMap::from([(air_sink_addr.to_string(), "stun_observed".to_string())]),
        )
        .await;
    mini_peers
        .record_direct_success(AIR_ID, Some(air_sink_addr))
        .await;
    let (transport_b, outbound_rx_b, mut remote_session_b) =
        part03_outbound_transport(AIR_ID).await;
    let (dataplane_tx_b, dataplane_rx_b) = mpsc::channel(4);
    let forwarder_b = tokio::spawn({
        let transport = transport_b.clone();
        async move { transport.run_outbound(dataplane_rx_b).await }
    });
    let (_relay_available_tx_b, relay_available_rx_b) = watch::channel(false);
    let (probe_tx_b, _probe_rx_b) = watch::channel(0u64);
    let queue_worker_b = tokio::spawn(run_network_outbound(
        outbound_rx_b,
        transport_b,
        mini_peers.clone(),
        true,
        Arc::new(tokio::sync::RwLock::new(Some(udp_b))),
        Arc::new(tokio::sync::RwLock::new(None)),
        relay_available_rx_b,
        RelayStartupWait {
            relay_expected: false,
            timeout: None,
        },
        probe_tx_b,
        ConnectionTimeline::new(MINI_ID, 0),
    ));
    let business_b_to_a = Ipv4Packet::build_icmp_echo_request(
        MINI_VIP.parse().unwrap(),
        AIR_VIP.parse().unwrap(),
        8,
        1,
        &[4, 3, 2, 1],
    );
    dataplane_tx_b
        .send(OutboundPacket {
            room_authorization: None,
            trace: None,
            peer_id: AIR_ID.to_string(),
            dst_ip: AIR_VIP.to_string(),
            packet: business_b_to_a.clone(),
        })
        .await
        .unwrap();
    let mut reverse_ciphertext = [0u8; 2048];
    let (reverse_received, _) = timeout(
        Duration::from_secs(2),
        air_sink.recv_from(&mut reverse_ciphertext),
    )
    .await
    .expect("reverse direct business packet must arrive on the real loopback socket")
    .unwrap();
    assert_eq!(
        remote_session_b
            .decrypt_from_bytes(&reverse_ciphertext[..reverse_received])
            .unwrap(),
        business_b_to_a
    );

    inbound_worker.abort();
    forwarder_a.abort();
    queue_worker_a.abort();
    forwarder_b.abort();
    queue_worker_b.abort();
    let _ = inbound_worker.await;
    let _ = forwarder_a.await;
    let _ = queue_worker_a.await;
    let _ = forwarder_b.await;
    let _ = queue_worker_b.await;
}

/// Offline replay of the field hotspot handover event order through the
/// production route-confirmation, peer lifecycle, candidate fencing,
/// Direct promotion and network-outbound queue path.
#[tokio::test]
async fn hotspot_event_replay_reaches_first_bidirectional_business_without_restart() {
    use crate::peer::CandidateSetApplyResult;

    // 1. Confirmed-route event replay. The interface address stays the same
    // while the default route changes; a transient empty route view must not
    // confirm the switch. Two fresh matching non-empty samples do.
    let wifi_route = vec![
        "default:en0:192.168.1.1".to_string(),
        "address:en0:192.168.1.50/24".to_string(),
    ];
    let hotspot_route = vec![
        "default:en0:172.20.10.1".to_string(),
        "address:en0:192.168.1.50/24".to_string(),
    ];
    let mut route_confirmation = RouteChangeConfirmation::new(wifi_route.clone());
    assert_eq!(route_confirmation.observe(wifi_route.clone()), None);
    assert_eq!(route_confirmation.observe(Vec::new()), None);
    assert_eq!(route_confirmation.observe(hotspot_route.clone()), None);
    // A second temporary no-route sample interrupts the first pending change;
    // recovery still requires two fresh matching observations.
    assert_eq!(route_confirmation.observe(Vec::new()), None);
    assert_eq!(route_confirmation.observe(hotspot_route.clone()), None);
    assert_eq!(
        route_confirmation.observe(hotspot_route.clone()),
        Some(hotspot_route.clone()),
        "same-interface address with a changed default route must confirm handover"
    );
    // A temporary no-route gap after confirmation followed by recovery of the
    // now-current route must not manufacture another handover generation.
    assert_eq!(route_confirmation.observe(Vec::new()), None);
    assert_eq!(route_confirmation.observe(hotspot_route.clone()), None);
    assert_eq!(route_confirmation.observe(hotspot_route), None);

    let air_identity = NodeIdentity::generate();
    let mini_identity = NodeIdentity::generate();
    let air_peers = Arc::new(PeerManager::new(config_for(&air_identity, AIR_ID, 1)));
    let mini_peers = Arc::new(PeerManager::new(config_for(&mini_identity, MINI_ID, 1)));
    let air_public_key = hex::encode(air_identity.public_key());
    let mini_public_key = hex::encode(mini_identity.public_key());

    let old_mini_sink = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let old_air_sink = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let old_mini_endpoint = old_mini_sink.local_addr().unwrap();
    let old_air_endpoint = old_air_sink.local_addr().unwrap();

    let mut air_peer_old = peer_info(
        MINI_ID,
        MINI_VIP,
        old_mini_endpoint,
        &mini_public_key,
        MINI_HINT,
    );
    air_peer_old.registration_seq = 1;
    let mut mini_peer_old = peer_info(AIR_ID, AIR_VIP, old_air_endpoint, &air_public_key, AIR_HINT);
    mini_peer_old.registration_seq = 1;
    air_peers.add_peer(&air_peer_old).await;
    mini_peers.add_peer(&mini_peer_old).await;
    air_peers
        .add_candidates_with_sources(
            MINI_ID,
            &[old_mini_endpoint.to_string()],
            &HashMap::from([(old_mini_endpoint.to_string(), "stun_observed".to_string())]),
        )
        .await;
    mini_peers
        .add_candidates_with_sources(
            AIR_ID,
            &[old_air_endpoint.to_string()],
            &HashMap::from([(old_air_endpoint.to_string(), "stun_observed".to_string())]),
        )
        .await;
    air_peers
        .record_direct_success(MINI_ID, Some(old_mini_endpoint))
        .await;
    mini_peers
        .record_direct_success(AIR_ID, Some(old_air_endpoint))
        .await;
    let old_air_generation = air_peers.current_network_generation().await;
    let old_connection = air_peers.get_connection(MINI_ID).await.unwrap();
    assert!(
        old_connection.online,
        "old connection is still shown online"
    );
    assert_eq!(old_connection.direct_generation, old_air_generation);
    let old_mini_peer_session = mini_peers.peer_session_generation_sync(AIR_ID).unwrap();

    // 2. The confirmed network route change eventually rebinds UDP and advances
    // the local network generation (production run_udp_direct_task_with_binder
    // performs this after a replacement bind). The old Control connection
    // remains online, but its old Direct generation is revoked.
    let new_generation = air_peers
        .advance_network_generation("udp_transport_rebind after confirmed route change")
        .await;
    assert_eq!(new_generation, old_air_generation + 1);
    let connection_after_change = air_peers.get_connection(MINI_ID).await.unwrap();
    assert!(
        connection_after_change.online,
        "stale Control online state must not be mistaken for a usable path"
    );
    assert_ne!(connection_after_change.direct_generation, new_generation);
    assert!(air_peers.direct_reclaim_active(MINI_ID).await);

    // 3. Candidate and re-registration arrive out of order on Mini's view of
    // Air: the new candidate signal arrives first, while the roster still has
    // Air's old online registration. The later registration snapshot rotates
    // the peer session and fences the old candidate revision.
    let air_business_sink = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let new_air_endpoint = air_business_sink.local_addr().unwrap();
    let new_air_candidate = vec![new_air_endpoint.to_string()];
    let new_air_sources =
        HashMap::from([(new_air_endpoint.to_string(), "stun_observed".to_string())]);
    assert_eq!(
        mini_peers
            .add_candidates_with_metadata(AIR_ID, &new_air_candidate, &new_air_sources, 2, None,)
            .await,
        CandidateSetApplyResult::Applied
    );

    let mut air_peer_reregistered = mini_peer_old.clone();
    air_peer_reregistered.registration_seq = 2;
    air_peer_reregistered.endpoint = new_air_endpoint.to_string();
    air_peer_reregistered.last_seen = 1;
    let reregistration = mini_peers.add_peer(&air_peer_reregistered).await;
    assert!(reregistration.registration_changed);
    let new_mini_peer_session = mini_peers.peer_session_generation_sync(AIR_ID).unwrap();
    assert_ne!(new_mini_peer_session, old_mini_peer_session);

    // The candidate that raced ahead of re-registration was cleared with the
    // old session and cannot be replayed with its old revision. A delayed
    // online heartbeat from the old connection also cannot roll the peer back.
    assert_eq!(
        mini_peers
            .add_candidates_with_metadata(AIR_ID, &new_air_candidate, &new_air_sources, 2, None,)
            .await,
        CandidateSetApplyResult::IgnoredStale
    );
    let stale_old_update = mini_peers.add_peer(&mini_peer_old).await;
    assert!(
        stale_old_update.last_seen_only,
        "a delayed old online registration snapshot must be fenced"
    );
    let connection_after_stale_snapshot = mini_peers.get_connection(AIR_ID).await.unwrap();
    assert!(
        connection_after_stale_snapshot.online,
        "Control still reports the old connection online"
    );
    assert_eq!(connection_after_stale_snapshot.registration_seq, 2);
    assert_eq!(
        mini_peers.peer_session_generation_sync(AIR_ID),
        Some(new_mini_peer_session),
        "stale old online connection snapshot must not reset the new session"
    );
    // The fresh post-registration candidate revision is accepted.
    assert_eq!(
        mini_peers
            .add_candidates_with_metadata(AIR_ID, &new_air_candidate, &new_air_sources, 3, None,)
            .await,
        CandidateSetApplyResult::Applied
    );

    // 4. Both peers keep the same PeerManager/session owners (no daemon or
    // service restart); only the UDP transport is replaced. Complete Direct
    // promotion on both sides for the post-handover generation/session.
    let mini_business_sink = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let mini_endpoint = mini_business_sink.local_addr().unwrap();
    air_peers
        .add_candidates_with_metadata(
            MINI_ID,
            &[mini_endpoint.to_string()],
            &HashMap::from([(mini_endpoint.to_string(), "stun_observed".to_string())]),
            4,
            None,
        )
        .await;
    air_peers
        .record_direct_success(MINI_ID, Some(mini_endpoint))
        .await;
    mini_peers
        .record_direct_success(AIR_ID, Some(new_air_endpoint))
        .await;
    assert_eq!(
        air_peers
            .get_connection(MINI_ID)
            .await
            .unwrap()
            .direct_generation,
        new_generation
    );
    assert_eq!(
        mini_peers
            .get_connection(AIR_ID)
            .await
            .unwrap()
            .direct_generation,
        mini_peers.current_network_generation().await
    );

    let udp_a = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), air_peers.clone())
        .await
        .unwrap()
        .with_local_node_id(AIR_ID);
    let udp_b = UdpTransport::bind("127.0.0.1:0".parse().unwrap(), mini_peers.clone())
        .await
        .unwrap()
        .with_local_node_id(MINI_ID);
    let (transport_a, outbound_rx_a, mut remote_session_a) =
        part03_outbound_transport(MINI_ID).await;
    let (dataplane_tx_a, dataplane_rx_a) = mpsc::channel(4);
    let forwarder_a = tokio::spawn({
        let transport = transport_a.clone();
        async move { transport.run_outbound(dataplane_rx_a).await }
    });
    let (_relay_available_tx_a, relay_available_rx_a) = watch::channel(false);
    let (probe_tx_a, _probe_rx_a) = watch::channel(0u64);
    let queue_worker_a = tokio::spawn(run_network_outbound(
        outbound_rx_a,
        transport_a,
        air_peers.clone(),
        true,
        Arc::new(tokio::sync::RwLock::new(Some(udp_a))),
        Arc::new(tokio::sync::RwLock::new(None)),
        relay_available_rx_a,
        RelayStartupWait {
            relay_expected: false,
            timeout: None,
        },
        probe_tx_a,
        ConnectionTimeline::new(AIR_ID, 0),
    ));

    let (transport_b, outbound_rx_b, mut remote_session_b) =
        part03_outbound_transport(AIR_ID).await;
    let (dataplane_tx_b, dataplane_rx_b) = mpsc::channel(4);
    let forwarder_b = tokio::spawn({
        let transport = transport_b.clone();
        async move { transport.run_outbound(dataplane_rx_b).await }
    });
    let (_relay_available_tx_b, relay_available_rx_b) = watch::channel(false);
    let (probe_tx_b, _probe_rx_b) = watch::channel(0u64);
    let queue_worker_b = tokio::spawn(run_network_outbound(
        outbound_rx_b,
        transport_b,
        mini_peers.clone(),
        true,
        Arc::new(tokio::sync::RwLock::new(Some(udp_b))),
        Arc::new(tokio::sync::RwLock::new(None)),
        relay_available_rx_b,
        RelayStartupWait {
            relay_expected: false,
            timeout: None,
        },
        probe_tx_b,
        ConnectionTimeline::new(MINI_ID, 0),
    ));

    // First usable business after the replayed handover: encrypted WireGuard
    // packets in both directions through the production outbound queues and
    // real loopback UDP sockets, without restarting either peer manager.
    let business_a_to_b = Ipv4Packet::build_icmp_echo_request(
        AIR_VIP.parse().unwrap(),
        MINI_VIP.parse().unwrap(),
        11,
        1,
        &[1, 2, 3, 4],
    );
    dataplane_tx_a
        .send(OutboundPacket {
            room_authorization: None,
            trace: None,
            peer_id: MINI_ID.to_string(),
            dst_ip: MINI_VIP.to_string(),
            packet: business_a_to_b.clone(),
        })
        .await
        .unwrap();
    let mut ciphertext = [0u8; 2048];
    let (received, _) = timeout(
        Duration::from_secs(2),
        mini_business_sink.recv_from(&mut ciphertext),
    )
    .await
    .expect("first A-to-B encrypted business must arrive after replay")
    .unwrap();
    assert_eq!(
        remote_session_a
            .decrypt_from_bytes(&ciphertext[..received])
            .unwrap(),
        business_a_to_b
    );

    let business_b_to_a = Ipv4Packet::build_icmp_echo_request(
        MINI_VIP.parse().unwrap(),
        AIR_VIP.parse().unwrap(),
        12,
        1,
        &[5, 6, 7, 8],
    );
    dataplane_tx_b
        .send(OutboundPacket {
            room_authorization: None,
            trace: None,
            peer_id: AIR_ID.to_string(),
            dst_ip: AIR_VIP.to_string(),
            packet: business_b_to_a.clone(),
        })
        .await
        .unwrap();
    let mut reverse_ciphertext = [0u8; 2048];
    let (reverse_received, _) = timeout(
        Duration::from_secs(2),
        air_business_sink.recv_from(&mut reverse_ciphertext),
    )
    .await
    .expect("first B-to-A encrypted business must arrive after replay")
    .unwrap();
    assert_eq!(
        remote_session_b
            .decrypt_from_bytes(&reverse_ciphertext[..reverse_received])
            .unwrap(),
        business_b_to_a
    );

    forwarder_a.abort();
    queue_worker_a.abort();
    forwarder_b.abort();
    queue_worker_b.abort();
    let _ = forwarder_a.await;
    let _ = queue_worker_a.await;
    let _ = forwarder_b.await;
    let _ = queue_worker_b.await;
}

/// Air dual-stack recovery regression: a transiently missing IPv6 category is
/// carried forward in the committed snapshot identity. An intermediate
/// refresh for a changed public endpoint while IPv6 is still missing must not
/// drop that carried-forward identity; otherwise restoring IPv6 with a new
/// address is mistaken for an inconclusive empty category and the local
/// network generation never advances.
#[test]
fn restored_ipv6_after_transient_absence_and_intermediate_refresh_advances_generation() {
    let old_v4 = "93.184.216.34:40000".to_string();
    let new_v4 = "93.184.216.34:40001".to_string();
    let old_v6 = "[2606:4700:4700::30]:51820".to_string();
    let new_v6 = "[2606:4700:4700::50]:51820".to_string();

    let prepare_with_snapshot =
        |previous_identity: &[String],
         previous_candidates: &[String],
         previous_sources: &HashMap<String, String>,
         candidates: &mut Vec<String>,
         sources: &mut HashMap<String, String>| {
            prepare_signal_candidates_and_network_identity_with_previous_identity(
                previous_identity,
                previous_candidates,
                previous_sources,
                candidates,
                sources,
            )
        };

    let mut full_candidates = vec![old_v4.clone(), old_v6.clone()];
    let mut full_sources = HashMap::from([
        (old_v4.clone(), "stun_observed".to_string()),
        (old_v6.clone(), "host".to_string()),
    ]);
    let full_identity = prepare_with_snapshot(
        &[],
        &[],
        &HashMap::new(),
        &mut full_candidates,
        &mut full_sources,
    );
    assert!(full_identity.contains(&"public-ip:93.184.216.34".to_string()));
    assert!(full_identity.contains(&"physical-host-ip:2606:4700:4700::30".to_string()));

    // IPv6 disappears. The missing category is carried forward.
    let mut missing_candidates = vec![old_v4.clone()];
    let mut missing_sources = HashMap::from([(old_v4.clone(), "stun_observed".to_string())]);
    let missing_identity = prepare_with_snapshot(
        &full_identity,
        &full_candidates,
        &full_sources,
        &mut missing_candidates,
        &mut missing_sources,
    );
    assert!(missing_identity.contains(&"physical-host-ip:2606:4700:4700::30".to_string()));

    // While IPv6 is still missing, the IPv4 public endpoint changes and commits
    // an intermediate snapshot. The carried-forward IPv6 category must remain
    // in that snapshot identity.
    let mut changed_candidates = vec![new_v4.clone()];
    let mut changed_sources = HashMap::from([(new_v4.clone(), "stun_observed".to_string())]);
    let changed_identity = prepare_with_snapshot(
        &missing_identity,
        &missing_candidates,
        &missing_sources,
        &mut changed_candidates,
        &mut changed_sources,
    );
    assert!(
        changed_identity.contains(&"physical-host-ip:2606:4700:4700::30".to_string()),
        "intermediate refresh while IPv6 is missing must preserve the carried-forward host identity: {changed_identity:?}"
    );

    // IPv6 returns with a new address. The previously observed old host
    // identity must classify this as a network identity replacement.
    let mut restored_candidates = vec![new_v4.clone(), new_v6.clone()];
    let mut restored_sources = HashMap::from([
        (new_v4.clone(), "stun_observed".to_string()),
        (new_v6.clone(), "host".to_string()),
    ]);
    let restored_identity = prepare_with_snapshot(
        &changed_identity,
        &changed_candidates,
        &changed_sources,
        &mut restored_candidates,
        &mut restored_sources,
    );
    assert!(restored_identity.contains(&"physical-host-ip:2606:4700:4700::50".to_string()));
    assert!(
        network_identity_changed(&changed_identity, &restored_identity),
        "restored IPv6 with a different address after an intermediate snapshot must advance the local generation: previous={changed_identity:?} next={restored_identity:?}"
    );
}
