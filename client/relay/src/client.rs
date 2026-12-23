//! Async relay client — connects to a DERP-like relay server.
//!
//! ## Usage
//!
//! ```no_run
//! use p2pnet_relay::client::RelayClient;
//!
//! # async fn example() {
//! // Connect and register with the relay server
//! let (mut client, mut rx) = RelayClient::connect("127.0.0.1:8080", "my-node-id")
//!     .await
//!     .unwrap();
//!
//! // Send encrypted data to a peer via the relay
//! client.send_data("peer-node-id", &[0x01, 0x02, 0x03]).await.unwrap();
//!
//! // Receive data from peers
//! while let Some(msg) = rx.recv().await {
//!     if let p2pnet_relay::RelayMessage::Data { from_node, data } = msg {
//!         println!("From {}: {:?}", from_node, data);
//!     }
//! }
//! # }
//! ```

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::{mpsc, oneshot, watch};
use tokio::time::MissedTickBehavior;
use tracing::{debug, info, warn};

use crate::error::{RelayError, Result};
use crate::protocol::*;
use crate::RelayClientConfig;

#[allow(dead_code)]
const RELAY_KEEPALIVE_INTERVAL: Duration = Duration::from_secs(5);

/// Give a keepalive response three scheduling intervals of grace beyond the
/// configured idle window. The writer and reader run in separate tasks, and a
/// busy executor (or a temporarily stalled mobile event loop) can delay a
/// ping/pong round past the nominal deadline even though the connection is
/// healthy. A silent peer still expires promptly because no inbound frame
/// refreshes this deadline.
fn effective_idle_timeout(idle_timeout: Duration, keepalive_interval: Duration) -> Duration {
    idle_timeout.saturating_add(keepalive_interval.saturating_mul(3))
}

/// Record the first close-reason attribution for a connection.
///
/// Both background tasks may observe the end of the connection (a write
/// failure races the read task's close observation); the first attribution
/// wins so a keepalive write failure is never mislabeled as a server close.
fn note_close_reason(
    reason: &Arc<std::sync::Mutex<RelayCloseReason>>,
    classification: RelayCloseReason,
) {
    let mut current = reason
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if *current == RelayCloseReason::Unknown {
        *current = classification;
    }
}

/// Resolve the final close reason, defaulting an unclassified end to a local
/// shutdown (the read loop ended because the connection was closed locally).
fn resolve_close_reason(reason: &Arc<std::sync::Mutex<RelayCloseReason>>) -> RelayCloseReason {
    let current = reason
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if *current == RelayCloseReason::Unknown {
        RelayCloseReason::LocalShutdown
    } else {
        *current
    }
}

/// A message received from the relay.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RelayMessage {
    /// Data from a peer.
    Data { from_node: String, data: Vec<u8> },
    /// Pong response echoing the ping token. `round_trip_time` is present only
    /// when the token belongs to an outstanding ping on this connection.  The
    /// sample is measured with the local monotonic clock at the writer/read
    /// boundaries; the protocol timestamp is never interpreted as wall time.
    Pong {
        timestamp: u64,
        round_trip_time: Option<Duration>,
    },
    /// Relay protocol or operational error.
    Error { code: u16, message: String },
    /// The relay connection ended, classified by the client's read/write
    /// tasks so the supervisor can distinguish server-side closes, TCP
    /// resets, idle timeouts and local write failures instead of collapsing
    /// every disconnect into one "connection closed".
    Closed { reason: RelayCloseReason },
}

/// Process-local source of opaque ping tokens.  Relay protocol v1 calls this
/// field a timestamp, but the server only echoes it; uniqueness within the
/// client process is the property needed to bind a pong to its send boundary.
static NEXT_PING_TOKEN: AtomicU64 = AtomicU64::new(1);

#[derive(Debug)]
struct PingExpectations {
    max_age: Duration,
    pending: HashMap<u64, Instant>,
}

impl PingExpectations {
    fn new(max_age: Duration) -> Self {
        Self {
            max_age,
            pending: HashMap::new(),
        }
    }

    fn register(&mut self, token: u64, sent_at: Instant) {
        self.pending
            .retain(|_, started| sent_at.saturating_duration_since(*started) <= self.max_age);
        self.pending.insert(token, sent_at);
    }

    fn cancel(&mut self, token: u64) {
        self.pending.remove(&token);
    }

    fn consume(&mut self, token: u64, received_at: Instant) -> Option<Duration> {
        let sent_at = self.pending.remove(&token)?;
        let elapsed = received_at.saturating_duration_since(sent_at);
        (elapsed <= self.max_age).then_some(elapsed)
    }
}

type SharedPingExpectations = Arc<std::sync::Mutex<PingExpectations>>;

fn new_ping_expectations(max_age: Duration) -> SharedPingExpectations {
    Arc::new(std::sync::Mutex::new(PingExpectations::new(max_age)))
}

