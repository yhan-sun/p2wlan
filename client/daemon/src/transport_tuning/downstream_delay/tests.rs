use super::super::loss::Loss;
use super::*;
use crate::config::FecMode;

#[derive(Default, Debug)]
struct Result {
    data: usize,
    accepted: usize,
    recovered: usize,
    parity: usize,
    delays: Vec<u64>,
    escaped: usize,
    refused: usize,
}

/// Originals leave the model sender immediately. A separate downstream FIFO services
/// bytes at 72 Mbit/s. Each video frame injects 90 packets/16.67ms (~62 Mbit/s
/// after headers). Timed probes traverse the same FIFO; no queue occupancy is
/// exposed to the policy. Receiver reports *all* wire gaps, not packet types.
fn run(guard: bool, mode: FecMode, bounded: bool, sparse: bool, burst_noise: bool) -> Result {
    let epoch = Instant::now();
    let mut estimate = Loss::default();
    let mut delay = DelayEvidence::new(Duration::from_millis(5), epoch);
    let mut hold_until = 0u64;
    let mut queue_end = 0u64;
    let mut result = Result::default();
    let mut state = 0x12345u32;
    let mut rx_loss = Loss::default();
    let mut counter = 0u64;
    let mut data_events = std::collections::VecDeque::<(u64, u64)>::new();
    let mut feedback_events = std::collections::VecDeque::<(u64, u16)>::new();
    let mut rtt_events = std::collections::VecDeque::<(u64, u64)>::new();
    let rate = if bounded { 9 } else { 1000 }; // bytes per microsecond
    for frame in 0..if sparse { 1920 } else { 360 } {
        let t = frame * 16_667;
        let now = epoch + Duration::from_micros(t);
        while let Some(&(due, us)) = rtt_events.front() {
            if due > t {
                break;
            }
            rtt_events.pop_front();
            delay.observe(
                Duration::from_micros(us),
                epoch + Duration::from_micros(due),
            );
        }
        // Receiver observes only records that arrive through the FIFO. Its
        // production reorder window, report pacing and estimator decide which
        // delay-correlated loss reports the sender actually sees.
        while let Some(&(due, counter)) = data_events.front() {
            if due > t {
                break;
            }
            data_events.pop_front();
            let at = tokio::time::Instant::from_std(epoch + Duration::from_micros(due));
            if let Some(bp) = rx_loss.observe(counter, at) {
                feedback_events.push_back((due + 2500, bp));
            }
        }
        while let Some(&(due, bp)) = feedback_events.front() {
            if due > t {
                break;
            }
            feedback_events.pop_front();
            estimate.receive_feedback(bp, tokio::time::Instant::from_std(now));
            if guard && mode == FecMode::Auto && delay.congested(bp, now) {
                hold_until = t + DOWNSTREAM_HOLD.as_micros() as u64;
                result.escaped += 1;
            }
        }
        let rows = if t < hold_until {
            0
        } else {
            estimate.rows(mode, tokio::time::Instant::from_std(now))
        };
        let mut put = |bytes: u64, at: u64, noise: bool| {
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            let end = queue_end.max(at) + bytes.div_ceil(rate);
            counter += 1;
            if (bounded && end > at + 65_000)
                || (noise
                    && if burst_noise {
                        (state % 1000 < 15) || (counter % 200 < 10)
                    } else {
                        state % 100 < 9
                    })
            {
                return false;
            }
            queue_end = end;
            data_events.push_back((end + 2500, counter));
            true
        };
        for _ in 0..15 {
            let noisy = !bounded || (12..42).contains(&frame); // startup noise seeds feedback
            let mut arrived = 0;
            for _ in 0..6 {
                arrived += usize::from(put(1452, t, noisy));
            }
            let mut complete = 0;
            for _ in 0..rows {
                let a = put(1100, t, noisy);
                let b = put(490, t, noisy);
                result.parity += 2;
                complete += usize::from(a && b);
            }
            result.data += 6;
            result.accepted += arrived;
            if arrived + complete >= 6 {
                result.recovered += 6 - arrived;
            }
        }
        // An independent low-rate probe is sent between video bursts. Only
        // successful, timed round trips establish delay; a lost probe does not.
        if frame % 3 == 0 {
            let at = t + 4_000;
            let end = queue_end.max(at) + 16;
            if !bounded || end <= at + 65_000 {
                queue_end = end;
                let rtt = 5_000 + end - at;
                // Diagnostic traffic never feeds policy. The sparse case models the
                // real default 8s Direct consent interval, not the test's control rate.
                if !sparse || frame % 480 == 0 {
                    rtt_events.push_back((at + rtt, rtt));
                }
                result.delays.push(rtt);
            } else {
                result.refused += 1;
            }
        }
    }
    result
}

