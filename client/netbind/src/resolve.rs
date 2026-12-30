//! Multi-address endpoint resolution for Control/Relay/WebSocket connections.
//!
//! The system resolver's `AF_UNSPEC` lookup can wait for a stalled AAAA query
//! even on IPv4-only networks. Resolve A and AAAA records separately instead:
//! expose addresses as each family resolves so connection attempts start
//! immediately, prefer IPv4 without dropping a late IPv6 fallback, and bound
//! every blocking lookup with a shared deadline and a finite concurrency
//! permit held until the system call really returns.

use std::io;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, LazyLock};
use std::time::Duration;

use tokio::sync::{mpsc, Semaphore};
use tokio::task::JoinHandle;

/// Shared total budget for one host resolution, including permit waits,
/// both family lookups, and late-family collection.
pub const RESOLUTION_BUDGET: Duration = Duration::from_secs(2);
/// Short grace granted to IPv4 when IPv6 resolves first, so a dual-stack
/// response still comes back in IPv4-first order without waiting the full
/// lookup budget for a stalled A lookup.
const IPV4_PREFERENCE_GRACE: Duration = Duration::from_millis(150);
/// Maximum blocking `getaddrinfo` calls allowed in flight globally. A lookup
/// owns its permit inside the blocking closure, so cancelling the async caller
/// cannot free the slot early or accumulate an unbounded pile of late tasks.
pub const MAX_CONCURRENT_BLOCKING_LOOKUPS: usize = 8;

static BLOCKING_LOOKUP_PERMITS: LazyLock<Arc<Semaphore>> =
    LazyLock::new(|| Arc::new(Semaphore::new(MAX_CONCURRENT_BLOCKING_LOOKUPS)));

type LookupFn = dyn Fn(&str, u16, Family) -> io::Result<Vec<SocketAddr>> + Send + Sync;

enum ResolutionEvent {
    Batch(Vec<SocketAddr>),
    Error(io::Error),
    Done,
}

/// Stream of resolved addresses. Each batch belongs to one family and is
/// delivered as soon as that family's lookup finishes; `None` means the
/// resolution is finished (either both families settled or the shared budget
/// expired). An `Err` is only delivered when no address was produced at all.
pub struct HostResolution {
    rx: mpsc::Receiver<ResolutionEvent>,
    finished: bool,
}

impl HostResolution {
    /// Wait for the next resolved address batch.
    pub async fn next(&mut self) -> Option<io::Result<Vec<SocketAddr>>> {
        if self.finished {
            return None;
        }
        match self.rx.recv().await {
            Some(ResolutionEvent::Batch(addresses)) => Some(Ok(addresses)),
            Some(ResolutionEvent::Error(error)) => {
                self.finished = true;
                Some(Err(error))
            }
            Some(ResolutionEvent::Done) | None => {
                self.finished = true;
                None
            }
        }
    }
}

/// Start resolving `host` into a stream of address batches.
pub fn resolve_host_stream(host: &str, port: u16) -> HostResolution {
    if let Some(address) = parse_literal(host, port) {
        return literal_resolution(address);
    }
    let lookup: Arc<LookupFn> = Arc::new(system_lookup_family);
    start_resolution_with_lookup(
        host,
        port,
        lookup,
        Arc::clone(&BLOCKING_LOOKUP_PERMITS),
        RESOLUTION_BUDGET,
    )
}

/// Resolve `host` into one address list, preferring IPv4 when both families
/// resolve close together while keeping IPv6 reachable.
pub async fn resolve_host_addresses(host: &str, port: u16) -> io::Result<Vec<SocketAddr>> {
    let mut stream = resolve_host_stream(host, port);
    collect_resolution(&mut stream, IPV4_PREFERENCE_GRACE).await
}

fn literal_resolution(address: SocketAddr) -> HostResolution {
    let (tx, rx) = mpsc::channel(2);
    let _ = tx.try_send(ResolutionEvent::Batch(vec![address]));
    drop(tx);
    HostResolution {
        rx,
        finished: false,
    }
}

fn start_resolution_with_lookup(
    host: &str,
    port: u16,
    lookup: Arc<LookupFn>,
    permits: Arc<Semaphore>,
    budget: Duration,
) -> HostResolution {
    let (tx, rx) = mpsc::channel(4);
    let host = host.to_owned();
    tokio::spawn(async move {
        run_resolution_worker(host, port, lookup, permits, budget, tx).await;
    });
    HostResolution {
        rx,
        finished: false,
    }
}

