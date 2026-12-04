//! Transport session: encrypt and decrypt IP packets after handshake.
//!
//! Uses ChaCha20-Poly1305 AEAD with counter-based nonces.
//! Implements replay protection via a sliding window.

use std::time::{Duration, Instant};
use zeroize::Zeroizing;

use p2pnet_crypto::{
    Hash, REJECT_AFTER_MESSAGES, REJECT_AFTER_TIME, REKEY_AFTER_MESSAGES, REKEY_AFTER_TIME,
    TAG_SIZE,
};

use crate::error::{Result, WireGuardError};
use crate::handshake::TransportKeyPair;
use crate::types::MessageTransport;

mod aead;
mod padding;
mod prepared;
pub use aead::{TransportAead, WireGuardChaCha20Poly1305};
pub use prepared::PreparedTransportBuffer;

/// Sliding window size for replay protection (RFC 6479 / standard WireGuard 2048-packet window).
const REPLAY_WINDOW_SIZE: u64 = 2048;
/// Ring buffer words: `REPLAY_WINDOW_SIZE / 64 + 1` guard word prevents modulo aliasing at the edge.
const REPLAY_WINDOW_WORDS: usize = (REPLAY_WINDOW_SIZE as usize / 64) + 1;

/// An established transport session for a single peer.
///
/// Handles encryption and decryption of IP packets using the
/// transport keys derived from the Noise IK handshake.
pub struct TransportSession<A = WireGuardChaCha20Poly1305> {
    aead: A,
    /// Key for sending data.
    send_key: Zeroizing<Hash>,
    /// Key for receiving data.
    recv_key: Zeroizing<Hash>,
    /// Our session index (used in the receiver_index field of outgoing messages).
    our_index: u32,
    /// Peer's session index (used to identify incoming messages).
    peer_index: u32,
    /// Current send counter (incremented per packet).
    send_counter: u64,
    /// Highest received counter (for replay protection).
    recv_highest: u64,
    /// Bitmap for the replay window (tracks which counters have been seen).
    replay_bitmap: [u64; REPLAY_WINDOW_WORDS],
    /// Whether we've received at least one packet.
    replay_initialized: bool,
    /// When this session was created (for time-based rekey / reject).
    created_at: Instant,
    /// Optional overrides used by tests to exercise rekey without waiting 2 minutes.
    rekey_after_messages: u64,
    rekey_after_time: Duration,
    reject_after_messages: u64,
    reject_after_time: Duration,
}

impl TransportSession {
    /// Create a new WireGuard transport session using the built-in AEAD.
    pub fn new(keys: TransportKeyPair) -> Self {
        Self::with_aead(keys, WireGuardChaCha20Poly1305)
    }
}

impl<A: TransportAead> TransportSession<A> {
    /// Create a session with a WireGuard-compatible AEAD implementation.
    /// Handshake, wire format, counter lifetime and replay checks are unchanged.
    pub fn with_aead(keys: TransportKeyPair, aead: A) -> Self {
        Self {
            aead,
            send_key: Zeroizing::new(keys.send_key),
            recv_key: Zeroizing::new(keys.recv_key),
            our_index: keys.our_index,
            peer_index: keys.peer_index,
            send_counter: 0,
            recv_highest: 0,
            replay_bitmap: [0u64; REPLAY_WINDOW_WORDS],
            replay_initialized: false,
            created_at: Instant::now(),
            rekey_after_messages: REKEY_AFTER_MESSAGES,
            rekey_after_time: Duration::from_secs(REKEY_AFTER_TIME),
            reject_after_messages: REJECT_AFTER_MESSAGES,
            reject_after_time: Duration::from_secs(REJECT_AFTER_TIME),
        }
    }

    /// Override rekey/reject thresholds (tests and controlled environments).
    pub fn with_thresholds(
        mut self,
        rekey_after_messages: u64,
        rekey_after_time: Duration,
        reject_after_messages: u64,
        reject_after_time: Duration,
    ) -> Self {
        self.rekey_after_messages = rekey_after_messages;
        self.rekey_after_time = rekey_after_time;
        self.reject_after_messages = reject_after_messages;
        self.reject_after_time = reject_after_time;
        self
    }