#[test]
fn downstream_capacity_loss_requires_less_redundancy_without_disabling_independent_loss_recovery() {
    let old = run(false, FecMode::Auto, true, false, false);
    let fixed = run(true, FecMode::Auto, true, false, false);
    let delivered = |r: &Result| r.accepted + r.recovered;
    let p95 = |r: &Result| {
        let mut q = r.delays.clone();
        q.sort_unstable();
        q[(q.len() * 95).div_ceil(100) - 1]
    };
    eprintln!("downstream FIFO: delivered {}/{} -> {}/{}, parity {} -> {}, probe p95 {} -> {} us, guarded feedbacks {}",
        delivered(&old),old.data,delivered(&fixed),fixed.data,old.parity,fixed.parity,p95(&old),p95(&fixed),fixed.escaped);
    assert!(delivered(&fixed) > delivered(&old) + old.data / 25);
    assert!(fixed.parity < old.parity && p95(&fixed) < p95(&old));
    for burst_noise in [false, true] {
        let random_ref = run(false, FecMode::Auto, false, false, burst_noise);
        let random = run(true, FecMode::Auto, false, false, burst_noise);
        assert_eq!(
            (random.accepted, random.recovered, random.parity),
            (random_ref.accepted, random_ref.recovered, random_ref.parity)
        );
        assert!(random.recovered > 0 && random.escaped == 0);
    }
    let old_sparse = run(false, FecMode::Auto, true, true, false);
    let guarded_sparse = run(true, FecMode::Auto, true, true, false);
    eprintln!("8s consent: delivered {}/{} -> {}/{}, parity {} -> {}, probe p95 {} -> {} us, guarded feedbacks {}",delivered(&old_sparse),old_sparse.data,delivered(&guarded_sparse),guarded_sparse.data,old_sparse.parity,guarded_sparse.parity,p95(&old_sparse),p95(&guarded_sparse),guarded_sparse.escaped);
    assert!(
        delivered(&guarded_sparse) > delivered(&old_sparse) + old_sparse.data / 25
            && guarded_sparse.parity < old_sparse.parity
    );
    assert!(p95(&guarded_sparse) <= p95(&old_sparse));
    for mode in [FecMode::Off, FecMode::Light, FecMode::Strong] {
        let old = run(false, mode, true, false, false);
        let fixed = run(true, mode, true, false, false);
        assert_eq!(
            (old.accepted, old.recovered, old.parity),
            (fixed.accepted, fixed.recovered, fixed.parity)
        );
    }
}

#[test]
fn path_delay_requires_recent_excess_and_independent_loss() {
    let t = Instant::now();
    let mut d = DelayEvidence::new(Duration::from_millis(80), t);
    assert!(!d.congested(900, t)); // slow but stable path
    d.observe(Duration::from_millis(145), t + Duration::from_millis(10));
    assert!(!d.congested(900, t + Duration::from_millis(10))); // not twice baseline
    d.observe(Duration::from_millis(200), t + Duration::from_millis(20));
    assert!(!d.congested(500, t + Duration::from_millis(25))); // marginal loss
    assert!(d.congested(501, t + Duration::from_millis(25)));
    assert!(!d.congested(990, t + Duration::from_secs(3))); // stale timestamp
    d.observe(Duration::from_millis(200), t + Duration::from_secs(60)); // rebaseline
    assert!(!d.congested(900, t + Duration::from_secs(60)));
}
