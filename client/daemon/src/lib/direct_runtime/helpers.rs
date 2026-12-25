fn direct_probe_ack_grace(probe_interval: Duration) -> Duration {
    probe_interval
        .saturating_mul(2)
        .clamp(Duration::from_secs(1), Duration::from_secs(2))
}

/// Return a bounded, de-duplicated immediate candidate window.
///
/// Candidate ordering is already produced by the peer candidate selector: the
/// first entries carry the strongest authenticated/learned evidence. The fast
/// window intentionally does not reorder or expand that set. A later
/// synchronized/scatter stage still owns the complete candidate coverage.
fn direct_fast_probe_candidates(candidates: &[SocketAddr]) -> Vec<SocketAddr> {
    direct_fast_probe_candidates_with_preferred(candidates, &[])
}

/// Build the bounded fast window, preferring an immutable fresh-prediction
/// snapshot when one is available.
///
/// The ordinary candidate selector deliberately keeps trusted, non-predicted
/// candidates first for the broad sweep. That ordering is correct for the
/// fallback plan, but it can hide the exact port window just advertised by a
/// fresh mapping signal from the first latency-sensitive probes. Prefer only
/// the already-accepted prediction snapshot here; all remaining candidates
/// retain their normal order and the synchronized sweep still covers the full
/// set.
fn direct_fast_probe_candidates_with_preferred(
    candidates: &[SocketAddr],
    preferred: &[SocketAddr],
) -> Vec<SocketAddr> {
    direct_fast_probe_candidates_with_preferred_limit(
        candidates,
        preferred,
        DIRECT_FAST_PROBE_MAX_CANDIDATES,
    )
}

/// Build the larger but still bounded immediate window for an already
/// classified predicted/peer-reflexive candidate set.  The preferred list is
/// ordered by the candidate selector; the ordinary list remains the fallback
/// suffix, so no FIFO work is discarded or reordered.
fn direct_fast_probe_candidates_with_predicted_window(
    candidates: &[SocketAddr],
    preferred: &[SocketAddr],
) -> Vec<SocketAddr> {
    direct_fast_probe_candidates_with_preferred_limit(
        candidates,
        preferred,
        DIRECT_FAST_PROBE_PREDICTED_MAX_CANDIDATES,
    )
}

fn direct_fast_probe_candidates_with_preferred_limit(
    candidates: &[SocketAddr],
    preferred: &[SocketAddr],
    max_candidates: usize,
) -> Vec<SocketAddr> {
    let mut selected = Vec::with_capacity(max_candidates);
    for candidate in preferred.iter().chain(candidates) {
        if selected.contains(candidate) {
            continue;
        }
        selected.push(*candidate);
        if selected.len() == max_candidates {
            break;
        }
    }
    selected
}

/// Merge a newer candidate snapshot without changing the order of the
/// already-owned punch plan.
///
/// The active per-peer session owns the current FIFO of probe work.  A late
/// control-plane refresh must therefore be appended to that FIFO, not replace
/// it or start a second worker.  The latency-sensitive prefix can still use
/// the refresh separately before this merged list reaches the broad sweep.
fn merge_unique_socket_addresses(base: &mut Vec<SocketAddr>, additions: &[SocketAddr]) -> usize {
    let mut added = 0;
    for endpoint in additions {
        if !base.contains(endpoint) {
            base.push(*endpoint);
            added += 1;
        }
    }
    added
}

fn direct_fast_probe_is_safe(remote_scatter_pool: bool, stable_remote_scatter: bool) -> bool {
    // This is only the bounded immediate prefix (at most 32 candidates for an
    // explicitly preferred prediction window, otherwise eight; one attempt,
    // through the active socket pool). It does not replace or accelerate the
    // unbounded scatter sweep, so it is safe to run before the synchronized
    // rendezvous even when the broad target set is classified as remote
    // scatter/stable scatter.
    let _ = (remote_scatter_pool, stable_remote_scatter);
    true
}

/// A fresh prediction remains useful for ordering the immediate prefix, but it
/// is not a prerequisite for the bounded prefix.  Waiting for a prediction or
/// the full synchronized window made a newly learned public endpoint sit
/// idle while relay carried the only usable path.
fn direct_fast_probe_is_allowed(
    remote_scatter_pool: bool,
    stable_remote_scatter: bool,
    _has_fresh_prediction_window: bool,
) -> bool {
    direct_fast_probe_is_safe(remote_scatter_pool, stable_remote_scatter)
}

