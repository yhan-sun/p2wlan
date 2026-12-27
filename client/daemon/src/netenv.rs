//! Network-environment proxy detection.
//!
//! A laptop on a broadband line can silently egress through an HTTP/SOCKS
//! proxy or a TUN-mode VPN/proxy client (Surge, Clash TUN, Tailscale, ...).
//! That changes the meaning of every STUN observation: the "public" endpoint
//! is the proxy egress, hairpin and port-preservation semantics are no longer
//! the local NAT's, and UDP may be filtered or blackholed entirely.  The
//! daemon cannot route around that, but it must be able to *say* so instead
//! of reporting a misleading NAT profile.
//!
//! Detection is intentionally best-effort and non-intrusive: environment
//! variables, the macOS system proxy dictionary, the default route, and
//! representative public-destination routes. TUN clients commonly install
//! two `/1` routes (or a larger split set) while leaving the literal default
//! route on Wi-Fi/Ethernet, so checking only `default` is not sufficient.
//! Everything here is a fast, synchronous probe; nothing opens a connection.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

#[path = "netenv/ipv4_dns.rs"]
pub(crate) mod ipv4_dns;

#[path = "netenv/route_watch.rs"]
pub(crate) mod route_watch;

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
use std::process::Command;

/// Proxy / TUN-capture environment verdict.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ProxyEnvironment {
    /// Proxy URLs observed in HTTP_PROXY / HTTPS_PROXY / ALL_PROXY /
    /// SOCKS_PROXY and lowercase variants, in the order found.
    pub env_proxies: Vec<String>,
    /// Human-readable system proxy description (macOS scutil --proxy), if
    /// the system dictionary reports an enabled HTTP/HTTPS/SOCKS proxy.
    pub system_proxy: Option<String>,
    /// Egress interface name for the default route, if readable.
    pub default_route_interface: Option<String>,
    /// Physical interface selected for socket-level TUN bypass.
    pub physical_route_interface: Option<String>,
    /// Interfaces selected by route lookup for representative public IPs.
    pub public_route_interfaces: Vec<String>,
    /// Whether the default route egress looks like a virtual capture
    /// interface (utun/tun/tap/wg/ppp...) that is not one of the
    /// excluded interfaces (the daemon's own TUN).
    pub tun_capture: bool,
    /// The first egress interface name that matched the virtual pattern
    /// (useful for the log message even when it also matches `excluded`).
    pub capture_iface: Option<String>,
}

/// Route-only snapshot for latency-sensitive socket selection and handover
/// monitoring. Unlike [`detect_proxy_environment`], this does not invoke
/// system proxy discovery (`scutil --proxy`) or read proxy environment values.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DirectRouteSnapshot {
    pub signature: Vec<String>,
    pub default_route_interface: Option<String>,
    pub physical_route_interface: Option<String>,
    pub ipv6_physical_route_interface: Option<String>,
    pub public_route_interfaces: Vec<String>,
    pub tun_capture: bool,
    pub ipv6_tun_capture: bool,
    pub capture_iface: Option<String>,
}

/// Interface binding policy for the secondary IPv6 UDP socket.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Ipv6SocketBindPlan {
    /// Bind `v6_socket` unpinned (`None`) or pinned to a physical interface.
    Bind(Option<String>),
    /// Do not bind a secondary `v6_socket`.
    Disabled,
}

/// Public destinations used only for local route lookup. No packet is sent.
/// The mix avoids treating a provider-specific exception as the global path.
const PUBLIC_ROUTE_PROBES: &[&str] = &["1.1.1.1", "8.8.8.8", "223.5.5.5", "119.29.29.29"];
const PUBLIC_IPV6_ROUTE_PROBES: &[&str] = &["2606:4700:4700::1111", "2400:3200::1"];
const DIRECT_ROUTE_CACHE_TTL: Duration = Duration::from_millis(500);

struct CachedDirectRouteSnapshot {
    captured_at: Instant,
    snapshot: DirectRouteSnapshot,
}

static DIRECT_ROUTE_CACHE: OnceLock<Mutex<HashMap<Vec<String>, CachedDirectRouteSnapshot>>> =
    OnceLock::new();

impl ProxyEnvironment {
    /// Short human label for diagnostics logs.
    pub fn label(&self) -> String {
        let mut parts = Vec::new();
        if self.tun_capture {
            parts.push("tun_capture");
        }
        if !self.env_proxies.is_empty() {
            parts.push("env_proxy");
        }
        if self.system_proxy.is_some() {
            parts.push("system_proxy");
        }
        if parts.is_empty() {
            "direct".to_string()
        } else {
            parts.join("+")
        }
    }

    /// True when egress is likely intercepted by a proxy or TUN client.
    pub fn intercepted(&self) -> bool {
        self.tun_capture || self.system_proxy.is_some() || !self.env_proxies.is_empty()
    }

    /// Select the physical interface for a direct socket. A foreign TUN with
    /// no known physical egress is a hard error: returning `None` in that
    /// state would silently send the supposedly direct socket into the TUN.
    pub fn direct_socket_interface(&self) -> std::result::Result<Option<String>, String> {
        if self.tun_capture && self.physical_route_interface.is_none() {
            return Err(format!(
                "foreign TUN capture detected on {:?}, but no physical bypass interface was found",
                self.capture_iface
            ));
        }
        Ok(self.physical_route_interface.clone())
    }
}

impl DirectRouteSnapshot {
    pub fn direct_socket_interface(&self) -> std::result::Result<Option<String>, String> {
        if self.tun_capture && self.physical_route_interface.is_none() {
            return Err(format!(
                "foreign TUN capture detected on {:?}, but no physical bypass interface was found",
                self.capture_iface
            ));
        }
        Ok(self.physical_route_interface.clone())
    }

