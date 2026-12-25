use super::*;

fn adapter(name: &str, luid: u64, address: &str) -> WindowsAdapter {
    WindowsAdapter {
        name: name.into(),
        luid,
        up: true,
        tunnel: false,
        network_id: "network-a".into(),
        ipv4_metric: 20,
        ipv6_metric: 30,
        addresses: vec![(address.parse().unwrap(), 24)],
    }
}

fn route(luid: u64, index: u32, gateway: &str) -> WindowsDefaultRoute {
    WindowsDefaultRoute {
        luid,
        index,
        next_hop: gateway.parse().unwrap(),
        scope: 0,
        metric: 10,
    }
}

fn unix_sample(
    default: &str,
    physical: &str,
    public: &[&str],
    entries: &[(&str, &str)],
) -> Vec<String> {
    let mut signature = vec![format!("default:{default}:192.0.2.1")];
    if !physical.is_empty() {
        signature.push(format!("physical:{physical}:192.0.2.1"));
    }
    let entries = entries
        .iter()
        .map(|(name, prefix)| (name.to_string(), prefix.to_string()))
        .collect::<Vec<_>>();
    append_unix_addresses_from_fixture(
        &mut signature,
        Some(default),
        (!physical.is_empty()).then_some(physical),
        &public
            .iter()
            .map(|name| name.to_string())
            .collect::<Vec<_>>(),
        &[],
        &entries,
    );
    signature
}

#[test]
fn windows_signature_is_stable_across_adapter_route_and_address_order() {
    let mut adapters = vec![
        adapter("Ethernet", 1, "192.0.2.2"),
        adapter("Wi-Fi", 2, "198.51.100.2"),
    ];
    adapters[0]
        .addresses
        .push(("2001:db8::2".parse().unwrap(), 64));
    let mut routes = vec![
        route(1, 4, "192.0.2.1"),
        route(1, 4, "fe80::1"),
        route(2, 5, "198.51.100.1"),
    ];
    let original = windows_signature(&adapters, &routes, &[]);
    assert!(
        !original.is_empty(),
        "Windows must provide a handover baseline"
    );
    adapters[0].addresses.reverse();
    adapters.reverse();
    routes.reverse();
    routes.push(routes[0].clone());
    assert_eq!(windows_signature(&adapters, &routes, &[]), original);
}

#[test]
fn windows_same_gateway_address_change_and_temporary_missing_restores() {
    let adapters = vec![adapter("Wi-Fi", 1, "192.0.2.2")];
    let routes = vec![route(1, 4, "192.0.2.1")];
    let baseline = windows_signature(&adapters, &routes, &[]);
    let mut changed = adapters.clone();
    changed[0].addresses[0].0 = "192.0.2.3".parse().unwrap();
    assert_ne!(
        windows_signature(&changed, &routes, &[]),
        baseline,
        "same gateway/same interface but a new source address must change identity"
    );
    let mut missing = adapters.clone();
    missing[0].addresses.clear();
    assert_ne!(
        windows_signature(&missing, &routes, &[]),
        baseline,
        "temporary missing address entries must be observable"
    );
    assert_eq!(windows_signature(&adapters, &routes, &[]), baseline);
}

#[test]
fn windows_tracks_network_guid_luid_metrics_scope_prefix_and_ipv6() {
    let adapters = vec![adapter("Wi-Fi", 1, "192.0.2.2")];
    let routes = vec![route(1, 4, "192.0.2.1")];
    let baseline = windows_signature(&adapters, &routes, &[]);
    let mut changed = adapters.clone();
    changed[0].network_id = "network-b".into();
    assert_ne!(windows_signature(&changed, &routes, &[]), baseline);
    let mut changed = adapters.clone();
    changed[0].luid = 9;
    let mut routes_changed = routes.clone();
    routes_changed[0].luid = 9;
    assert_ne!(windows_signature(&changed, &routes_changed, &[]), baseline);
    let mut changed = adapters.clone();
    changed[0].ipv4_metric += 1;
    assert_ne!(windows_signature(&changed, &routes, &[]), baseline);
    let mut changed = routes.clone();
    changed[0].metric += 1;
    assert_ne!(windows_signature(&adapters, &changed, &[]), baseline);
    let mut changed = routes.clone();
    changed[0].scope = 4;
    assert_ne!(windows_signature(&adapters, &changed, &[]), baseline);
    let mut changed = adapters.clone();
    changed[0].addresses[0].1 = 25;
    assert_ne!(windows_signature(&changed, &routes, &[]), baseline);
    // IPv6-only route: scope and IPv6 metric are observable.
    let mut v6_adapters = vec![adapter("Wi-Fi", 1, "2001:db8::2")];
    v6_adapters[0].addresses[0].1 = 64;
    let mut v6_routes = vec![route(1, 4, "fe80::1")];
    v6_routes[0].scope = 4;
    let v6_baseline = windows_signature(&v6_adapters, &v6_routes, &[]);
    v6_adapters[0].ipv6_metric += 10;
    assert_ne!(
        windows_signature(&v6_adapters, &v6_routes, &[]),
        v6_baseline
    );
    v6_adapters[0].ipv6_metric -= 10;
    v6_routes[0].scope = 5;
    assert_ne!(
        windows_signature(&v6_adapters, &v6_routes, &[]),
        v6_baseline
    );
}

