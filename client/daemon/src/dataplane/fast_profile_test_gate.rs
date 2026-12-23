//! Only this sender thread observes its chosen real histogram publication.
use super::*;
use std::cell::RefCell;

type Hook = (&'static str, Box<dyn FnOnce()>);
thread_local! { static NEXT: RefCell<Option<Hook>> = const { RefCell::new(None) }; }

pub(crate) fn at_next_publication(stage: &'static str, hook: impl FnOnce() + 'static) {
    NEXT.with(|slot| *slot.borrow_mut() = Some((stage, Box::new(hook))));
}

pub(super) fn before_publication(stage: &'static str) {
    let hook = NEXT.with(|slot| slot.borrow_mut().take_if(|(key, _)| *key == stage));
    if let Some((_, run)) = hook {
        run();
    }
}

pub(crate) fn while_histogram_locked<R>(operation: impl FnOnce() -> R) -> R {
    let _held = global_dataplane_profiler().state.lock().unwrap();
    operation()
}
