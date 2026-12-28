//! Resume bounded completion metadata on the existing descriptor actor.
//! No task, packet retry, fresh deadline or replacement native fact is created.
#[cfg(test)]
use super::FullRetentionLossReason;
use super::{CaptureSession, KernelReadBinding};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tokio::sync::Notify;

const CONTENDED_RETRY_DELAY: std::time::Duration = std::time::Duration::from_millis(1);

#[derive(Default)]
struct RetryState {
    pending: bool,
    due: Option<tokio::time::Instant>,
    generation: u64,
}

pub(super) struct CompletionSignal {
    pending: AtomicBool,
    window_pending: AtomicBool,
    terminal_pending: AtomicBool,
    retry: std::sync::Mutex<RetryState>,
    ready: Notify,
    retry_ready: Notify,
}

impl CompletionSignal {
    pub(super) fn new() -> Self {
        Self {
            pending: AtomicBool::new(false),
            window_pending: AtomicBool::new(false),
            terminal_pending: AtomicBool::new(false),
            retry: std::sync::Mutex::new(RetryState::default()),
            ready: Notify::new(),
            retry_ready: Notify::new(),
        }
    }

    fn request(&self) {
        self.pending.store(true, Ordering::Release);
        self.ready.notify_one();
    }

    pub(super) fn notify_ready(&self) {
        // A readiness wake only. The sole metadata rows and pending markers
        // remain authoritative; this cannot create a native observation.
        self.ready.notify_one();
    }

    pub(super) fn defer_window_until_unlock(&self) {
        // A busy metadata executor will wake after releasing its own mutex.
        // Do not spin the descriptor actor by immediately notifying it here.
        self.window_pending.store(true, Ordering::Release);
    }

    pub(super) fn request_window(&self) {
        // A bounded metadata wakeup, never a real Full marker or I/O fact.
        self.window_pending.store(true, Ordering::Release);
        self.ready.notify_one();
    }

    fn request_terminal(&self) {
        self.terminal_pending.store(true, Ordering::Release);
        self.ready.notify_one();
    }

    fn lock_retry(&self) -> std::sync::MutexGuard<'_, RetryState> {
        self.retry.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub(super) fn request_retry(&self) {
        // Transient pre-commit peer lock contention is not terminal evidence.
        // Keep the open slot retryable inside the unchanged original window.
        // The fixed due point and its pending flag share one lock/generation;
        // a concurrent attempt can never clear a newer request or split them.
        let notify = {
            let mut state = self.lock_retry();
            state.generation = state.generation.wrapping_add(1);
            state.pending = true;
            if state.due.is_some() {
                false
            } else {
                state.due = Some(tokio::time::Instant::now() + CONTENDED_RETRY_DELAY);
                true
            }
        };
        if notify {
            self.retry_ready.notify_one();
        }
    }

    pub(super) fn request_retry_if_pending(&self) {
        // Only re-arm an attempt that is already pending. A poisoned metadata
        // clear can turn pending off; this must not resurrect that scope.
        let notify = {
            let mut state = self.lock_retry();
            if !state.pending || state.due.is_some() {
                false
            } else {
                state.due = Some(tokio::time::Instant::now() + CONTENDED_RETRY_DELAY);
                true
            }
        };
        if notify {
            self.retry_ready.notify_one();
        }
    }

    pub(super) fn retry_pending(&self) -> bool {
        self.lock_retry().pending
    }

    pub(super) fn retry_due(&self) -> Option<tokio::time::Instant> {
        self.lock_retry().due
    }

    pub(super) fn take_retry_due(&self) -> Option<u64> {
        let mut state = self.lock_retry();
        let generation = state.due.take().map(|_| state.generation)?;
        Some(generation)
    }

    pub(super) fn clear_retry_if_generation(&self, expected: u64) {
        let mut state = self.lock_retry();
        if state.generation == expected {
            state.pending = false;
            state.due = None;
        }
    }

