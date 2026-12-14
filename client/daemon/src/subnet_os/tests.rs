use super::*;
use std::sync::{Arc, Mutex};

const LAN: &str = "default via 192.168.50.1 dev br-lan\n192.168.50.0/24 dev br-lan proto kernel scope link src 192.168.50.2\nlocal 192.168.50.2 dev br-lan table local proto kernel scope host src 192.168.50.2\nbroadcast 192.168.50.255 dev br-lan table local proto kernel scope link src 192.168.50.2\n";
const REMOTE: &str = "default via 172.22.0.1 dev eth0\n172.22.0.0/24 dev eth0 proto kernel scope link src 172.22.0.3\n";
const PREFIX: &str = "192.168.50.0/24";
const OVERLAY: &str = "10.20.0.0/16";

fn client(prefix: &str) -> SubnetSpec {
    SubnetSpec::Client {
        tun: "p2wlan0".into(),
        prefix: prefix.into(),
        overlay: OVERLAY.into(),
    }
}

fn gateway(prefix: &str) -> SubnetSpec {
    SubnetSpec::Gateway {
        tun: "p2wlan0".into(),
        lan: "br-lan".into(),
        prefix: prefix.into(),
        overlay: OVERLAY.into(),
    }
}

#[derive(Default)]
struct Fixture {
    inventory: String,
    route: String,
    table: String,
    script: String,
    changes: Vec<String>,
    simulate_timeout: bool,
    simulate_denial: bool,
    forwarding_disabled: bool,
    policy_conflict: bool,
    pause: Option<(oneshot::Sender<()>, oneshot::Receiver<()>)>,
    removed: Option<oneshot::Sender<()>>,
}

#[derive(Clone, Default)]
struct Mock(Arc<Mutex<Fixture>>);

impl Mock {
    fn new(inventory: &str) -> Self {
        let m = Self::default();
        m.0.lock().unwrap().inventory = inventory.into();
        m
    }

    fn changes(&self) -> Vec<String> {
        self.0.lock().unwrap().changes.clone()
    }
}

impl Runner for Mock {
    async fn run(&mut self, command: Op<'_>) -> OsResult<String> {
        if matches!(command, Op::Route { add: true, .. }) {
            let pause = self.0.lock().unwrap().pause.take();
            if let Some((ready, release)) = pause {
                let _ = ready.send(());
                let _ = release.await;
            }
        }
        let mut state = self.0.lock().unwrap();
        match command {
            Op::VerifyTun(name) => assert_eq!(name, "p2wlan0"),
            Op::VerifyForwarding if state.forwarding_disabled => {
                return Err("subnet_forwarding_disabled")
            }
            Op::VerifyForwarding => {}
            Op::PolicyRules if state.policy_conflict => return Ok("0: from all lookup local\n1: from all lookup vpn\n32766: from all lookup main\n".into()),
            Op::PolicyRules => return Ok("0: from all lookup local\n32766: from all lookup main\n32767: from all lookup default\n".into()),
            Op::Inventory => return Ok(format!("{}{}", state.inventory, state.route)),
            Op::Route {
                add,
                prefix,
                tun,
                metric,
            } => {
                if add {
                    if state.simulate_denial {
                        return Err("subnet_ip_failed");
                    }
                    state.route =
                        format!("{prefix} dev {tun} proto static scope link metric {metric}\n");
                    state.changes.push(format!("add {prefix}"));
                    if state.simulate_timeout {
                        return Err("subnet_command_timeout");
                    }
                } else {
                    assert_eq!(
                        state.route,
                        format!("{prefix} dev {tun} proto static scope link metric {metric}\n")
                    );
                    state.route.clear();
                    state.changes.push(format!("del {prefix}"));
                    if let Some(done) = state.removed.take() {
                        let _ = done.send(());
                    }
                }
            }
            Op::Firewall(script) if script.starts_with("create") => {
                let name = script.split_ascii_whitespace().nth(3).unwrap();
                assert!(name.starts_with("p2wlan_s_"));
                assert!(state.table.is_empty());
                state.table = name.into();
                state.script = script.into();
                state.changes.push("create".into());
            }
            Op::Firewall(script) => {
                assert_eq!(script, format!("delete table ip {}\n", state.table));
                state.script.clear();
                state.table.clear();
                state.changes.push("delete".into());
            }
            Op::Tables => return Ok(format!("table ip other\ntable ip {}\n", state.table)),
            Op::Snapshot(name) if name == state.table => return Ok(state.script.clone()),
            Op::Snapshot(_) => return Err("subnet_nft_failed"),
        }
        Ok(String::new())
    }
}

fn worker(host: Mock) -> SubnetOs {
    SubnetOs {
        sender: Some(start_worker(host).unwrap()),
    }
}

