//! Multi-address endpoint resolution for Control/Relay connections.
//!
//! The system resolver's `AF_UNSPEC` lookup can wait for a stalled AAAA query
//! even on IPv4-only networks. Resolve A and AAAA records separately instead:
//! prefer IPv4 when it is available, include IPv6 when it resolves promptly,
//! and fall back to IPv6 when IPv4 has no result, fails, or times out. This
//! avoids both forcing IPv4 globally and waiting on a stalled IPv6 lookup.

use std::future::Future;
use std::io;
use std::net::{IpAddr, SocketAddr};
use std::time::Duration;

const FAMILY_LOOKUP_TIMEOUT: Duration = Duration::from_secs(2);
const IPV6_GRACE_AFTER_IPV4: Duration = Duration::from_millis(150);

/// Resolve `host` into socket addresses, preferring IPv4 without dropping
/// IPv6 fallback or waiting indefinitely on a stalled family lookup.
pub async fn resolve_host_addresses(host: &str, port: u16) -> io::Result<Vec<SocketAddr>> {
    if let Some(address) = parse_literal(host, port) {
        return Ok(vec![address]);
    }

    let ipv4_handle = tokio::task::spawn_blocking({
        let host = host.to_owned();
        move || system_lookup_family(&host, port, Family::V4)
    });
    let ipv6_handle = tokio::task::spawn_blocking({
        let host = host.to_owned();
        move || system_lookup_family(&host, port, Family::V6)
    });
    let ipv4_lookup = async move {
        ipv4_handle
            .await
            .map_err(|error| io::Error::other(format!("DNS resolver task failed: {error}")))?
    };
    let ipv6_lookup = async move {
        ipv6_handle
            .await
            .map_err(|error| io::Error::other(format!("DNS resolver task failed: {error}")))?
    };
    resolve_lookup_futures(
        ipv4_lookup,
        ipv6_lookup,
        FAMILY_LOOKUP_TIMEOUT,
        IPV6_GRACE_AFTER_IPV4,
    )
    .await
}

async fn resolve_lookup_futures<F4, F6>(
    ipv4: F4,
    ipv6: F6,
    timeout: Duration,
    ipv6_grace: Duration,
) -> io::Result<Vec<SocketAddr>>
where
    F4: Future<Output = io::Result<Vec<SocketAddr>>>,
    F6: Future<Output = io::Result<Vec<SocketAddr>>>,
{
    tokio::pin!(ipv4);
    tokio::pin!(ipv6);

    let mut addresses = Vec::new();
    let mut ipv4_error: Option<io::Error> = None;
    let ipv4_result = tokio::time::timeout(timeout, ipv4.as_mut()).await;
    let has_ipv4 = match ipv4_result {
        Ok(Ok(found)) => {
            append_unique(&mut addresses, found);
            !addresses.is_empty()
        }
        Ok(Err(error)) => {
            ipv4_error = Some(error);
            false
        }
        Err(_) => {
            ipv4_error = Some(io::Error::new(
                io::ErrorKind::TimedOut,
                "IPv4 DNS lookup timed out",
            ));
            false
        }
    };

    // When IPv4 is usable, do not hold the connection behind a stalled AAAA
    // query. When IPv4 is absent or failed, give IPv6 the full timeout budget
    // so IPv6-only deployments keep working.
    let ipv6_wait = if has_ipv4 { ipv6_grace } else { timeout };
    match tokio::time::timeout(ipv6_wait, ipv6.as_mut()).await {
        Ok(Ok(found)) => append_unique(&mut addresses, found),
        Ok(Err(error)) => {
            if addresses.is_empty() {
                return Err(merge_lookup_errors(ipv4_error, error));
            }
        }
        Err(_) => {
            if addresses.is_empty() {
                return Err(ipv4_error.unwrap_or_else(|| {
                    io::Error::new(io::ErrorKind::TimedOut, "IPv6 DNS lookup timed out")
                }));
            }
        }
    }

    if addresses.is_empty() {
        return Err(ipv4_error.unwrap_or_else(|| {
            io::Error::new(
                io::ErrorKind::AddrNotAvailable,
                "resolver returned no addresses",
            )
        }));
    }
    Ok(addresses)
}

