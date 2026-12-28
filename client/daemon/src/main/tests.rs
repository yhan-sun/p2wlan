use super::*;
use clap::Parser;

fn test_cli(control: Option<&str>, network: Option<&str>) -> Cli {
    Cli {
        build_info: false,
        overlay_burst: 0,
        config: PathBuf::from("p2wlan-config.json"),
        init: false,
        control: control.map(ToString::to_string),
        network: network.map(ToString::to_string),
        status: false,
        token_file: None,
        token_stdin: false,
        interface: None,
        address: None,
        manual: false,
        managed: false,
        netmask: None,
        mtu: None,
        fec_mode: None,
        compression: None,
        qos: None,
        heartbeat_interval: None,
        udp_bind: None,
        udp_advertise: None,
        stun: None,
        udp_observer: None,
        stun_timeout_ms: None,
        punch_interval_ms: None,
        punch_attempts: None,
        socket_pool: None,
        keepalive_interval_secs: None,
        relay: None,
        allow_insecure_plaintext_relay: false,
        relay_regions: None,
        relay_selection_timeout_ms: None,
        relay_startup_timeout_ms: None,
        diagnostics_bind: None,
        #[cfg(target_os = "windows")]
        wake_allow_remote: None,
        diagnostics_disable: false,
        prefer_relay: false,
        prefer_direct: false,
        relay_only: false,
        fresh_mapping_harness_loopback: false,
        hard_hard_experiment_only: false,
        no_host_candidates: false,
        disable_fresh_mapping_punch: false,
        disable_predicted_candidates: false,
        disable_birthday_probing: false,
        validate_overlay: false,
        overlay_start_gate_file: None,

        overlay_any_path: false,

        proxy_mode: None,
        device_name: None,
        diagnostics_url: None,
        diagnostics_client_sid: None,
        windows_service: false,
        windows_service_name: None,
        log_file: None,
    }
}

#[test]
fn plaintext_relay_requires_explicit_daemon_flag() {
    let mut config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    let mut args = vec!["p2wlan-daemon", "--relay", "tcp://127.0.0.1:18081"];
    let cli = Cli::try_parse_from(&args).unwrap();
    apply_cli_overrides(&mut config, &cli);
    assert!(!config.relay.allow_insecure_plaintext);

    args.push("--allow-insecure-plaintext-relay");
    let cli = Cli::try_parse_from(&args).unwrap();
    apply_cli_overrides(&mut config, &cli);
    assert!(config.relay.allow_insecure_plaintext);
}

#[test]
fn overlay_start_gate_requires_overlay_validation() {
    assert!(Cli::try_parse_from(["p2wlan-daemon", "--overlay-start-gate-file", "gate",]).is_err());

    let cli = Cli::try_parse_from([
        "p2wlan-daemon",
        "--validate-overlay",
        "--overlay-start-gate-file",
        "gate",
    ])
    .unwrap();
    assert_eq!(cli.overlay_start_gate_file, Some(PathBuf::from("gate")));
}

#[test]
fn overlay_start_gate_is_runtime_only() {
    let mut config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    let mut cli = test_cli(None, None);
    cli.validate_overlay = true;
    cli.overlay_start_gate_file = Some(PathBuf::from("business-validation.start-gate"));

    apply_cli_overrides(&mut config, &cli);

    assert!(config.network.validate_overlay);
    assert_eq!(
        config.network.overlay_start_gate_file,
        Some(PathBuf::from("business-validation.start-gate"))
    );
    let persisted = serde_json::to_value(&config.network).unwrap();
    assert!(persisted.get("overlay_start_gate_file").is_none());
}

#[test]
fn explicit_control_and_network_override_loaded_config() {
    let mut config = Config::generate_default("https://old.example", "old-net").unwrap();
    let cli = test_cli(Some("http://127.0.0.1:18080"), Some("default"));

    apply_cli_overrides(&mut config, &cli);

    assert_eq!(config.control.server_url, "http://127.0.0.1:18080");
    assert_eq!(config.network.network_id, "default");
}

#[test]
fn omitted_control_and_network_preserve_loaded_config() {
    let mut config = Config::generate_default("https://old.example", "old-net").unwrap();
    let cli = test_cli(None, None);

    apply_cli_overrides(&mut config, &cli);

    assert_eq!(config.control.server_url, "https://old.example");
    assert_eq!(config.network.network_id, "old-net");
}

