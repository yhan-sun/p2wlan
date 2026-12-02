//! X25519 Diffie-Hellman key exchange (Curve25519 ECDH).
//!
//! Used by WireGuard's Noise protocol for session key agreement.
//! Each party has a static (long-term) key pair and generates an ephemeral
//! key pair per handshake.

use rand::rngs::OsRng;
use rand::RngCore;
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::Zeroize;

use crate::error::{CryptoError, Result};

/// A 32-byte X25519 private key.
pub type PrivateKey = [u8; 32];

/// A 32-byte X25519 public key.
pub type PublicKeyBytes = [u8; 32];

/// A 32-byte shared secret from ECDH.
pub type SharedSecret = [u8; 32];

/// An X25519 key pair used for Diffie-Hellman key exchange.
///
/// Wraps `x25519_dalek::StaticSecret` which provides automatic
/// zeroization when dropped.
#[derive(Clone)]
pub struct DhKeyPair {
    secret: StaticSecret,
    public: PublicKey,
}

impl DhKeyPair {
    /// Generate a new random X25519 key pair.
    pub fn generate() -> Self {
        let mut secret_bytes = [0u8; 32];
        OsRng.fill_bytes(&mut secret_bytes);
        let secret = StaticSecret::from(secret_bytes);
        secret_bytes.zeroize();
        let public = PublicKey::from(&secret);
        Self { secret, public }
    }

    /// Create a key pair from an existing 32-byte private key.
    pub fn from_private_key(private_key: PrivateKey) -> Self {
        let secret = StaticSecret::from(private_key);
        let public = PublicKey::from(&secret);
        Self { secret, public }
    }

    /// Get the public key as 32 bytes.
    pub fn public_key(&self) -> PublicKeyBytes {
        self.public.to_bytes()
    }

    /// Get the private key as 32 bytes.
    ///
    /// The caller is responsible for zeroizing the returned bytes
    /// when no longer needed.
    pub fn private_key(&self) -> PrivateKey {
        self.secret.to_bytes()
    }

    /// Compute the shared secret via ECDH with the given peer public key.
    ///
    /// `DH(our_private, peer_public) -> shared_secret`
    pub fn diffie_hellman(&self, peer_public: &PublicKeyBytes) -> Result<SharedSecret> {
        let peer_pub = PublicKey::from(*peer_public);

        let shared = self.secret.diffie_hellman(&peer_pub);
        // Checking the result covers all low-order inputs, including their
        // non-canonical and high-bit aliases accepted by X25519 decoding.
        // Require both parties to contribute to this API's shared secret.
        if !shared.was_contributory() {
            return Err(CryptoError::InvalidInput(
                "peer public key produces a non-contributory shared secret".to_string(),
            ));
        }
        Ok(*shared.as_bytes())
    }

    /// Generate a random 32-byte private key.
    pub fn random_private_key() -> PrivateKey {
        let mut key = [0u8; 32];
        rand::thread_rng().fill_bytes(&mut key);
        // Clamp the key per RFC 7748
        key[0] &= 248;
        key[31] &= 127;
        key[31] |= 64;
        key
    }
}

impl std::fmt::Debug for DhKeyPair {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DhKeyPair")
            .field("public_key", &hex::encode(self.public_key()))
            .finish_non_exhaustive()
    }
}

impl Drop for DhKeyPair {
    fn drop(&mut self) {
        // StaticSecret handles zeroization internally,
        // but we also zeroize the public key bytes for completeness.
        let mut pk = self.public.to_bytes();
        pk.zeroize();
    }
}