    pub fn direct_ipv6_socket_interface(&self) -> std::result::Result<Option<String>, String> {
        if (self.ipv6_tun_capture || self.tun_capture)
            && self.ipv6_physical_route_interface.is_none()
        {
            return Err(format!(
                "foreign TUN capture detected on {:?}, but no physical IPv6 bypass interface was found",
                self.capture_iface
            ));
        }
        Ok(self.ipv6_physical_route_interface.clone())
    }

    pub fn direct_ipv6_bind_plan(&self) -> Ipv6SocketBindPlan {
        let primary_has_v6 = self
            .physical_route_interface
            .as_deref()
            .is_some_and(p2pnet_nat::ice::interface_has_candidate_ipv6);
        let any_candidate_v6 = || {
            p2pnet_nat::ice::gather_local_addresses()
                .into_iter()
                .any(|ip| ip.is_ipv6())
        };
        self.resolve_ipv6_bind_plan(primary_has_v6, any_candidate_v6)
    }

    fn resolve_ipv6_bind_plan(
        &self,
        primary_has_candidate_v6: bool,
        host_has_any_candidate_v6: impl FnOnce() -> bool,
    ) -> Ipv6SocketBindPlan {
        if let Some(interface) = &self.ipv6_physical_route_interface {
            return Ipv6SocketBindPlan::Bind(Some(interface.clone()));
        }
        if self.ipv6_tun_capture || self.tun_capture {
            return Ipv6SocketBindPlan::Disabled;
        }
        if let Some(interface) = &self.physical_route_interface {
            if primary_has_candidate_v6 {
                return Ipv6SocketBindPlan::Bind(Some(interface.clone()));
            }
            return Ipv6SocketBindPlan::Disabled;
        }
        if host_has_any_candidate_v6() {
            Ipv6SocketBindPlan::Bind(None)
        } else {
            Ipv6SocketBindPlan::Disabled
        }
    }
}

/// Proxy-related environment variables, both cases, in priority order.
const PROXY_ENV_NAMES: &[&str] = &[
    "ALL_PROXY",
    "HTTPS_PROXY",
    "HTTP_PROXY",
    "SOCKS_PROXY",
    "all_proxy",
    "https_proxy",
    "http_proxy",
    "socks_proxy",
];

/// Interface name patterns that indicate a virtual capture device.
const VIRTUAL_CAPTURE_PREFIXES: &[&str] = &[
    "utun",
    "tun",
    "tap",
    "wg",
    "ppp",
    "gpd",
    "clat",
    "tailscale",
    "ipsec",
    "tunl",
];

/// Read proxy URLs from the environment.
pub fn env_proxies() -> Vec<String> {
    PROXY_ENV_NAMES
        .iter()
        .filter_map(|name| std::env::var(name).ok())
        .filter(|value| !value.is_empty() && *value != "none")
        .collect()
}

/// Whether an interface name is virtual, regardless of ownership.
///
/// This deliberately does not know about the daemon's own TUN.  Physical
/// interface selection must reject *all* virtual devices, including our own;
/// otherwise an excluded `utun` can be selected as the bypass and create a
/// routing loop.
fn is_virtual_interface_name(name: &str) -> bool {
    let name = name.trim().to_ascii_lowercase();
    if name.is_empty() {
        return false;
    }
    VIRTUAL_CAPTURE_PREFIXES
        .iter()
        .any(|prefix| name == *prefix || name.starts_with(prefix))
}

/// Whether an interface name is a virtual capture device not owned by the
/// caller.
pub fn is_virtual_capture_interface(name: &str, excluded: &[String]) -> bool {
    is_virtual_interface_name(name)
        && !excluded
            .iter()
            .any(|excluded| excluded.trim().eq_ignore_ascii_case(name.trim()))
}

/// macOS `scutil --proxy` dictionary output → enabled proxy description.
///
/// ```text
/// <dictionary> {
///   HTTPEnable : 1
///   HTTPPort : 7890
///   HTTPProxy : 127.0.0.1
///   ... }
/// ```
pub fn parse_scutil_proxy_output(output: &str) -> Option<String> {
    let mut found: Vec<String> = Vec::new();
    let mut dictionary: Vec<(String, String)> = Vec::new();
    for line in output.lines() {
        let line = line.trim();
        if let Some((key, value)) = line.split_once(':') {
            dictionary.push((key.trim().to_string(), value.trim().to_string()));
        }
    }
    for (key, value) in &dictionary {
        match (key.as_str(), value.as_str()) {
            ("HTTPEnable" | "HTTPSEnable" | "SOCKSEnable", "1") => {}
            ("HTTPProxy" | "HTTPSProxy" | "SOCKSServer", proxy)
                if !proxy.is_empty()
                    && proxy != "0.0.0.0"
                    && proxy != "empty"
                    && dictionary.iter().any(|(enable_key, enable_value)| {
                        let enable_key = enable_key.as_str();
                        enable_value == "1"
                            && matches!(
                                (enable_key, key.as_str()),
                                ("HTTPEnable", "HTTPProxy")
                                    | ("HTTPSEnable", "HTTPSProxy")
                                    | ("SOCKSEnable", "SOCKSServer")
                            )
                    }) =>
            {
                let port = dictionary
                    .iter()
                    .find(|(port_key, _)| {
                        matches!(
                            (port_key.as_str(), key.as_str()),
                            ("HTTPPort", "HTTPProxy")
                                | ("HTTPSPort", "HTTPSProxy")
                                | ("SOCKSPort", "SOCKSServer")
                        )
                    })
                    .map(|(_, port)| port.as_str())
                    .unwrap_or("");
                found.push(format!("{key}={proxy}:{port}"));
            }
            _ => {}
        }
    }
    if found.is_empty() {
        None
    } else {
        Some(found.join(", "))
    }
}