async fn run_resolution_worker(
    host: String,
    port: u16,
    lookup: Arc<LookupFn>,
    permits: Arc<Semaphore>,
    budget: Duration,
    tx: mpsc::Sender<ResolutionEvent>,
) {
    let deadline = tokio::time::Instant::now() + budget;
    let v4 = lookup_with_permit(
        Arc::clone(&permits),
        deadline,
        Arc::clone(&lookup),
        host.clone(),
        port,
        Family::V4,
    );
    let v6 = lookup_with_permit(permits, deadline, lookup, host, port, Family::V6);
    tokio::pin!(v4);
    tokio::pin!(v6);

    let mut v4_done = false;
    let mut v6_done = false;
    let mut v4_error: Option<io::Error> = None;
    let mut v6_error: Option<io::Error> = None;
    let mut sent_addresses = false;

    while !(v4_done && v6_done) {
        if tokio::time::Instant::now() >= deadline {
            break;
        }
        let event = tokio::select! {
            biased;
            _ = tx.closed() => return,
            result = &mut v4, if !v4_done => Some((Family::V4, result)),
            result = &mut v6, if !v6_done => Some((Family::V6, result)),
            _ = tokio::time::sleep_until(deadline) => None,
        };
        let Some((family, result)) = event else {
            break;
        };
        match result {
            Ok(addresses) if !addresses.is_empty() => {
                if tx.send(ResolutionEvent::Batch(addresses)).await.is_err() {
                    return;
                }
                sent_addresses = true;
            }
            Ok(_) => {
                let error = io::Error::new(
                    io::ErrorKind::AddrNotAvailable,
                    "resolver returned no addresses",
                );
                match family {
                    Family::V4 => v4_error = Some(error),
                    Family::V6 => v6_error = Some(error),
                }
            }
            Err(error) => match family {
                Family::V4 => v4_error = Some(error),
                Family::V6 => v6_error = Some(error),
            },
        }
        match family {
            Family::V4 => v4_done = true,
            Family::V6 => v6_done = true,
        }
    }

    if sent_addresses {
        let _ = tx.send(ResolutionEvent::Done).await;
    } else {
        let error = match (v4_error, v6_error) {
            (Some(v4), Some(v6)) => merge_lookup_errors(Some(v4), v6),
            (Some(error), None) | (None, Some(error)) => error,
            (None, None) => io::Error::new(io::ErrorKind::TimedOut, "DNS lookup timed out"),
        };
        let _ = tx.send(ResolutionEvent::Error(error)).await;
    }
}

async fn lookup_with_permit(
    permits: Arc<Semaphore>,
    deadline: tokio::time::Instant,
    lookup: Arc<LookupFn>,
    host: String,
    port: u16,
    family: Family,
) -> io::Result<Vec<SocketAddr>> {
    let permit = match tokio::time::timeout_at(deadline, permits.acquire_owned()).await {
        Ok(Ok(permit)) => permit,
        Ok(Err(_)) => {
            return Err(io::Error::other("DNS lookup concurrency limiter closed"));
        }
        Err(_) => {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "DNS lookup concurrency slot wait timed out",
            ));
        }
    };
    let mut handle: JoinHandle<io::Result<Vec<SocketAddr>>> =
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            lookup(&host, port, family)
        });
    match tokio::time::timeout_at(deadline, &mut handle).await {
        Ok(joined) => joined
            .map_err(|error| io::Error::other(format!("DNS resolver task failed: {error}")))?,
        Err(_) => Err(io::Error::new(
            io::ErrorKind::TimedOut,
            "DNS lookup timed out",
        )),
    }
}

async fn collect_resolution(
    stream: &mut HostResolution,
    ipv4_preference_grace: Duration,
) -> io::Result<Vec<SocketAddr>> {
    let mut ipv4 = Vec::new();
    let mut ipv6 = Vec::new();
    loop {
        // If IPv6 resolved first, give IPv4 only a short grace to preserve
        // IPv4-first ordering. Do not wait the full budget for a stalled A.
        // If IPv4 resolved first, keep consuming the stream until IPv6 arrives
        // or the shared deadline closes it, so a late IPv6 fallback is kept.
        let next = if !ipv6.is_empty() && ipv4.is_empty() {
            match tokio::time::timeout(ipv4_preference_grace, stream.next()).await {
                Ok(next) => next,
                Err(_) => break,
            }
        } else {
            stream.next().await
        };
        match next {
            Some(Ok(addresses)) => {
                for address in addresses {
                    let target = if address.is_ipv4() {
                        &mut ipv4
                    } else {
                        &mut ipv6
                    };
                    if !target.contains(&address) {
                        target.push(address);
                    }
                }
                if !ipv4.is_empty() && !ipv6.is_empty() {
                    break;
                }
            }
            Some(Err(error)) => {
                if ipv4.is_empty() && ipv6.is_empty() {
                    return Err(error);
                }
                break;
            }
            None => break,
        }
    }
    if ipv4.is_empty() && ipv6.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            "resolver returned no addresses",
        ));
    }
    ipv4.extend(ipv6);
    Ok(ipv4)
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

