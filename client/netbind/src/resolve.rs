//! IPv4-first endpoint resolution for Control/Relay connections.
//!
//! `tokio::net::lookup_host` calls `getaddrinfo(AF_UNSPEC)`. On IPv4-only NAS
//! networks, the AAAA half of that lookup can stall for ~5 seconds even when
//! the domain has no AAAA record. That stall matches the relay's 5-second
//! `register_timeout`, causing Control WebSocket disconnects and relay
//! registration timeouts on every reconnect.
//!
//! Resolving A records first keeps dynamic DNS (the server IP may change at
//! any time) without a hardcoded hosts entry, and falls back to `AF_UNSPEC`
//! only when IPv4 yields no address (IPv6-only deployments).

use std::io;
use std::net::{IpAddr, SocketAddr};
use std::time::Duration;
use tokio::net::lookup_host;

const IPV4_LOOKUP_TIMEOUT: Duration = Duration::from_secs(2);

/// Resolve `host` to socket addresses, preferring IPv4 to avoid AAAA stalls.
///
/// Literal IP addresses are returned immediately. For DNS names this asks the
/// system resolver for A records only; if no A record exists, it falls back to
/// the standard `AF_UNSPEC` lookup so IPv6-only setups keep working.
pub async fn resolve_host_ipv4_first(host: &str, port: u16) -> io::Result<Vec<SocketAddr>> {
    if let Some(addr) = parse_literal(host, port) {
        return Ok(vec![addr]);
    }

    let lookup = tokio::task::spawn_blocking({
        let host = host.to_owned();
        move || getaddrinfo_ipv4(&host, port)
    });
    match tokio::time::timeout(IPV4_LOOKUP_TIMEOUT, lookup).await {
        Ok(Ok(Ok(addrs))) if !addrs.is_empty() => return Ok(dedup(addrs)),
        Ok(Ok(Err(error))) => {
            // Resolver answered with no usable A record: try AF_UNSPEC for IPv6-only sites.
            tracing::debug!("IPv4 resolution failed for {host}: {error}; trying AF_UNSPEC");
        }
        Ok(Err(error)) => {
            return Err(io::Error::other(format!("DNS resolver task failed: {error}")));
        }
        Err(_) => {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                format!("IPv4 DNS lookup for {host} timed out"),
            ));
        }
        Ok(Ok(Ok(_))) => {}
    }

    let mut out = Vec::new();
    for addr in lookup_host((host, port)).await? {
        if !out.contains(&addr) {
            out.push(addr);
        }
    }
    if out.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            format!("resolver returned no addresses for {host}:{port}"),
        ));
    }
    Ok(out)
}

fn parse_literal(host: &str, port: u16) -> Option<SocketAddr> {
    let bare = host
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(host);
    bare.parse::<IpAddr>()
        .ok()
        .map(|ip| SocketAddr::new(ip, port))
}

fn dedup(addrs: Vec<SocketAddr>) -> Vec<SocketAddr> {
    let mut out = Vec::with_capacity(addrs.len());
    for addr in addrs {
        if !out.contains(&addr) {
            out.push(addr);
        }
    }
    out
}

#[cfg(unix)]
fn getaddrinfo_ipv4(host: &str, port: u16) -> io::Result<Vec<SocketAddr>> {
    use std::ffi::{CStr, CString};

    let c_host = CString::new(host)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "host contains NUL byte"))?;
    let c_port = CString::new(port.to_string()).map_err(io::Error::other)?;
    let mut hints: libc::addrinfo = unsafe { std::mem::zeroed() };
    hints.ai_family = libc::AF_INET;
    hints.ai_socktype = libc::SOCK_STREAM;
    let mut result: *mut libc::addrinfo = std::ptr::null_mut();
    let code = unsafe { libc::getaddrinfo(c_host.as_ptr(), c_port.as_ptr(), &hints, &mut result) };
    if code != 0 {
        let reason = unsafe { CStr::from_ptr(libc::gai_strerror(code)) }
            .to_string_lossy()
            .into_owned();
        return Err(io::Error::other(format!("getaddrinfo(AF_INET): {reason}")));
    }
    let mut addrs = Vec::new();
    let mut current = result;
    unsafe {
        while !current.is_null() {
            let info = &*current;
            if info.ai_family == libc::AF_INET && !info.ai_addr.is_null() {
                let sock = &*(info.ai_addr as *const libc::sockaddr_in);
                let ip = std::net::Ipv4Addr::from(u32::from_be(sock.sin_addr.s_addr));
                addrs.push(SocketAddr::new(ip.into(), u16::from_be(sock.sin_port)));
            }
            current = info.ai_next;
        }
        libc::freeaddrinfo(result);
    }
    if addrs.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            "getaddrinfo(AF_INET) returned no addresses",
        ));
    }
    Ok(addrs)
}

