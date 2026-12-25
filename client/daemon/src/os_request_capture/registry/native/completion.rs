//! One terminal metadata slot for each registered request. Reservation is
//! scheduling only: the unchanged PeerManager transaction alone consumes once.
use super::frozen_sources::{FrozenFlowSources, FrozenRequestSources};
use super::*;
use std::sync::atomic::{AtomicBool, AtomicU8};
use std::sync::OnceLock;

const OPEN: u8 = 0;
const CLAIMED: u8 = 1;
const CLAIMED_WITH_WAKE: u8 = 3;
const TERMINAL: u8 = 4;

struct SlotState {
    phase: AtomicU8,
    retry_requested: AtomicBool,
    outcome: OnceLock<NativeFrameOutcome>,
}

pub(in crate::os_request_capture::registry) struct NativeFrameSlot(Arc<SlotState>);

impl NativeFrameSlot {
    pub(in crate::os_request_capture::registry) fn new() -> Self {
        Self(Arc::new(SlotState {
            phase: AtomicU8::new(OPEN),
            retry_requested: AtomicBool::new(false),
            outcome: OnceLock::new(),
        }))
    }
    pub(in crate::os_request_capture::registry) fn as_ref(&self) -> Option<&NativeFrameOutcome> {
        self.0.outcome.get()
    }
    pub(in crate::os_request_capture::registry) fn is_some(&self) -> bool {
        self.as_ref().is_some()
    }
    #[cfg(all(unix, test))]
    pub(in crate::os_request_capture::registry) fn is_none(&self) -> bool {
        self.as_ref().is_none()
    }
    pub(in crate::os_request_capture::registry) fn shared(&self) -> Self {
        Self(self.0.clone())
    }

    pub(in crate::os_request_capture::registry) fn retry_pending(&self) -> bool {
        self.0.outcome.get().is_none() && self.0.retry_requested.load(Ordering::Acquire)
    }

    fn claim(&self, scope: &Arc<CaptureSession>, retry: bool) -> Option<CompletionClaim> {
        if self.0.retry_requested.load(Ordering::Acquire) != retry {
            return None;
        }
        match self
            .0
            .phase
            .compare_exchange(OPEN, CLAIMED, Ordering::AcqRel, Ordering::Acquire)
        {
            Ok(_) => Some(CompletionClaim {
                state: self.0.clone(),
                scope: Arc::downgrade(scope),
                retry,
                released: false,
            }),
            Err(CLAIMED) => {
                // If release won this race, request a wake after it. Otherwise
                // the sole in-flight owner observes the bit when it releases.
                if self.0.phase.compare_exchange(
                    CLAIMED,
                    CLAIMED_WITH_WAKE,
                    Ordering::AcqRel,
                    Ordering::Acquire,
                ) == Err(OPEN)
                {
                    scope.pending_full.request_window();
                }
                None
            }
            Err(_) => None,
        }
    }

    // Existing fixtures install negative metadata only, before any candidate.
    #[cfg(all(unix, test))]
    pub(in crate::os_request_capture::registry) fn get_or_insert_with(
        &mut self,
        make: impl FnOnce() -> NativeFrameOutcome,
    ) -> &NativeFrameOutcome {
        let result = self.0.outcome.get_or_init(make);
        self.0.retry_requested.store(false, Ordering::Release);
        self.0.phase.store(TERMINAL, Ordering::Release);
        result
    }
}

#[cfg(all(unix, test))]
impl From<Option<NativeFrameOutcome>> for NativeFrameSlot {
    fn from(value: Option<NativeFrameOutcome>) -> Self {
        let mut slot = Self::new();
        if let Some(value) = value {
            slot.get_or_insert_with(|| value);
        }
        slot
    }
}

struct CompletionClaim {
    state: Arc<SlotState>,
    scope: Weak<CaptureSession>,
    retry: bool,
    released: bool,
}

impl CompletionClaim {
    fn finish(mut self, result: NativeFrameOutcome) {
        // Only this reservation can reach the original native transaction.
        // Terminal refusals stay immutable; pre-commit peer lock contention is
        // deferred by complete() before this method is called.
        let duplicate = self.state.outcome.set(result).is_err();
        self.state.retry_requested.store(false, Ordering::Release);
        self.state.phase.store(TERMINAL, Ordering::Release);
        self.released = true;
        if let Some(scope) = self.scope.upgrade() {
            if duplicate {
                scope.original_full_retention_lost(FullRetentionLossReason::HistoryContended);
            }
            scope.record_native_terminal_progress();
        }
    }
    fn wait_for_executor(mut self) {
        self.state.phase.store(OPEN, Ordering::Release);
        self.released = true;
        if let Some(scope) = self.scope.upgrade() {
            if self.retry {
                scope.pending_full.request_retry_if_pending();
            } else {
                scope.pending_full.defer_window_until_unlock();
            }
        }
    }
    fn not_ready(mut self) {
        let previous = self.state.phase.swap(OPEN, Ordering::AcqRel);
        self.released = true;
        if let Some(scope) = self.scope.upgrade() {
            if previous == CLAIMED_WITH_WAKE && !self.retry {
                scope.pending_full.request_window();
            }
            if self.retry {
                scope.pending_full.request_retry();
            }
        }
    }
    fn contended(mut self) {
        // Pre-commit try-lock contention keeps the slot open and schedules a
        // fixed retry due point. No terminal outcome or side effect exists yet.
        self.state.retry_requested.store(true, Ordering::Release);
        let previous = self.state.phase.swap(OPEN, Ordering::AcqRel);
        self.released = true;
        if let Some(scope) = self.scope.upgrade() {
            if previous == CLAIMED_WITH_WAKE {
                scope.pending_full.request_window();
            }
            scope.pending_full.request_retry();
        }
    }
}