#[cfg(windows)]
fn ensure_winsock_initialized() -> io::Result<()> {
    use windows_sys::Win32::Networking::WinSock::{WSAStartup, WSADATA};

    static INIT: std::sync::OnceLock<Result<(), i32>> = std::sync::OnceLock::new();
    let result = INIT.get_or_init(|| unsafe {
        let mut data: WSADATA = std::mem::zeroed();
        let code = WSAStartup(0x0202, &mut data);
        if code == 0 {
            Ok(())
        } else {
            Err(code)
        }
    });
    match *result {
        Ok(()) => Ok(()),
        Err(code) => Err(io::Error::other(format!(
            "WSAStartup failed with code {code}"
        ))),
    }
}

#[cfg(windows)]
fn system_lookup_family(host: &str, port: u16, family: Family) -> io::Result<Vec<SocketAddr>> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Networking::WinSock::{
        FreeAddrInfoW, GetAddrInfoW, ADDRINFOW, AF_INET, AF_INET6, SOCK_STREAM,
    };

    ensure_winsock_initialized()?;
    let host_wide = std::ffi::OsStr::new(host)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect::<Vec<u16>>();
    let port_wide = port
        .to_string()
        .encode_utf16()
        .chain(std::iter::once(0))
        .collect::<Vec<u16>>();
    let mut hints: ADDRINFOW = unsafe { std::mem::zeroed() };
    hints.ai_family = match family {
        Family::V4 => AF_INET as i32,
        Family::V6 => AF_INET6 as i32,
    };
    hints.ai_socktype = SOCK_STREAM;
    let mut result: *mut ADDRINFOW = std::ptr::null_mut();
    let code = unsafe { GetAddrInfoW(host_wide.as_ptr(), port_wide.as_ptr(), &hints, &mut result) };
    if code != 0 {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            format!("GetAddrInfoW failed with code {code}"),
        ));
    }

    let mut addresses = Vec::new();
    unsafe {
        let mut current = result;
        while !current.is_null() {
            let info = &*current;
            if !info.ai_addr.is_null() && info.ai_addrlen >= 8 {
                // Parse the returned sockaddr bytes directly instead of
                // depending on target-specific union field names.
                let bytes = std::slice::from_raw_parts(info.ai_addr as *const u8, info.ai_addrlen);
                let raw_family = u16::from_ne_bytes([bytes[0], bytes[1]]);
                let port = u16::from_be_bytes([bytes[2], bytes[3]]);
                match (family, raw_family) {
                    (Family::V4, AF_INET) if bytes.len() >= 8 => {
                        let ip = std::net::Ipv4Addr::new(bytes[4], bytes[5], bytes[6], bytes[7]);
                        addresses.push(SocketAddr::new(ip.into(), port));
                    }
                    (Family::V6, AF_INET6) if bytes.len() >= 24 => {
                        let mut octets = [0u8; 16];
                        octets.copy_from_slice(&bytes[8..24]);
                        let ip = std::net::Ipv6Addr::from(octets);
                        addresses.push(SocketAddr::new(ip.into(), port));
                    }
                    _ => {}
                }
            }
            current = info.ai_next;
        }
        FreeAddrInfoW(result);
    }
    if addresses.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::AddrNotAvailable,
            "resolver returned no addresses",
        ));
    }
    Ok(addresses)
}

#[cfg(not(any(unix, windows)))]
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
pub(crate) struct TestResolutionSender {
    tx: mpsc::Sender<ResolutionEvent>,
}

#[cfg(test)]
impl TestResolutionSender {
    pub(crate) async fn batch(&self, addresses: Vec<SocketAddr>) -> bool {
        self.tx
            .send(ResolutionEvent::Batch(addresses))
            .await
            .is_ok()
    }

    pub(crate) async fn done(&self) -> bool {
        self.tx.send(ResolutionEvent::Done).await.is_ok()
    }
}