#[test]
fn subnet_os_rejects_noncanonical_reserved_and_unsafe_values() {
    for invalid in [
        "0.0.0.0/0",
        "10.0.0.0/8",
        "10.20.0.1/32",
        "10.21.0.0/16",
        "192.168.50.2/24",
        "192.168.50.2",
        "192.168.50.0/+24",
        "172.32.0.0/12",
        "192.168.50.0/24; drop",
        "192.168.50.0/33",
        "::/0",
    ] {
        assert!(route::validate(&client(invalid)).is_err(), "{invalid}");
    }
    for bad in [
        "",
        "lo",
        "/dev",
        "wlan*",
        "p2wlan0",
        "eth0;",
        "x\n",
        "br-lan\"",
        "../x",
        "0123456789012345",
    ] {
        let mut spec = gateway(PREFIX);
        if let SubnetSpec::Gateway { lan, .. } = &mut spec {
            *lan = bad.into();
        }
        assert_eq!(
            route::validate(&spec),
            Err("subnet_invalid_interface"),
            "{bad}"
        );
    }
}

#[test]
fn subnet_os_conflict_checks_cover_local_hosts_and_other_vpns() {
    let candidate = client(PREFIX);
    for inv in [
        LAN,
        "192.168.0.0/16 dev vpn0 table 77",
        "unreachable 192.168.50.4/32 metric 100",
        "local 192.168.50.7 dev lo table local",
        "192.168.50.5 via 192.168.40.7 dev eth0",
        "192.168.50.128/25 dev tun0",
        "192.168.50.0/24 dev p2wlan0",
    ] {
        assert_eq!(
            route::preflight(&candidate, inv, None),
            Err("subnet_route_conflict"),
            "{inv}"
        );
    }
    assert!(route::preflight(&candidate, "not-a-route", None).is_err());
    assert!(route::preflight(&candidate, REMOTE, None).is_ok());
    assert!(route::preflight(&gateway(PREFIX), LAN, None).is_ok());
    assert!(route::preflight(&gateway("192.168.50.9/32"), LAN, None).is_ok());
    assert!(route::preflight(&gateway("192.168.50.2/32"), LAN, None).is_err());
    assert!(route::preflight(&gateway(PREFIX), REMOTE, None).is_err());
    assert!(route::preflight(
        &gateway(PREFIX),
        &format!("{LAN}192.168.50.10 via 172.16.1.1 dev wan"),
        None
    )
    .is_err());
    assert!(route::preflight(
        &gateway(PREFIX),
        "192.168.50.0/24 via 172.16.1.1 dev br-lan",
        None
    )
    .is_err());
}

#[tokio::test]
async fn subnet_os_renewal_replacement_and_tombstone() {
    let mock = Mock::new(REMOTE);
    let mut os = worker(mock.clone());
    os.apply(1, client(PREFIX)).await.unwrap();
    os.apply(1, client(PREFIX)).await.unwrap();
    os.apply(2, client(PREFIX)).await.unwrap();
    assert_eq!(mock.changes(), ["add 192.168.50.0/24"]);
    assert_eq!(
        os.apply(2, client("192.168.12.0/24")).await,
        Err("subnet_stale_generation")
    );
    os.apply(3, client("192.168.12.0/24")).await.unwrap();
    assert_eq!(os.revoke(2).await, Err("subnet_stale_generation"));
    os.revoke(3).await.unwrap();
    os.revoke(3).await.unwrap();
    assert_eq!(
        os.apply(3, client(PREFIX)).await,
        Err("subnet_stale_generation")
    );
    assert_eq!(
        mock.changes(),
        [
            "add 192.168.50.0/24",
            "del 192.168.50.0/24",
            "add 192.168.12.0/24",
            "del 192.168.12.0/24"
        ]
    );
}

#[tokio::test]
async fn subnet_os_only_removes_owned_route_on_network_change() {
    let mock = Mock::new(REMOTE);
    let mut os = worker(mock.clone());
    os.apply(1, client(PREFIX)).await.unwrap();
    mock.0.lock().unwrap().inventory = LAN.into();
    assert_eq!(
        os.apply(1, client(PREFIX)).await,
        Err("subnet_route_conflict")
    );
    assert_eq!(
        mock.changes(),
        ["add 192.168.50.0/24", "del 192.168.50.0/24"]
    );
    mock.0.lock().unwrap().inventory = REMOTE.into();
    os.apply(1, client(PREFIX)).await.unwrap();
    mock.0.lock().unwrap().route =
        "192.168.50.0/24 dev p2wlan0 proto static scope link metric 120\n".into();
    os.revoke(2).await.unwrap();
    assert_eq!(mock.changes().len(), 3);
    assert!(!mock.0.lock().unwrap().route.is_empty());
}

