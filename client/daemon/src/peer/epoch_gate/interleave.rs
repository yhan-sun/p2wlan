//! Per-fixture checkpoint, built only for Unix tests. Neither hook takes the epoch.
use super::NetworkEpochGate;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, sync_channel, Receiver, Sender, SyncSender};
use std::sync::OnceLock;
use std::time::Duration;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Point {
    BeforeTry,
    AfterTry,
    AfterDiagnostics,
}

#[derive(Default)]
pub(super) struct Probe {
    schedule: OnceLock<(Point, Sender<SyncSender<()>>)>,
    used: AtomicBool,
}

impl Probe {
    pub(super) fn visit(&self, point: Point) {
        let Some((before, hit)) = self.schedule.get() else {
            return;
        };
        if *before != point || self.used.swap(true, Ordering::AcqRel) {
            return;
        }
        let (resume, resumed) = sync_channel(1);
        hit.send(resume).unwrap();
        resumed.recv_timeout(Duration::from_secs(5)).unwrap();
    }
}

impl NetworkEpochGate {
    /// Pause a single original observation at one specified real boundary.
    pub(crate) fn pause_original_try_for_test(&self, point: Point) -> Receiver<SyncSender<()>> {
        let (hit, checkpoint) = channel();
        self.test_interleave.schedule.set((point, hit)).unwrap();
        checkpoint
    }
}