#[cfg(test)]
pub(crate) fn resolution_stream_for_test() -> (TestResolutionSender, HostResolution) {
    let (tx, rx) = mpsc::channel(4);
    (
        TestResolutionSender { tx },
        HostResolution {
            rx,
            finished: false,
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Barrier;
    use tokio::sync::Notify;

    fn test_lookup<F>(lookup: F) -> Arc<LookupFn>
    where
        F: Fn(&str, u16, Family) -> io::Result<Vec<SocketAddr>> + Send + Sync + 'static,
    {
        Arc::new(lookup) as Arc<LookupFn>
    }

    async fn resolve_with_lookup(
        host: &str,
        port: u16,
        lookup: Arc<LookupFn>,
        permits: Arc<Semaphore>,
        budget: Duration,
        ipv4_preference_grace: Duration,
    ) -> io::Result<Vec<SocketAddr>> {
        let mut stream = start_resolution_with_lookup(host, port, lookup, permits, budget);
        collect_resolution(&mut stream, ipv4_preference_grace).await
    }

    async fn wait_for_available_permits(permits: &Arc<Semaphore>, expected: usize) {
        tokio::time::timeout(Duration::from_secs(2), async {
            while permits.available_permits() != expected {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("permits did not settle");
    }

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
        let lookup = test_lookup(|_host, _port, family| match family {
            Family::V4 => Ok(vec!["127.0.0.2:80".parse().unwrap()]),
            Family::V6 => Ok(vec!["[::1]:80".parse().unwrap()]),
        });
        let result = resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::new(Semaphore::new(4)),
            Duration::from_secs(1),
            Duration::from_millis(100),
        )
        .await
        .unwrap();
        assert_eq!(
            result,
            vec!["127.0.0.2:80".parse().unwrap(), "[::1]:80".parse().unwrap()]
        );
    }

    #[tokio::test]
    async fn ipv6_is_used_when_ipv4_has_no_addresses() {
        let lookup = test_lookup(|_host, _port, family| match family {
            Family::V4 => Err(io::Error::new(
                io::ErrorKind::AddrNotAvailable,
                "no A record",
            )),
            Family::V6 => Ok(vec!["[::1]:80".parse().unwrap()]),
        });
        let result = resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::new(Semaphore::new(4)),
            Duration::from_secs(1),
            Duration::from_millis(100),
        )
        .await
        .unwrap();
        assert_eq!(result, vec!["[::1]:80".parse().unwrap()]);
    }

    #[tokio::test]
    async fn both_families_failing_returns_an_error() {
        let lookup = test_lookup(|_host, _port, family| match family {
            Family::V4 => Err(io::Error::new(
                io::ErrorKind::AddrNotAvailable,
                "no A record",
            )),
            Family::V6 => Err(io::Error::new(
                io::ErrorKind::AddrNotAvailable,
                "no AAAA record",
            )),
        });
        let result = resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::new(Semaphore::new(4)),
            Duration::from_secs(1),
            Duration::from_millis(100),
        )
        .await;
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn empty_family_results_are_not_reported_as_success() {
        let lookup = test_lookup(|_host, _port, _family| Ok(Vec::new()));
        let result = resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::new(Semaphore::new(4)),
            Duration::from_secs(1),
            Duration::from_millis(100),
        )
        .await;
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn ipv4_success_keeps_a_late_ipv6_fallback_past_the_grace() {
        let v4_done = Arc::new(Notify::new());
        let release_v6 = Arc::new(Barrier::new(2));
        let lookup = test_lookup({
            let v4_done = Arc::clone(&v4_done);
            let release_v6 = Arc::clone(&release_v6);
            move |_host, _port, family| match family {
                Family::V4 => {
                    v4_done.notify_one();
                    Ok(vec!["127.0.0.2:80".parse().unwrap()])
                }
                Family::V6 => {
                    release_v6.wait();
                    Ok(vec!["[::1]:80".parse().unwrap()])
                }
            }
        });
        let mut task = tokio::spawn(resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::new(Semaphore::new(4)),
            Duration::from_secs(2),
            Duration::from_millis(10),
        ));
        tokio::time::timeout(Duration::from_secs(1), v4_done.notified())
            .await
            .expect("IPv4 lookup did not run");
        assert!(
            tokio::time::timeout(Duration::from_millis(40), &mut task)
                .await
                .is_err(),
            "resolver must not drop IPv6 after the 10ms grace"
        );
        release_v6.wait();
        let result = tokio::time::timeout(Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(
            result,
            vec!["127.0.0.2:80".parse().unwrap(), "[::1]:80".parse().unwrap()]
        );
    }

    #[tokio::test]
    async fn ipv6_success_does_not_wait_for_stalled_ipv4() {
        let v4_started = Arc::new(Notify::new());
        let release_v4 = Arc::new(Barrier::new(2));
        let lookup = test_lookup({
            let v4_started = Arc::clone(&v4_started);
            let release_v4 = Arc::clone(&release_v4);
            move |_host, _port, family| match family {
                Family::V4 => {
                    v4_started.notify_one();
                    release_v4.wait();
                    Ok(vec!["127.0.0.2:80".parse().unwrap()])
                }
                Family::V6 => Ok(vec!["[::1]:80".parse().unwrap()]),
            }
        });
        let permits = Arc::new(Semaphore::new(2));
        let mut task = tokio::spawn(resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::clone(&permits),
            Duration::from_secs(2),
            Duration::from_millis(20),
        ));
        tokio::time::timeout(Duration::from_secs(1), v4_started.notified())
            .await
            .expect("IPv4 lookup did not start");
        let started = tokio::time::Instant::now();
        let result = tokio::time::timeout(Duration::from_millis(500), &mut task)
            .await
            .expect("IPv6 result waited for stalled IPv4")
            .unwrap()
            .unwrap();
        assert_eq!(result, vec!["[::1]:80".parse().unwrap()]);
        assert!(started.elapsed() < Duration::from_millis(500));
        release_v4.wait();
        wait_for_available_permits(&permits, 2).await;
    }

    #[tokio::test]
    async fn cancelled_lookup_keeps_permit_until_blocking_call_returns_and_bounds_new_work() {
        let starts = Arc::new(AtomicUsize::new(0));
        let release = Arc::new(Barrier::new(3));
        let lookup = test_lookup({
            let starts = Arc::clone(&starts);
            let release = Arc::clone(&release);
            move |_host, _port, family| {
                starts.fetch_add(1, Ordering::SeqCst);
                release.wait();
                match family {
                    Family::V4 => Ok(vec!["127.0.0.2:80".parse().unwrap()]),
                    Family::V6 => Ok(vec!["[::1]:80".parse().unwrap()]),
                }
            }
        });
        let permits = Arc::new(Semaphore::new(2));
        let first = tokio::spawn(resolve_with_lookup(
            "example.test",
            80,
            Arc::clone(&lookup),
            Arc::clone(&permits),
            Duration::from_secs(2),
            Duration::from_millis(10),
        ));
        tokio::time::timeout(Duration::from_secs(1), async {
            while starts.load(Ordering::SeqCst) < 2 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("both blocking lookups did not start");
        assert_eq!(permits.available_permits(), 0);

        first.abort();
        let _ = first.await;
        // Cancelling the caller does not cancel already-entered blocking
        // calls; both permits remain attached until the closures return.
        assert_eq!(permits.available_permits(), 0);

        let blocked = resolve_with_lookup(
            "example.test",
            80,
            Arc::clone(&lookup),
            Arc::clone(&permits),
            Duration::from_millis(50),
            Duration::from_millis(10),
        )
        .await;
        assert!(blocked.is_err());
        assert_eq!(starts.load(Ordering::SeqCst), 2);

        release.wait();
        wait_for_available_permits(&permits, 2).await;
        let mut recovered = tokio::spawn(resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::clone(&permits),
            Duration::from_secs(1),
            Duration::from_millis(10),
        ));
        tokio::time::timeout(Duration::from_secs(1), async {
            while starts.load(Ordering::SeqCst) < 4 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("recovered blocking lookups did not start");
        release.wait();
        let recovered = tokio::time::timeout(Duration::from_secs(1), &mut recovered)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(
            recovered,
            vec!["127.0.0.2:80".parse().unwrap(), "[::1]:80".parse().unwrap()]
        );
        wait_for_available_permits(&permits, 2).await;
    }

    #[tokio::test]
    async fn both_families_share_one_total_deadline() {
        let release = Arc::new(Barrier::new(3));
        let lookup = test_lookup({
            let release = Arc::clone(&release);
            move |_host, _port, _family| {
                release.wait();
                Ok(vec!["127.0.0.2:80".parse().unwrap()])
            }
        });
        let permits = Arc::new(Semaphore::new(2));
        let started = tokio::time::Instant::now();
        let result = resolve_with_lookup(
            "example.test",
            80,
            lookup,
            Arc::clone(&permits),
            Duration::from_millis(200),
            Duration::from_millis(20),
        )
        .await;
        assert!(result.is_err());
        assert!(
            started.elapsed() < Duration::from_millis(350),
            "families must share one 200ms deadline, not run 2x200ms serially"
        );
        release.wait();
        wait_for_available_permits(&permits, 2).await;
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