/// macOS `route -n get default` output → egress interface name.
///
/// ```text
///    route to: default
/// destination: default
///        mask: default
///     gateway: 192.168.1.1
///   interface: en0
/// ```
pub fn parse_route_get_interface(output: &str) -> Option<String> {
    output
        .lines()
        .find_map(|line| {
            let trimmed = line.trim();
            let (key, value) = trimmed.split_once(':')?;
            (key.trim() == "interface").then(|| value.trim().to_string())
        })
        .filter(|name| !name.is_empty())
}

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn parse_route_get_gateway(output: &str) -> Option<String> {
    output
        .lines()
        .find_map(|line| {
            let (key, value) = line.trim().split_once(':')?;
            (key.trim() == "gateway").then(|| value.trim().to_string())
        })
        .filter(|gateway| !gateway.is_empty())
}

/// `ip route show default` / `route -n` output → egress interface name
/// (Linux, BSD variants).
///
/// Linux: `default via 192.168.1.1 dev en0 proto dhcp metric 100`
/// BSD: `default            192.168.1.1        UGScg           en0`
pub fn parse_route_default_interface(output: &str) -> Option<String> {
    parse_route_default_path(output).map(|(interface, _)| interface)
}

fn parse_route_default_path(output: &str) -> Option<(String, Option<String>)> {
    for line in output.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        // Linux "dev <iface>".
        if let Some(pos) = trimmed.find(" dev ") {
            let rest = trimmed[pos + 5..].trim();
            let iface = rest.split_whitespace().next().unwrap_or_default();
            if !iface.is_empty() {
                let gateway = trimmed
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .windows(2)
                    .find_map(|pair| (pair[0] == "via").then(|| pair[1].to_string()));
                return Some((iface.to_string(), gateway));
            }
        }
        // BSD/macOS `route -n` table line: interface precedes optional Expire column.
        let tokens: Vec<&str> = trimmed.split_whitespace().collect();
        if tokens.len() >= 2 && tokens[0] == "default" {
            if let Some(iface) = tokens[1..]
                .iter()
                .rev()
                .copied()
                .find(|token| is_candidate_route_iface_token(token))
            {
                let gateway = tokens
                    .get(1)
                    .filter(|gateway| **gateway != "default" && !gateway.eq_ignore_ascii_case("-"));
                return Some((iface.to_string(), gateway.map(|value| value.to_string())));
            }
        }
    }
    None
}

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn parse_physical_default_path(output: &str) -> Option<(String, Option<String>)> {
    output.lines().find_map(|line| {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            return None;
        }
        let (interface, gateway) = parse_route_default_path(trimmed)?;
        (is_candidate_route_iface_token(&interface) && !is_virtual_interface_name(&interface))
            .then_some((interface, gateway))
    })
}

fn is_candidate_route_iface_token(token: &str) -> bool {
    token.starts_with("en")
        || token.starts_with("eth")
        || token.starts_with("wl")
        || token.starts_with("wlan")
        || token.starts_with("wwan")
        || token.starts_with("usb")
        || token.starts_with("rmnet")
        || token.starts_with("bridge")
        || token.starts_with("br")
        || token.starts_with("bond")
        || token.starts_with("vlan")
        || token.starts_with("em")
        || is_virtual_capture_interface(token, &[])
}

/// Best-effort default-route egress interface.
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
pub fn default_route_interface() -> Option<String> {
    // Prefer `route -n get default` (macOS/BSD) because it also works for
    // rootless users; fall back to `ip route show default`.
    if cfg!(target_os = "macos") {
        if let Ok(output) = Command::new("route")
            .args(["-n", "get", "default"])
            .output()
        {
            if let Some(iface) = parse_route_get_interface(&String::from_utf8_lossy(&output.stdout))
            {
                return Some(iface);
            }
        }
    }
    if let Ok(output) = Command::new("ip")
        .args(["route", "show", "default"])
        .output()
    {
        if let Some(iface) = parse_route_default_interface(&String::from_utf8_lossy(&output.stdout))
        {
            return Some(iface);
        }
    }
    None
}

#[cfg(target_os = "windows")]
fn resolve_windows_route_path(destination: &str) -> Option<(String, Option<String>)> {
    let target_ip: std::net::IpAddr = if destination == "default" {
        return PUBLIC_ROUTE_PROBES
            .iter()
            .find_map(|probe| resolve_windows_route_path(probe));
    } else {
        destination.parse().ok()?
    };
    let resolved = p2pnet_netbind::resolve_route(target_ip)?;
    let interface = resolved
        .interface_name
        .filter(|name| !name.trim().is_empty())
        .or_else(|| {
            resolved
                .interface_index
                .map(|index| format!("ifindex-{index}"))
        })?;
    let source = resolved.preferred_source.map(|ip| ip.to_string());
    Some((interface, source))
}

#[cfg(target_os = "windows")]
pub fn default_route_interface() -> Option<String> {
    resolve_windows_route_path("default").map(|(interface, _)| interface)
}

#[cfg(not(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos")),
    target_os = "windows"
)))]
pub fn default_route_interface() -> Option<String> {
    None
}

/// Best-effort route path (`interface`, `gateway`) for a concrete destination.
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn route_path_for_destination(destination: &str) -> Option<(String, Option<String>)> {
    if cfg!(target_os = "macos") {
        let output = Command::new("route")
            .args(["-n", "get", destination])
            .output()
            .ok()?;
        let text = String::from_utf8_lossy(&output.stdout);
        return parse_route_get_interface(&text)
            .map(|interface| (interface, parse_route_get_gateway(&text)));
    }

    if destination == "default" {
        let output = Command::new("ip")
            .args(["route", "show", "default"])
            .output()
            .ok()?;
        let text = String::from_utf8_lossy(&output.stdout);
        return parse_route_default_path(&text);
    }

    let output = Command::new("ip")
        .args(["route", "get", destination])
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&output.stdout);
    let interface = parse_route_default_interface(&text)?;
    let tokens = text.split_whitespace().collect::<Vec<_>>();
    let gateway = tokens
        .windows(2)
        .find_map(|pair| (pair[0] == "via").then(|| pair[1].to_string()));
    Some((interface, gateway))
}

