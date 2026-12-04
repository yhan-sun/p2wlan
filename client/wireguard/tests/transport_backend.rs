use std::sync::atomic::{AtomicUsize, Ordering};

use p2pnet_crypto::{AeadKey, Result, TAG_SIZE};
use p2pnet_wireguard::{
    TransportAead, TransportKeyPair, TransportSession, WireGuardChaCha20Poly1305, WireGuardError,
};

#[derive(Default)]
struct CountingBackend {
    seals: AtomicUsize,
    opens: AtomicUsize,
}

impl TransportAead for &CountingBackend {
    fn seal(&self, key: &AeadKey, counter: u64, payload: &mut [u8]) -> Result<[u8; TAG_SIZE]> {
        self.seals.fetch_add(1, Ordering::Relaxed);
        WireGuardChaCha20Poly1305.seal(key, counter, payload)
    }

    fn open(
        &self,
        key: &AeadKey,
        counter: u64,
        payload: &mut [u8],
        tag: &[u8; TAG_SIZE],
    ) -> Result<()> {
        self.opens.fetch_add(1, Ordering::Relaxed);
        WireGuardChaCha20Poly1305.open(key, counter, payload, tag)
    }
}

#[test]
fn compatible_backend_interoperates_on_both_transport_entry_points() {
    let backend = CountingBackend::default();
    let mut a = TransportSession::with_aead(
        TransportKeyPair {
            our_index: 1,
            peer_index: 2,
            send_key: [1; 32],
            recv_key: [2; 32],
        },
        &backend,
    );
    let mut b = TransportSession::new(TransportKeyPair {
        our_index: 2,
        peer_index: 1,
        send_key: [2; 32],
        recv_key: [1; 32],
    });
    let wire = a.encrypt_to_bytes(b"prepared payload").unwrap();
    assert_eq!(b.decrypt_from_bytes(&wire).unwrap(), b"prepared payload");
    let msg = b.encrypt(b"framed payload").unwrap();
    assert_eq!(a.decrypt(&msg).unwrap(), b"framed payload");
    assert!(matches!(
        a.decrypt(&msg),
        Err(WireGuardError::ReplayDetected(_))
    ));
    let msg = a.encrypt(b"second payload").unwrap();
    assert_eq!(b.decrypt(&msg).unwrap(), b"second payload");
    let wire = b.encrypt_to_bytes(b"other prepared payload").unwrap();
    assert_eq!(
        a.decrypt_from_bytes(&wire).unwrap(),
        b"other prepared payload"
    );
    assert_eq!(backend.seals.load(Ordering::Relaxed), 2);
    assert_eq!(backend.opens.load(Ordering::Relaxed), 2);
}
