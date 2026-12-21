//! Error types for the daemon.

use thiserror::Error;

/// Result type alias for daemon operations.
pub type Result<T> = std::result::Result<T, DaemonError>;

/// Errors that can occur in the daemon.
#[derive(Debug, Error)]
pub enum DaemonError {
    /// Configuration error.
    #[error("config error: {0}")]
    Config(String),

    /// Network/interface error.
    #[error("network error: {0}")]
    Network(String),

    /// OHOS VPN interface identity was missing or invalid.
    #[error("OHOS VPN identity invalid reason_code=ohos_vpn_identity_invalid")]
    OhosVpnIdentityInvalid,

    /// The route manager was already bound to a VPN identity.
    #[error(
        "OHOS VPN route authority already bound reason_code=ohos_route_authority_already_bound"
    )]
    OhosRouteAuthorityAlreadyBound,

    /// The OHOS native bridge attempted to attach more than one startup waiter.
    #[error(
        "OHOS startup readiness waiter already bound reason_code=ohos_startup_ready_already_bound"
    )]
    OhosStartupReadyAlreadyBound,

    /// The OHOS native bridge did not register a startup readiness receiver.
    #[error("OHOS startup readiness waiter not bound reason_code=ohos_startup_ready_not_bound")]
    OhosStartupReadyNotBound,

    /// The supplied OHOS TUN worker failed before registering its first read.
    #[error("OHOS TUN worker did not become ready reason_code=ohos_tun_worker_not_ready")]
    OhosTunWorkerNotReady,

    /// An essential OHOS dataplane task exited before startup readiness was published.
    #[error(
        "OHOS startup task is not running task={task} reason_code=ohos_startup_task_not_ready"
    )]
    OhosStartupTaskNotReady { task: String },

    /// The native bridge stopped observing startup before the daemon became ready.
    #[error(
        "OHOS startup readiness receiver closed reason_code=ohos_startup_ready_receiver_closed"
    )]
    OhosStartupReadyReceiverClosed,

    /// A CIDR supplied as an OHOS VPN route confirmation is malformed.
    #[error(
        "OHOS VPN route confirmation contains invalid CIDR reason_code=ohos_route_confirmation_invalid cidr={cidr}"
    )]
    OhosRouteConfirmationInvalid { cidr: String },

    /// No successful create(config) route confirmation belongs to this VPN.
    #[error("OHOS VPN route confirmation missing reason_code=ohos_route_confirmation_missing")]
    OhosRouteConfirmationMissing,

    /// The installed route proof belongs to a replaced VPN generation.
    #[error(
        "OHOS VPN route proof is stale reason_code=ohos_route_confirmation_stale current_instance_id={current_instance_id} current_generation={current_generation} confirmed_instance_id={confirmed_instance_id} confirmed_generation={confirmed_generation}"
    )]
    OhosRouteConfirmationStale {
        current_instance_id: String,
        current_generation: u64,
        confirmed_instance_id: String,
        confirmed_generation: u64,
    },

    /// The live VPN was not configured with this exact overlay CIDR.
    #[error(
        "OHOS VPN route was not configured reason_code=ohos_route_not_configured cidr={cidr} generation={generation}"
    )]
    OhosRouteNotConfigured { cidr: String, generation: u64 },

    /// A UDP datagram was synchronously rejected by the local kernel with
    /// EMSGSIZE/WSAEMSGSIZE. Keeping this typed prevents normal business sends
    /// from flattening PMTU evidence into an ordinary Direct health failure.
    #[error(
        "UDP packet too large for peer {peer_id} at {endpoint}: datagram_size={datagram_size}"
    )]
    UdpPacketTooLarge {
        peer_id: String,
        endpoint: String,
        datagram_size: usize,
    },

    /// The prepared send could not take the original session mutex immediately.
    /// No session mutation, counter allocation, or handoff has happened.
    #[error("outbound session registry is busy")]
    OutboundSessionBusy,

    /// Peer connection error.
    #[error("peer error: {0}")]
    Peer(String),

    /// Tunnel error.
    #[error("tunnel error: {0}")]
    Tunnel(String),

    /// Control plane communication error.
    #[error("control plane error: {0}")]
    ControlPlane(String),

    /// A bounded local diagnostic/cache resource cannot admit another key.
    #[error("resource capacity exceeded: {resource} limit={limit}")]
    ResourceLimit {
        resource: &'static str,
        limit: usize,
    },

    /// Relay error.
    #[error("relay error: {0}")]
    Relay(String),

    /// The kernel route used by a live Relay connection changed. This is a
    /// local handover signal, not a relay-endpoint failure, so the supervisor
    /// reconnects immediately without putting that relay into cooldown.
    #[error("relay route changed for {endpoint}: {signature:?}")]
    RelayRouteChanged {
        endpoint: String,
        signature: Vec<String>,
    },

    /// A relay data command failed after the daemon handed it to the relay
    /// client's command boundary.  Keeping the original typed relay error is
    /// important here: `try_send` rejection is safe to re-encrypt from
    /// plaintext, while a writer completion error is delivery-uncertain and
    /// must consume the WireGuard counter terminally.  Flattening both into a
    /// string makes that distinction brittle and can reintroduce replay.
    #[error("relay send to {endpoint} failed reason_code={}: {error}", error.to_snake_case())]
    RelaySend {
        endpoint: String,
        #[source]
        error: p2pnet_relay::RelayError,
    },

    /// Port mapping error.
    #[error("port mapping error: {0}")]
    PortMapping(String),

    /// DNS error.
    #[error("DNS error: {0}")]
    Dns(String),

    /// ACL error.
    #[error("ACL error: {0}")]
    Acl(String),

    /// I/O error.
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),

    /// Serialization error.
    #[error("serialization error: {0}")]
    Serialization(#[from] serde_json::Error),

    /// Auth/credential is permanently invalid.
    #[error("authentication failed: {0}")]
    Auth(String),

    /// Handshake timed out.
    #[error("handshake timeout for {0}")]
    HandshakeTimeout(String),

    /// Task crashed.
    #[error("task crashed: {0}")]
    TaskCrash(String),
}

