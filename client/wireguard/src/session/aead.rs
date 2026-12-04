//! WireGuard transport AEAD implementation boundary; not a negotiated suite.

use p2pnet_crypto::{
    aead::{decrypt_in_place_with_counter, encrypt_in_place_with_counter},
    AeadKey, Result, TAG_SIZE,
};

/// Compatible authenticated encryption for WireGuard transport packets.
///
/// Implementations must reproduce the WireGuard ChaCha20-Poly1305 wire format:
/// empty associated data, nonce derived from the provided little-endian packet
/// counter and the detached 16-byte tag. Opening a packet must authenticate it
/// before releasing plaintext and must return an error for invalid tags.
/// A backend must not allocate or reuse counters, retain session keys, or do
/// I/O or blocking work. The session owns keys, counters, replay and expiry.
/// This is a compile-time embedding interface, not an algorithm negotiation or
/// a configurable plugin for the P2WLAN clients.
pub trait TransportAead {
    /// Encrypt an existing payload and return its authentication tag.
    fn seal(&self, key: &AeadKey, counter: u64, payload: &mut [u8]) -> Result<[u8; TAG_SIZE]>;

    /// Verify the detached tag before decrypting an existing payload.
    fn open(
        &self,
        key: &AeadKey,
        counter: u64,
        payload: &mut [u8],
        tag: &[u8; TAG_SIZE],
    ) -> Result<()>;
}

/// Default WireGuard ChaCha20-Poly1305 implementation.
pub struct WireGuardChaCha20Poly1305;

impl TransportAead for WireGuardChaCha20Poly1305 {
    fn seal(&self, key: &AeadKey, counter: u64, payload: &mut [u8]) -> Result<[u8; TAG_SIZE]> {
        encrypt_in_place_with_counter(key, counter, b"", payload)
    }

    fn open(
        &self,
        key: &AeadKey,
        counter: u64,
        payload: &mut [u8],
        tag: &[u8; TAG_SIZE],
    ) -> Result<()> {
        decrypt_in_place_with_counter(key, counter, b"", payload, tag)
    }
}