fn merge_lookup_errors(ipv4_error: Option<io::Error>, ipv6_error: io::Error) -> io::Error {
    match ipv4_error {
        Some(ipv4_error) => io::Error::new(
            ipv6_error.kind(),
            format!("IPv4 lookup failed: {ipv4_error}; IPv6 lookup failed: {ipv6_error}"),
        ),
        None => ipv6_error,
    }
}

fn append_unique(addresses: &mut Vec<SocketAddr>, found: Vec<SocketAddr>) {
    for address in found {
        if !addresses.contains(&address) {
            addresses.push(address);
        }
    }
}

fn parse_literal(host: &str, port: u16) -> Option<SocketAddr> {
    let bare = host
        .strip_prefix('[')
        .and_then(|value| value.strip_suffix(']'))
        .unwrap_or(host);
    bare.parse::<IpAddr>()
        .ok()
        .map(|ip| SocketAddr::new(ip, port))
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Family {
    V4,
    V6,
}

#[cfg(unix)]
fn system_lookup_family(host: &str, port: u16, family: Family) -> io::Result<Vec<SocketAddr>> {
    use std::ffi::{CStr, CString};
    use std::os::raw::c_char;

    let host = CString::new(host)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "host contains NUL byte"))?;
    let port = CString::new(port.to_string()).map_err(io::Error::other)?;
    let mut hints: libc::addrinfo = unsafe { std::mem::zeroed() };
    hints.ai_family = match family {
        Family::V4 => libc::AF_INET,
        Family::V6 => libc::AF_INET6,
    };
    hints.ai_socktype = libc::SOCK_STREAM;
    let mut result: *mut libc::addrinfo = std::ptr::null_mut();
    let code = unsafe {
        libc::getaddrinfo(
            host.as_ptr(),
            port.as_ptr(),
            &hints,
            &mut result as *mut *mut libc::addrinfo,
        )
    };
    if code != 0 {
        let message = unsafe {
            let pointer: *const c_char = libc::gai_strerror(code);
            if pointer.is_null() {
                format!("getaddrinfo failed with code {code}")
            } else {
                CStr::from_ptr(pointer).to_string_lossy().into_owned()
            }
        };
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            format!("getaddrinfo failed: {message}"),
        ));
    }

    let mut addresses = Vec::new();
    unsafe {
        let mut current = result;
        while !current.is_null() {
            let info = &*current;
            if !info.ai_addr.is_null() {
                match (family, info.ai_family) {
                    (Family::V4, libc::AF_INET) => {
                        let sock = &*(info.ai_addr as *const libc::sockaddr_in);
                        let ip = std::net::Ipv4Addr::from(u32::from_be(sock.sin_addr.s_addr));
                        addresses.push(SocketAddr::new(ip.into(), u16::from_be(sock.sin_port)));
                    }
                    (Family::V6, libc::AF_INET6) => {
                        let sock = &*(info.ai_addr as *const libc::sockaddr_in6);
                        let ip = std::net::Ipv6Addr::from(sock.sin6_addr.s6_addr);
                        addresses.push(SocketAddr::new(ip.into(), u16::from_be(sock.sin6_port)));
                    }
                    _ => {}
                }
            }
            current = info.ai_next;
        }
        libc::freeaddrinfo(result);
    }
    if addresses.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            "resolver returned no addresses",
        ));
    }
    Ok(addresses)
}

