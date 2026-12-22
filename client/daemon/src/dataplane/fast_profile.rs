//! Original sampled LAN send observations. Only histogram publication is moved.
use super::{duration_us, DataplaneProfiler, ProfileUnit};
use std::time::Duration;

#[derive(Clone, Copy)]
pub(crate) enum FastProfileStage {
    EmitWait,
    EpochWait,
    UdpWait,
    UdpHold,
    SocketLookup,
    TunToEncrypt,
    RouteToEncrypt,
    Encrypt,
    FastEncrypt,
}

const KEYS: [&str; 9] = [
    "tx_emit_guard_wait_us",
    "tx_epoch_gate_wait_us",
    "tx_udp_transport_rwlock_wait_us",
    "tx_udp_transport_rwlock_hold_us",
    "udp_socket_lookup_us",
    "tun_read_to_encrypt_us",
    "route_to_encrypt_us",
    "encrypt_us",
    "tx_fast_path_encrypt_us",
];

/// Declare before the emit and epoch guards: every return publishes only after
/// both are released. Fixed one-per-stage slots; no packet or grant is retained.
pub(crate) struct DeferredFastProfile<'a> {
    profiler: &'a DataplaneProfiler,
    samples: Option<[Option<(u64, u64)>; KEYS.len()]>,
}

impl<'a> DeferredFastProfile<'a> {
    pub(crate) fn new(profiler: &'a DataplaneProfiler) -> Self {
        Self {
            profiler,
            samples: None,
        }
    }
    pub(crate) fn record(&mut self, sampled: bool, stage: FastProfileStage, duration: Duration) {
        if sampled {
            self.samples.get_or_insert_with(|| [None; KEYS.len()])[stage as usize] = Some((
                duration_us(duration),
                duration_us(self.profiler.started_at.elapsed()),
            ));
        }
    }
}

impl Drop for DeferredFastProfile<'_> {
    fn drop(&mut self) {
        let Some(samples) = self.samples.take() else {
            return;
        };
        for (key, sample) in KEYS.into_iter().zip(samples) {
            if let Some((value, observed_at_us)) = sample {
                self.profiler.record_value_at(
                    key,
                    value,
                    ProfileUnit::Microseconds,
                    observed_at_us,
                );
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fast_profile_preserves_original_values_clocks_units_and_partial_return() {
        use FastProfileStage::*;
        for present in [0, 4, KEYS.len()] {
            let profiler = DataplaneProfiler::new();
            let mut deferred = DeferredFastProfile::new(&profiler);
            let held = profiler.state.lock().unwrap();
            for (i, stage) in [
                EmitWait,
                EpochWait,
                UdpWait,
                UdpHold,
                SocketLookup,
                TunToEncrypt,
                RouteToEncrypt,
                Encrypt,
                FastEncrypt,
            ]
            .into_iter()
            .enumerate()
            {
                deferred.record(i < present, stage, Duration::from_micros(9 + i as u64));
            }
            assert!(held.stages.is_empty());
            let originals = deferred.samples;
            drop(held);
            drop(deferred);
            let state = profiler.state.lock().unwrap();
            assert_eq!(state.stages.len(), present);
            for (i, key) in KEYS.iter().copied().take(present).enumerate() {
                let samples = &state.stages[&(key, ProfileUnit::Microseconds)];
                assert_eq!(samples.total, 1);
                let s = &samples.values[0];
                assert_eq!(s.value, 9 + i as u64);
                assert_eq!((s.value, s.observed_at_us), originals.unwrap()[i].unwrap());
            }
        }
    }
}