#[test]
fn traversal_ablation_flags_disable_only_the_requested_strategies() {
    let mut config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    let mut cli = test_cli(None, None);
    cli.disable_fresh_mapping_punch = true;
    cli.disable_predicted_candidates = true;
    cli.disable_birthday_probing = true;

    apply_cli_overrides(&mut config, &cli);

    assert!(!config.network.fresh_mapping_punch_enabled);
    assert!(!config.network.predicted_candidates_enabled);
    assert!(!config.network.birthday_probing_enabled);
}

#[test]
fn hard_hard_experiment_lane_is_explicit_and_runtime_only() {
    let mut config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    assert!(!config.network.hard_hard_experiment_only);
    let mut cli = test_cli(None, None);
    cli.hard_hard_experiment_only = true;

    apply_cli_overrides(&mut config, &cli);

    assert!(config.network.hard_hard_experiment_only);
    let persisted = serde_json::to_value(&config.network).unwrap();
    assert!(persisted.get("hard_hard_experiment_only").is_none());
}

#[test]
fn prefer_relay_keeps_background_direct_upgrade_enabled() {
    let mut config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    config.relay.prefer_direct = false;
    let mut cli = test_cli(None, None);
    cli.prefer_relay = true;

    apply_cli_overrides(&mut config, &cli);

    assert!(config.relay.prefer_direct);
    assert_eq!(config.relay.path_policy, PathPolicy::Auto);

    let mut relay_only_config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    let mut relay_only_cli = test_cli(None, None);
    relay_only_cli.relay_only = true;

    apply_cli_overrides(&mut relay_only_config, &relay_only_cli);

    assert!(!relay_only_config.relay.prefer_direct);
    assert_eq!(relay_only_config.relay.path_policy, PathPolicy::RelayOnly);

    let mut sticky_config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    sticky_config.relay.path_policy = PathPolicy::RelayOnly;
    let mut direct_cli = test_cli(None, None);
    direct_cli.prefer_direct = true;
    apply_cli_overrides(&mut sticky_config, &direct_cli);
    assert!(sticky_config.relay.prefer_direct);
    assert_eq!(sticky_config.relay.path_policy, PathPolicy::DirectFirst);
}

#[test]
fn network_arguments_override_generated_config() {
    let mut config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    let cli = Cli {
        build_info: false,
        overlay_burst: 0,
        config: PathBuf::from("p2wlan-config.json"),
        init: false,
        control: Some("http://127.0.0.1".to_string()),
        network: Some("default".to_string()),
        status: false,
        token_file: None,
        token_stdin: false,
        interface: None,
        address: None,
        manual: false,
        managed: false,
        netmask: Some("255.255.255.255".to_string()),
        mtu: None,
        fec_mode: None,
        compression: None,
        qos: None,
        heartbeat_interval: None,
        udp_bind: None,
        udp_advertise: None,
        stun: None,
        udp_observer: None,
        stun_timeout_ms: None,
        punch_interval_ms: None,
        punch_attempts: None,
        socket_pool: Some("3".to_string()),
        keepalive_interval_secs: None,
        relay: Some("cn-east@127.0.0.1:8080,us-west@127.0.0.1:8081".to_string()),
        allow_insecure_plaintext_relay: false,
        relay_regions: Some("cn-east,us-west".to_string()),
        relay_selection_timeout_ms: Some(750),
        relay_startup_timeout_ms: None,
        diagnostics_bind: None,
        #[cfg(target_os = "windows")]
        wake_allow_remote: None,
        diagnostics_disable: false,
        prefer_relay: false,
        prefer_direct: false,
        relay_only: false,
        fresh_mapping_harness_loopback: false,
        hard_hard_experiment_only: false,
        no_host_candidates: false,
        disable_fresh_mapping_punch: false,
        disable_predicted_candidates: false,
        disable_birthday_probing: false,
        validate_overlay: false,
        overlay_start_gate_file: None,

        overlay_any_path: false,

        proxy_mode: None,
        device_name: None,
        diagnostics_url: None,
        diagnostics_client_sid: None,
        windows_service: false,
        windows_service_name: None,
        log_file: None,
    };

    apply_cli_overrides(&mut config, &cli);

    assert_eq!(config.network.netmask, "255.255.255.255");
    assert_eq!(
        config.relay.servers,
        vec![
            "cn-east@127.0.0.1:8080".to_string(),
            "us-west@127.0.0.1:8081".to_string()
        ]
    );
    assert_eq!(config.relay.preferred_regions, vec!["cn-east", "us-west"]);
    assert_eq!(config.relay.selection_timeout_ms, 750);
    assert!(config.network.socket_pool_enabled);
    assert_eq!(config.network.socket_pool_size, 3);
}

