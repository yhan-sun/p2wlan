use super::{ConnectionTimeline, HardHardBusinessAttributionIdentity};

impl ConnectionTimeline {
    /// Admission uses the original timeline identity. Format expensive packet
    /// details only for its winner, after releasing the admission mutex.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn emit_first_scoped_with_lazy_detail(
        &self,
        scope: &str,
        key: &str,
        event: &'static str,
        path: Option<&str>,
        reason_code: Option<&str>,
        detail: impl FnOnce() -> Option<String>,
        business_attribution_identity: Option<HardHardBusinessAttributionIdentity>,
    ) -> bool {
        let mut firsts = self
            .first_events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let identity = format!("{event}:{key}");
        if !firsts.insert((scope.to_string(), identity)) {
            return false;
        }
        drop(firsts);
        self.emit_with_business_attribution_identity(
            event,
            path,
            reason_code,
            detail(),
            business_attribution_identity,
        );
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_render_is_once_per_original_key_and_outside_both_timeline_mutexes() {
        let timeline = ConnectionTimeline::new("node", 1);
        let emit = |key: &str, value: &str| {
            timeline.emit_first_scoped_with_lazy_detail(
                "peer:test:0",
                key,
                "fixture",
                Some("direct"),
                None,
                || {
                    assert!(timeline.first_events.try_lock().is_ok());
                    assert!(timeline.events.try_lock().is_ok());
                    assert_ne!(value, "duplicate payload was evaluated");
                    Some(value.to_owned())
                },
                None,
            )
        };
        assert!(emit("a", "first a"));
        assert!(!emit("a", "duplicate payload was evaluated"));
        assert!(emit("b", "first b"));
        let snapshot = timeline.snapshot();
        let details: Vec<_> = snapshot
            .events
            .iter()
            .filter(|e| e.event == "fixture")
            .map(|e| e.detail.as_deref())
            .collect();
        assert_eq!(details, [Some("first a"), Some("first b")]);
    }
}
