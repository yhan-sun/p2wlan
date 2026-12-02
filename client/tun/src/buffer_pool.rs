//! Bounded mutex-guarded packet buffer pool for blocking TUN I/O loops.
//!
//! Keeps packet `Vec<u8>` allocations near zero in steady state without holding
//! any lock across channel sends, awaits, or blocking `read`/`write` syscalls.

use std::sync::{Arc, Mutex};

#[derive(Clone, Debug)]
pub(crate) struct PacketBufferPool {
    inner: Arc<Mutex<Vec<Vec<u8>>>>,
    max_cached: usize,
    default_capacity: usize,
}

impl PacketBufferPool {
    pub(crate) fn new(max_cached: usize, default_capacity: usize) -> Self {
        Self {
            inner: Arc::new(Mutex::new(Vec::with_capacity(max_cached))),
            max_cached,
            default_capacity,
        }
    }

    pub(crate) fn take_with_slice(&self, bytes: &[u8]) -> Vec<u8> {
        let mut buf = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .pop()
            .unwrap_or_else(|| Vec::with_capacity(self.default_capacity.max(bytes.len())));
        buf.clear();
        buf.extend_from_slice(bytes);
        buf
    }

    pub(crate) fn recycle(&self, mut buf: Vec<u8>) {
        if self.max_cached == 0 {
            return;
        }
        buf.clear();
        let mut guard = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if guard.len() < self.max_cached {
            guard.push(buf);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::PacketBufferPool;

    #[test]
    fn reuses_recycled_buffers_and_respects_cache_bound() {
        let pool = PacketBufferPool::new(2, 2048);
        let first = pool.take_with_slice(&[1, 2, 3, 4]);
        let ptr = first.as_ptr();
        let cap = first.capacity();
        assert!(cap >= 2048);

        pool.recycle(first);
        let second = pool.take_with_slice(&[9, 8]);
        assert_eq!(second.as_ptr(), ptr);
        assert_eq!(&second, &[9, 8]);

        pool.recycle(Vec::with_capacity(2048));
        pool.recycle(Vec::with_capacity(2048));
        pool.recycle(Vec::with_capacity(2048));
        assert_eq!(pool.inner.lock().unwrap().len(), 2);
    }
}