#[cfg(target_os = "windows")]
fn route_path_for_destination(destination: &str) -> Option<(String, Option<String>)> {
    resolve_windows_route_path(destination)
}

#[cfg(not(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos")),
    target_os = "windows"
)))]
fn route_path_for_destination(_destination: &str) -> Option<(String, Option<String>)> {
    None
}

/// Select the underlying non-virtual default interface. This remains useful
/// when public destinations are captured by more-specific TUN routes.
pub fn physical_route_interface(excluded: &[String]) -> Option<String> {
    physical_route_interface_from_default(default_route_interface(), excluded)
}

fn physical_route_path_from_default(
    default_path: Option<(String, Option<String>)>,
) -> Option<(String, Option<String>)> {
    if let Some(path) = default_path.filter(|(interface, _)| !is_virtual_interface_name(interface))
    {
        return Some(path);
    }

    #[cfg(target_os = "macos")]
    if let Ok(output) = Command::new("netstat").args(["-rn", "-f", "inet"]).output() {
        if let Some(path) = parse_physical_default_path(&String::from_utf8_lossy(&output.stdout)) {
            return Some(path);
        }
    }
    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
    if let Ok(output) = Command::new("ip")
        .args(["route", "show", "default"])
        .output()
    {
        if let Some(path) = parse_physical_default_path(&String::from_utf8_lossy(&output.stdout)) {
            return Some(path);
        }
    }
    None
}

fn physical_route_interface_from_default(
    default_interface: Option<String>,
    _excluded: &[String],
) -> Option<String> {
    physical_route_path_from_default(default_interface.map(|interface| (interface, None)))
        .map(|(interface, _)| interface)
}

fn capture_interface(
    default_route_interface: Option<&String>,
    public_route_interfaces: &[String],
    excluded: &[String],
) -> Option<String> {
    default_route_interface
        .into_iter()
        .chain(public_route_interfaces.iter())
        .find(|interface| is_virtual_capture_interface(interface, excluded))
        .cloned()
}

/// Stable local route signature used to notice interface/gateway/TUN changes.
/// It includes gateways so switching between two networks on the same `en0`
/// still causes the UDP transport to be rebuilt in the common case.
pub fn network_route_signature(excluded: &[String]) -> Vec<String> {
    direct_route_snapshot(excluded).signature
}

/// Capture the route paths and physical bypass interface once. Callers that
/// need both TUN detection and a handover signature should use this instead of
/// launching the same route commands twice.
pub fn direct_route_snapshot(excluded: &[String]) -> DirectRouteSnapshot {
    let mut cache_key = excluded
        .iter()
        .map(|interface| interface.trim().to_ascii_lowercase())
        .filter(|interface| !interface.is_empty())
        .collect::<Vec<_>>();
    cache_key.sort();
    cache_key.dedup();

    // Route consumers (UDP, Relay, control HTTP, WebSocket and liveness)
    // commonly sample on the same one-second cadence. Serialize one short
    // capture per exclusion set and let the others reuse it for 500ms instead
    // of launching dozens of identical `route`/`ip` processes each second.
    let cache = DIRECT_ROUTE_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    let mut cache = cache
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if let Some(cached) = cache.get(&cache_key) {
        if cached.captured_at.elapsed() < DIRECT_ROUTE_CACHE_TTL {
            return cached.snapshot.clone();
        }
    }

    let snapshot = capture_direct_route_snapshot(excluded);
    cache.retain(|_, cached| cached.captured_at.elapsed() < Duration::from_secs(10));
    cache.insert(
        cache_key,
        CachedDirectRouteSnapshot {
            captured_at: Instant::now(),
            snapshot: snapshot.clone(),
        },
    );
    snapshot
}

fn capture_direct_route_snapshot(excluded: &[String]) -> DirectRouteSnapshot {
    let mut signature = Vec::new();
    let default_path = route_path_for_destination("default");
    if let Some((interface, gateway)) = &default_path {
        signature.push(format!(
            "default:{interface}:{}",
            gateway.as_deref().unwrap_or_default()
        ));
    }
    let default_route_interface = default_path
        .as_ref()
        .map(|(interface, _)| interface.clone())
        .or_else(default_route_interface);
    let physical_route_path = physical_route_path_from_default(default_path.clone());
    let physical_route_interface = physical_route_path
        .as_ref()
        .map(|(interface, _)| interface.clone());
    let mut public_route_interfaces = Vec::new();
    for destination in PUBLIC_ROUTE_PROBES {
        if let Some((interface, gateway)) = route_path_for_destination(destination) {
            public_route_interfaces.push(interface.clone());
            signature.push(format!(
                "{destination}:{interface}:{}",
                gateway.unwrap_or_default()
            ));
        }
    }
    if let Some(interface) = &physical_route_interface {
        for prefix in p2pnet_nat::ice::interface_route_prefixes(interface) {
            signature.push(format!("address:{interface}:{prefix}"));
        }
        #[cfg(target_os = "linux")]
        if let Ok(changes) = std::fs::read_to_string(
            std::path::Path::new("/sys/class/net")
                .join(interface)
                .join("carrier_changes"),
        ) {
            if let Ok(count) = changes.trim().parse::<u64>() {
                signature.push(format!("carrier:{interface}:{count}"));
            }
        }
        signature.push(format!(
            "physical:{interface}:{}",
            physical_route_path
                .as_ref()
                .and_then(|(_, gateway)| gateway.as_deref())
                .unwrap_or_default()
        ));
    }
    let ipv6_route = capture_ipv6_route_snapshot(excluded);
    let ipv6_physical_route_interface = ipv6_route
        .physical_path
        .as_ref()
        .map(|(interface, _)| interface.clone());
    signature.extend(ipv6_route.signature_entries);
    if let Some((interface, gateway)) = &ipv6_route.physical_path {
        if physical_route_interface.as_deref() != Some(interface.as_str()) {
            for prefix in p2pnet_nat::ice::interface_route_prefixes(interface) {
                signature.push(format!("address:{interface}:{prefix}"));
            }
        }
        signature.push(format!(
            "physical_v6:{interface}:{}",
            gateway.as_deref().unwrap_or_default()
        ));
    }
    signature.sort();
    signature.dedup();
    let ipv4_capture_iface = capture_interface(
        default_route_interface.as_ref(),
        &public_route_interfaces,
        excluded,
    );
    let tun_capture = ipv4_capture_iface.is_some();
    let capture_iface = ipv4_capture_iface.or(ipv6_route.capture_iface);
    DirectRouteSnapshot {
        signature,
        default_route_interface,
        physical_route_interface,
        ipv6_physical_route_interface,
        public_route_interfaces,
        tun_capture,
        ipv6_tun_capture: ipv6_route.tun_capture,
        capture_iface,
    }
}

