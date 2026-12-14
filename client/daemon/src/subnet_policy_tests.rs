use super::*;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const LOCAL: &str = "10.20.0.10";
const PEER: &str = "10.20.0.11";
const NAS: &str = "192.168.50.2";
const PREFIX: &str = "192.168.50.0/24";
const OVERLAY: &str = "10.20.0.0/16";

fn grant(role: SubnetRole, network: Arc<AtomicBool>) -> SubnetGrant {
    SubnetGrant {
        role,
        deadline: Instant::now() + Duration::from_secs(30),
        scope: Arc::new(LiveSendScope::guarded(move || {
            network.load(Ordering::Acquire)
        })),
    }
}

#[test]
fn client_returns_only_from_selected_current_gateway_and_revokes_queued_requests() {
    let network = Arc::new(AtomicBool::new(true));
    let rule = SubnetPolicy::new(SubnetPrefix::private(PREFIX, OVERLAY).unwrap(), true);
    let role = SubnetRole::Client {
        gateway: "gateway".into(),
        registration_seq: 2,
    };
    assert!(matches!(
        rule.outbound(LOCAL, NAS, LOCAL),
        SubnetOutbound::Deny
    ));
    rule.set(Some(grant(role.clone(), network.clone())));
    let SubnetOutbound::Request { peer, seq, permit } = rule.outbound(LOCAL, NAS, LOCAL) else {
        panic!("active route did not select a gateway");
    };
    assert_eq!((peer.as_str(), seq), ("gateway", 2));
    assert!(permit.is_valid());
    assert!(matches!(
        rule.inbound(NAS, LOCAL, LOCAL, "gateway", PEER, 2),
        SubnetInbound::Routed(_)
    ));
    for (peer, seq, dst) in [
        ("different", 2, LOCAL),
        ("gateway", 1, LOCAL),
        ("gateway", 2, PEER),
    ] {
        assert!(matches!(
            rule.inbound(NAS, dst, LOCAL, peer, PEER, seq),
            SubnetInbound::Deny
        ));
    }
    assert!(matches!(
        rule.outbound(PEER, NAS, LOCAL),
        SubnetOutbound::Deny
    ));
    assert!(matches!(
        rule.outbound(LOCAL, PEER, LOCAL),
        SubnetOutbound::Overlay
    ));
    network.store(false, Ordering::Release);
    assert!(!permit.is_valid());
    assert!(matches!(
        rule.outbound(LOCAL, NAS, LOCAL),
        SubnetOutbound::Deny
    ));
    rule.set(None);
    rule.set(Some(grant(role, Arc::new(AtomicBool::new(true)))));
    assert!(
        !permit.is_valid(),
        "new lease should not revive old queue entries"
    );
}

#[test]
fn gateway_limit_preserves_legacy_overlay_and_requires_exact_peer_source() {
    let rule = SubnetPolicy::new(SubnetPrefix::private(PREFIX, OVERLAY).unwrap(), false);
    rule.set(Some(grant(
        SubnetRole::Gateway,
        Arc::new(AtomicBool::new(true)),
    )));
    assert!(matches!(
        rule.inbound(PEER, NAS, LOCAL, "peer", PEER, 3),
        SubnetInbound::Routed(_)
    ));
    assert!(matches!(
        rule.outbound(NAS, PEER, LOCAL),
        SubnetOutbound::Reply(_)
    ));
    assert!(matches!(
        rule.inbound(LOCAL, NAS, LOCAL, "peer", PEER, 3),
        SubnetInbound::Deny
    ));
    assert!(matches!(
        rule.inbound(PEER, "192.168.50.255", LOCAL, "peer", PEER, 3),
        SubnetInbound::Deny
    ));
    assert!(matches!(
        rule.inbound(PEER, LOCAL, LOCAL, "peer", PEER, 3),
        SubnetInbound::Overlay
    ));
    assert!(matches!(
        rule.outbound(LOCAL, PEER, LOCAL),
        SubnetOutbound::Overlay
    ));
    rule.set(None);
    assert!(matches!(
        rule.inbound(PEER, NAS, LOCAL, "peer", PEER, 3),
        SubnetInbound::Deny
    ));
    assert!(matches!(
        rule.outbound(NAS, PEER, LOCAL),
        SubnetOutbound::Deny
    ));
}

#[test]
fn rejects_default_public_room_overlap_and_noncanonical_prefixes() {
    for ip in [
        "0.0.0.0/0",
        "10.20.1.0/24",
        "10.21.1.1/32",
        "10.0.0.0/8",
        "169.254.0.1/32",
        "192.168.0.0/15",
        "192.168.1.4/24",
        "8.8.8.8/32",
        "192.168.1.0/024",
        "2001:db8::/32",
    ] {
        assert!(SubnetPrefix::private(ip, OVERLAY).is_none(), "{ip}");
    }
    assert!(SubnetPrefix::private("192.168.1.9/32", OVERLAY)
        .unwrap()
        .unicast("192.168.1.9"));
}