    pub(super) fn clear_retry(&self) {
        let mut state = self.lock_retry();
        state.pending = false;
        state.due = None;
    }

    pub(super) fn normal_pending(&self) -> bool {
        self.pending.load(Ordering::Acquire)
            || self.window_pending.load(Ordering::Acquire)
            || self.terminal_pending.load(Ordering::Acquire)
    }

    #[cfg(test)]
    fn metadata_pending(&self) -> bool {
        self.normal_pending() || self.lock_retry().pending
    }

    pub(super) fn clear(&self) {
        self.pending.store(false, Ordering::Release);
        self.window_pending.store(false, Ordering::Release);
        self.terminal_pending.store(false, Ordering::Release);
        self.clear_retry();
    }
}

impl KernelReadBinding {
    pub(super) fn complete_original_full_or_notify(self: &Arc<Self>, scope: &Arc<CaptureSession>) {
        let mut completion = super::native::completion::NativeCompletionBatch::new();
        if !completion.begin(scope) {
            self.full_completion_pending.store(true, Ordering::Release);
            scope.pending_full.request();
            return;
        }
        scope.prepare_original_frames(self.flow, &self.slots, &mut completion);
        completion.finish(scope);
    }
}

impl CaptureSession {
    pub(super) fn wake_original_terminal_loss(&self) {
        // Only a wakeup for the existing metadata actor. A lost observation
        // is never a real-Full pending marker or a replacement native fact.
        self.pending_full.request_terminal();
    }

    pub(in crate::os_request_capture) async fn full_completion_ready(&self) {
        self.pending_full.ready.notified().await;
    }

    pub(in crate::os_request_capture) async fn full_metadata_released(&self) {
        tokio::select! {
            _ = self.state.completion_released() => {},
            _ = self.window_commands.completion_released() => {},
            _ = self.system_write_state.completion_released() => {},
        }
    }

    pub(in crate::os_request_capture) fn full_completion_pending(&self) -> bool {
        self.pending_full.pending.load(Ordering::Acquire)
    }

    #[cfg(test)]
    pub(in crate::os_request_capture) fn metadata_completion_pending(&self) -> bool {
        self.pending_full.metadata_pending()
    }

    pub(in crate::os_request_capture) fn normal_completion_pending(&self) -> bool {
        self.pending_full.normal_pending()
    }

    pub(in crate::os_request_capture) fn contended_retry_pending(&self) -> bool {
        self.pending_full.retry_pending()
    }

    pub(in crate::os_request_capture) fn contended_retry_due(
        &self,
    ) -> Option<tokio::time::Instant> {
        self.pending_full.retry_due()
    }

    #[cfg(all(unix, test))]
    pub(in crate::os_request_capture) fn test_trigger_full_loss(&self) {
        self.original_full_retention_lost(FullRetentionLossReason::ObservationDropped);
    }

    #[cfg(all(unix, test))]
    pub(in crate::os_request_capture) fn test_request_normal_window(&self) {
        self.pending_full.request_window();
    }

    #[cfg(all(unix, test))]
    pub(in crate::os_request_capture) fn test_notify_full_ready(&self) {
        self.pending_full.notify_ready();
    }

    pub(in crate::os_request_capture) async fn contended_retry_ready(&self) {
        self.pending_full.retry_ready.notified().await;
    }

    pub(in crate::os_request_capture) fn complete_pending_fulls(self: &Arc<Self>) {
        if !self.normal_completion_pending() || !self.is_live(std::time::Instant::now()) {
            return;
        }
        let completion = self.prepare_pending_fulls();
        completion.finish(self);
    }

    fn has_contended_retries(&self) -> bool {
        self.sources
            .flows
            .iter()
            .any(|flow| flow.requests.iter().any(|request| request.retry_pending()))
    }