#[cfg(windows)]
fn getaddrinfo_ipv4(host: &str, port: u16) -> io::Result<Vec<SocketAddr>> {
    use std::sync::Once;
    use windows_sys::Win32::Networking::WinSock::{
        freeaddrinfo, getaddrinfo, WSAStartup, ADDRINFOA, AF_INET, SOCKADDR_IN, SOCK_STREAM,
        WSADATA,
    };

    // Direct getaddrinfo calls need Winsock initialized even before tokio net runs.
    static WINSOCK: Once = Once::new();
    WINSOCK.call_once(|| unsafe {
        let mut data: WSADATA = std::mem::zeroed();
        let _ = WSAStartup(0x0202, &mut data);
    });

    let c_host = std::ffi::CString::new(host)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "host contains NUL byte"))?;
    let c_port = std::ffi::CString::new(port.to_string()).map_err(io::Error::other)?;
    let hints: ADDRINFOA = unsafe { std::mem::zeroed() };
    let mut hints = hints;
    hints.ai_family = i32::from(AF_INET);
    hints.ai_socktype = i32::from(SOCK_STREAM);
    let mut result: *mut ADDRINFOA = std::ptr::null_mut();
    let code = unsafe {
        getaddrinfo(
            c_host.as_ptr().cast(),
            c_port.as_ptr().cast(),
            &hints,
            &mut result,
        )
    };
    if code != 0 {
        return Err(io::Error::other(format!(
            "getaddrinfo(AF_INET) failed: winsock error {code}"
        )));
    }
    let mut addrs = Vec::new();
    let mut current = result;
    unsafe {
        while !current.is_null() {
            let info = &*current;
            if info.ai_family == i32::from(AF_INET) && !info.ai_addr.is_null() {
                let sock = &*(info.ai_addr as *const SOCKADDR_IN);
                let ip = std::net::Ipv4Addr::from(u32::from_be(sock.sin_addr.S_un.S_addr));
                addrs.push(SocketAddr::new(ip.into(), u16::from_be(sock.sin_port)));
            }
            current = info.ai_next;
        }
        freeaddrinfo(result);
    }
    if addrs.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            "getaddrinfo(AF_INET) returned no addresses",
        ));
    }
    Ok(addrs)
}

#[cfg(not(any(unix, windows)))]
fn getaddrinfo_ipv4(_host: &str, _port: u16) -> io::Result<Vec<SocketAddr>> {
    Err(io::ErrorKind::Unsupported.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn literal_ipv4_and_ipv6_bypass_resolver() {
        let v4 = resolve_host_ipv4_first("127.0.0.1", 18081).await.unwrap();
        assert_eq!(v4, vec!["127.0.0.1:18081".parse().unwrap()]);
        let v6 = resolve_host_ipv4_first("::1", 18081).await.unwrap();
        assert_eq!(v6, vec!["[::1]:18081".parse().unwrap()]);
        let bracketed = resolve_host_ipv4_first("[::1]", 18081).await.unwrap();
        assert_eq!(bracketed, vec!["[::1]:18081".parse().unwrap()]);
    }

    #[tokio::test]
    async fn localhost_resolves_to_ipv4_without_af_unspec_stall() {
        let addrs = resolve_host_ipv4_first("localhost", 18081).await.unwrap();
        assert!(addrs.iter().all(|a| a.is_ipv4()));
        assert!(!addrs.is_empty());
    }
}