    /// Age of this session.
    pub fn age(&self) -> Duration {
        self.created_at.elapsed()
    }

    /// Instant when this session was created.
    pub fn created_at(&self) -> Instant {
        self.created_at
    }

    /// Get our session index.
    pub fn our_index(&self) -> u32 {
        self.our_index
    }

    /// Get the peer's session index.
    pub fn peer_index(&self) -> u32 {
        self.peer_index
    }

    /// Get the current send counter.
    pub fn send_counter(&self) -> u64 {
        self.send_counter
    }

    /// Encrypt an IP packet into a WireGuard transport message.
    ///
    /// # Arguments
    ///
    /// * `packet` - The raw IP packet to encrypt
    ///
    /// # Returns
    ///
    /// A WireGuard transport data message (Type 4).
    pub fn encrypt(&mut self, packet: &[u8]) -> Result<MessageTransport> {
        let (encrypted_payload, counter) = self.encrypt_payload(|aead, key, counter| {
            let mut payload = Vec::with_capacity(packet.len().saturating_add(TAG_SIZE));
            payload.extend_from_slice(packet);
            let tag = aead.seal(key, counter, &mut payload)?;
            payload.extend_from_slice(&tag);
            Ok(payload)
        })?;
        Ok(MessageTransport {
            receiver_index: self.peer_index,
            counter,
            encrypted_payload,
        })
    }

    // Both representations allocate their nonce only at this actual session.
    // Expiry and overflow precede crypto; only successful crypto advances it.
    fn encrypt_payload<T>(
        &mut self,
        encrypt: impl FnOnce(&A, &Hash, u64) -> Result<T>,
    ) -> Result<(T, u64)> {
        if self.is_expired() {
            return Err(WireGuardError::InvalidPacket(
                "session expired; rekey required".into(),
            ));
        }
        if self.send_counter == u64::MAX {
            return Err(WireGuardError::NonceOverflow);
        }

        let counter = self.send_counter;

        let encrypted = encrypt(&self.aead, &self.send_key, counter)?;
        self.send_counter += 1;
        Ok((encrypted, counter))
    }

    /// Encrypt a packet and serialize to wire format in one call.
    pub fn encrypt_to_bytes(&mut self, packet: &[u8]) -> Result<Vec<u8>> {
        self.encrypt_into_prepared(packet, PreparedTransportBuffer::new(packet.len())?)
    }

    /// Decrypt a WireGuard transport message into an IP packet.
    ///
    /// # Arguments
    ///
    /// * `msg` - The received transport data message
    ///
    /// # Returns
    ///
    /// The decrypted IP packet, or an error if decryption fails or replay is detected.
    pub fn decrypt(&mut self, msg: &MessageTransport) -> Result<Vec<u8>> {
        self.authorize_receive(msg.receiver_index, msg.counter)?;
        let (ciphertext, tag) = msg
            .encrypted_payload
            .split_last_chunk::<TAG_SIZE>()
            .ok_or(WireGuardError::DecryptionFailed)?;
        let mut plaintext = ciphertext.to_vec();
        self.aead
            .open(&self.recv_key, msg.counter, &mut plaintext, tag)
            .map_err(|_| WireGuardError::DecryptionFailed)?;
        self.update_replay(msg.counter);
        // Interpret lengths only after authentication. Non-IP control data,
        // keepalives and nonzero/malformed trailers retain their exact bytes.
        padding::strip_ip_padding(&mut plaintext);
        Ok(plaintext)
    }

    fn authorize_receive(&self, receiver_index: u32, counter: u64) -> Result<()> {
        if self.is_expired() {
            return Err(WireGuardError::InvalidPacket(
                "session expired; rekey required".into(),
            ));
        }
        // Verify the message is addressed to us
        if receiver_index != self.our_index {
            return Err(WireGuardError::InvalidPacket(format!(
                "receiver_index mismatch: got {}, expected {}",
                receiver_index, self.our_index
            )));
        }

        // Replay protection
        if !self.check_replay(counter) {
            return Err(WireGuardError::ReplayDetected(counter));
        }
        Ok(())
    }