    pub(in crate::os_request_capture) fn complete_contended_retries(self: &Arc<Self>) {
        if !self.contended_retry_pending() {
            return;
        }
        if !self.is_live(std::time::Instant::now()) {
            self.pending_full.clear_retry();
            return;
        }
        let Some(generation) = self.pending_full.take_retry_due() else {
            return;
        };
        let completion = self.prepare_contended_retries();
        completion.finish(self);
        let has_retries = self.has_contended_retries();
        #[cfg(all(unix, test))]
        retry_scan_probe_for_test();
        if has_retries {
            // A poisoned metadata begin clears the signal; never re-arm that
            // failed scope into a timer loop. Normal contention/Pending paths
            // keep the signal and establish one new fixed due point.
            self.pending_full.request_retry_if_pending();
        } else {
            // Never overwrite a concurrent producer's request_retry. Only the
            // exact generation observed when this attempt consumed the due
            // point may be cleared; split flag/due clearing is impossible now.
            self.pending_full.clear_retry_if_generation(generation);
        }
    }

    pub(super) fn prepare_pending_fulls(
        self: &Arc<Self>,
    ) -> super::native::completion::NativeCompletionBatch {
        let mut completion = super::native::completion::NativeCompletionBatch::new();
        if !self.normal_completion_pending()
            || !self.is_live(std::time::Instant::now())
            || !completion.begin(self)
        {
            return completion;
        }
        // Clear only after a stable source version. A busy writer keeps its marker
        // and waits for an unlock, rather than polling or losing the event.
        if self.full_completion_pending() {
            self.pending_full.pending.store(false, Ordering::Release);
            for read in self.sources.reads.iter() {
                if !read.full_completion_pending.swap(false, Ordering::AcqRel) {
                    continue;
                }
                let read = read.clone();
                // The original transaction still checks its original window and
                // current owners try-only. Existing terminal outcomes are skipped.
                self.prepare_original_frames(read.flow, &read.slots, &mut completion);
            }
        }
        let window_pending = self
            .pending_full
            .window_pending
            .swap(false, Ordering::AcqRel);
        let terminal_pending = self
            .pending_full
            .terminal_pending
            .swap(false, Ordering::AcqRel);
        if window_pending || terminal_pending {
            let missing = !self.read_complete.load(Ordering::Acquire)
                || !self.full_complete.load(Ordering::Acquire)
                || !self.inbound_complete.load(Ordering::Acquire);
            // Registration already bounds both dimensions. These signals
            // carry no observations: the unchanged capture predicate decides
            // eligibility and rejects missing provenance before owner/once.
            for (flow, source) in self.sources.flows.iter().enumerate() {
                for (slot, request) in source.requests.iter().enumerate() {
                    if missing || (window_pending && request.window.is_some()) {
                        self.prepare_original_frames(flow, &[slot], &mut completion);
                    }
                }
            }
        }
        completion
    }

    pub(super) fn prepare_contended_retries(
        self: &Arc<Self>,
    ) -> super::native::completion::NativeCompletionBatch {
        let mut completion = super::native::completion::NativeCompletionBatch::new();
        if !self.is_live(std::time::Instant::now()) || !completion.begin(self) {
            return completion;
        }
        for (flow, source) in self.sources.flows.iter().enumerate() {
            for (slot, request) in source.requests.iter().enumerate() {
                if request.retry_pending() {
                    self.prepare_original_frames_retry(flow, &[slot], &mut completion);
                }
            }
        }
        completion
    }
}

#[cfg(all(unix, test))]
thread_local! {
    static RETRY_SCAN_PROBE: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(all(unix, test))]
pub(super) fn on_next_retry_scan_for_test(probe: impl FnOnce() + 'static) {
    RETRY_SCAN_PROBE.with(|slot| {
        assert!(slot.borrow_mut().replace(Box::new(probe)).is_none());
    });
}

#[cfg(all(unix, test))]
fn retry_scan_probe_for_test() {
    if let Some(probe) = RETRY_SCAN_PROBE.with(|slot| slot.borrow_mut().take()) {
        probe();
    }
}

#[cfg(test)]
mod tests;
