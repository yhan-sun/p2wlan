fn apply_cli_overrides(config: &mut Config, cli: &Cli) {
    if let Some(ref control) = cli.control {
        config.control.server_url = control.clone();
    }
    if let Some(ref network) = cli.network {
        config.network.network_id = network.clone();
    }
    if let Some(ref interface) = cli.interface {
        config.network.interface = interface.clone();
    }
    if let Some(ref address) = cli.address {
        config.network.virtual_ip = address.clone();
    }
    if cli.manual {
        config.network.manual = true;
    }
    if cli.managed {
        config.network.manual = false;
    }
    if let Some(ref netmask) = cli.netmask {
        config.network.netmask = netmask.clone();
    }
    if let Some(mtu) = cli.mtu {
        config.network.mtu = mtu;
    }
    if let Some(interval) = cli.heartbeat_interval {
        config.control.heartbeat_interval_secs = interval;
    }
    if let Some(ref udp_bind) = cli.udp_bind {
        config.network.udp_bind = udp_bind.clone();
    }
    if let Some(ref udp_advertise) = cli.udp_advertise {
        config.network.udp_advertise = Some(udp_advertise.clone());
    }
    if let Some(ref stun_servers) = cli.stun {
        config.network.stun_servers = stun_servers
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string)
            .collect();
    }
    if let Some(ref observers) = cli.udp_observer {
        config.network.udp_observers = observers
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string)
            .collect();
    }
    if let Some(timeout_ms) = cli.stun_timeout_ms {
        config.network.stun_timeout_ms = timeout_ms;
    }
    if let Some(interval_ms) = cli.punch_interval_ms {
        config.network.punch_interval_ms = interval_ms;
    }
    if let Some(attempts) = cli.punch_attempts {
        config.network.punch_attempts = attempts;
    }
    if let Some(ref socket_pool) = cli.socket_pool {
        if let Ok((enabled, count)) = parse_socket_pool_override(socket_pool) {
            config.network.socket_pool_enabled = enabled;
            config.network.socket_pool_size = count;
        }
    }
    if let Some(interval_secs) = cli.keepalive_interval_secs {
        config.network.keepalive_interval_secs = interval_secs;
    }
    if let Some(ref relay_servers) = cli.relay {
        config.relay.servers = relay_servers
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string)
            .collect();
    }
    if cli.allow_insecure_plaintext_relay {
        config.relay.allow_insecure_plaintext = true;
    }
    if let Some(ref preferred_regions) = cli.relay_regions {
        config.relay.preferred_regions = preferred_regions
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string)
            .collect();
    }
    if let Some(timeout_ms) = cli.relay_selection_timeout_ms {
        config.relay.selection_timeout_ms = timeout_ms;
    }
    if let Some(timeout_ms) = cli.relay_startup_timeout_ms {
        config.relay.relay_startup_timeout_ms = timeout_ms;
    }
    if let Some(ref bind) = cli.diagnostics_bind {
        config.diagnostics.enabled = true;
        config.diagnostics.bind = bind.clone();
    }
    #[cfg(target_os = "windows")]
    if let Some(allow_remote) = cli.wake_allow_remote {
        config.wake.allow_remote = allow_remote;
    }
    if cli.diagnostics_disable {
        config.diagnostics.enabled = false;
    }
    if cli.relay_only {
        config.relay.prefer_direct = false;
        config.relay.path_policy = PathPolicy::RelayOnly;
    } else if cli.prefer_direct {
        config.relay.prefer_direct = true;
        config.relay.path_policy = PathPolicy::DirectFirst;
    } else if cli.prefer_relay {
        // Explicit compatibility mode: do not disable eventual Direct upgrade.
        config.relay.prefer_direct = true;
        config.relay.path_policy = PathPolicy::Auto;
    }
    if cli.fresh_mapping_harness_loopback {
        config.network.fresh_mapping_harness_loopback = true;
    }
    if cli.hard_hard_experiment_only {
        config.network.hard_hard_experiment_only = true;
    }
    if cli.no_host_candidates {
        config.network.gather_host_candidates = false;
    }
    if cli.disable_fresh_mapping_punch {
        config.network.fresh_mapping_punch_enabled = false;
    }
    if cli.disable_predicted_candidates {
        config.network.predicted_candidates_enabled = false;
    }
    if cli.disable_birthday_probing {
        config.network.birthday_probing_enabled = false;
    }
    if cli.validate_overlay {
        config.network.validate_overlay = true;
    }
    if let Some(ref gate_file) = cli.overlay_start_gate_file {
        config.network.validate_overlay = true;
        config.network.overlay_start_gate_file = Some(gate_file.clone());
    }
    if cli.overlay_any_path {
        config.network.overlay_any_path = true;
    }
    if cli.overlay_burst > 0 {
        config.network.overlay_burst = cli.overlay_burst;
    }
    if let Some(ref mode) = cli.proxy_mode {
        config.control.proxy_mode = match mode.as_str() {
            "environment" => ControlProxyMode::Environment,
            _ => ControlProxyMode::Direct,
        };
    }
    if let Some(ref name) = cli.device_name {
        config.node.device_name = name.clone();
    }
}

fn validate_room_profile_overrides(config: &Config, cli: &Cli) -> Result<(), DaemonError> {
    let next_network = cli.network.as_deref().unwrap_or(&config.network.network_id);
    let room = config.network.network_id.starts_with("room-") || next_network.starts_with("room-");
    if room
        && (next_network != config.network.network_id
            || cli.control.as_deref().is_some_and(|server| {
                server.trim_end_matches('/') != config.control.server_url.trim_end_matches('/')
            }))
    {
        return Err(DaemonError::Config("Room identities cannot be moved between networks or control servers; use a separate --config profile".into()));
    }
    if room && (cli.manual || cli.address.is_some()) {
        return Err(DaemonError::Config(
            "Room addresses must be assigned by the control server".into(),
        ));
    }
    Ok(())
}

// These desktop launch overrides intentionally do not participate in the
// persisted config initialization. Removing a GUI override must restore the
// profile file's native value, including any explicit CLI changes.
fn apply_runtime_transport_overrides(config: &mut Config, cli: &Cli) {
    config.apply_runtime_transport_overrides(cli.fec_mode, cli.compression, cli.qos);
}

fn parse_fec_override(value: &str) -> Result<FecMode, &'static str> {
    match value {
        "auto" => Ok(FecMode::Auto),
        "off" => Ok(FecMode::Off),
        "light" => Ok(FecMode::Light),
        "strong" => Ok(FecMode::Strong),
        _ => Err("FEC must be auto, off, light, or strong"),
    }
}

fn parse_compression_override(value: &str) -> Result<CompressionMode, &'static str> {
    match value {
        "auto" => Ok(CompressionMode::Auto),
        "off" => Ok(CompressionMode::Off),
        _ => Err("compression must be auto or off"),
    }
}