struct CapturedIpv6Route {
    physical_path: Option<(String, Option<String>)>,
    capture_iface: Option<String>,
    tun_capture: bool,
    signature_entries: Vec<String>,
}

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn route_path_for_ipv6_destination(destination: &str) -> Option<(String, Option<String>)> {
    if cfg!(target_os = "macos") {
        let output = Command::new("route")
            .args(["-n", "get", "-inet6", destination])
            .output()
            .ok()?;
        let text = String::from_utf8_lossy(&output.stdout);
        return parse_route_get_interface(&text)
            .map(|interface| (interface, parse_route_get_gateway(&text)));
    }

    if destination == "default" {
        let output = Command::new("ip")
            .args(["-6", "route", "show", "default"])
            .output()
            .ok()?;
        let text = String::from_utf8_lossy(&output.stdout);
        return parse_route_default_path(&text);
    }

    let output = Command::new("ip")
        .args(["-6", "route", "get", destination])
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&output.stdout);
    let interface = parse_route_default_interface(&text)?;
    let tokens = text.split_whitespace().collect::<Vec<_>>();
    let gateway = tokens
        .windows(2)
        .find_map(|pair| (pair[0] == "via").then(|| pair[1].to_string()));
    Some((interface, gateway))
}

#[cfg(target_os = "macos")]
fn parse_macos_inet6_default_routes(output: &str) -> Vec<(String, Option<String>, bool)> {
    let mut routes = Vec::new();
    for line in output.lines() {
        let tokens: Vec<&str> = line.split_whitespace().collect();
        if tokens.len() < 4 || tokens[0] != "default" {
            continue;
        }
        let gateway = (tokens[1] != "default" && !tokens[1].eq_ignore_ascii_case("-"))
            .then(|| tokens[1].to_string());
        let is_scoped = tokens[2].contains('I');
        if let Some(iface) = tokens[3..]
            .iter()
            .rev()
            .copied()
            .find(|token| is_candidate_route_iface_token(token))
        {
            routes.push((iface.to_string(), gateway, is_scoped));
        }
    }
    routes
}

#[cfg(target_os = "macos")]
fn select_physical_macos_ipv6_route(
    default_v6_path: Option<(String, Option<String>)>,
    probe_v6_paths: &[(String, Option<String>)],
    inet6_defaults: &[(String, Option<String>, bool)],
    has_candidate_ipv6: impl Fn(&str) -> bool,
) -> Option<(String, Option<String>)> {
    if let Some(path) =
        default_v6_path.filter(|(interface, _)| !is_virtual_interface_name(interface))
    {
        return Some(path);
    }
    if let Some((interface, gateway)) = probe_v6_paths
        .iter()
        .find(|(interface, _)| !is_virtual_interface_name(interface))
    {
        return Some((interface.clone(), gateway.clone()));
    }
    let physical_rows = inet6_defaults
        .iter()
        .filter(|(interface, _, _)| !is_virtual_interface_name(interface));
    if let Some((interface, gateway, _)) = physical_rows.clone().find(|(_, _, scoped)| !scoped) {
        return Some((interface.clone(), gateway.clone()));
    }
    // Scoped (`UGcIg`) IPv6 default routes on macOS can appear on interfaces
    // without any non-link-local IPv6 address; only select one if it carries
    // a usable candidate IPv6 address.
    if let Some((interface, gateway, _)) = physical_rows
        .clone()
        .find(|(interface, _, _)| has_candidate_ipv6(interface))
    {
        return Some((interface.clone(), gateway.clone()));
    }
    None
}