impl Drop for CompletionClaim {
    fn drop(&mut self) {
        if !self.released {
            // Cancellation before a synchronous transaction enters may wake
            // the existing metadata actor. No terminal native check is retried.
            self.state.phase.store(OPEN, Ordering::Release);
            if let Some(scope) = self.scope.upgrade() {
                if self.retry {
                    scope.pending_full.request_retry();
                } else {
                    scope.pending_full.request_window();
                }
            }
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum CompletionAction {
    Terminal,
    RetryContended,
}

pub(super) fn completion_action(outcome: &Outcome) -> CompletionAction {
    if matches!(outcome, Outcome::Contended(_)) {
        CompletionAction::RetryContended
    } else {
        CompletionAction::Terminal
    }
}

enum Complete {
    Ready(NativeFrameOutcome),
    Pending,
    Contended,
}

struct PreparedCompletion {
    source: FrozenRequestSources,
    claim: CompletionClaim,
}

#[must_use = "finish only after releasing the original input registry guard"]
pub(in crate::os_request_capture::registry) struct NativeCompletionBatch {
    flows: Vec<(usize, Arc<FrozenFlowSources>)>,
    requests: Vec<PreparedCompletion>,
    version: Option<(u64, u64, u64)>,
    unstable: bool,
}

impl NativeCompletionBatch {
    pub(in crate::os_request_capture::registry) fn new() -> Self {
        Self {
            flows: Vec::new(),
            requests: Vec::new(),
            version: None,
            unstable: false,
        }
    }
    fn prepare(&mut self, scope: &Arc<CaptureSession>, flow: usize, slot: usize, retry: bool) {
        if !self.begin(scope) {
            return;
        }
        let Some(original) = scope
            .sources
            .flows
            .get(flow)
            .and_then(|f| f.requests.get(slot))
        else {
            return;
        };
        let Some(claim) = original.credit.claim(scope, retry) else {
            return;
        };
        let sources =
            if let Some((_, sources)) = self.flows.iter().find(|(index, _)| *index == flow) {
                sources.clone()
            } else {
                let Some(sources) = FrozenFlowSources::capture(&scope.sources, flow) else {
                    claim.finish(NativeFrameOutcome::failure(unknown()));
                    return;
                };
                if self.flows.try_reserve(1).is_err() {
                    claim.finish(NativeFrameOutcome::failure(unknown()));
                    return;
                }
                let sources = Arc::new(sources);
                self.flows.push((flow, sources.clone()));
                sources
            };
        if self.requests.try_reserve(1).is_err() {
            claim.finish(NativeFrameOutcome::failure(unknown()));
            return;
        }
        self.requests.push(PreparedCompletion {
            source: FrozenRequestSources::capture(original, flow, slot, sources),
            claim,
        });
    }
    pub(in crate::os_request_capture::registry) fn begin(
        &mut self,
        scope: &CaptureSession,
    ) -> bool {
        if self.unstable {
            return false;
        }
        match scope.try_source_metadata_versions() {
            Ok(version) if self.version.is_none_or(|old| old == version) => {
                self.version = Some(version);
                true
            }
            Err(std::sync::TryLockError::Poisoned(_)) => {
                scope.original_full_retention_lost(FullRetentionLossReason::HistoryContended);
                scope.pending_full.clear();
                self.unstable = true;
                false
            }
            _ => {
                self.unstable = true;
                false
            }
        }
    }
    pub(in crate::os_request_capture::registry) fn finish(mut self, scope: &Arc<CaptureSession>) {
        if !self.begin(scope) {
            for prepared in self.requests {
                prepared.claim.not_ready();
            }
            if matches!(
                scope.try_source_metadata_versions(),
                Err(std::sync::TryLockError::Poisoned(_))
            ) {
                scope.pending_full.clear();
                return;
            }
            scope.pending_full.defer_window_until_unlock();
            // Subscribe first, then check: an unlock that already happened
            // must not strand the one existing metadata actor's pending work.
            if scope.try_source_metadata_versions().is_ok() {
                scope.pending_full.request_window();
            }
            return;
        }
        if self.requests.is_empty() {
            return;
        }
        // Preserve the original serialization of native owner/once checks,
        // using a separate synchronous metadata gate after input unlock.
        let _guard = match scope.native_completion.try_enter(&scope.pending_full) {
            Ok(guard) => guard,
            Err(super::completion_gate::EnterError::Busy) => {
                for prepared in self.requests {
                    prepared.claim.wait_for_executor();
                }
                scope
                    .native_completion
                    .probe_released_after_defer(&scope.pending_full);
                return;
            }
            Err(super::completion_gate::EnterError::Poisoned) => {
                scope.original_full_retention_lost(FullRetentionLossReason::HistoryContended);
                for prepared in self.requests {
                    prepared
                        .claim
                        .finish(NativeFrameOutcome::failure(unknown()));
                }
                return;
            }
        };
        for prepared in self.requests {
            match complete(scope, &prepared.source) {
                Complete::Ready(result) => prepared.claim.finish(result),
                Complete::Pending => prepared.claim.not_ready(),
                Complete::Contended => prepared.claim.contended(),
            }
        }
    }
}

impl CaptureSession {
    #[cfg(all(unix, test))]
    pub(in crate::os_request_capture) fn test_native_terminal(
        &self,
        flow: usize,
        slot: usize,
    ) -> Option<(String, bool, Option<u64>, bool)> {
        let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let credit = &state.flows.get(flow)?.requests.get(slot)?.native_credit;
        let outcome = credit.as_ref()?;
        Some((
            format!("{:?}", outcome.outcome),
            outcome.committed,
            outcome.commit_ns,
            credit.retry_pending(),
        ))
    }

    pub(in crate::os_request_capture::registry) fn prepare_original_frames(
        self: &Arc<Self>,
        flow: usize,
        slots: &[usize],
        batch: &mut NativeCompletionBatch,
    ) {
        for &slot in slots {
            batch.prepare(self, flow, slot, false);
        }
    }

    pub(in crate::os_request_capture::registry) fn prepare_original_frames_retry(
        self: &Arc<Self>,
        flow: usize,
        slots: &[usize],
        batch: &mut NativeCompletionBatch,
    ) {
        for &slot in slots {
            batch.prepare(self, flow, slot, true);
        }
    }
}

fn complete(scope: &Arc<CaptureSession>, source: &FrozenRequestSources) -> Complete {
    #[cfg(all(unix, test))]
    if let Some(step) = scope.test_completion_step(source.flow_index, source.slot) {
        return match step {
            super::super::TestCompletionStep::Contended => Complete::Contended,
            super::super::TestCompletionStep::Ready {
                outcome,
                owner_check,
                committed,
                commit_ns,
            } => {
                let mut result = NativeFrameOutcome::failure(unknown());
                result.outcome = outcome;
                result.owner_check = owner_check;
                result.committed = committed;
                result.commit_ns = commit_ns;
                Complete::Ready(result)
            }
        };
    }
    let candidate = match OriginalKernelExchange::capture(scope, source) {
        Ok(Some(candidate)) => candidate,
        Ok(None) => return Complete::Pending,
        Err(reason) => return Complete::Ready(NativeFrameOutcome::failure(reason)),
    };
    let mut result = NativeFrameOutcome::failure(unknown());
    if result
        .read_ordinals
        .try_reserve(candidate.reads.len())
        .is_err()
        || result
            .write_ordinals
            .try_reserve(candidate.writes.len())
            .is_err()
        || result
            .skipped_read_attempts
            .try_reserve(candidate.skipped.len())
            .is_err()
    {
        return Complete::Ready(result);
    }
    result
        .read_ordinals
        .extend(candidate.reads.iter().map(|read| read.read.ordinal()));
    result.skipped_read_attempts.extend(
        candidate
            .skipped
            .iter()
            .map(|(read, fence)| (read.read.ordinal(), fence.attempt_id())),
    );
    result.write_ordinals.extend(
        candidate
            .writes
            .iter()
            .filter_map(|source| source.original_write().map(|write| write.ordinal())),
    );
    if let (Some(peers), Some(owners)) = (
        scope.peers.upgrade(),
        source
            .flow
            .owners
            .as_ref()
            .and_then(|owners| owners.upgrade()),
    ) {
        let mut once = OriginalKernelOnce {
            committed: &mut result.committed,
            commit_ns: &mut result.commit_ns,
        };
        let outcome = peers.try_commit_original_kernel_exchange(
            &owners,
            &candidate,
            &mut once,
            &mut result.owner_check,
        );
        if completion_action(&outcome) == CompletionAction::RetryContended {
            // Pre-commit try-lock contention is provisional scheduling, not a
            // terminal refusal. The existing metadata actor retries this open
            // slot at bounded intervals only while the unchanged original write
            // window and capture lifetime remain live; expiry becomes the
            // existing structured Stale(OriginalWindow)/ControlNotReady result.
            return Complete::Contended;
        }
        result.outcome = outcome;
    }
    Complete::Ready(result)
}