/// Register the local monotonic expectation immediately before the writer
/// enters `write_all`.  The echoed wire value is an opaque correlation token.
fn begin_ping(expectations: &SharedPingExpectations) -> (u64, Frame) {
    let token = NEXT_PING_TOKEN.fetch_add(1, Ordering::Relaxed);
    expectations
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .register(token, Instant::now());
    (token, Frame::ping_with_timestamp(token))
}

fn cancel_ping(expectations: &SharedPingExpectations, token: u64) {
    expectations
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .cancel(token);
}

fn consume_ping_rtt(expectations: &SharedPingExpectations, token: u64) -> Option<Duration> {
    expectations
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .consume(token, Instant::now())
}

/// Why a relay connection ended.  The read task attributes transport-level
/// failures; the write task attributes keepalive/data write failures.  The
/// first attribution wins, so a write failure that races the read task's
/// close observation is not mislabeled.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RelayCloseReason {
    /// Classification was not recorded (local shutdown is the fallback).
    Unknown,
    /// The server sent a Close frame.
    ServerCloseFrame,
    /// The server closed the TCP connection with a clean FIN.
    ServerEof,
    /// The TCP connection was reset (RST).
    TcpReset,
    /// The client read loop hit its idle timeout (an Error frame with code
    /// 4009 was delivered before this).
    IdleTimeout,
    /// A keepalive or data write to the server failed.
    LocalWriteFailed,
    /// The connection was shut down locally.
    LocalShutdown,
    /// An unreclassified I/O error ended the read loop.
    IoError,
}

/// Commands sent from the client handle to the background write task.
type WriteBoundaryHook = Box<dyn FnOnce(Instant) -> bool + Send + 'static>;
type WriteObserver = Box<dyn FnOnce(OriginalRelayWriteFact) + Send + 'static>;

enum ClientCommand {
    /// Send a raw frame (currently unused by public API but available for extensions).
    #[allow(dead_code)]
    SendFrame(Frame),
    /// Send data to a peer.
    SendData {
        dst: String,
        data: Vec<u8>,
        /// Optional synchronous commit hook invoked by the writer after it
        /// dequeues and encodes this frame, immediately before `write_all`.
        /// Returning false rejects the frame without touching the socket.
        write_boundary: Option<WriteBoundaryHook>,
        /// Opt-in observation after the original full frame write succeeds.
        write_observer: Option<WriteObserver>,
        /// Completion is sent only after the writer has completed
        /// `write_all`. A successful `try_send` alone is only local queue
        /// acceptance and must not be reported as transport success.
        completion: oneshot::Sender<Result<()>>,
    },
    /// Send a ping.
    Ping,
}

/// A relay client connection.
///
/// The client maintains a background task that handles reading from and
/// writing to the relay server. Data received from peers is delivered via
/// the `mpsc::Receiver<RelayMessage>` returned by [`connect`].
#[derive(Debug, Clone)]
pub struct RelayClient {
    /// Command channel to the background task.
    cmd_tx: mpsc::Sender<ClientCommand>,
    /// Immediate shutdown signal for transport replacement or an outbound
    /// write timeout.  It must not wait behind a potentially blocked
    /// `SendData` command in `cmd_tx`.
    close_signal: Arc<close::RelayCloseSignal>,
    udp: bool,
}

impl RelayClient {
    /// Test-only shell: a client handle backed by a closed command channel,
    /// for unit tests that only exercise transport metadata and lifecycle
    /// logic without a live relay connection.
    #[doc(hidden)]
    #[allow(dead_code)]
    pub fn new_for_test() -> Self {
        let (tx, _rx) = mpsc::channel(1);
        let (close_signal, _close_rx) = close::RelayCloseSignal::new();
        Self {
            cmd_tx: tx,
            close_signal,
            udp: false,
        }
    }

    pub fn is_udp(&self) -> bool {
        self.udp
    }

    /// Synchronously close this client without waiting behind queued writes or
    /// network IO. A short borrowed open guard may delay close publication;
    /// callers must never abort while holding that same client's open guard.
    pub fn abort(&self) {
        self.close_signal
            .publish_closed(close::ClosePublisher::Abort);
    }
}

mod close;
pub use close::{RelayClientOpenError, RelayClientOpenGuard};

impl RelayClient {
    /// Freeze this exact client's original close watch, without waiting for its gate.
    /// Does not establish current route, transport, peer or session ownership.
    pub fn try_open_guard(
        &self,
    ) -> std::result::Result<RelayClientOpenGuard<'_>, RelayClientOpenError> {
        self.close_signal.try_open()
    }
}

mod read_origin;
#[cfg(test)]
use read_origin::OriginalRelayReadWitness;
pub use read_origin::{OriginalRelayDelivery, OriginalRelayFrameRead};
use read_origin::{ReadInput, ReadOptions};

mod write_origin;
pub use write_origin::OriginalRelayWriteFact;

mod commands;
mod connect;
mod data_completion;
mod legacy_tcp;
mod preferred;
mod quic;
mod write_batch;

#[cfg(test)]
pub(crate) mod original_workers_for_test;

#[cfg(test)]
mod tests;
