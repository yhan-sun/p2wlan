//! Capacity-one wakeup for authorized Android and confirmed desktop route
//! edges. This projects existing network observers without owning route state.

use super::*;
use crate::AndroidNetworkChangeHint;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum NetworkEdgeOrigin {
    Android,
    ConfirmedRoute,
}

/// Immutable published edge. Existing Android fields stay queryable so callers
/// and diagnostics keep one shape; `requires_http_rebuild` distinguishes a
/// raw Android hint (explicit pool rebuild needed) from a desktop route edge
/// whose HTTP pool was already replaced before notification.
#[derive(Debug, Clone)]
pub(super) struct ControlNetworkEdge {
    pub(super) network_identity_hash: String,
    pub(super) kotlin_network_generation: u64,
    origin: NetworkEdgeOrigin,
}

impl ControlNetworkEdge {
    fn android(hint: AndroidNetworkChangeHint) -> Self {
        Self {
            network_identity_hash: hint.network_identity_hash,
            kotlin_network_generation: hint.kotlin_network_generation,
            origin: NetworkEdgeOrigin::Android,
        }
    }

    fn confirmed_route(signature: Vec<String>, generation: u64) -> Self {
        Self {
            network_identity_hash: format!("route:{}", signature.join("|")),
            kotlin_network_generation: generation,
            origin: NetworkEdgeOrigin::ConfirmedRoute,
        }
    }

    pub(super) fn requires_http_rebuild(&self) -> bool {
        self.origin == NetworkEdgeOrigin::Android
    }

    #[cfg(test)]
    fn is_confirmed_route(&self) -> bool {
        self.origin == NetworkEdgeOrigin::ConfirmedRoute
    }
}

type NetworkEdgeSnapshot = Option<Arc<ControlNetworkEdge>>;

/// Bridges the desktop route observer to the control lifecycle. The HTTP pool
/// is published before `notify` is called; a confirmed route edge does not ask
/// the loop to force another rebuild (avoiding a rebuild feedback loop).
#[derive(Clone)]
pub(super) struct ControlRouteChangeNotifier {
    changes: Arc<ControlNetworkChanges>,
    commands: mpsc::UnboundedSender<ControlCommand>,
}

impl ControlRouteChangeNotifier {
    pub(super) fn new(
        changes: Arc<ControlNetworkChanges>,
        commands: mpsc::UnboundedSender<ControlCommand>,
    ) -> Self {
        Self { changes, commands }
    }

    pub(super) fn notify(&self, route_signature: Vec<String>) -> bool {
        if self.changes.observe_confirmed_route(route_signature) {
            let _ = self
                .commands
                .send(ControlCommand::NetworkChanged(self.changes.clone()));
            true
        } else {
            false
        }
    }
}

#[derive(Default)]
struct NetworkEdgeState {
    latest: NetworkEdgeSnapshot,
    consumed: NetworkEdgeSnapshot,
    wake_queued: bool,
    last_confirmed_route: Option<Vec<String>>,
    confirmed_route_generation: u64,
}

#[derive(Default)]
pub(super) struct ControlNetworkChanges {
    state: std::sync::Mutex<NetworkEdgeState>,
    changed: tokio::sync::Notify,
}

fn same_network_edge(left: &NetworkEdgeSnapshot, right: &NetworkEdgeSnapshot) -> bool {
    match (left, right) {
        (Some(left), Some(right)) => Arc::ptr_eq(left, right),
        (None, None) => true,
        _ => false,
    }
}

impl ControlNetworkChanges {
    /// Returns true only when the caller must enqueue the one wakeup. Arc
    /// identity follows accepted order even when a new service resets gen to 1.
    pub(super) fn observe(&self, hint: AndroidNetworkChangeHint) -> bool {
        self.observe_edge(ControlNetworkEdge::android(hint))
    }

    /// Observe a confirmed desktop route binding. Repeated identical route
    /// signatures are deduplicated so one effective change yields one edge and
    /// one wakeup; a disconnect (empty signature) and its recovery are distinct
    /// confirmed changes and each yields one edge. No wait or I/O is performed
    /// under the state mutex.
    pub(super) fn observe_confirmed_route(&self, signature: Vec<String>) -> bool {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if state.last_confirmed_route.is_none() && signature.is_empty() {
            // The first observation with no physical route is the baseline,
            // not an effective handover. Record it so the first real route or a
            // later disconnect/recovery remains observable.
            state.last_confirmed_route = Some(Vec::new());
            return false;
        }
        if state.last_confirmed_route.as_deref() == Some(signature.as_slice()) {
            return false;
        }
        state.last_confirmed_route = Some(signature.clone());
        state.confirmed_route_generation = state.confirmed_route_generation.saturating_add(1);
        let generation = state.confirmed_route_generation;
        state.latest = Some(Arc::new(ControlNetworkEdge::confirmed_route(
            signature, generation,
        )));
        let enqueue = !state.wake_queued;
        state.wake_queued = true;
        drop(state);
        self.changed.notify_waiters();
        enqueue
    }