#[tokio::test]
async fn subnet_os_rolls_back_uncertain_add_but_never_adopts_another_route() {
    let mock = Mock::new(REMOTE);
    let mut os = worker(mock.clone());
    mock.0.lock().unwrap().simulate_denial = true;
    assert_eq!(os.apply(1, client(PREFIX)).await, Err("subnet_ip_failed"));
    assert!(mock.changes().is_empty());
    mock.0.lock().unwrap().simulate_denial = false;
    mock.0.lock().unwrap().simulate_timeout = true;
    assert_eq!(
        os.apply(1, client(PREFIX)).await,
        Err("subnet_command_timeout")
    );
    assert_eq!(
        mock.changes(),
        ["add 192.168.50.0/24", "del 192.168.50.0/24"]
    );
}

#[tokio::test]
async fn subnet_os_gateway_has_narrow_snat_input_and_forward_guards() {
    let mock = Mock::new(LAN);
    let mut os = worker(mock.clone());
    mock.0.lock().unwrap().forwarding_disabled = true;
    assert_eq!(
        os.apply(1, gateway(PREFIX)).await,
        Err("subnet_forwarding_disabled")
    );
    assert!(mock.changes().is_empty());
    mock.0.lock().unwrap().forwarding_disabled = false;
    os.apply(1, gateway(PREFIX)).await.unwrap();
    os.apply(1, gateway(PREFIX)).await.unwrap();
    let script = mock.0.lock().unwrap().script.clone();
    assert!(script.contains(r#"input_guard iif "p2wlan0" ip daddr 192.168.50.0/24 drop"#));
    assert!(script.contains(
        r#"iif "p2wlan0" oif "br-lan" ip saddr 10.20.0.0/16 ip daddr 192.168.50.0/24 masquerade"#
    ));
    assert!(script.contains(r#"forward_guard iif "p2wlan0" drop"#));
    assert!(script.contains(r#"forward_guard oif "p2wlan0" drop"#));
    assert!(script.contains("ct status snat ct state established accept"));
    assert!(!script.contains("flush") && !script.contains("fw4"));
    os.revoke(2).await.unwrap();
    assert_eq!(mock.changes(), ["create", "delete"]);
}

#[tokio::test]
async fn subnet_os_changed_foreign_table_not_deleted() {
    let mock = Mock::new(LAN);
    let mut os = worker(mock.clone());
    os.apply(1, gateway(PREFIX)).await.unwrap();
    mock.0.lock().unwrap().script = "operator has replaced our table".into();
    assert_eq!(os.revoke(2).await, Err("subnet_firewall_replaced"));
    assert_eq!(mock.changes(), ["create"]);
}

#[tokio::test]
async fn subnet_os_drop_after_cancelled_apply_cleans_late_kernel_success() {
    let mock = Mock::new(REMOTE);
    let (ready, ready_rx) = oneshot::channel();
    let (release, release_rx) = oneshot::channel();
    let (done, done_rx) = oneshot::channel();
    mock.0.lock().unwrap().pause = Some((ready, release_rx));
    mock.0.lock().unwrap().removed = Some(done);
    let mut os = worker(mock.clone());
    let task = tokio::spawn(async move { os.apply(1, client(PREFIX)).await });
    tokio::time::timeout(Duration::from_secs(3), ready_rx)
        .await
        .unwrap()
        .unwrap();
    task.abort();
    assert!(task.await.unwrap_err().is_cancelled());
    release.send(()).unwrap();
    tokio::time::timeout(Duration::from_secs(3), done_rx)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        mock.changes(),
        ["add 192.168.50.0/24", "del 192.168.50.0/24"]
    );
}

#[tokio::test]
async fn subnet_os_holds_gateway_guard_until_explicit_revoke_after_failed_refresh() {
    let mock = Mock::new(LAN);
    let mut os = worker(mock.clone());
    os.apply(1, gateway(PREFIX)).await.unwrap();
    mock.0.lock().unwrap().forwarding_disabled = true;
    assert_eq!(
        os.apply(2, gateway(PREFIX)).await,
        Err("subnet_forwarding_disabled")
    );
    assert_eq!(mock.changes(), ["create"]);
    os.revoke(3).await.unwrap();
    assert_eq!(mock.changes(), ["create", "delete"]);
}

#[tokio::test]
async fn subnet_os_custom_policy_cannot_redirect_selected_client_subnet() {
    assert!(route::check_rules("0: from all lookup 255\n32766: from all lookup 254\n").is_ok());
    assert!(route::check_rules(
        "0: from all lookup local\n32766: from all lookup main suppress_prefixlength 24"
    )
    .is_err());
    let mock = Mock::new(REMOTE);
    let mut os = worker(mock.clone());
    os.apply(1, client(PREFIX)).await.unwrap();
    mock.0.lock().unwrap().policy_conflict = true;
    assert_eq!(
        os.apply(2, client(PREFIX)).await,
        Err("subnet_policy_conflict")
    );
    assert_eq!(
        mock.changes(),
        ["add 192.168.50.0/24", "del 192.168.50.0/24"]
    );
    assert_eq!(
        os.apply(3, client(PREFIX)).await,
        Err("subnet_policy_conflict")
    );
    assert_eq!(mock.changes().len(), 2);
}
