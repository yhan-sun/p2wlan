/// Parse the normalized `a.b.c.d/prefix` destination prefix used by the
/// route manager into an IPv4 network address and prefix length.
#[cfg(any(target_os = "windows", test))]
fn parse_destination_prefix(value: &str) -> crate::Result<(Ipv4Addr, u8)> {
    let (address, prefix) = value.split_once('/').ok_or_else(|| {
        crate::DaemonError::Network(format!("invalid destination prefix: {value}"))
    })?;
    let network: Ipv4Addr = address
        .parse()
        .map_err(|_| crate::DaemonError::Network(format!("invalid destination prefix: {value}")))?;
    let prefix: u8 = prefix
        .parse()
        .map_err(|_| crate::DaemonError::Network(format!("invalid destination prefix: {value}")))?;
    if prefix > 32 {
        return Err(crate::DaemonError::Network(format!(
            "invalid destination prefix: {value}"
        )));
    }
    Ok((network, prefix))
}

/// Read the live IPv4 routing table through the Windows IP Helper API and
/// return every interface alias that owns `destination_prefix`.
///
/// This is the fast path used by `/routes/verify`: it queries the forwarding
/// table in-process instead of spawning a fresh `powershell.exe` for every
/// request, which used to take 4-15 seconds and repeatedly exceed the
/// client's 3.5 second read budget.
#[cfg(target_os = "windows")]
fn windows_get_route_aliases_native(destination_prefix: &str) -> crate::Result<Vec<String>> {
    use std::ffi::c_void;
    use windows_sys::Win32::Foundation::NO_ERROR;
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        FreeMibTable, GetIfEntry2, GetIpForwardTable2, MIB_IF_ROW2, MIB_IPFORWARD_TABLE2,
    };
    use windows_sys::Win32::Networking::WinSock::AF_INET;

    let (network, prefix_len) = parse_destination_prefix(destination_prefix)?;
    // IP Helper stores the IPv4 address in `SOCKADDR_IN.sin_addr.S_addr` in
    // network byte order. Reading that field as a native u32 on little-endian
    // Windows yields the bytes reversed, so build the comparison value from
    // the address octets in little-endian order. Using `u32::from(network)`
    // here would never match and would turn every healthy route into Missing.
    let target: u32 = u32::from_le_bytes(network.octets());

    let mut table: *mut MIB_IPFORWARD_TABLE2 = std::ptr::null_mut();
    let status = unsafe { GetIpForwardTable2(AF_INET, &mut table) };
    if status != NO_ERROR {
        return Err(crate::DaemonError::Network(format!(
            "GetIpForwardTable2 failed for {destination_prefix}: status={status}"
        )));
    }

    // IP Helper allocates the table with LocalAlloc; always release it,
    // including on an interface-name conversion failure.
    struct TableGuard(*mut MIB_IPFORWARD_TABLE2);
    impl Drop for TableGuard {
        fn drop(&mut self) {
            unsafe { FreeMibTable(self.0 as *const c_void) };
        }
    }
    let _table_guard = TableGuard(table);

    let mut aliases = Vec::new();
    unsafe {
        let count = (*table).NumEntries as usize;
        let rows = std::slice::from_raw_parts((*table).Table.as_ptr(), count);
        for row in rows {
            if row.DestinationPrefix.Prefix.si_family != AF_INET
                || row.DestinationPrefix.PrefixLength != prefix_len
                || row.DestinationPrefix.Prefix.Ipv4.sin_addr.S_un.S_addr != target
            {
                continue;
            }
            // `ConvertInterfaceLuidToNameW` returns the internal interface
            // name (e.g. `iftype53_32769`), which does NOT match the alias
            // reported by `Get-NetRoute` / expected by the TUN (`p2r<hash>`).
            // Resolve the alias through `GetIfEntry2.Alias` using the row's
            // interface index, which is the same value routing tools show.
            let mut if_row: MIB_IF_ROW2 = unsafe { std::mem::zeroed() };
            if_row.InterfaceIndex = row.InterfaceIndex;
            let result = unsafe { GetIfEntry2(&mut if_row) };
            if result != NO_ERROR {
                return Err(crate::DaemonError::Network(format!(
                    "GetIfEntry2 failed for {destination_prefix} index {}: status={result}",
                    row.InterfaceIndex
                )));
            }
            let len = if_row
                .Alias
                .iter()
                .position(|c| *c == 0)
                .unwrap_or(if_row.Alias.len());
            aliases.push(String::from_utf16_lossy(&if_row.Alias[..len]));
        }
    }
    Ok(aliases)
}