#[test]
fn test_validate_cli_invalid_cases() {
    // Create base Cli
    let base_cli = Cli {
        build_info: false,
        overlay_burst: 0,
        config: PathBuf::from("p2wlan-config.json"),
        init: false,
        control: Some("https://control.p2wlan.io".to_string()),
        network: Some("default".to_string()),
        status: false,
        token_file: None,
        token_stdin: false,
        interface: None,
        address: None,
        manual: false,
        managed: false,
        netmask: None,
        mtu: None,
        fec_mode: None,
        compression: None,
        qos: None,
        heartbeat_interval: None,
        udp_bind: None,
        udp_advertise: None,
        stun: None,
        udp_observer: None,
        stun_timeout_ms: None,
        punch_interval_ms: None,
        punch_attempts: None,
        socket_pool: None,
        keepalive_interval_secs: None,
        relay: None,
        allow_insecure_plaintext_relay: false,
        relay_regions: None,
        relay_selection_timeout_ms: None,
        relay_startup_timeout_ms: None,
        diagnostics_bind: None,
        #[cfg(target_os = "windows")]
        wake_allow_remote: None,
        diagnostics_disable: false,
        prefer_relay: false,
        prefer_direct: false,
        relay_only: false,
        fresh_mapping_harness_loopback: false,
        hard_hard_experiment_only: false,
        no_host_candidates: false,
        disable_fresh_mapping_punch: false,
        disable_predicted_candidates: false,
        disable_birthday_probing: false,
        validate_overlay: false,
        overlay_start_gate_file: None,

        overlay_any_path: false,

        proxy_mode: None,
        device_name: None,
        diagnostics_url: None,
        diagnostics_client_sid: None,
        windows_service: false,
        windows_service_name: None,
        log_file: None,
    };

    // 1. Invalid control URL
    let mut cli = base_cli.clone();
    cli.control = Some("not-a-url".to_string());
    assert!(validate_cli(&cli).is_err());

    // 2. Invalid address
    let mut cli = base_cli.clone();
    cli.address = Some("999.999.999.999".to_string());
    assert!(validate_cli(&cli).is_err());

    // 3. Invalid netmask
    let mut cli = base_cli.clone();
    cli.netmask = Some("bad-netmask".to_string());
    assert!(validate_cli(&cli).is_err());

    // 4. Invalid MTU
    let mut cli = base_cli.clone();
    cli.mtu = Some(100);
    assert!(validate_cli(&cli).is_err());

    // 5. Invalid udp-bind
    let mut cli = base_cli.clone();
    cli.udp_bind = Some("bad-bind".to_string());
    assert!(validate_cli(&cli).is_err());

    // 6. Invalid udp-advertise
    let mut cli = base_cli.clone();
    cli.udp_advertise = Some("bad:99999".to_string());
    assert!(validate_cli(&cli).is_err());

    // 7. Invalid relay server endpoint format
    let mut cli = base_cli.clone();
    cli.relay = Some("bad:99999".to_string());
    assert!(validate_cli(&cli).is_err());

    let mut cli = base_cli.clone();
    cli.relay = Some("cn-east@bad:99999".to_string());
    assert!(validate_cli(&cli).is_err());

    // 8. Empty region in relay spec
    let mut cli = base_cli.clone();
    cli.relay = Some("@127.0.0.1:8080".to_string());
    assert!(validate_cli(&cli).is_err());

    // 9. Invalid control scheme (non-http/https)
    let mut cli = base_cli.clone();
    cli.control = Some("ftp://127.0.0.1".to_string());
    assert!(validate_cli(&cli).is_err());

    // Valid cases should pass
    let mut cli = base_cli.clone();
    cli.control = Some("http://127.0.0.1:18080".to_string());
    cli.address = Some("10.20.0.2".to_string());
    cli.netmask = Some("255.255.255.0".to_string());
    cli.mtu = Some(1420);
    cli.udp_bind = Some("0.0.0.0:51820".to_string());
    cli.udp_advertise = Some("203.0.113.10:51820".to_string());
    cli.stun = Some("stun.l.google.com:19302,stun.example.com:19302".to_string());
    cli.udp_observer = Some("127.0.0.1:18082".to_string());
    cli.relay = Some("cn-east@127.0.0.1:8080,us-west@127.0.0.1:8081".to_string());
    assert!(validate_cli(&cli).is_ok());

    cli.stun = Some("not-a-stun-server".to_string());
    assert!(validate_cli(&cli).is_err());

    cli.stun = None;
    cli.udp_observer = Some("bad-observer".to_string());
    assert!(validate_cli(&cli).is_err());

    cli.udp_observer = None;
    cli.socket_pool = Some("4".to_string());
    assert!(validate_cli(&cli).is_ok());
    cli.socket_pool = Some("5".to_string());
    assert!(validate_cli(&cli).is_err());

    cli.socket_pool = None;
    cli.manual = true;
    cli.managed = true;
    assert!(validate_cli(&cli).is_err());
}

