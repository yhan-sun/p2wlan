/// Parse the normalized `a.b.c.d/prefix` destination prefix used by the
/// Windows route manager. IPv6 and malformed values are rejected instead of
/// being passed to either route-query backend.
#[cfg(any(target_os = "windows", test))]
fn windows_parse_ipv4_destination_prefix(value: &str) -> crate::Result<(Ipv4Addr, u8)> {
    let value = value.trim();
    let invalid = || crate::DaemonError::Network(format!("invalid destination prefix: {value}"));
    let (address, prefix) = value.split_once('/').ok_or_else(invalid)?;
    let network: Ipv4Addr = address.parse().map_err(|_| invalid())?;
    let prefix_len: u8 = prefix.parse().map_err(|_| invalid())?;
    if prefix_len > 32 {
        return Err(invalid());
    }
    Ok((network, prefix_len))
}

// WinSock `AF_INET` has the stable numeric value 2. Keep the row-selection
// helper usable in host tests while the native table path remains Windows-only.
#[cfg(any(target_os = "windows", test))]
const WINDOWS_AF_INET: u16 = 2;

#[cfg(any(target_os = "windows", test))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct WindowsRouteRow {
    family: u16,
    prefix_len: u8,
    destination: Ipv4Addr,
    interface_luid: u64,
    interface_index: u32,
}

#[cfg(any(target_os = "windows", test))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct WindowsRouteInterface {
    interface_luid: u64,
    interface_index: u32,
}

/// Select every IPv4 interface whose exact destination prefix matches.
/// Interfaces are keyed by their route LUID rather than the reusable numeric
/// index. Matching is deliberately exact, like
/// `Get-NetRoute -DestinationPrefix`: default (`/0`) queries can return
/// multiple interfaces, while unrelated prefixes and IPv6 rows never leak
/// into an IPv4 overlay observation.
#[cfg(any(target_os = "windows", test))]
fn windows_collect_route_interfaces(
    rows: &[WindowsRouteRow],
    expected_network: Ipv4Addr,
    expected_prefix_len: u8,
) -> Vec<WindowsRouteInterface> {
    let mut interfaces: Vec<WindowsRouteInterface> = Vec::new();
    for row in rows {
        if row.family != WINDOWS_AF_INET
            || row.prefix_len != expected_prefix_len
            || row.destination != expected_network
        {
            continue;
        }
        let interface = WindowsRouteInterface {
            interface_luid: row.interface_luid,
            interface_index: row.interface_index,
        };
        if !interfaces
            .iter()
            .any(|existing| existing.interface_luid == interface.interface_luid)
        {
            interfaces.push(interface);
        }
    }
    interfaces
}

#[cfg(any(target_os = "windows", test))]
fn windows_route_interface_identity_matches(
    expected: WindowsRouteInterface,
    resolved_luid: u64,
    resolved_index: u32,
) -> bool {
    expected.interface_luid != 0
        && expected.interface_luid == resolved_luid
        && expected.interface_index == resolved_index
}

/// Resolve every selected interface to its alias and verify that the
/// interface returned by `GetIfEntry2` is still the same LUID/index pair as
/// the forwarding-table row. Windows can reuse an interface index after the
/// old interface is deleted and recreated; accepting a reused index would
/// attribute a route to the wrong interface and could mis-detect or attempt
/// stale-route cleanup for the wrong alias. Any mismatch, API error, or empty
/// alias returns an error so the caller runs the PowerShell fallback and
/// retries the complete live observation instead of using a partial result.
#[cfg(any(target_os = "windows", test))]
fn windows_resolve_route_aliases<F>(
    interfaces: &[WindowsRouteInterface],
    mut resolve_alias: F,
) -> crate::Result<Vec<String>>
where
    F: FnMut(WindowsRouteInterface) -> crate::Result<(u64, u32, String)>,
{
    let mut aliases: Vec<String> = Vec::new();
    for &interface in interfaces {
        let (resolved_luid, resolved_index, alias) = resolve_alias(interface)?;
        if !windows_route_interface_identity_matches(interface, resolved_luid, resolved_index) {
            return Err(crate::DaemonError::Network(format!(
                "Windows interface identity changed for index {} (route LUID {:#x}, resolved LUID {:#x}, resolved index {}); refusing inconsistent route alias",
                interface.interface_index,
                interface.interface_luid,
                resolved_luid,
                resolved_index
            )));
        }
        let alias = alias.trim();
        if alias.is_empty() {
            return Err(crate::DaemonError::Network(format!(
                "empty interface alias for Windows route query index {}",
                interface.interface_index
            )));
        }
        if !aliases
            .iter()
            .any(|existing| windows_interface_alias_eq(existing, alias))
        {
            aliases.push(alias.to_string());
        }
    }
    Ok(aliases)
}

