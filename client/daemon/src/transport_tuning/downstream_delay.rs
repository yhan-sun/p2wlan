//! Fresh, same-path delay corroborates a loss report; loss alone is not congestion.
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Copy)]
pub(crate) struct DelayEvidence {
    baseline: Duration,
    baseline_at: Instant,
    last: Duration,
    last_at: Instant,
}

pub(super) const DOWNSTREAM_HOLD: Duration = Duration::from_millis(600);

impl DelayEvidence {
    pub(crate) fn new(sample: Duration, now: Instant) -> Self {
        Self {
            baseline: sample,
            baseline_at: now,
            last: sample,
            last_at: now,
        }
    }
    pub(crate) fn observe(&mut self, sample: Duration, now: Instant) {
        if now.saturating_duration_since(self.baseline_at) >= Duration::from_secs(60)
            || sample <= self.baseline
        {
            self.baseline = sample;
            self.baseline_at = now;
        }
        self.last = sample;
        self.last_at = now;
    }
    pub(crate) fn congested(&self, loss_bp: u16, now: Instant) -> bool {
        loss_bp > 500
            && now.saturating_duration_since(self.last_at) <= Duration::from_secs(2)
            && now.saturating_duration_since(self.baseline_at) < Duration::from_secs(60)
            && self.last.saturating_sub(self.baseline)
                >= self.baseline.max(Duration::from_millis(25))
    }
}
#[cfg(test)]
#[path = "downstream_delay/tests.rs"]
mod tests;