#[test]
fn windows_excludes_tunnel_overlay_down_unrouted_and_excluded_adapters() {
    let mut adapters = vec![adapter("Ethernet", 1, "192.0.2.2")];
    let mut routes = vec![route(1, 4, "192.0.2.1")];
    let baseline = windows_signature(&adapters, &routes, &[]);
    adapters.push(adapter("P2WLAN-room", 2, "10.0.0.2"));
    adapters.push(adapter("Tunnel with custom alias", 3, "10.1.0.2"));
    adapters[2].tunnel = true;
    adapters.push(adapter("Unused Ethernet", 4, "198.51.100.2"));
    adapters.push(adapter("Disconnected Ethernet", 5, "203.0.113.2"));
    adapters[4].up = false;
    adapters.push(adapter("Owned overlay with custom alias", 6, "10.2.0.2"));
    for luid in [2, 3, 5, 6] {
        routes.push(route(luid, luid as u32, "10.0.0.1"));
    }
    assert_eq!(
        windows_signature(
            &adapters,
            &routes,
            &["Owned overlay with custom alias".into()]
        ),
        baseline
    );
}

#[test]
fn unix_multi_egress_same_gateway_address_change_is_detected() {
    let before = unix_sample(
        "en5",
        "en5",
        &["en0", "en5"],
        &[
            ("en0", "198.51.100.2/24"),
            ("en5", "192.0.2.2/24"),
            ("en0", "2001:db8::2/64"),
        ],
    );
    let changed = unix_sample(
        "en5",
        "en5",
        &["en0", "en5"],
        &[
            ("en0", "198.51.100.3/24"),
            ("en5", "192.0.2.2/24"),
            ("en0", "2001:db8::2/64"),
        ],
    );
    assert_ne!(
        before, changed,
        "a non-physical public-egress interface address change must change identity"
    );
    let prefix_changed = unix_sample(
        "en5",
        "en5",
        &["en0", "en5"],
        &[
            ("en0", "198.51.100.2/25"),
            ("en5", "192.0.2.2/24"),
            ("en0", "2001:db8::2/64"),
        ],
    );
    assert_ne!(before, prefix_changed);
    let v6_changed = unix_sample(
        "en5",
        "en5",
        &["en0", "en5"],
        &[
            ("en0", "198.51.100.2/24"),
            ("en5", "192.0.2.2/24"),
            ("en0", "2001:db8::3/64"),
        ],
    );
    assert_ne!(before, v6_changed);
}

#[test]
fn unix_interface_order_jitter_duplicate_events_and_temp_missing() {
    let entries = [("en0", "198.51.100.2/24"), ("en5", "192.0.2.2/24")];
    let baseline = unix_sample("en5", "en5", &["en0", "en5"], &entries);
    let reversed = unix_sample("en5", "en5", &["en5", "en0"], &[entries[1], entries[0]]);
    assert_eq!(baseline, reversed, "order jitter must be stable");
    let duplicated = unix_sample(
        "en5",
        "en5",
        &["en5", "en0", "en5", "en0"],
        &[entries[0], entries[1], entries[0], entries[1]],
    );
    assert_eq!(baseline, duplicated, "duplicate entries must be normalized");
    let missing = unix_sample("en5", "en5", &["en0", "en5"], &[entries[1]]);
    assert_ne!(
        baseline, missing,
        "temporarily missing relevant address entries must be observed"
    );
    let restored = unix_sample("en5", "en5", &["en0", "en5"], &entries);
    assert_eq!(baseline, restored);
}

