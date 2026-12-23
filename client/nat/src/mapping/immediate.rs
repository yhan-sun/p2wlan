//! Ranked ports for an ordinary fresh socket whose first peer send is imminent.
//! The scheduled rendezvous uses its own horizon and hypothesis policy.
use super::{modular_add, predict_ports_with_learning, PortModel, PortModelKind};

/// At this boundary the signaling payload retains ranked ports, not model reasons.
pub fn predict_peer_ports(
    model: &PortModel,
    last: u16,
    measurement_span_ms: u64,
    gap_ms: u64,
    step_estimate: Option<i16>,
    reverse_window: bool,
) -> Vec<u16> {
    let mut ports: Vec<_> = predict_ports_with_learning(
        model,
        last,
        measurement_span_ms,
        gap_ms,
        step_estimate,
        reverse_window,
    )
    .into_iter()
    .map(|c| c.port)
    .collect();
    let PortModelKind::Linear { step } = model.kind else {
        return ports;
    };
    if step.unsigned_abs() < 2 || model.sequence.last() != Some(&last) {
        return ports;
    }

    // A median says which single step to try first; unlike FixedStep, it
    // does not prove all subsequent mappings share the median's residue.
    // After the unchanged top pick, reserve at most two EXISTING slots for
    // different off-stride one-step movements measured on this very socket.
    let mut slot = 1;
    for &delta in model.deltas.iter().rev() {
        if slot >= ports.len() || slot > 2 {
            break;
        }
        if delta.signum() != step.signum() || delta % step == 0 {
            continue;
        }
        let port = modular_add(last, delta);
        if port == 0 || ports[..slot].contains(&port) {
            continue;
        }
        // Promote an existing (e.g. learned) alternate or evict the least
        // likely tail entry; never grow the budget or introduce duplicates.
        let end = ports
            .iter()
            .position(|p| *p == port)
            .unwrap_or(ports.len() - 1);
        ports[slot..=end].rotate_right(1);
        ports[slot] = port;
        slot += 1;
    }
    ports
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mapping::build_model;
    use std::collections::HashSet;

    #[test]
    fn ordinary_fresh_reuses_observed_jitter_inside_the_existing_window() {
        // Synthetic base with the +2,+3,+1 movements observed during a cold start.
        // The actual peer-facing port is unknown; assert coverage, not connectivity.
        let sample = [30000, 30002, 30005, 30006];
        let model = build_model(&sample, None, 0);
        assert!(matches!(model.kind, PortModelKind::Linear { step: 2 }));
        assert_eq!(model.confidence, 80);
        let last = sample[3];
        let original = predict_ports_with_learning(&model, last, 100, 1, Some(2), false);
        let ports = predict_peer_ports(&model, last, 100, 1, Some(2), false);
        assert_eq!(ports.len(), original.len());
        assert_eq!(ports[0], original[0].port);
        assert_eq!(&ports[..3], &[30008, 30007, 30009]);
        for delta in [2, 3, 1] {
            assert!(
                ports[..3].contains(&modular_add(last, delta)),
                "missing observed offset {delta} in {ports:?}"
            );
        }
        assert_eq!(ports.iter().collect::<HashSet<_>>().len(), ports.len());
        assert_eq!(ports.len(), 13);
    }

    #[test]
    fn reverse_and_wrap_keep_the_top_pick_and_never_emit_zero_or_duplicates() {
        for sample in [
            [100, 98, 95, 94],
            [65528, 65530, 65533, 65534],
            [7, 5, 2, 1],
        ] {
            let model = build_model(&sample, None, 0);
            let last = sample[3];
            for estimate in [None, Some(1), Some(-1), Some(2), Some(-2)] {
                let original = predict_ports_with_learning(&model, last, 100, 40, estimate, true);
                let ports = predict_peer_ports(&model, last, 100, 40, estimate, true);
                assert_eq!(ports[0], original[0].port);
                assert_eq!(ports.len(), original.len());
                assert!(!ports.contains(&0));
                assert_eq!(ports.iter().collect::<HashSet<_>>().len(), ports.len());
                let step = match model.kind {
                    PortModelKind::Linear { step } => step,
                    _ => panic!("invalid fixture"),
                };
                for &d in &model.deltas {
                    let port = modular_add(last, d);
                    if d % step != 0 && port != 0 {
                        assert!(ports[..3].contains(&port), "{sample:?} {ports:?}");
                    }
                }
            }
        }
    }

    #[test]
    fn stable_regular_rejected_and_unit_stride_predictions_are_unchanged() {
        for sample in [
            &[24, 24, 24, 24][..],
            &[100, 102, 104, 106],
            &[11, 9, 7, 5],
            &[1000, 1005, 1001, 1009, 1002],
            &[33051, 33052, 33053, 33055],
        ] {
            let model = build_model(sample, None, 0);
            let last = *sample.last().unwrap();
            for estimate in [None, Some(1), Some(3)] {
                let primary: Vec<_> =
                    predict_ports_with_learning(&model, last, 100, 500, estimate, false)
                        .into_iter()
                        .map(|p| p.port)
                        .collect();
                assert_eq!(
                    predict_peer_ports(&model, last, 100, 500, estimate, false),
                    primary
                );
            }
        }
    }
}