#[test]
fn managed_argument_overrides_existing_manual_config() {
    let mut config = Config::generate_default("http://127.0.0.1", "default").unwrap();
    config.network.manual = true;

    let cli = Cli {
        build_info: false,
        overlay_burst: 0,
        config: PathBuf::from("p2wlan-config.json"),
        init: false,
        control: Some("http://127.0.0.1".to_string()),
        network: Some("default".to_string()),
        status: false,
        token_file: None,
        token_stdin: false,
        interface: None,
        address: None,
        manual: false,
        managed: true,
        netmask: None,
        mtu: None,
        fec_mode: None,
        compression: None,
        qos: None,
        heartbeat_interval: None,
        udp_bind: None,
        udp_advertise: None,
        stun: None,
        udp_observer: None,
        stun_timeout_ms: None,
        punch_interval_ms: None,
        punch_attempts: None,
        socket_pool: None,
        keepalive_interval_secs: None,
        relay: None,
        allow_insecure_plaintext_relay: false,
        relay_regions: None,
        relay_selection_timeout_ms: None,
        relay_startup_timeout_ms: None,
        diagnostics_bind: None,
        #[cfg(target_os = "windows")]
        wake_allow_remote: None,
        diagnostics_disable: false,
        prefer_relay: false,
        prefer_direct: false,
        relay_only: false,
        fresh_mapping_harness_loopback: false,
        hard_hard_experiment_only: false,
        no_host_candidates: false,
        disable_fresh_mapping_punch: false,
        disable_predicted_candidates: false,
        disable_birthday_probing: false,
        validate_overlay: false,
        overlay_start_gate_file: None,

        overlay_any_path: false,

        proxy_mode: None,
        device_name: None,
        diagnostics_url: None,
        diagnostics_client_sid: None,
        windows_service: false,
        windows_service_name: None,
        log_file: None,
    };

    apply_cli_overrides(&mut config, &cli);

    assert!(!config.network.manual);
}

#[test]
fn test_clap_parsing() {
    use clap::Parser;

    // Verify valid parsing
    let parsed = Cli::try_parse_from([
        "p2wlan-daemon",
        "--config",
        "custom.json",
        "--control",
        "http://127.0.0.1:8080",
        "--network",
        "testnet",
        "--init",
    ]);
    assert!(parsed.is_ok());
    let cli = parsed.unwrap();
    assert_eq!(cli.config, PathBuf::from("custom.json"));
    assert_eq!(cli.control.as_deref(), Some("http://127.0.0.1:8080"));
    assert_eq!(cli.network.as_deref(), Some("testnet"));
    assert!(cli.init);

    // Verify version and help parse cleanly
    let parsed_help = Cli::try_parse_from(["p2wlan-daemon", "--help"]);
    assert!(parsed_help.is_err()); // Clap returns an Error of kind DisplayHelp
    assert_eq!(
        parsed_help.unwrap_err().kind(),
        clap::error::ErrorKind::DisplayHelp
    );

    let relay_first = Cli::try_parse_from(["p2wlan-daemon", "--prefer-relay"]);
    assert!(relay_first.is_ok());
    let relay_only = Cli::try_parse_from(["p2wlan-daemon", "--relay-only"]);
    assert!(relay_only.is_ok());
    let conflicting_paths =
        Cli::try_parse_from(["p2wlan-daemon", "--prefer-relay", "--relay-only"]);
    assert!(conflicting_paths.is_err());

    let parsed_version = Cli::try_parse_from(["p2wlan-daemon", "--version"]);
    assert!(parsed_version.is_err());
    assert_eq!(
        parsed_version.unwrap_err().kind(),
        clap::error::ErrorKind::DisplayVersion
    );
}