#[test]
fn unix_excludes_virtual_loopback_unrelated_and_excluded_addresses() {
    let relevant = ["en0".to_string(), "en5".to_string()];
    let mut signature = Vec::new();
    append_unix_addresses_from_fixture(
        &mut signature,
        Some("en0"),
        Some("en5"),
        &relevant,
        &["custom-overlay".to_string()],
        &[
            ("en1".into(), "192.0.2.2/24".into()),
            ("utun1".into(), "192.0.2.3/24".into()),
            ("p2wlan0".into(), "192.0.2.4/24".into()),
            ("tap0".into(), "192.0.2.5/24".into()),
            ("veth0".into(), "192.0.2.6/24".into()),
            ("lo0".into(), "127.0.0.1/8".into()),
            ("custom-overlay".into(), "192.0.2.7/24".into()),
        ],
    );
    assert!(
        signature.is_empty(),
        "virtual/loopback/unrelated/excluded entries must be ignored: {signature:?}"
    );
    append_unix_addresses_from_fixture(
        &mut signature,
        Some("en0"),
        Some("en5"),
        &relevant,
        &[],
        &[
            ("en0".into(), "198.51.100.2/24".into()),
            ("en5".into(), "2001:db8::2/64".into()),
            ("br-lan".into(), "192.0.2.8/24".into()),
        ],
    );
    assert_eq!(
        signature,
        vec![
            "address:en0:198.51.100.2/24".to_string(),
            "address:en5:2001:db8::2/64".to_string()
        ]
    );
}

#[test]
fn invalid_addresses_are_not_physical_identity() {
    for (address, prefix) in [
        ("0.0.0.0", 0),
        ("127.0.0.1", 8),
        ("224.0.0.1", 4),
        ("::", 0),
        ("::1", 128),
        ("ff02::1", 16),
        ("192.0.2.2", 33),
        ("2001:db8::2", 129),
    ] {
        assert!(address_entry("interface", address.parse().unwrap(), prefix).is_none());
    }
}

#[test]
fn ipv6_only_observation_provides_baseline_and_tracks_its_addresses() {
    let mut signature = Vec::new();
    let interface = append_ipv6_default(
        &mut signature,
        Some(("en0".into(), Some("fe80::1%en0".into()))),
        &[],
    )
    .unwrap();
    append_relevant_address(
        &mut signature,
        &[&interface],
        &[],
        &interface,
        "2001:db8::2".parse().unwrap(),
        64,
    );
    assert_eq!(
        signature,
        ["default6:en0:fe80::1%en0", "address:en0:2001:db8::2/64"]
    );
    assert_eq!(
        append_ipv6_default(
            &mut signature,
            Some(("utun9".into(), Some("fe80::1%utun9".into()))),
            &[]
        ),
        None
    );
    assert_eq!(signature.len(), 2);
}

#[test]
fn ppp_upstreams_are_observed_without_changing_socket_binding_policy() {
    assert!(physical_interface_name("ppp0", &[]));
    assert!(super::super::is_virtual_interface_name("ppp0"));
    let adapters = vec![adapter("ppp0", 1, "192.0.2.2")];
    assert!(!windows_signature(&adapters, &[route(1, 4, "192.0.2.1")], &[]).is_empty());
    let mut signature = Vec::new();
    append_relevant_address(
        &mut signature,
        &["ppp0"],
        &[],
        "ppp0",
        "192.0.2.2".parse().unwrap(),
        32,
    );
    assert_eq!(signature, ["address:ppp0:192.0.2.2/32"]);
}

#[test]
fn windows_hyperv_default_route_remains_observable() {
    let mut adapters = vec![adapter("vEthernet (External Switch)", 1, "192.0.2.2")];
    let mut routes = vec![route(1, 4, "192.0.2.1")];
    let baseline = windows_signature(&adapters, &routes, &[]);
    assert!(!baseline.is_empty());
    adapters[0].addresses[0].0 = "192.0.2.3".parse().unwrap();
    assert_ne!(windows_signature(&adapters, &routes, &[]), baseline);
    routes[0].next_hop = "192.0.2.254".parse().unwrap();
    assert_ne!(windows_signature(&adapters, &routes, &[]), baseline);
    assert!(windows_signature(&adapters, &routes, &[adapters[0].name.clone()]).is_empty());
    adapters[0].tunnel = true;
    assert!(windows_signature(&adapters, &routes, &[]).is_empty());
}