    /// Decrypt from raw wire-format bytes.
    pub fn decrypt_from_bytes(&mut self, data: &[u8]) -> Result<Vec<u8>> {
        let (index, counter, tag) = prepared::frame_header(data)?;
        self.authorize_receive(index, counter)?;
        let mut plaintext = data[16..data.len() - tag.len()].to_vec();
        self.aead
            .open(&self.recv_key, counter, &mut plaintext, &tag)
            .map_err(|_| WireGuardError::DecryptionFailed)?;
        self.update_replay(counter);
        padding::strip_ip_padding(&mut plaintext);
        Ok(plaintext)
    }

    /// Check if a counter is within the replay window (not a replay).
    ///
    /// Uses a sliding window of `REPLAY_WINDOW_SIZE` packets.
    fn check_replay(&self, counter: u64) -> bool {
        // First packet is always accepted
        if !self.replay_initialized {
            return true;
        }

        // Counter is above the highest seen -> valid (new)
        if counter > self.recv_highest {
            return true;
        }

        // Counter is below the window -> replay
        if counter + REPLAY_WINDOW_SIZE <= self.recv_highest {
            return false;
        }

        // Counter is within the window -> check word bit in RFC 6479 ring buffer
        let word_idx = ((counter >> 6) as usize) % REPLAY_WINDOW_WORDS;
        let bit = 1u64 << (counter & 63);
        (self.replay_bitmap[word_idx] & bit) == 0
    }

    /// Update the replay window after receiving a valid packet.
    fn update_replay(&mut self, counter: u64) {
        if !self.replay_initialized {
            self.replay_initialized = true;
            self.recv_highest = counter;
            self.replay_bitmap.fill(0);
            let word_idx = ((counter >> 6) as usize) % REPLAY_WINDOW_WORDS;
            self.replay_bitmap[word_idx] = 1u64 << (counter & 63);
            return;
        }

        if counter > self.recv_highest {
            let old_index = self.recv_highest >> 6;
            let new_index = counter >> 6;
            let word_diff = new_index - old_index;
            if word_diff >= REPLAY_WINDOW_WORDS as u64 {
                self.replay_bitmap.fill(0);
            } else {
                for step in 1..=word_diff {
                    let word_idx = ((old_index + step) as usize) % REPLAY_WINDOW_WORDS;
                    self.replay_bitmap[word_idx] = 0;
                }
            }
            let new_word_idx = (new_index as usize) % REPLAY_WINDOW_WORDS;
            self.replay_bitmap[new_word_idx] |= 1u64 << (counter & 63);
            self.recv_highest = counter;
        } else {
            let word_idx = ((counter >> 6) as usize) % REPLAY_WINDOW_WORDS;
            self.replay_bitmap[word_idx] |= 1u64 << (counter & 63);
        }
    }

    /// Check if rekeying is needed (message counter or time threshold).
    pub fn needs_rekey(&self) -> bool {
        self.send_counter >= self.rekey_after_messages || self.age() >= self.rekey_after_time
    }

    /// Check if the session has exceeded its hard lifetime and must be rejected.
    pub fn is_expired(&self) -> bool {
        self.send_counter >= self.reject_after_messages || self.age() >= self.reject_after_time
    }

    /// Remaining time before the time-based hard reject threshold.
    ///
    /// Message-count rejection is represented by zero once reached; before
    /// that point the time limit is the useful deadline for scheduling rekey
    /// retries.
    pub fn expires_in(&self) -> Duration {
        if self.send_counter >= self.reject_after_messages {
            Duration::ZERO
        } else {
            self.reject_after_time.saturating_sub(self.age())
        }
    }
}

impl<A: TransportAead> std::fmt::Debug for TransportSession<A> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TransportSession")
            .field("our_index", &self.our_index)
            .field("peer_index", &self.peer_index)
            .field("send_counter", &self.send_counter)
            .field("recv_highest", &self.recv_highest)
            .field("age_secs", &self.age().as_secs())
            .field("needs_rekey", &self.needs_rekey())
            .field("is_expired", &self.is_expired())
            .finish_non_exhaustive()
    }
}

#[cfg(test)]
include!("session/tests.rs");

#[cfg(test)]
mod prepared_tests;

#[cfg(test)]
mod padding_tests;