/// Use the in-process IP Helper query first and preserve the existing
/// PowerShell `Get-NetRoute` query as the reliable fallback. An empty native
/// result is authoritative "no route", not a fallback trigger.
#[cfg(any(target_os = "windows", test))]
fn windows_query_route_aliases_with_fallback<N, F>(
    destination_prefix: &str,
    native: N,
    fallback: F,
) -> crate::Result<Vec<String>>
where
    N: FnOnce(Ipv4Addr, u8) -> crate::Result<Vec<String>>,
    F: FnOnce(&str) -> crate::Result<Vec<String>>,
{
    let (network, prefix_len) = windows_parse_ipv4_destination_prefix(destination_prefix)?;
    let started = std::time::Instant::now();
    match native(network, prefix_len) {
        Ok(aliases) => {
            tracing::debug!(
                event = "route_alias_native",
                cidr = destination_prefix,
                elapsed_ms = started.elapsed().as_millis() as u64,
                aliases = aliases.len(),
                "Resolved Windows route aliases with IP Helper"
            );
            Ok(aliases)
        }
        Err(error) => {
            tracing::warn!(
                event = "route_alias_fallback",
                cidr = destination_prefix,
                elapsed_ms = started.elapsed().as_millis() as u64,
                error = %error,
                "Native Windows route query failed; falling back to Get-NetRoute"
            );
            let fallback_started = std::time::Instant::now();
            let result = fallback(destination_prefix);
            if let Err(ref fallback_error) = result {
                tracing::warn!(
                    event = "route_alias_fallback_failed",
                    cidr = destination_prefix,
                    elapsed_ms = fallback_started.elapsed().as_millis() as u64,
                    error = %fallback_error,
                    "PowerShell route alias fallback also failed"
                );
            }
            result
        }
    }
}

#[cfg(target_os = "windows")]
fn windows_get_route_aliases(destination_prefix: &str) -> crate::Result<Vec<String>> {
    windows_query_route_aliases_with_fallback(
        destination_prefix,
        |network, prefix_len| {
            windows_get_route_aliases_native(destination_prefix, network, prefix_len)
        },
        windows_get_route_aliases_powershell,
    )
}