fn capture_ipv6_route_snapshot(excluded: &[String]) -> CapturedIpv6Route {
    #[allow(unused_mut)]
    let mut signature_entries = Vec::new();

    #[cfg(target_os = "macos")]
    {
        let default_v6_path = route_path_for_ipv6_destination("default");
        if let Some((interface, gateway)) = &default_v6_path {
            signature_entries.push(format!(
                "default6:{interface}:{}",
                gateway.as_deref().unwrap_or_default()
            ));
        }
        let mut probe_v6_paths = Vec::new();
        for destination in PUBLIC_IPV6_ROUTE_PROBES {
            if let Some((interface, gateway)) = route_path_for_ipv6_destination(destination) {
                signature_entries.push(format!(
                    "{destination}:{interface}:{}",
                    gateway.as_deref().unwrap_or_default()
                ));
                probe_v6_paths.push((interface, gateway));
            }
        }
        let inet6_defaults = Command::new("netstat")
            .args(["-rn", "-f", "inet6"])
            .output()
            .ok()
            .map(|output| {
                parse_macos_inet6_default_routes(&String::from_utf8_lossy(&output.stdout))
            })
            .unwrap_or_default();
        let unscoped_virtual = inet6_defaults
            .iter()
            .filter(|(interface, _, scoped)| {
                !scoped && is_virtual_capture_interface(interface, excluded)
            })
            .map(|(interface, _, _)| interface.clone());
        let probed_virtual = default_v6_path
            .iter()
            .chain(probe_v6_paths.iter())
            .filter(|(interface, _)| is_virtual_capture_interface(interface, excluded))
            .map(|(interface, _)| interface.clone());
        let capture_iface = probed_virtual.chain(unscoped_virtual).next();
        let physical_path = select_physical_macos_ipv6_route(
            default_v6_path,
            &probe_v6_paths,
            &inet6_defaults,
            p2pnet_nat::ice::interface_has_candidate_ipv6,
        );
        CapturedIpv6Route {
            physical_path,
            tun_capture: capture_iface.is_some(),
            capture_iface,
            signature_entries,
        }
    }

    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
    {
        let default_v6_path = route_path_for_ipv6_destination("default");
        if let Some((interface, gateway)) = &default_v6_path {
            signature_entries.push(format!(
                "default6:{interface}:{}",
                gateway.as_deref().unwrap_or_default()
            ));
        }
        let mut public_v6_ifaces = Vec::new();
        let mut physical_probe_path = None;
        for destination in PUBLIC_IPV6_ROUTE_PROBES {
            if let Some((interface, gateway)) = route_path_for_ipv6_destination(destination) {
                signature_entries.push(format!(
                    "{destination}:{interface}:{}",
                    gateway.as_deref().unwrap_or_default()
                ));
                if physical_probe_path.is_none() && !is_virtual_interface_name(&interface) {
                    physical_probe_path = Some((interface.clone(), gateway));
                }
                public_v6_ifaces.push(interface);
            }
        }
        let capture_iface = capture_interface(
            default_v6_path.as_ref().map(|(iface, _)| iface),
            &public_v6_ifaces,
            excluded,
        );
        let physical_path = default_v6_path
            .clone()
            .filter(|(interface, _)| !is_virtual_interface_name(interface))
            .or_else(|| {
                Command::new("ip")
                    .args(["-6", "route", "show", "default"])
                    .output()
                    .ok()
                    .and_then(|output| {
                        parse_physical_default_path(&String::from_utf8_lossy(&output.stdout))
                    })
            })
            .or(physical_probe_path);
        CapturedIpv6Route {
            physical_path,
            tun_capture: capture_iface.is_some(),
            capture_iface,
            signature_entries,
        }
    }

    #[cfg(target_os = "windows")]
    {
        let mut public_v6_ifaces = Vec::new();
        let mut physical_path = None;
        for destination in PUBLIC_IPV6_ROUTE_PROBES {
            if let Some((interface, gateway)) = resolve_windows_route_path(destination) {
                signature_entries.push(format!(
                    "{destination}:{interface}:{}",
                    gateway.as_deref().unwrap_or_default()
                ));
                if physical_path.is_none() && !is_virtual_interface_name(&interface) {
                    physical_path = Some((interface.clone(), gateway));
                }
                public_v6_ifaces.push(interface);
            }
        }
        let capture_iface = capture_interface(None, &public_v6_ifaces, excluded);
        CapturedIpv6Route {
            physical_path,
            tun_capture: capture_iface.is_some(),
            capture_iface,
            signature_entries,
        }
    }

    #[cfg(not(any(
        target_os = "macos",
        all(target_os = "linux", not(target_env = "ohos")),
        target_os = "windows"
    )))]
    {
        let _ = excluded;
        CapturedIpv6Route {
            physical_path: None,
            capture_iface: None,
            tun_capture: false,
            signature_entries,
        }
    }
}

/// System proxy dictionary on macOS.
#[cfg(target_os = "macos")]
pub fn system_proxy() -> Option<String> {
    let output = Command::new("scutil").arg("--proxy").output().ok()?;
    parse_scutil_proxy_output(&String::from_utf8_lossy(&output.stdout))
}

#[cfg(not(target_os = "macos"))]
pub fn system_proxy() -> Option<String> {
    None
}

