//! Keepalive sleep/wake drift detection and fast follow-up recovery helpers.

use std::time::{Duration, SystemTime};

use tokio::time::{sleep, Instant};
use tracing::debug;

pub(super) const DIRECT_KEEPALIVE_RETRY_AFTER_TIMEOUT: Duration = Duration::from_millis(750);
const SLEEP_WAKE_DRIFT_THRESHOLD: Duration = Duration::from_secs(15);

pub(super) fn detect_sleep_wake_jump(
    mono_elapsed: Duration,
    wall_elapsed: Duration,
    keepalive_interval: Duration,
) -> bool {
    wall_elapsed.saturating_sub(mono_elapsed) >= SLEEP_WAKE_DRIFT_THRESHOLD
        || mono_elapsed
            >= keepalive_interval
                .saturating_mul(2)
                .saturating_add(Duration::from_secs(5))
}

pub(super) fn next_keepalive_delay(
    any_timeout: bool,
    round_elapsed: Duration,
    keepalive_interval: Duration,
) -> Duration {
    if any_timeout {
        DIRECT_KEEPALIVE_RETRY_AFTER_TIMEOUT.min(keepalive_interval)
    } else {
        // Preserve fixed-rate spacing relative to round start (matching
        // Interval::Skip) so long ACK waits do not stretch a 1s keepalive
        // cycle past the 3s consent stall budget.
        keepalive_interval.saturating_sub(round_elapsed)
    }
}

pub(super) async fn sleep_until_next_round(wait: Duration, keepalive_interval: Duration) {
    if wait.is_zero() {
        return;
    }
    let started_mono = Instant::now();
    let started_wall = SystemTime::now();
    sleep(wait).await;
    let mono_elapsed = started_mono.elapsed();
    let wall_elapsed = SystemTime::now()
        .duration_since(started_wall)
        .unwrap_or(Duration::ZERO);
    if detect_sleep_wake_jump(mono_elapsed, wall_elapsed, keepalive_interval) {
        debug!(
            event = "direct_keepalive_wake_detected",
            mono_elapsed_ms = mono_elapsed.as_millis() as u64,
            wall_elapsed_ms = wall_elapsed.as_millis() as u64,
            "direct_keepalive_wake_detected; probing direct peers immediately"
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fast_retry_follows_keepalive_timeout_without_exceeding_interval() {
        let interval = Duration::from_secs(8);
        assert_eq!(
            next_keepalive_delay(false, Duration::ZERO, interval),
            Duration::from_secs(8)
        );
        assert_eq!(
            next_keepalive_delay(false, Duration::from_secs(2), interval),
            Duration::from_secs(6)
        );
        assert_eq!(
            next_keepalive_delay(false, Duration::from_secs(2), Duration::from_secs(1)),
            Duration::ZERO
        );
        assert_eq!(
            next_keepalive_delay(true, Duration::from_secs(2), interval),
            Duration::from_millis(750)
        );
        assert_eq!(
            next_keepalive_delay(true, Duration::from_secs(2), Duration::from_millis(200)),
            Duration::from_millis(200)
        );
    }

    #[test]
    fn sleep_wake_detector_flags_wall_drift_and_long_suspends() {
        let interval = Duration::from_secs(8);
        assert!(!detect_sleep_wake_jump(
            Duration::from_secs(8),
            Duration::from_secs(8),
            interval
        ));
        assert!(detect_sleep_wake_jump(
            Duration::from_secs(8),
            Duration::from_secs(24),
            interval
        ));
        assert!(detect_sleep_wake_jump(
            Duration::from_secs(22),
            Duration::from_secs(22),
            interval
        ));
    }
}