#[test]
fn daemon_instance_lock_rejects_second_owner_for_same_config() {
    let unique = format!(
        "p2wlan-instance-lock-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    );
    let directory = std::env::temp_dir().join(unique);
    std::fs::create_dir_all(&directory).unwrap();
    let config_path = directory.join("p2wlan-config.json");
    std::fs::write(&config_path, b"{}").unwrap();

    let first = DaemonInstanceLock::acquire(&config_path).unwrap();
    let error = DaemonInstanceLock::acquire(&config_path).unwrap_err();
    assert!(error
        .to_string()
        .contains("another P2WLAN daemon is already running"));

    drop(first);
    assert!(DaemonInstanceLock::acquire(&config_path).is_ok());
    let _ = std::fs::remove_dir_all(directory);
}

fn diagnostics_test_config(directory: &std::path::Path) -> Config {
    let mut config =
        Config::generate_default("http://127.0.0.1:8080", "test").expect("default config");
    config.diagnostics.enabled = true;
    config.diagnostics.log_path = Some(directory.join("p2wlan-daemon.log"));
    config
}

#[test]
fn diagnostics_auth_is_not_touched_when_second_instance_loses_lock() {
    let directory = tempfile_directory("diagnostics-race");
    let config_path = directory.join("p2wlan-config.json");
    std::fs::write(&config_path, b"{}").unwrap();

    let first_lock = DaemonInstanceLock::acquire(&config_path).unwrap();
    let mut first_config = diagnostics_test_config(&directory);
    let first_guard = DiagnosticsAuthGuard::prepare(&mut first_config, &config_path, None)
        .unwrap()
        .expect("diagnostics enabled");
    let auth_path = first_guard.path.clone();
    let token_a = std::fs::read_to_string(&auth_path).unwrap();

    let second_lock = DaemonInstanceLock::acquire(&config_path);
    assert!(second_lock.is_err(), "the second daemon must lose the lock");
    assert_eq!(std::fs::read_to_string(&auth_path).unwrap(), token_a);

    drop(first_guard);
    assert!(
        !auth_path.exists(),
        "the owner guard removes its session file"
    );
    drop(first_lock);
    let _ = std::fs::remove_dir_all(directory);
}

#[test]
fn diagnostics_auth_guard_cleans_up_after_normal_error_and_unwind_paths() {
    let directory = tempfile_directory("diagnostics-cleanup");
    let config_path = directory.join("p2wlan-config.json");
    std::fs::write(&config_path, b"{}").unwrap();
    let lock = DaemonInstanceLock::acquire(&config_path).unwrap();

    let mut config = diagnostics_test_config(&directory);
    let path = {
        let guard = DiagnosticsAuthGuard::prepare(&mut config, &config_path, None)
            .unwrap()
            .expect("diagnostics enabled");
        let path = guard.path.clone();
        drop(guard);
        path
    };
    assert!(!path.exists(), "normal return must remove the auth file");

    let mut config = diagnostics_test_config(&directory);
    let (error_result, path) = diagnostics_scope_returns_error(&mut config, &config_path);
    assert!(error_result.is_err());
    assert!(
        !path.exists(),
        "error-path guard drop must remove the auth file"
    );

    let mut config = diagnostics_test_config(&directory);
    let path = directory.join("p2wlan-daemon.diag-auth");
    let unwind = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let _guard = DiagnosticsAuthGuard::prepare(&mut config, &config_path, None)
            .unwrap()
            .expect("diagnostics enabled");
        assert!(path.exists());
        panic!("controlled diagnostics panic");
    }));
    assert!(unwind.is_err());
    assert!(!path.exists(), "unwind must drop the auth guard");

    drop(lock);
    let _ = std::fs::remove_dir_all(directory);
}