/// Run all cheap probes and assemble the environment verdict.
///
/// `excluded` should contain the daemon's own TUN interface name(s) so a
/// self-owned utun/p2wlan device is not mistaken for a capture client.
pub fn detect_proxy_environment(excluded: &[String]) -> ProxyEnvironment {
    let env_proxies = env_proxies();
    let system_proxy = system_proxy();
    let routes = direct_route_snapshot(excluded);
    ProxyEnvironment {
        env_proxies,
        system_proxy,
        default_route_interface: routes.default_route_interface,
        physical_route_interface: routes.physical_route_interface,
        public_route_interfaces: routes.public_route_interfaces,
        tun_capture: routes.tun_capture,
        capture_iface: routes.capture_iface,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;
    use std::sync::MutexGuard;

    // Tests mutate process environment variables; serialize them so parallel
    // runs cannot observe each other's leftovers.
    fn env_guard() -> MutexGuard<'static, ()> {
        static ENV_LOCK: Mutex<()> = Mutex::new(());
        ENV_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn clear_proxy_environment() -> Vec<(&'static str, Option<String>)> {
        let previous = PROXY_ENV_NAMES
            .iter()
            .copied()
            .map(|name| (name, std::env::var(name).ok()))
            .collect::<Vec<_>>();
        for name in PROXY_ENV_NAMES {
            std::env::remove_var(name);
        }
        previous
    }

    fn restore_proxy_environment(previous: Vec<(&'static str, Option<String>)>) {
        for (name, value) in previous {
            match value {
                Some(value) => std::env::set_var(name, value),
                None => std::env::remove_var(name),
            }
        }
    }

    #[test]
    fn env_proxies_collects_configured_variables() {
        let _guard = env_guard();
        let previous = clear_proxy_environment();
        std::env::set_var("HTTP_PROXY", "http://127.0.0.1:7890");
        std::env::set_var("ALL_PROXY", "socks5://127.0.0.1:7891");
        std::env::set_var("HTTPS_PROXY", "");
        let proxies = env_proxies();
        assert!(proxies.contains(&"http://127.0.0.1:7890".to_string()));
        assert!(proxies.contains(&"socks5://127.0.0.1:7891".to_string()));
        restore_proxy_environment(previous);
    }

    #[test]
    fn env_proxies_ignores_none_sentinel() {
        let _guard = env_guard();
        let previous = clear_proxy_environment();
        std::env::set_var("HTTPS_PROXY", "none");
        assert!(env_proxies().is_empty());
        restore_proxy_environment(previous);
    }

    #[test]
    fn scutil_proxy_output_parses_enabled_proxy() {
        let output = "<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 1
  HTTPSPort : 7890
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 0
}";
        let parsed = parse_scutil_proxy_output(output).unwrap();
        assert!(parsed.contains("HTTPSProxy=127.0.0.1:7890"), "{parsed}");
    }

    #[test]
    fn scutil_proxy_output_ignores_disabled_proxy() {
        let output = "<dictionary> {
  HTTPEnable : 0
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  SOCKSEnable : 0
}";
        assert!(parse_scutil_proxy_output(output).is_none());
    }

    #[test]
    fn route_get_interface_parses_macos_output() {
        let output = "   route to: default
destination: default
       mask: default
    gateway: 192.168.1.1
  interface: utun4
";
        assert_eq!(parse_route_get_interface(output).as_deref(), Some("utun4"));
    }

    #[test]
    fn ip_route_default_parses_linux_output() {
        let output = "default via 192.168.1.1 dev en0 proto dhcp metric 100\n";
        assert_eq!(
            parse_route_default_interface(output).as_deref(),
            Some("en0")
        );
        let tun_output = "default via 10.0.0.1 dev tun0 proto static\n";
        assert_eq!(
            parse_route_default_interface(tun_output).as_deref(),
            Some("tun0")
        );
        assert_eq!(
            parse_route_default_path(output),
            Some(("en0".to_string(), Some("192.168.1.1".to_string())))
        );
    }

    #[test]
    fn route_table_output_parses_bsd_style() {
        let output = "Routing tables

Internet:
Destination        Gateway            Flags        Netif Expire
default            192.168.1.1        UGScg            en0
default            10.0.0.1           UGScg           utun3
";
        assert_eq!(
            parse_route_default_interface(output).as_deref(),
            Some("en0")
        );
    }

    #[cfg(any(
        target_os = "macos",
        all(target_os = "linux", not(target_env = "ohos"))
    ))]
    #[test]
    fn physical_default_parser_skips_split_tun_route() {
        let output = "default 10.0.0.1 UGScg utun23\n\
default 192.168.0.1 UGScg en5\n";
        assert_eq!(
            parse_physical_default_path(output),
            Some(("en5".to_string(), Some("192.168.0.1".to_string())))
        );
    }

    #[cfg(any(
        target_os = "macos",
        all(target_os = "linux", not(target_env = "ohos"))
    ))]
    #[test]
    fn physical_selection_rejects_own_excluded_tun() {
        let output = "default 10.0.0.1 UGScg utun9\n\
default 192.168.0.1 UGScg en5\n";
        // Exclusion is intentionally irrelevant to physical selection: an
        // excluded/self TUN is still virtual and must never be returned as a
        // socket bypass.
        assert_eq!(
            parse_physical_default_path(output),
            Some(("en5".to_string(), Some("192.168.0.1".to_string())))
        );
    }

    #[test]
    fn split_public_routes_are_detected_even_when_default_is_physical() {
        let default = "en5".to_string();
        let public = vec!["utun23".to_string(), "utun23".to_string()];
        assert_eq!(
            capture_interface(Some(&default), &public, &[]).as_deref(),
            Some("utun23")
        );
    }

    #[test]
    fn virtual_capture_interface_excludes_self_tun() {
        let none: Vec<String> = vec![];
        assert!(is_virtual_capture_interface("utun4", &none));
        assert!(is_virtual_capture_interface(
            "tun0",
            &["p2wlan0".to_string()]
        ));
        assert!(!is_virtual_capture_interface(
            "utun4",
            &["utun4".to_string()]
        ));
        assert!(!is_virtual_capture_interface("en0", &none));
        assert!(!is_virtual_capture_interface("", &none));
    }

    #[test]
    fn detect_marks_tun_capture_and_excludes_self() {
        let _guard = env_guard();
        let previous = clear_proxy_environment();
        std::env::set_var("HTTP_PROXY", "http://127.0.0.1:7890");
        let env = detect_proxy_environment(&["utun9".to_string()]);
        assert!(!env.env_proxies.is_empty());
        assert!(env.label().contains("env_proxy"));
        assert!(env.intercepted());
        restore_proxy_environment(previous);
    }

    #[test]
    fn direct_environment_label() {
        let env = ProxyEnvironment {
            env_proxies: vec![],
            system_proxy: None,
            default_route_interface: Some("en0".to_string()),
            physical_route_interface: Some("en0".to_string()),
            public_route_interfaces: vec!["en0".to_string()],
            tun_capture: false,
            capture_iface: None,
        };
        assert_eq!(env.label(), "direct");
        assert!(!env.intercepted());
    }

    #[test]
    fn direct_socket_interface_fails_closed_without_tun_bypass() {
        let captured = ProxyEnvironment {
            tun_capture: true,
            capture_iface: Some("utun23".to_string()),
            ..Default::default()
        };
        assert!(captured.direct_socket_interface().is_err());

        let bypassable = ProxyEnvironment {
            tun_capture: true,
            capture_iface: Some("utun23".to_string()),
            physical_route_interface: Some("en5".to_string()),
            ..Default::default()
        };
        assert_eq!(
            bypassable.direct_socket_interface().unwrap().as_deref(),
            Some("en5")
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_inet6_default_routes_prefer_physical_candidate_interface_and_ignore_scoped_utun() {
        let table = "Routing tables

Internet6:
Destination                             Gateway                                 Flags               Netif Expire
default                                 fe80::1%en0                             UGcIg                 en0       
default                                 fe80::2%en5                             UGcIg                 en5       86400
default                                 fe80::%utun0                            UGcIg               utun0       
";
        let rows = parse_macos_inet6_default_routes(table);
        assert_eq!(
            rows,
            vec![
                ("en0".to_string(), Some("fe80::1%en0".to_string()), true),
                ("en5".to_string(), Some("fe80::2%en5".to_string()), true),
                ("utun0".to_string(), Some("fe80::%utun0".to_string()), true),
            ]
        );
        // Prefer the interface that actually has a non-link-local IPv6 address.
        let picked = select_physical_macos_ipv6_route(None, &[], &rows, |iface| iface == "en0");
        assert_eq!(
            picked,
            Some(("en0".to_string(), Some("fe80::1%en0".to_string())))
        );
        // Scoped routes without candidate IPv6 addresses must not be chosen.
        assert_eq!(
            select_physical_macos_ipv6_route(None, &[], &rows, |_| false),
            None
        );
        // Scoped `utun0` must not trigger foreign TUN capture.
        let unscoped_virtual = rows
            .iter()
            .any(|(iface, _, scoped)| !scoped && is_virtual_capture_interface(iface, &[]));
        assert!(!unscoped_virtual);
    }

    #[test]
    fn direct_ipv6_bind_plan_respects_split_nics_tun_capture_and_ipv4_only_hosts() {
        let split_mac = DirectRouteSnapshot {
            physical_route_interface: Some("en5".to_string()),
            ipv6_physical_route_interface: Some("en0".to_string()),
            ..Default::default()
        };
        assert_eq!(
            split_mac.resolve_ipv6_bind_plan(false, || true),
            Ipv6SocketBindPlan::Bind(Some("en0".to_string()))
        );

        let ipv4_only = DirectRouteSnapshot {
            physical_route_interface: Some("en5".to_string()),
            ipv6_physical_route_interface: None,
            ..Default::default()
        };
        assert_eq!(
            ipv4_only.resolve_ipv6_bind_plan(false, || true),
            Ipv6SocketBindPlan::Disabled
        );

        let ula_only_same_iface = DirectRouteSnapshot {
            physical_route_interface: Some("eth0".to_string()),
            ipv6_physical_route_interface: None,
            ..Default::default()
        };
        assert_eq!(
            ula_only_same_iface.resolve_ipv6_bind_plan(true, || true),
            Ipv6SocketBindPlan::Bind(Some("eth0".to_string()))
        );

        let captured_without_v6_bypass = DirectRouteSnapshot {
            physical_route_interface: Some("en5".to_string()),
            ipv6_physical_route_interface: None,
            tun_capture: true,
            ..Default::default()
        };
        assert_eq!(
            captured_without_v6_bypass.resolve_ipv6_bind_plan(true, || true),
            Ipv6SocketBindPlan::Disabled
        );
    }
}

/// Difference between kernel clocks that include and exclude system suspend.
#[derive(Default)]
pub(crate) struct ResumeWatch(Option<Duration>);

impl ResumeWatch {
    pub(crate) fn resumed(&mut self) -> bool {
        self.observe(suspended_time())
    }

    fn observe(&mut self, sample: Option<Duration>) -> bool {
        let Some(sample) = sample else {
            return false;
        };
        self.0
            .replace(sample)
            .is_some_and(|previous| sample.saturating_sub(previous) >= Duration::from_secs(2))
    }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
fn suspended_time() -> Option<Duration> {
    #[cfg(target_os = "linux")]
    let (continuous, active) = (libc::CLOCK_BOOTTIME, libc::CLOCK_MONOTONIC);
    #[cfg(target_os = "macos")]
    let (continuous, active) = (libc::CLOCK_MONOTONIC_RAW, libc::CLOCK_UPTIME_RAW);
    fn read(id: libc::clockid_t) -> Option<Duration> {
        let mut ts = std::mem::MaybeUninit::<libc::timespec>::uninit();
        // SAFETY: clock_gettime initializes the entire timespec on success.
        if unsafe { libc::clock_gettime(id, ts.as_mut_ptr()) } != 0 {
            return None;
        }
        let ts = unsafe { ts.assume_init() };
        Some(Duration::new(
            ts.tv_sec.try_into().ok()?,
            ts.tv_nsec.try_into().ok()?,
        ))
    }
    Some(read(continuous)?.saturating_sub(read(active)?))
}

#[cfg(not(any(target_os = "linux", target_os = "macos")))]
fn suspended_time() -> Option<Duration> {
    None
}

#[cfg(test)]
#[test]
fn suspend_delta_reports_one_resume_without_wall_clock_jumps() {
    let mut watch = ResumeWatch::default();
    assert!(!watch.observe(Some(Duration::ZERO)));
    assert!(watch.observe(Some(Duration::from_secs(3))));
    assert!(!watch.observe(Some(Duration::from_secs(3))));
}