#[cfg(not(unix))]
fn system_lookup_family(host: &str, port: u16, family: Family) -> io::Result<Vec<SocketAddr>> {
    use std::net::ToSocketAddrs;

    let addresses = (host, port)
        .to_socket_addrs()?
        .filter(|address| match family {
            Family::V4 => address.is_ipv4(),
            Family::V6 => address.is_ipv6(),
        })
        .collect::<Vec<_>>();
    if addresses.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            "resolver returned no addresses",
        ));
    }
    Ok(addresses)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::future::pending;

    #[tokio::test]
    async fn literal_ipv4_and_ipv6_bypass_resolver() {
        let v4 = resolve_host_addresses("127.0.0.1", 18081).await.unwrap();
        assert_eq!(v4, vec!["127.0.0.1:18081".parse().unwrap()]);
        let v6 = resolve_host_addresses("::1", 18081).await.unwrap();
        assert_eq!(v6, vec!["[::1]:18081".parse().unwrap()]);
        let bracketed = resolve_host_addresses("[::1]", 18081).await.unwrap();
        assert_eq!(bracketed, vec!["[::1]:18081".parse().unwrap()]);
    }

    #[tokio::test]
    async fn ipv4_and_fast_ipv6_results_are_combined_in_ipv4_first_order() {
        let result = resolve_lookup_futures(
            async { Ok(vec!["127.0.0.2:80".parse().unwrap()]) },
            async {
                tokio::task::yield_now().await;
                Ok(vec!["[::1]:80".parse().unwrap()])
            },
            Duration::from_millis(100),
            Duration::from_millis(50),
        )
        .await
        .unwrap();
        assert_eq!(
            result,
            vec!["127.0.0.2:80".parse().unwrap(), "[::1]:80".parse().unwrap()]
        );
    }

    #[tokio::test]
    async fn ipv4_success_does_not_wait_for_a_stalled_aaaa_lookup() {
        let started = tokio::time::Instant::now();
        let result = resolve_lookup_futures(
            async { Ok(vec!["127.0.0.2:80".parse().unwrap()]) },
            pending::<io::Result<Vec<SocketAddr>>>(),
            Duration::from_millis(500),
            Duration::from_millis(10),
        )
        .await
        .unwrap();
        assert_eq!(result, vec!["127.0.0.2:80".parse().unwrap()]);
        assert!(started.elapsed() < Duration::from_millis(200));
    }

    #[tokio::test]
    async fn ipv6_is_used_when_ipv4_has_no_addresses() {
        let result = resolve_lookup_futures(
            async {
                Err(io::Error::new(
                    io::ErrorKind::AddrNotAvailable,
                    "no A record",
                ))
            },
            async { Ok(vec!["[::1]:80".parse().unwrap()]) },
            Duration::from_millis(100),
            Duration::from_millis(50),
        )
        .await
        .unwrap();
        assert_eq!(result, vec!["[::1]:80".parse().unwrap()]);
    }

    #[tokio::test]
    async fn ipv6_is_used_when_ipv4_times_out() {
        let result = resolve_lookup_futures(
            pending::<io::Result<Vec<SocketAddr>>>(),
            async { Ok(vec!["[::1]:80".parse().unwrap()]) },
            Duration::from_millis(30),
            Duration::from_millis(50),
        )
        .await
        .unwrap();
        assert_eq!(result, vec!["[::1]:80".parse().unwrap()]);
    }

    #[tokio::test]
    async fn both_families_failing_returns_an_error() {
        let result = resolve_lookup_futures(
            async {
                Err(io::Error::new(
                    io::ErrorKind::AddrNotAvailable,
                    "no A record",
                ))
            },
            async {
                Err(io::Error::new(
                    io::ErrorKind::AddrNotAvailable,
                    "no AAAA record",
                ))
            },
            Duration::from_millis(100),
            Duration::from_millis(50),
        )
        .await;
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn empty_family_results_are_not_reported_as_success() {
        let result = resolve_lookup_futures(
            async { Ok(Vec::new()) },
            async { Ok(Vec::new()) },
            Duration::from_millis(100),
            Duration::from_millis(50),
        )
        .await;
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn localhost_resolves_with_ipv4_first_when_available() {
        let addrs = resolve_host_addresses("localhost", 18081).await.unwrap();
        assert!(!addrs.is_empty());
        if let Some(first_ipv6_index) = addrs.iter().position(|addr| addr.is_ipv6()) {
            let first_ipv4_index = addrs
                .iter()
                .position(|addr| addr.is_ipv4())
                .expect("IPv4 address should remain when IPv6 is present");
            assert!(
                first_ipv4_index < first_ipv6_index,
                "IPv4 addresses must precede IPv6 addresses"
            );
        }
    }
}