/// Resolved route aliases via IP Helper, falling back to the legacy
/// `Get-NetRoute` PowerShell query when the native API reports an error.
/// Both the fallback and its failure are logged with the target prefix and
/// elapsed time so a silent `Unknown` observation can no longer hide a
/// failing query.
#[cfg(target_os = "windows")]
fn windows_get_route_aliases(destination_prefix: &str) -> crate::Result<Vec<String>> {
    let started = std::time::Instant::now();
    match windows_get_route_aliases_native(destination_prefix) {
        Ok(aliases) => {
            tracing::debug!(
                event = "route_alias_native",
                cidr = destination_prefix,
                elapsed_ms = started.elapsed().as_millis() as u64,
                count = aliases.len(),
                "Resolved Windows route aliases with IP Helper"
            );
            Ok(aliases)
        }
        Err(error) => {
            warn!(
                event = "route_alias_fallback",
                cidr = destination_prefix,
                elapsed_ms = started.elapsed().as_millis() as u64,
                error = %error,
                "Native route query failed; falling back to Get-NetRoute"
            );
            let fallback_started = std::time::Instant::now();
            let result = windows_get_route_aliases_powershell(destination_prefix);
            if let Err(ref fallback_error) = result {
                warn!(
                    event = "route_alias_fallback_failed",
                    cidr = destination_prefix,
                    elapsed_ms = fallback_started.elapsed().as_millis() as u64,
                    error = %fallback_error,
                    "PowerShell route query fallback also failed"
                );
            }
            result
        }
    }
}

#[cfg(target_os = "windows")]
fn windows_get_route_aliases_powershell(destination_prefix: &str) -> crate::Result<Vec<String>> {
    let output = windows_powershell_output(&format!(
        "$ErrorActionPreference = 'SilentlyContinue'; Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '{}' -ErrorAction SilentlyContinue 2>$null | ForEach-Object {{ $_.InterfaceAlias }}; exit 0",
        ps_quote(destination_prefix)
    ), WINDOWS_ROUTE_QUERY_TIMEOUT)?;

    if !output.status.success() {
        return Err(crate::DaemonError::Network(format!(
            "Get-NetRoute failed for {destination_prefix}: {}",
            powershell_failure_detail(&output)
        )));
    }

    Ok(String::from_utf8_lossy(&output.stdout)
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(ToString::to_string)
        .collect())
}

#[cfg(target_os = "windows")]
fn windows_remove_stale_managed_routes(
    destination_prefix: &str,
    current_interface: &str,
    aliases: &[String],
) -> bool {
    let stale_aliases: Vec<&str> = aliases
        .iter()
        .map(String::as_str)
        .filter(|alias| !windows_interface_alias_eq(alias, current_interface))
        .filter(|alias| windows_is_managed_interface_alias(alias))
        .collect();

    for alias in &stale_aliases {
        info!(
            "Removing stale Windows route for {destination_prefix} via {alias} before using {current_interface}"
        );
        let output = windows_powershell_output(&format!(
            "$ErrorActionPreference = 'SilentlyContinue'; Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '{}' -InterfaceAlias '{}' -ErrorAction SilentlyContinue 2>$null | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue; exit 0",
            ps_quote(destination_prefix),
            ps_quote(alias)
        ), WINDOWS_ROUTE_QUERY_TIMEOUT);

        match output {
            Ok(output) if output.status.success() => {}
            Ok(output) => {
                warn!(
                    "Could not remove stale Windows route for {destination_prefix} via {alias}: {}",
                    powershell_failure_detail(&output)
                );
            }
            Err(err) => {
                warn!(
                    "Could not run stale Windows route cleanup for {destination_prefix} via {alias}: {err}"
                );
            }
        }
    }

    !stale_aliases.is_empty()
}

#[cfg(any(target_os = "windows", test))]
fn windows_is_managed_interface_alias(alias: &str) -> bool {
    let alias = alias.trim().to_ascii_lowercase();
    alias == "p2wlan"
        || alias.starts_with("p2wlan-")
        || alias.starts_with("p2pnet")
        || alias.starts_with("p2r")
}

#[cfg(target_os = "windows")]
fn windows_route_already_exists(output: &std::process::Output) -> bool {
    windows_route_already_exists_message(
        &String::from_utf8_lossy(&output.stdout),
        &String::from_utf8_lossy(&output.stderr),
    )
}

