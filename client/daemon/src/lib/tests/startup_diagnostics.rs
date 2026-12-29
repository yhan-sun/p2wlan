use super::*;

const CHILD_CASE: &str = "P2WLAN_STARTUP_DIAGNOSTICS_TEST_CHILD";

fn isolated(test_name: &str, case: &str) {
    if std::env::var(CHILD_CASE).as_deref() == Ok(case) {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                match case {
                    "early-bind" => observe_early_diagnostics().await,
                    "rollback" => observe_startup_failure_rollback().await,
                    "unready-shutdown" => observe_unready_shutdown_rollback().await,
                    "parallel-isolation" => observe_parallel_gate_isolation().await,
                    _ => panic!("unknown startup diagnostics case"),
                }
            });
        return;
    }
    let mut child = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--exact", test_name, "--nocapture", "--test-threads=1"])
        .env(CHILD_CASE, case)
        .env("P2WLAN_DISABLE_TUN", "1")
        .env_remove("P2WLAN_OS_REQUEST_CONTROL_FD")
        .env_remove("P2WLAN_OS_REQUEST_CONTROL_SOCKET")
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    let end = Instant::now() + Duration::from_secs(60);
    let ended = loop {
        if child.try_wait().unwrap().is_some() {
            break true;
        }
        if Instant::now() >= end {
            child.kill().unwrap();
            break false;
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    let output = child.wait_with_output().unwrap();
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(
        stdout.contains("1 passed; 0 failed; 0 ignored"),
        "child did not execute its exact startup diagnostics control: status={} stdout={stdout} stderr={}",
        output.status,
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(
        ended && output.status.success(),
        "startup diagnostics child {case}: ended={ended} status={} stdout={} stderr={}",
        output.status,
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

fn diagnostics_config(port: u16) -> Config {
    let mut config =
        Config::generate_default("http://127.0.0.1:1", "startup-diagnostics-control").unwrap();
    config.config_path = None;
    config.network.manual = true;
    config.network.validate_overlay = false;
    config.network.udp_bind = "127.0.0.1:0".into();
    config.network.fresh_mapping_harness_loopback = true;
    config.network.upnp_enabled = false;
    config.network.socket_pool_enabled = false;
    config.network.stun_timeout_ms = 20;
    config.network.stun_servers = vec!["none".into()];
    config.network.udp_observers = vec!["none".into()];
    config.relay.servers.clear();
    config.relay.path_policy = PathPolicy::Auto;
    config.relay.prefer_direct = true;
    config.diagnostics.enabled = true;
    config.diagnostics.bind = format!("127.0.0.1:{port}");
    config.diagnostics.auth_token = Some("startup-diagnostics-test-token".into());
    config
}

fn unused_loopback_port() -> u16 {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.local_addr().unwrap().port()
}

async fn wait_for_tcp(port: u16, timeout: Duration) -> bool {
    let deadline = tokio::time::Instant::now() + timeout;
    loop {
        if tokio::net::TcpStream::connect(("127.0.0.1", port))
            .await
            .is_ok()
        {
            return true;
        }
        if tokio::time::Instant::now() >= deadline {
            return false;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
}

async fn diagnostics_request(port: u16, method: &str, path: &str, token: &str) -> (u16, String) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let mut stream = tokio::net::TcpStream::connect(("127.0.0.1", port))
        .await
        .expect("connect to diagnostics endpoint");
    let request = format!(
        "{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {token}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    );
    stream
        .write_all(request.as_bytes())
        .await
        .expect("write diagnostics request");
    let mut response = Vec::new();
    timeout(Duration::from_secs(5), stream.read_to_end(&mut response))
        .await
        .expect("diagnostics response deadline")
        .expect("read diagnostics response");
    let text = String::from_utf8_lossy(&response);
    let (head, body) = text.split_once("\r\n\r\n").unwrap_or((&text, ""));
    let status = head
        .lines()
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|code| code.parse::<u16>().ok())
        .expect("HTTP status line");
    (status, body.to_string())
}

async fn wait_for_tasks(
    manager: &Arc<crate::tasks::TaskManager>,
    required: &[&str],
    deadline: Duration,
) -> Vec<crate::tasks::TaskStatus> {
    timeout(deadline, async {
        loop {
            let statuses = manager.task_statuses().await;
            if required
                .iter()
                .all(|name| statuses.iter().any(|task| task.name == *name))
            {
                return statuses;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("bounded startup observation expired")
}

async fn observe_early_diagnostics() {
    let port = unused_loopback_port();
    let config = diagnostics_config(port);
    let mut daemon = Daemon::new(config);
    let manager = daemon.task_manager.clone();
    let shutdown = daemon.shutdown_tx.clone();
    let gate = daemon.install_startup_route_test_gate();
    let run = tokio::spawn(async move { daemon.run().await });

    timeout(Duration::from_secs(5), gate.reached.notified())
        .await
        .expect("startup did not reach the pre-route gate");
    assert!(
        wait_for_tcp(port, Duration::from_secs(2)).await,
        "diagnostics endpoint must be bound before the slow route work"
    );
    let (status, body) =
        diagnostics_request(port, "GET", "/health", "startup-diagnostics-test-token").await;
    assert_eq!(status, 200, "early diagnostics health body={body}");
    let (status, body) = diagnostics_request(
        port,
        "POST",
        "/routes/repair",
        "startup-diagnostics-test-token",
    )
    .await;
    assert_eq!(
        status, 503,
        "route repair must be rejected before startup ready: body={body}"
    );
    assert!(
        body.contains("startup_not_ready"),
        "unexpected early repair body={body}"
    );
    let (status, body) = diagnostics_request(
        port,
        "POST",
        "/speedtest?peer=peer1",
        "startup-diagnostics-test-token",
    )
    .await;
    assert_eq!(
        status, 503,
        "speedtest must be rejected before startup ready: body={body}"
    );
    assert!(
        body.contains("startup_not_ready"),
        "unexpected early speedtest body={body}"
    );

    gate.release.notify_one();
    let required = [
        "network-outbound",
        "relay-peer-validation",
        "relay-peer-probe",
        "handshake-maintenance",
    ];
    let startup = wait_for_tasks(&manager, &required, Duration::from_secs(8)).await;
    assert!(startup
        .iter()
        .any(|task| task.name == "diagnostics" && task.running));

    shutdown.send_replace(true);
    let result = timeout(Duration::from_secs(7), run)
        .await
        .expect("owned daemon did not join")
        .expect("daemon task panicked");
    result.expect("daemon returned an error");
    assert!(
        !wait_for_tcp(port, Duration::from_millis(300)).await,
        "diagnostics endpoint remained bound after daemon shutdown"
    );
}

async fn observe_startup_failure_rollback() {
    let port = unused_loopback_port();
    let mut config = diagnostics_config(port);
    config.network.udp_bind = "invalid-udp-bind".into();
    let mut daemon = Daemon::new(config);
    let manager = daemon.task_manager.clone();
    let result = timeout(Duration::from_secs(5), daemon.run())
        .await
        .expect("startup failure exceeded bounded timeout");
    assert!(result.is_err(), "invalid udp_bind must fail startup");
    assert!(
        !wait_for_tcp(port, Duration::from_millis(300)).await,
        "early diagnostics endpoint must be released on startup rollback"
    );
    assert!(
        std::net::TcpListener::bind(("127.0.0.1", port)).is_ok(),
        "diagnostics port must be immediately reusable after rollback"
    );
    let statuses = manager.task_statuses().await;
    assert!(
        statuses.is_empty(),
        "startup rollback must stop spawned tasks: {statuses:?}"
    );
}

async fn observe_unready_shutdown_rollback() {
    let port = unused_loopback_port();
    let config = diagnostics_config(port);
    let mut daemon = Daemon::new(config);
    let manager = daemon.task_manager.clone();
    let gate = daemon.install_startup_route_test_gate();
    let run = tokio::spawn(async move { daemon.run().await });

    timeout(Duration::from_secs(5), gate.reached.notified())
        .await
        .expect("startup did not reach the pre-route gate");
    assert!(wait_for_tcp(port, Duration::from_secs(2)).await);
    let (status, body) =
        diagnostics_request(port, "POST", "/shutdown", "startup-diagnostics-test-token").await;
    assert_eq!(status, 200, "shutdown during startup body={body}");

    gate.release.notify_one();
    let result = timeout(Duration::from_secs(7), run)
        .await
        .expect("early shutdown did not abort startup")
        .expect("daemon task panicked");
    result.expect("shutdown during startup must be a clean stop");
    assert!(
        !wait_for_tcp(port, Duration::from_millis(300)).await,
        "early diagnostics endpoint remained bound after startup shutdown rollback"
    );
    let statuses = manager.task_statuses().await;
    assert!(
        statuses.is_empty(),
        "startup shutdown rollback must stop spawned tasks: {statuses:?}"
    );
}

async fn observe_parallel_gate_isolation() {
    let port_a = unused_loopback_port();
    let mut daemon_a = Daemon::new(diagnostics_config(port_a));
    let gate_a = daemon_a.install_startup_route_test_gate();
    let shutdown_a = daemon_a.shutdown_tx.clone();
    let run_a = tokio::spawn(async move { daemon_a.run().await });
    timeout(Duration::from_secs(5), gate_a.reached.notified())
        .await
        .expect("gated daemon did not reach its route gate");
    assert!(wait_for_tcp(port_a, Duration::from_secs(2)).await);

    let mut config_b = diagnostics_config(unused_loopback_port());
    config_b.diagnostics.enabled = false;
    let mut daemon_b = Daemon::new(config_b);
    let manager_b = daemon_b.task_manager.clone();
    let shutdown_b = daemon_b.shutdown_tx.clone();
    let run_b = tokio::spawn(async move { daemon_b.run().await });
    let required = [
        "network-outbound",
        "relay-peer-validation",
        "relay-peer-probe",
        "handshake-maintenance",
    ];
    wait_for_tasks(&manager_b, &required, Duration::from_secs(5)).await;
    assert!(
        !run_a.is_finished(),
        "the gated daemon must still be waiting at its own instance-local gate"
    );

    shutdown_b.send_replace(true);
    timeout(Duration::from_secs(7), run_b)
        .await
        .expect("ungated parallel daemon did not stop")
        .expect("ungated daemon task panicked")
        .expect("ungated daemon returned an error");
    shutdown_a.send_replace(true);
    gate_a.release.notify_one();
    let result = timeout(Duration::from_secs(7), run_a)
        .await
        .expect("gated daemon did not stop after release")
        .expect("gated daemon task panicked");
    result.expect("gated daemon returned an error");
    assert!(!wait_for_tcp(port_a, Duration::from_millis(300)).await);
}

#[test]
fn diagnostics_bind_precedes_route_work_and_rolls_back_on_failure() {
    isolated(
        "tests::startup_diagnostics::diagnostics_bind_precedes_route_work_and_rolls_back_on_failure",
        "early-bind",
    );
}

#[test]
fn startup_failure_releases_early_diagnostics() {
    isolated(
        "tests::startup_diagnostics::startup_failure_releases_early_diagnostics",
        "rollback",
    );
}

#[test]
fn startup_shutdown_and_unready_control_requests_roll_back() {
    isolated(
        "tests::startup_diagnostics::startup_shutdown_and_unready_control_requests_roll_back",
        "unready-shutdown",
    );
}

#[test]
fn startup_route_gate_is_instance_local_under_parallel_daemons() {
    isolated(
        "tests::startup_diagnostics::startup_route_gate_is_instance_local_under_parallel_daemons",
        "parallel-isolation",
    );
}
