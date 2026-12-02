//! OS-native routing/interface change notifications with bounded polling fallback.
//!
//! Avoids 1Hz route subprocess polling during idle operation while reacting in
//! roughly 100–250ms when physical interfaces, addresses, or default routes shift.

use std::time::Duration;

use tokio::time::sleep;
use tracing::debug;

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
use std::os::unix::io::{AsRawFd, FromRawFd, OwnedFd};
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
use tokio::io::unix::AsyncFd;

/// Debounce window to coalesce a burst of kernel route/address updates into
/// a single signature evaluation.
pub(crate) const ROUTE_EVENT_COALESCE: Duration = Duration::from_millis(100);
/// Fast second-sample delay once an initial route signature delta is observed.
pub(crate) const ROUTE_CONFIRM_DEBOUNCE: Duration = Duration::from_millis(150);
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
const MAX_DRAIN_MESSAGES: usize = 64;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RouteTrigger {
    KernelEvent,
    Confirm,
    Backstop,
    Fallback,
}

/// Per-owner OS routing event watcher.
///
/// Dropping this watcher closes the underlying kernel socket / handle cleanly
/// without leaving orphaned background tasks or threads behind.
pub(crate) struct RouteEdgeWatcher {
    #[cfg(any(
        target_os = "macos",
        all(target_os = "linux", not(target_env = "ohos"))
    ))]
    native: Option<AsyncFd<OwnedFd>>,
    #[cfg(target_os = "windows")]
    native: Option<WindowsRouteNotify>,
    fallback_interval: Duration,
    backstop_interval: Duration,
}

impl RouteEdgeWatcher {
    pub(crate) fn new(fallback_interval: Duration, backstop_interval: Duration) -> Self {
        #[cfg(any(
            target_os = "macos",
            all(target_os = "linux", not(target_env = "ohos"))
        ))]
        let native = if tokio::runtime::Handle::try_current().is_ok() {
            open_native_route_async_fd()
        } else {
            None
        };
        #[cfg(target_os = "windows")]
        let native = if tokio::runtime::Handle::try_current().is_ok() {
            WindowsRouteNotify::open()
        } else {
            None
        };
        Self {
            #[cfg(any(
                target_os = "macos",
                all(target_os = "linux", not(target_env = "ohos")),
                target_os = "windows"
            ))]
            native,
            fallback_interval,
            backstop_interval,
        }
    }

    #[cfg(test)]
    pub(crate) fn fallback_only(fallback_interval: Duration) -> Self {
        Self {
            #[cfg(any(
                target_os = "macos",
                all(target_os = "linux", not(target_env = "ohos")),
                target_os = "windows"
            ))]
            native: None,
            fallback_interval,
            backstop_interval: fallback_interval,
        }
    }

    #[cfg(test)]
    pub(crate) fn is_native(&self) -> bool {
        #[cfg(any(
            target_os = "macos",
            all(target_os = "linux", not(target_env = "ohos")),
            target_os = "windows"
        ))]
        {
            self.native.is_some()
        }
        #[cfg(not(any(
            target_os = "macos",
            all(target_os = "linux", not(target_env = "ohos")),
            target_os = "windows"
        )))]
        {
            false
        }
    }

    pub(crate) async fn wait_for_trigger(&mut self, pending_confirm: bool) -> RouteTrigger {
        if pending_confirm {
            sleep(ROUTE_CONFIRM_DEBOUNCE).await;
            self.drain_pending_native();
            return RouteTrigger::Confirm;
        }

        #[cfg(any(
            target_os = "macos",
            all(target_os = "linux", not(target_env = "ohos"))
        ))]
        if let Some(async_fd) = self.native.as_ref() {
            enum WaitOutcome {
                Readable,
                Error,
                Backstop,
            }

            let outcome = tokio::select! {
                ready = async_fd.readable() => match ready {
                    Ok(mut guard) => {
                        let drained = drain_native_socket(guard.get_inner().as_raw_fd());
                        guard.clear_ready();
                        if drained {
                            WaitOutcome::Readable
                        } else {
                            WaitOutcome::Error
                        }
                    }
                    Err(err) => {
                        debug!("OS route socket readiness failed; falling back to timer polling: {err}");
                        WaitOutcome::Error
                    }
                },
                _ = sleep(self.backstop_interval) => WaitOutcome::Backstop,
            };

            match outcome {
                WaitOutcome::Readable => {
                    sleep(ROUTE_EVENT_COALESCE).await;
                    self.drain_pending_native();
                    return RouteTrigger::KernelEvent;
                }
                WaitOutcome::Backstop => return RouteTrigger::Backstop,
                WaitOutcome::Error => {
                    self.native = None;
                }
            }
        }

        #[cfg(target_os = "windows")]
        if let Some(notify) = self.native.as_mut() {
            enum WaitOutcome {
                Changed,
                Error,
                Backstop,
            }

            let outcome = tokio::select! {
                changed = notify.rx.changed() => match changed {
                    Ok(()) => WaitOutcome::Changed,
                    Err(_) => WaitOutcome::Error,
                },
                _ = sleep(self.backstop_interval) => WaitOutcome::Backstop,
            };

            match outcome {
                WaitOutcome::Changed => {
                    sleep(ROUTE_EVENT_COALESCE).await;
                    self.drain_pending_native();
                    return RouteTrigger::KernelEvent;
                }
                WaitOutcome::Backstop => return RouteTrigger::Backstop,
                WaitOutcome::Error => {
                    self.native = None;
                }
            }
        }

        sleep(self.fallback_interval).await;
        RouteTrigger::Fallback
    }

    fn drain_pending_native(&mut self) {
        #[cfg(any(
            target_os = "macos",
            all(target_os = "linux", not(target_env = "ohos"))
        ))]
        if let Some(async_fd) = self.native.as_ref() {
            let ok = drain_native_socket(async_fd.get_ref().as_raw_fd());
            if !ok {
                self.native = None;
            }
        }
        #[cfg(target_os = "windows")]
        if let Some(notify) = self.native.as_mut() {
            notify.rx.borrow_and_update();
        }
    }
}