/// Determine whether a control-plane error is retryable.
/// 4xx errors (other than 429) are permanent; 5xx and network errors are retryable.
pub fn is_retryable_control_error(code: u16) -> bool {
    match code {
        401 | 403 | 404 => false,
        429 => true,
        _ => code >= 500,
    }
}

/// Classify an HTTP status code for control-plane operations.
pub fn classify_http_status(status: u16) -> ControlErrorKind {
    match status {
        200..=399 => ControlErrorKind::Success,
        401..=404 => ControlErrorKind::Auth,
        429 => ControlErrorKind::RateLimit,
        400..=499 => ControlErrorKind::Client,
        500..=599 => ControlErrorKind::Server,
        _ => ControlErrorKind::Unknown,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ControlErrorKind {
    Success,
    Auth,
    RateLimit,
    Client,
    Server,
    Unknown,
}

impl std::fmt::Display for ControlErrorKind {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Success => write!(f, "success"),
            Self::Auth => write!(f, "auth"),
            Self::RateLimit => write!(f, "rate_limit"),
            Self::Client => write!(f, "client_error"),
            Self::Server => write!(f, "server_error"),
            Self::Unknown => write!(f, "unknown"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_error_display() {
        let e = DaemonError::Config("bad config".into());
        assert!(e.to_string().contains("bad config"));
    }

    #[test]
    fn test_io_error_conversion() {
        let io_err = std::io::Error::new(std::io::ErrorKind::ConnectionRefused, "refused");
        let daemon_err: DaemonError = io_err.into();
        assert!(matches!(daemon_err, DaemonError::Io(_)));
    }

    #[test]
    fn test_is_retryable() {
        assert!(!is_retryable_control_error(401));
        assert!(!is_retryable_control_error(403));
        assert!(!is_retryable_control_error(404));
        assert!(is_retryable_control_error(429));
        assert!(is_retryable_control_error(500));
        assert!(is_retryable_control_error(502));
        assert!(is_retryable_control_error(503));
    }

    #[test]
    fn test_classify_http_status() {
        assert_eq!(classify_http_status(200), ControlErrorKind::Success);
        assert_eq!(classify_http_status(401), ControlErrorKind::Auth);
        assert_eq!(classify_http_status(403), ControlErrorKind::Auth);
        assert_eq!(classify_http_status(404), ControlErrorKind::Auth);
        assert_eq!(classify_http_status(429), ControlErrorKind::RateLimit);
        assert_eq!(classify_http_status(400), ControlErrorKind::Client);
        assert_eq!(classify_http_status(500), ControlErrorKind::Server);
    }
}