#[cfg(any(target_os = "windows", test))]
fn windows_route_already_exists_message(stdout: &str, stderr: &str) -> bool {
    let text = format!("{stdout}\n{stderr}").to_ascii_lowercase();
    text.contains("already exists")
        || text.contains("object already exists")
        || text.contains("对象已存在")
        || text.contains("物件已存在")
        || text.contains("路由已存在")
        || (text.contains("msft_netroute") && text.contains("system error 87"))
}

#[cfg(any(target_os = "windows", test))]
fn windows_netsh_route_output_has_interface(
    stdout: &str,
    destination_prefix: &str,
    interface: &str,
) -> bool {
    let interface = interface.to_ascii_lowercase();
    stdout.lines().any(|line| {
        line.contains(destination_prefix) && line.to_ascii_lowercase().contains(&interface)
    })
}

#[cfg(target_os = "windows")]
fn windows_interface_alias_eq(left: &str, right: &str) -> bool {
    left.trim().eq_ignore_ascii_case(right.trim())
}

#[cfg(any(target_os = "windows", test))]
fn windows_icmp_echo_rule_name(destination_prefix: &str, interface: &str) -> String {
    use sha2::{Digest, Sha256};
    let identity = format!(
        "p2wlan-icmpv4-v2\0{}\0{}",
        destination_prefix,
        interface.trim().to_ascii_lowercase()
    );
    format!(
        "P2WLAN-ICMPv4-{}",
        hex::encode(Sha256::digest(identity.as_bytes()))
    )
}

#[cfg(any(target_os = "windows", test))]
fn windows_icmp_echo_firewall_script(destination_prefix: &str, interface: &str) -> String {
    format!(
        "$name = '{}'\n$cidr = '{}'\n$interface = '{}'\n{}",
        ps_quote(&windows_icmp_echo_rule_name(destination_prefix, interface)),
        ps_quote(destination_prefix),
        ps_quote(interface),
        include_str!("icmp_echo.ps1"),
    )
}

#[cfg(target_os = "windows")]
fn windows_ensure_icmp_echo_firewall_rule(destination_prefix: &str, interface: &str) {
    let output = windows_powershell_output(
        &windows_icmp_echo_firewall_script(destination_prefix, interface),
        std::time::Duration::from_secs(8),
    );

    match output {
        Ok(output) if output.status.success() => {
            info!("Windows firewall rule ensured for ICMPv4 echo on {interface} ({destination_prefix})");
        }
        Ok(output) => {
            warn!(
                event = "overlay_icmp_firewall_failed",
                interface,
                cidr = destination_prefix,
                "Could not ensure Windows firewall ICMPv4 echo rule: {}",
                powershell_failure_detail(&output)
            );
        }
        Err(err) => {
            warn!(
                event = "overlay_icmp_firewall_failed",
                interface,
                cidr = destination_prefix,
                "Could not run Windows firewall ICMPv4 echo rule command: {err}"
            );
        }
    }
}

#[cfg(target_os = "windows")]
fn windows_netsh_route_exists_on_interface(destination_prefix: &str, interface: &str) -> bool {
    let output = windows_command_output_with_timeout(
        {
            let mut command = windows_hidden_command("netsh.exe");
            command
                .args(["interface", "ipv4", "show", "route"])
                .arg("level=verbose")
                .arg("store=active");
            command
        },
        std::time::Duration::from_secs(8),
    );

    match output {
        Ok(output) if output.status.success() => {
            let stdout = String::from_utf8_lossy(&output.stdout);
            windows_netsh_route_output_has_interface(&stdout, destination_prefix, interface)
        }
        Ok(output) => {
            warn!(
                "Could not query Windows route table with netsh for {destination_prefix} via {interface}: {}",
                command_failure_detail(&output)
            );
            false
        }
        Err(err) => {
            warn!(
                "Could not run netsh route query for {destination_prefix} via {interface}: {err}"
            );
            false
        }
    }
}