#[cfg(target_os = "windows")]
struct WindowsRouteNotify {
    handle: windows_sys::Win32::Foundation::HANDLE,
    rx: tokio::sync::watch::Receiver<u64>,
    tx_ptr: *const tokio::sync::watch::Sender<u64>,
}

// SAFETY: `handle` is canceled via `CancelMibChangeNotify2` in `Drop` before
// reclaiming `tx_ptr`, and the watch sender/receiver pair is thread-safe.
#[cfg(target_os = "windows")]
unsafe impl Send for WindowsRouteNotify {}

#[cfg(target_os = "windows")]
impl WindowsRouteNotify {
    fn open() -> Option<Self> {
        use std::sync::Arc;
        use windows_sys::Win32::Foundation::NO_ERROR;
        use windows_sys::Win32::NetworkManagement::IpHelper::NotifyRouteChange2;
        use windows_sys::Win32::Networking::WinSock::AF_UNSPEC;

        let (tx, rx) = tokio::sync::watch::channel(0u64);
        let tx_arc = Arc::new(tx);
        let tx_ptr = Arc::into_raw(tx_arc);
        let mut handle = std::ptr::null_mut();
        // SAFETY: `tx_ptr` remains valid until `CancelMibChangeNotify2(handle)`
        // completes synchronously in `Drop` (or immediately on failure below).
        let rc = unsafe {
            NotifyRouteChange2(
                AF_UNSPEC,
                Some(windows_route_change_callback),
                tx_ptr.cast(),
                0,
                &mut handle,
            )
        };
        if rc != NO_ERROR || handle.is_null() {
            // SAFETY: registration failed so no callback was registered; reclaim Arc.
            unsafe { drop(Arc::from_raw(tx_ptr)) };
            debug!("Unable to register Win32 NotifyRouteChange2 handle (code={rc}); using polling fallback");
            return None;
        }
        Some(Self { handle, rx, tx_ptr })
    }
}

#[cfg(target_os = "windows")]
impl Drop for WindowsRouteNotify {
    fn drop(&mut self) {
        use std::sync::Arc;
        use windows_sys::Win32::NetworkManagement::IpHelper::CancelMibChangeNotify2;
        // SAFETY: `CancelMibChangeNotify2` deregisters the notification and
        // waits for any in-flight callback to finish before returning.
        unsafe {
            let _ = CancelMibChangeNotify2(self.handle);
            drop(Arc::from_raw(self.tx_ptr));
        }
    }
}

#[cfg(target_os = "windows")]
unsafe extern "system" fn windows_route_change_callback(
    caller_context: *const core::ffi::c_void,
    _row: *const windows_sys::Win32::NetworkManagement::IpHelper::MIB_IPFORWARD_ROW2,
    _notification_type: windows_sys::Win32::NetworkManagement::IpHelper::MIB_NOTIFICATION_TYPE,
) {
    if caller_context.is_null() {
        return;
    }
    // SAFETY: `caller_context` is an `Arc<watch::Sender<u64>>` kept alive until
    // `CancelMibChangeNotify2` returns in `WindowsRouteNotify::drop`.
    let tx = unsafe { &*caller_context.cast::<tokio::sync::watch::Sender<u64>>() };
    tx.send_modify(|revision| *revision = revision.wrapping_add(1));
}

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn open_native_route_async_fd() -> Option<AsyncFd<OwnedFd>> {
    let fd = open_native_route_fd()?;
    // SAFETY: `fd` is an exclusively owned descriptor moved into `AsyncFd`; it
    // is neither closed nor replaced before `AsyncFd` deregisters and drops it.
    match unsafe { AsyncFd::register(fd) } {
        Ok(async_fd) => Some(async_fd),
        Err(err) => {
            debug!("Failed to register OS route socket with Tokio AsyncFd: {err}");
            None
        }
    }
}