/// Hard deadline for one owned punch session.
///
/// Remote-scatter sweeps cover hundreds of ports across every bound socket and
/// need the schedule-derived deadline (bounded at 10s); every other session keeps
/// the fixed 24s bound.
fn punch_session_deadline(
    candidates: &[SocketAddr],
    probe_interval: Duration,
    attempts: u32,
    remote_scatter_pool: bool,
    socket_count: usize,
) -> Duration {
    if remote_scatter_pool {
        estimate_remote_scatter_punch_deadline(
            candidates,
            probe_interval,
            attempts,
            socket_count,
            direct_probe_ack_grace(probe_interval),
        )
    } else {
        PUNCH_SESSION_HARD_DEADLINE
    }
}

fn unix_time_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
}

fn relay_assisted_punch_at_ms() -> u64 {
    unix_time_millis().saturating_add(RELAY_ASSISTED_PUNCH_DELAY.as_millis() as u64)
}

fn new_probe_session_id() -> String {
    let mut bytes = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}

fn new_probe_ephemeral_keypair() -> (DhKeyPair, String) {
    let keypair = DhKeyPair::generate();
    let public_key_hex = hex::encode(keypair.public_key());
    (keypair, public_key_hex)
}

fn derive_probe_ephemeral_shared(
    local_keypair: &DhKeyPair,
    peer_public_key_hex: &str,
) -> Result<[u8; 32]> {
    let peer_public = decode_x25519_key(peer_public_key_hex, "probe ephemeral public key")?;
    local_keypair
        .diffie_hellman(&peer_public)
        .map_err(|e| DaemonError::Peer(format!("probe ephemeral X25519 failed: {e}")))
}

fn relay_assisted_punch_delay(punch_at_ms: Option<u64>) -> Duration {
    let Some(punch_at_ms) = punch_at_ms else {
        return Duration::ZERO;
    };
    let now = unix_time_millis();
    if punch_at_ms > now {
        return Duration::from_millis(punch_at_ms - now).saturating_sub(RELAY_ASSISTED_PUNCH_LEAD);
    }
    let stale_by = Duration::from_millis(now - punch_at_ms);
    if stale_by > RELAY_ASSISTED_PUNCH_STALE_AFTER {
        debug!(
            "Relay-assisted punch window is stale by {}ms; punching immediately",
            stale_by.as_millis()
        );
    }
    Duration::ZERO
}

/// The UDP send report records the first physical send on the transport's
/// monotonic millisecond clock, while `punch_at_ms` is a host Unix wall-clock
/// deadline. Convert the actual send into the wall-clock domain using the
/// dispatch pair captured at the same boundary before comparing the two.
pub(crate) fn punch_first_send_deviation_ms(
    dispatch_at_ms: u64,
    dispatch_monotonic_ms: u64,
    actual_first_send_at_ms: Option<u64>,
    punch_at_ms: Option<u64>,
) -> Option<i128> {
    let actual = actual_first_send_at_ms?;
    let scheduled = punch_at_ms?;
    let actual_at_wall_ms =
        dispatch_at_ms.saturating_add(actual.saturating_sub(dispatch_monotonic_ms));
    Some(i128::from(actual_at_wall_ms) - i128::from(scheduled))
}

pub(crate) fn actual_first_send_wall_ms(
    dispatch_at_ms: u64,
    dispatch_monotonic_ms: u64,
    actual_first_send_at_ms: Option<u64>,
) -> Option<u64> {
    actual_first_send_at_ms
        .map(|actual| dispatch_at_ms.saturating_add(actual.saturating_sub(dispatch_monotonic_ms)))
}

async fn log_inbound_packets_without_tun(
    mut inbound_rx: crate::dataplane_resources::PlaintextRxReceiver,
    capture: Option<Arc<crate::dataplane_resources::ResourceCapture>>,
) {
    while let Some(packet) = inbound_rx.recv(capture.as_ref()).await {
        debug!(
            "Dropping {} decrypted inbound bytes from peer {} because TUN is disabled",
            packet.packet.len(),
            packet.peer_id
        );
    }
}

fn decode_x25519_key(hex_value: &str, label: &str) -> Result<[u8; 32]> {
    let bytes = hex::decode(hex_value.trim())
        .map_err(|e| DaemonError::Config(format!("invalid {label} hex: {e}")))?;
    <[u8; 32]>::try_from(bytes.as_slice()).map_err(|_| {
        DaemonError::Config(format!(
            "invalid {label} length: expected 32 bytes, got {} bytes",
            bytes.len()
        ))
    })
}