#[cfg(target_os = "windows")]
fn windows_netsh_add_route(
    destination_prefix: &str,
    interface: &str,
    network: Ipv4Addr,
    mask: Ipv4Addr,
    manager: &RouteManager,
) -> crate::Result<()> {
    let output = windows_command_output_with_timeout(
        {
            let mut command = windows_hidden_command("netsh.exe");
            command
                .args(["interface", "ipv4", "add", "route"])
                .arg(format!("prefix={destination_prefix}"))
                .arg(format!("interface={interface}"))
                .arg("nexthop=0.0.0.0")
                .arg("store=active");
            command
        },
        std::time::Duration::from_secs(8),
    )
    .map_err(|error| {
        crate::DaemonError::Network(format!("failed to run netsh route add: {error}"))
    })?;

    if output.status.success() {
        if let Ok(mut added) = manager.routes_added.lock() {
            added.push((network, mask));
        }
        info!("Windows route for {destination_prefix} via {interface} added using netsh");
        return Ok(());
    }

    if windows_route_already_exists(&output) {
        let existing_after = windows_get_route_aliases(destination_prefix).unwrap_or_default();
        if existing_after.is_empty()
            || existing_after
                .iter()
                .any(|alias| windows_interface_alias_eq(alias, interface))
        {
            if let Ok(mut added) = manager.routes_added.lock() {
                added.push((network, mask));
            }
            info!(
                "Windows route for {destination_prefix} via {interface} already exists after netsh fallback"
            );
            return Ok(());
        }
        return Err(crate::DaemonError::Network(format!(
            "routing conflict: route to {destination_prefix} already exists on another interface: {}",
            existing_after.join(", ")
        )));
    }

    if windows_netsh_route_exists_on_interface(destination_prefix, interface) {
        if let Ok(mut added) = manager.routes_added.lock() {
            added.push((network, mask));
        }
        info!(
            "Windows route for {destination_prefix} via {interface} exists after netsh fallback failure"
        );
        return Ok(());
    }

    Err(crate::DaemonError::Network(format!(
        "netsh route add failed for {destination_prefix} via {interface}: {}",
        command_failure_detail(&output)
    )))
}

#[cfg(target_os = "windows")]
fn powershell_failure_detail(output: &std::process::Output) -> String {
    command_failure_detail(output)
}

#[cfg(target_os = "windows")]
fn command_failure_detail(output: &std::process::Output) -> String {
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    match (stderr.is_empty(), stdout.is_empty(), output.status.code()) {
        (false, false, code) => format!(
            "exit={}; stderr={}; stdout={}",
            code.map_or_else(|| "unknown".to_string(), |code| code.to_string()),
            stderr,
            stdout
        ),
        (false, true, code) => format!(
            "exit={}; stderr={}",
            code.map_or_else(|| "unknown".to_string(), |code| code.to_string()),
            stderr
        ),
        (true, false, code) => format!(
            "exit={}; stdout={}",
            code.map_or_else(|| "unknown".to_string(), |code| code.to_string()),
            stdout
        ),
        (true, true, code) => format!(
            "exit={}; no PowerShell output",
            code.map_or_else(|| "unknown".to_string(), |code| code.to_string())
        ),
    }
}

#[cfg(any(target_os = "windows", test))]
fn ps_quote(value: &str) -> String {
    value.replace('\'', "''")
}

#[cfg(target_os = "windows")]
fn windows_powershell_command(script: &str) -> Command {
    use std::os::windows::process::CommandExt;

    const CREATE_NO_WINDOW: u32 = 0x08000000;
    let mut command = Command::new("powershell.exe");
    command.creation_flags(CREATE_NO_WINDOW).args([
        "-NoProfile",
        "-NonInteractive",
        "-ExecutionPolicy",
        "Bypass",
        "-Command",
        script,
    ]);
    command
}

#[cfg(target_os = "windows")]
fn windows_powershell_output(
    script: &str,
    timeout: std::time::Duration,
) -> crate::Result<std::process::Output> {
    windows_command_output_with_timeout(windows_powershell_command(script), timeout).map_err(
        |error| {
            crate::DaemonError::Network(format!(
                "PowerShell command timed out or failed after {:?}: {error}",
                timeout
            ))
        },
    )
}

#[cfg(target_os = "windows")]
fn windows_hidden_command(program: &str) -> Command {
    use std::os::windows::process::CommandExt;

    const CREATE_NO_WINDOW: u32 = 0x08000000;
    let mut command = Command::new(program);
    command.creation_flags(CREATE_NO_WINDOW);
    command
}

#[cfg(target_os = "windows")]
fn windows_command_output_with_timeout(
    mut command: Command,
    timeout: std::time::Duration,
) -> std::io::Result<std::process::Output> {
    use std::io;
    use std::process::Stdio;

    let mut child = command
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let started = std::time::Instant::now();
    loop {
        if child.try_wait()?.is_some() {
            return child.wait_with_output();
        }
        if started.elapsed() >= timeout {
            let _ = child.kill();
            let _ = child.wait();
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                format!("command exceeded {:?}", timeout),
            ));
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
}