    fn observe_edge(&self, edge: ControlNetworkEdge) -> bool {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        state.latest = Some(Arc::new(edge));
        let enqueue = !state.wake_queued;
        state.wake_queued = true;
        drop(state);
        self.changed.notify_waiters();
        enqueue
    }

    pub(super) fn take_pending(&self, consuming_wakeup: bool) -> NetworkEdgeSnapshot {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if consuming_wakeup {
            state.wake_queued = false;
        }
        if same_network_edge(&state.latest, &state.consumed) {
            return None;
        }
        state.consumed = state.latest.clone();
        state.latest.clone()
    }

    pub(super) fn snapshot(&self) -> NetworkEdgeSnapshot {
        self.state
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .latest
            .clone()
    }

    pub(super) fn begin_registration(&self) -> (NetworkEdgeSnapshot, bool) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        let changed = !same_network_edge(&state.latest, &state.consumed);
        state.consumed = state.latest.clone();
        (state.latest.clone(), changed)
    }

    pub(super) fn commit_if_current(
        &self,
        expected: &NetworkEdgeSnapshot,
        commit: impl FnOnce(),
    ) -> bool {
        let state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if !same_network_edge(&state.latest, expected) {
            return false;
        }
        // Synchronous publication only: no I/O or await under this guard.
        commit();
        true
    }

    /// Wait for an edge change or a finite backoff deadline, outside all
    /// locks. Returns true only when an edge actually changed before timeout.
    pub(super) async fn changed_since_or_timeout(
        &self,
        expected: &NetworkEdgeSnapshot,
        delay: Duration,
    ) -> bool {
        tokio::select! {
            _ = tokio::time::sleep(delay) => false,
            _ = self.changed_since(expected) => true,
        }
    }

    pub(super) async fn changed_since(&self, expected: &NetworkEdgeSnapshot) {
        loop {
            let notified = self.changed.notified();
            tokio::pin!(notified);
            notified.as_mut().enable();
            if !same_network_edge(&self.snapshot(), expected) {
                return;
            }
            notified.await;
        }
    }

    pub(super) fn commit_registration_if_current(
        &self,
        expected: &NetworkEdgeSnapshot,
        auth: &watch::Sender<Option<CriticalControlAuth>>,
        clock: &ServerClockEstimate,
        commit: impl FnOnce(),
    ) -> bool {
        if self.commit_if_current(expected, commit) {
            return true;
        }
        auth.send_replace(None);
        clock.invalidate_registration();
        false
    }

    pub(super) async fn during_registration<F: std::future::Future>(
        &self,
        expected: &NetworkEdgeSnapshot,
        auth: &watch::Sender<Option<CriticalControlAuth>>,
        clock: &ServerClockEstimate,
        work: F,
    ) -> Option<F::Output> {
        tokio::select! {
            biased;
            _ = self.changed_since(expected) => {
                auth.send_replace(None);
                clock.invalidate_registration();
                None
            }
            result = work => self.commit_registration_if_current(expected, auth, clock, || {}).then_some(result),
        }
    }

    /// Credential issuance is a server-side write. Revoke use of the old
    /// registration immediately, but retain its bounded response so a
    /// successfully issued credential can be persisted before retrying.
    pub(super) async fn finish_registration_side_effect<F: std::future::Future>(
        &self,
        expected: &NetworkEdgeSnapshot,
        auth: &watch::Sender<Option<CriticalControlAuth>>,
        clock: &ServerClockEstimate,
        work: F,
    ) -> F::Output {
        tokio::pin!(work);
        tokio::select! {
            biased;
            _ = self.changed_since(expected) => {
                auth.send_replace(None);
                clock.invalidate_registration();
                work.await
            }
            result = &mut work => result,
        }
    }
}

#[cfg(test)]
#[path = "tests/network_change.rs"]
mod tests;