#[cfg(target_os = "macos")]
fn open_native_route_fd() -> Option<OwnedFd> {
    // SAFETY: PF_ROUTE raw socket requires no privilege on macOS and we take
    // ownership via OwnedFd immediately so every failure path closes cleanly.
    let raw = unsafe { libc::socket(libc::PF_ROUTE, libc::SOCK_RAW, 0) };
    if raw < 0 {
        let err = std::io::Error::last_os_error();
        debug!("Unable to open macOS PF_ROUTE socket; using polling fallback: {err}");
        return None;
    }
    let fd = unsafe { OwnedFd::from_raw_fd(raw) };
    if !configure_nonblocking_cloexec(fd.as_raw_fd()) {
        return None;
    }
    Some(fd)
}

#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
fn open_native_route_fd() -> Option<OwnedFd> {
    // SAFETY: NETLINK_ROUTE socket is unprivileged for reading routing/link
    // notifications; OwnedFd guarantees descriptor cleanup on error.
    let raw = unsafe {
        libc::socket(
            libc::AF_NETLINK,
            libc::SOCK_RAW | libc::SOCK_NONBLOCK | libc::SOCK_CLOEXEC,
            libc::NETLINK_ROUTE,
        )
    };
    if raw < 0 {
        let err = std::io::Error::last_os_error();
        debug!("Unable to open NETLINK_ROUTE socket; using polling fallback: {err}");
        return None;
    }
    let fd = unsafe { OwnedFd::from_raw_fd(raw) };
    // SAFETY: Zero-initialized sockaddr_nl with explicit family/groups only.
    let mut addr: libc::sockaddr_nl = unsafe { std::mem::zeroed() };
    addr.nl_family = libc::AF_NETLINK as libc::sa_family_t;
    addr.nl_groups = (libc::RTMGRP_LINK
        | libc::RTMGRP_IPV4_IFADDR
        | libc::RTMGRP_IPV4_ROUTE
        | libc::RTMGRP_IPV6_IFADDR
        | libc::RTMGRP_IPV6_ROUTE) as u32;
    let rc = unsafe {
        libc::bind(
            fd.as_raw_fd(),
            (&addr as *const libc::sockaddr_nl).cast::<libc::sockaddr>(),
            std::mem::size_of::<libc::sockaddr_nl>() as libc::socklen_t,
        )
    };
    if rc < 0 {
        let err = std::io::Error::last_os_error();
        debug!("Unable to bind NETLINK_ROUTE socket; using polling fallback: {err}");
        return None;
    }
    Some(fd)
}

#[cfg(target_os = "macos")]
fn configure_nonblocking_cloexec(raw_fd: libc::c_int) -> bool {
    // SAFETY: Standard fcntl operations on our freshly opened OwnedFd.
    if unsafe { libc::fcntl(raw_fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
        return false;
    }
    let flags = unsafe { libc::fcntl(raw_fd, libc::F_GETFL, 0) };
    if flags < 0 {
        return false;
    }
    (unsafe { libc::fcntl(raw_fd, libc::F_SETFL, flags | libc::O_NONBLOCK) }) >= 0
}

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn drain_native_socket(raw_fd: libc::c_int) -> bool {
    let mut buf = [0u8; 2048];
    for _ in 0..MAX_DRAIN_MESSAGES {
        // SAFETY: Non-blocking recv into stack scratch buffer on valid fd.
        let n = unsafe {
            libc::recv(
                raw_fd,
                buf.as_mut_ptr().cast(),
                buf.len(),
                libc::MSG_DONTWAIT,
            )
        };
        if n > 0 {
            continue;
        }
        if n == 0 {
            return false;
        }
        let err = std::io::Error::last_os_error();
        match err.raw_os_error() {
            Some(code) if code == libc::EINTR => continue,
            Some(code) if code == libc::EAGAIN || code == libc::EWOULDBLOCK => return true,
            // Kernel socket queue overflow means routing updates definitely occurred.
            Some(code) if code == libc::ENOBUFS => continue,
            _ => {
                debug!("OS route socket recv error; switching to polling fallback: {err}");
                return false;
            }
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn confirm_trigger_uses_short_debounce() {
        let mut watcher = RouteEdgeWatcher::fallback_only(Duration::from_secs(10));
        assert!(!watcher.is_native());
        let trigger = tokio::time::timeout(Duration::from_secs(2), watcher.wait_for_trigger(true))
            .await
            .expect("confirm wait must complete quickly");
        assert_eq!(trigger, RouteTrigger::Confirm);
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn macos_opens_native_route_socket_and_respects_backstop() {
        let mut watcher = RouteEdgeWatcher::new(Duration::from_secs(10), Duration::from_millis(40));
        // Sandboxes rarely deny PF_ROUTE, but accept fallback if restricted.
        if watcher.is_native() {
            let trigger = watcher.wait_for_trigger(false).await;
            assert!(matches!(
                trigger,
                RouteTrigger::Backstop | RouteTrigger::KernelEvent
            ));
        }
    }
}