/// Query the IPv4 forwarding table and interface aliases through IP Helper.
/// The row count is bounded, rows are copied before the table is released, and
/// any table/alias error falls back instead of producing a partial result.
#[cfg(target_os = "windows")]
fn windows_get_route_aliases_native(
    destination_prefix: &str,
    expected_network: Ipv4Addr,
    expected_prefix_len: u8,
) -> crate::Result<Vec<String>> {
    use std::ptr;
    use windows_sys::Win32::Foundation::NO_ERROR;
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        FreeMibTable, GetIfEntry2, GetIpForwardTable2, MIB_IF_ROW2, MIB_IPFORWARD_ROW2,
        MIB_IPFORWARD_TABLE2,
    };
    use windows_sys::Win32::Networking::WinSock::AF_INET;

    const MAX_ROUTE_ROWS: usize = 16384;

    struct MibRouteTable(*mut MIB_IPFORWARD_TABLE2);
    impl Drop for MibRouteTable {
        fn drop(&mut self) {
            if !self.0.is_null() {
                // SAFETY: GetIpForwardTable2 allocated this table and this
                // guard is its sole owner.
                unsafe { FreeMibTable(self.0.cast()) };
            }
        }
    }

    let mut table = MibRouteTable(ptr::null_mut());
    // SAFETY: output pointer is valid and starts null; the guard frees any
    // successful allocation on every later return.
    let status = unsafe { GetIpForwardTable2(AF_INET, &mut table.0) };
    if status != NO_ERROR || table.0.is_null() {
        return Err(crate::DaemonError::Network(format!(
            "GetIpForwardTable2 failed for {destination_prefix}: Win32 error {status}"
        )));
    }
    // SAFETY: a successful table contains NumEntries rows; use a raw field
    // address so a zero-row result never forms a one-row reference.
    let count = unsafe { (*table.0).NumEntries as usize };
    if count > MAX_ROUTE_ROWS {
        return Err(crate::DaemonError::Network(format!(
            "GetIpForwardTable2 returned too many rows for {destination_prefix}: {count} > {MAX_ROUTE_ROWS}"
        )));
    }

    let rows = unsafe { ptr::addr_of!((*table.0).Table).cast::<MIB_IPFORWARD_ROW2>() };
    let mut candidates = Vec::with_capacity(count);
    for index in 0..count {
        // SAFETY: index is within the API row count, bounded above, and the
        // allocation stays owned by `table` throughout the loop.
        let row = unsafe { ptr::read(rows.add(index)) };
        // SAFETY: IP Helper initializes the prefix union; inspect family
        // before reading the IPv4 address representation.
        let family = unsafe { row.DestinationPrefix.Prefix.si_family };
        let destination = if family == AF_INET {
            // SAFETY: AF_INET identifies the IPv4 union member; S_addr stores
            // the address bytes in network byte order.
            let address = unsafe { row.DestinationPrefix.Prefix.Ipv4.sin_addr.S_un.S_addr };
            Ipv4Addr::from(address.to_ne_bytes())
        } else {
            Ipv4Addr::UNSPECIFIED
        };
        // SAFETY: InterfaceLuid is the documented full-width LUID union
        // member and identifies the interface independently of reusable index.
        let interface_luid = unsafe { row.InterfaceLuid.Value };
        candidates.push(WindowsRouteRow {
            family: if family == AF_INET {
                WINDOWS_AF_INET
            } else {
                family
            },
            prefix_len: row.DestinationPrefix.PrefixLength,
            destination,
            interface_luid,
            interface_index: row.InterfaceIndex,
        });
    }
    drop(table);

    let interfaces =
        windows_collect_route_interfaces(&candidates, expected_network, expected_prefix_len);
    windows_resolve_route_aliases(&interfaces, |interface| {
        let mut row: MIB_IF_ROW2 = unsafe { std::mem::zeroed() };
        row.InterfaceIndex = interface.interface_index;
        // SAFETY: row is a valid, zero-initialized output buffer.
        let status = unsafe { GetIfEntry2(&mut row) };
        if status != NO_ERROR {
            return Err(crate::DaemonError::Network(format!(
                "GetIfEntry2 failed for {destination_prefix} interface index {}: Win32 error {status}",
                interface.interface_index
            )));
        }
        // SAFETY: InterfaceLuid is the documented full-width LUID union
        // member filled by GetIfEntry2 for the returned interface.
        let resolved_luid = unsafe { row.InterfaceLuid.Value };
        let resolved_index = row.InterfaceIndex;
        let length = row
            .Alias
            .iter()
            .position(|&unit| unit == 0)
            .unwrap_or(row.Alias.len());
        let alias = String::from_utf16_lossy(&row.Alias[..length]);
        if alias.trim().is_empty() {
            return Err(crate::DaemonError::Network(format!(
                "GetIfEntry2 returned an empty alias for {destination_prefix} interface index {}",
                interface.interface_index
            )));
        }
        Ok((resolved_luid, resolved_index, alias))
    })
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

#[cfg(any(target_os = "windows", test))]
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