/// Compute X25519 ECDH from raw private and public key bytes.
///
/// Convenience function for one-off DH computations.
pub fn diffie_hellman(
    our_private: &PrivateKey,
    peer_public: &PublicKeyBytes,
) -> Result<SharedSecret> {
    let keypair = DhKeyPair::from_private_key(*our_private);
    keypair.diffie_hellman(peer_public)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_key_generation() {
        let kp1 = DhKeyPair::generate();
        let kp2 = DhKeyPair::generate();

        // Two random key pairs should have different keys
        assert_ne!(kp1.public_key(), kp2.public_key());
        assert_ne!(kp1.private_key(), kp2.private_key());
    }

    #[test]
    fn test_ecdh_symmetric() {
        // DH(a_priv, b_pub) == DH(b_priv, a_pub)
        let alice = DhKeyPair::generate();
        let bob = DhKeyPair::generate();

        let shared_ab = alice.diffie_hellman(&bob.public_key()).unwrap();
        let shared_ba = bob.diffie_hellman(&alice.public_key()).unwrap();

        assert_eq!(shared_ab, shared_ba);
    }

    #[test]
    fn test_ecdh_deterministic() {
        // Same private keys always produce same shared secret
        let alice_key = DhKeyPair::random_private_key();
        let bob_key = DhKeyPair::random_private_key();

        let alice = DhKeyPair::from_private_key(alice_key);
        let bob = DhKeyPair::from_private_key(bob_key);

        let shared1 = alice.diffie_hellman(&bob.public_key()).unwrap();
        let shared2 = bob.diffie_hellman(&alice.public_key()).unwrap();

        assert_eq!(shared1, shared2);

        // Recreate from same keys and verify same result
        let alice2 = DhKeyPair::from_private_key(alice_key);
        let bob2 = DhKeyPair::from_private_key(bob_key);
        let shared3 = alice2.diffie_hellman(&bob2.public_key()).unwrap();
        assert_eq!(shared1, shared3);
    }

    #[test]
    fn test_from_private_key_deterministic() {
        let key = DhKeyPair::random_private_key();
        let kp1 = DhKeyPair::from_private_key(key);
        let kp2 = DhKeyPair::from_private_key(key);

        assert_eq!(kp1.public_key(), kp2.public_key());
        assert_eq!(kp1.private_key(), kp2.private_key());
    }

    #[test]
    fn test_zero_public_key_rejected() {
        let kp = DhKeyPair::generate();
        let zero_pub = [0u8; 32];
        assert!(kp.diffie_hellman(&zero_pub).is_err());
    }

    #[test]
    fn rejects_non_contributory_public_keys_and_aliases() {
        let mut one = [0u8; 32];
        one[0] = 1;
        let mut p_minus_one = [0xff; 32];
        p_minus_one[0] = 0xec;
        p_minus_one[31] = 0x7f;
        let mut p = p_minus_one;
        p[0] = 0xed;
        let mut p_plus_one = p_minus_one;
        p_plus_one[0] = 0xee;

        // X25519 also accepts encodings with the high bit set and reduces
        // non-canonical field elements. Check the shared output rather than
        // maintaining an incomplete input blacklist.
        for private in [[0x42; 32], [0x73; 32]] {
            let keypair = DhKeyPair::from_private_key(private);
            for public in [[0; 32], one, p_minus_one, p, p_plus_one] {
                for high_bit in [0, 0x80] {
                    let mut encoded = public;
                    encoded[31] |= high_bit;
                    assert!(keypair.diffie_hellman(&encoded).is_err());
                    assert!(diffie_hellman(&private, &encoded).is_err());
                }
            }
        }
    }

    #[test]
    fn contributory_public_key_aliases_remain_compatible() {
        let keypair = DhKeyPair::from_private_key([0x42; 32]);
        let mut basepoint = [0u8; 32];
        basepoint[0] = 9;
        let expected = keypair.diffie_hellman(&basepoint).unwrap();
        assert_ne!(expected, [0; 32]);

        let mut noncanonical = [0xff; 32];
        noncanonical[0] = 0xf6; // p + 9
        noncanonical[31] = 0x7f;
        for public in [basepoint, noncanonical] {
            for high_bit in [0, 0x80] {
                let mut encoded = public;
                encoded[31] |= high_bit;
                assert_eq!(keypair.diffie_hellman(&encoded).unwrap(), expected);
            }
        }
    }

    #[test]
    fn test_raw_diffie_hellman() {
        let alice = DhKeyPair::generate();
        let bob = DhKeyPair::generate();

        let shared1 = alice.diffie_hellman(&bob.public_key()).unwrap();
        let shared2 = diffie_hellman(&alice.private_key(), &bob.public_key()).unwrap();

        assert_eq!(shared1, shared2);
    }
}