#[tokio::test]
async fn diagnostics_auth_guard_repairs_missing_or_stale_file_while_running() {
    let directory = tempfile_directory("diagnostics-repair");
    let config_path = directory.join("p2wlan-config.json");
    std::fs::write(&config_path, b"{}").unwrap();
    let lock = DaemonInstanceLock::acquire(&config_path).unwrap();

    let mut config = diagnostics_test_config(&directory);
    let guard = DiagnosticsAuthGuard::prepare(&mut config, &config_path, None)
        .unwrap()
        .expect("diagnostics enabled");
    let path = guard.path.clone();
    let token = std::fs::read_to_string(&path).unwrap();

    std::fs::remove_file(&path).unwrap();
    wait_for_auth_file(&path, &token).await;

    std::fs::write(&path, b"stale-token").unwrap();
    wait_for_auth_file(&path, &token).await;

    drop(guard);
    assert!(
        !path.exists(),
        "shutdown must remove the repaired auth file"
    );
    drop(lock);
    let _ = std::fs::remove_dir_all(directory);
}

async fn wait_for_auth_file(path: &std::path::Path, expected: &str) {
    for _ in 0..30 {
        if std::fs::read_to_string(path)
            .map(|value| value == expected)
            .unwrap_or(false)
        {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    panic!("diagnostics auth file was not repaired: {}", path.display());
}

#[test]
fn diagnostics_auth_creation_fails_closed_when_runtime_directory_is_invalid() {
    let directory = tempfile_directory("diagnostics-fail-closed");
    let invalid_parent = directory.join("not-a-directory");
    std::fs::write(&invalid_parent, b"file").unwrap();
    let config_path = directory.join("p2wlan-config.json");
    std::fs::write(&config_path, b"{}").unwrap();

    let mut config = diagnostics_test_config(&invalid_parent);
    let result = DiagnosticsAuthGuard::prepare(&mut config, &config_path, None);
    assert!(result.is_err());
    assert!(config.diagnostics.auth_token.is_none());
    assert!(config.diagnostics.auth_token_path.is_none());

    let _ = std::fs::remove_dir_all(directory);
}

#[test]
fn one_time_launch_token_file_is_read_once_and_deleted() {
    let directory = tempfile_directory("launch-token");
    let path = directory.join("p2wlan-launch-test.token");
    std::fs::write(&path, b"launch-token\n").unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut permissions = std::fs::metadata(&path).unwrap().permissions();
        permissions.set_mode(0o600);
        std::fs::set_permissions(&path, permissions).unwrap();
    }

    let token = read_launch_token_file(&path).unwrap();
    assert_eq!(token, "launch-token");
    assert!(
        !path.exists(),
        "daemon must not retain the launch token file"
    );
    let _ = std::fs::remove_dir_all(directory);
}

#[test]
fn token_transport_cli_has_no_plaintext_token_argument() {
    let parsed = Cli::try_parse_from(["p2wlan-daemon", "--managed", "--token-stdin"])
        .expect("--token-stdin should be accepted");
    assert!(parsed.token_stdin);
    assert!(Cli::try_parse_from([
        "p2wlan-daemon",
        "--managed",
        "--token-stdin",
        "--token-file",
        "launch.token",
    ])
    .is_err());
    assert!(Cli::try_parse_from(["p2wlan-daemon", "--managed", "--token", "secret"]).is_err());
}

fn tempfile_directory(label: &str) -> std::path::PathBuf {
    let unique = format!(
        "p2wlan-{label}-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    );
    let directory = std::env::temp_dir().join(unique);
    std::fs::create_dir_all(&directory).unwrap();
    directory
}

fn diagnostics_scope_returns_error(
    config: &mut Config,
    config_path: &std::path::Path,
) -> (p2pnet_daemon::Result<()>, std::path::PathBuf) {
    let guard = DiagnosticsAuthGuard::prepare(config, config_path, None)
        .unwrap()
        .expect("diagnostics enabled");
    let path = guard.path.clone();
    let result = Err(DaemonError::Config("controlled runtime error".to_string()));
    (result, path)
}

include!("diagnostics_auth_tests.rs");
include!("runtime_directory_prepare_tests.rs");

#[cfg(target_os = "windows")]
#[test]
fn explicit_remote_wake_opt_out_updates_the_loaded_profile() {
    let mut config = Config::generate_default("https://control.example.com", "default").unwrap();
    assert!(!config.wake.allow_remote);
    apply_cli_overrides(
        &mut config,
        &Cli::try_parse_from(["p2wlan-daemon", "--wake-allow-remote", "true"]).unwrap(),
    );
    assert!(config.wake.allow_remote);
    apply_cli_overrides(&mut config, &test_cli(None, None));
    assert!(config.wake.allow_remote);
    apply_cli_overrides(
        &mut config,
        &Cli::try_parse_from(["p2wlan-daemon", "--wake-allow-remote", "false"]).unwrap(),
    );
    assert!(!config.wake.allow_remote);
}

#[test]
fn optional_transport_overrides_preserve_native_profile_and_validate_values() {
    let mut profile = Config::generate_default("https://control.invalid", "default").unwrap();
    profile.transport.fec_mode = FecMode::Strong;
    profile.transport.compression = CompressionMode::Off;
    profile.transport.enable_qos = false;
    let absent = Cli::try_parse_from(["p2wlan-daemon"]).unwrap();
    apply_runtime_transport_overrides(&mut profile, &absent);
    assert_eq!(profile.transport.fec_mode, FecMode::Strong);
    assert_eq!(profile.transport.compression, CompressionMode::Off);
    assert!(!profile.transport.enable_qos);

    let args = Cli::try_parse_from([
        "p2wlan-daemon",
        "--fec-mode",
        "auto",
        "--compression",
        "auto",
        "--qos",
        "true",
    ])
    .unwrap();
    // Fresh profile persisted by the runtime uses apply_cli_overrides only,
    // before the distinct runtime-only application.
    apply_cli_overrides(&mut profile, &args);
    assert_eq!(profile.transport.fec_mode, FecMode::Strong);
    assert_eq!(profile.transport.compression, CompressionMode::Off);
    assert!(!profile.transport.enable_qos);
    let mut runtime = profile.clone();
    apply_runtime_transport_overrides(&mut runtime, &args);
    assert_eq!(runtime.transport.fec_mode, FecMode::Auto);
    assert_eq!(runtime.transport.compression, CompressionMode::Auto);
    assert!(runtime.transport.enable_qos);
    let directory = tempfile::tempdir().unwrap();
    let file = directory.path().join("profile.json");
    profile.save_to_file(&file).unwrap();
    // Exercise the same clone-and-save path that persists Control-assigned
    // network settings during registration; only its transport preferences
    // return to profile values.
    let mut registered = runtime.clone();
    registered.network.virtual_ip = "10.20.0.17".into();
    registered.save_to_file(&file).unwrap();
    let saved = Config::load_from_file(&file).unwrap();
    assert_eq!(saved.network.virtual_ip, "10.20.0.17");
    assert_eq!(saved.transport.fec_mode, FecMode::Strong);
    assert_eq!(saved.transport.compression, CompressionMode::Off);
    assert!(!saved.transport.enable_qos);
    assert_eq!(registered.transport.fec_mode, FecMode::Auto);
    assert!(registered.transport.enable_qos);

    let subset = Cli::try_parse_from(["p2wlan-daemon", "--fec-mode", "light"]).unwrap();
    apply_runtime_transport_overrides(&mut profile, &subset);
    assert_eq!(profile.transport.fec_mode, FecMode::Light);
    assert_eq!(profile.transport.compression, CompressionMode::Off);
    assert!(!profile.transport.enable_qos);
    for invalid in [
        ["--fec-mode", "invalid"],
        ["--compression", "strong"],
        ["--qos", "unknown"],
    ] {
        assert!(Cli::try_parse_from(["p2wlan-daemon", invalid[0], invalid[1]]).is_err());
    }
    assert!(Cli::try_parse_from(["p2wlan-daemon", "--init", "--qos", "false"]).is_err());
}

include!("desktop_transport_contract_tests.rs");
