// Canonical physical facts. This is not final ACK or current-owner credit.
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock, Weak};
use std::time::Instant;

use super::CanonicalOverlayRequest;
use crate::peer::PeerManager;
use crate::relay::RelayFullSendFact;
use crate::request_carriage::{in_original_window, RequestBindingState};
use crate::transport::OriginalEncryptionSource;
use crate::udp::UdpFullSendFact;

mod input;
use input::OriginalPhysicalInput;

const ID_MAX: u64 = (1u64 << 61) - 1;
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u64)]
pub(crate) enum PhysicalPublicationState {
    Idle = 0,
    Open = 1,
    Publishing = 2,
    Recorded = 3,
    DefinitelyNotHanded = 4,
    CancelledOrUncertain = 5,
    MetadataFailed = 6,
    Exhausted = 7,
}
fn packed(id: u64, state: PhysicalPublicationState) -> u64 {
    (id << 3) | state as u64
}
fn state(word: u64) -> PhysicalPublicationState {
    match word & 7 {
        0 => PhysicalPublicationState::Idle,
        1 => PhysicalPublicationState::Open,
        2 => PhysicalPublicationState::Publishing,
        3 => PhysicalPublicationState::Recorded,
        4 => PhysicalPublicationState::DefinitelyNotHanded,
        5 => PhysicalPublicationState::CancelledOrUncertain,
        6 => PhysicalPublicationState::MetadataFailed,
        _ => PhysicalPublicationState::Exhausted,
    }
}

pub(crate) struct PhysicalSendPublication {
    phase: AtomicU64,
    record: OnceLock<PhysicalSendRecord>,
    recorded_observed_at: OnceLock<Instant>,
    #[cfg(test)]
    recorded_observation_hook: std::sync::Mutex<Option<Box<dyn FnOnce() + Send + 'static>>>,
}

/// Captured only from the original producer's proven non-delivery terminal.
/// A reopen changes the attempt word, so it cannot masquerade as this fence.
#[cfg(any(target_os = "linux", all(unix, test)))]
pub(crate) struct OriginalNonDeliveryFence {
    owner: usize,
    word: u64,
}

#[cfg(any(target_os = "linux", all(unix, test)))]
impl OriginalNonDeliveryFence {
    pub(crate) fn attempt_id(&self) -> u64 {
        self.word >> 3
    }
}
impl PhysicalSendPublication {
    #[cfg(any(target_os = "linux", all(unix, test)))]
    pub(crate) fn original_non_delivery_fence(&self) -> Option<OriginalNonDeliveryFence> {
        let word = self.phase.load(Ordering::Acquire);
        (state(word) == PhysicalPublicationState::DefinitelyNotHanded).then_some(
            OriginalNonDeliveryFence {
                owner: self as *const Self as usize,
                word,
            },
        )
    }
    #[cfg(any(target_os = "linux", all(unix, test)))]
    pub(crate) fn still_original_non_delivery(&self, original: &OriginalNonDeliveryFence) -> bool {
        original.owner == self as *const Self as usize
            && self.phase.load(Ordering::Acquire) == original.word
    }
    pub(crate) fn new() -> Self {
        Self {
            phase: AtomicU64::new(0),
            record: OnceLock::new(),
            recorded_observed_at: OnceLock::new(),
            #[cfg(test)]
            recorded_observation_hook: std::sync::Mutex::new(None),
        }
    }
    /// Original producer observation only. Fixture callbacks must use a fixed
    /// bounded wait; they cannot set the phase, record, or monotonic timestamp.
    #[cfg(test)]
    pub(crate) fn set_recorded_observation_hook_for_test(
        &self,
        hook: impl FnOnce() + Send + 'static,
    ) {
        *self.recorded_observation_hook.lock().unwrap() = Some(Box::new(hook));
    }
    #[allow(dead_code)] // Historical publication phase; not a current-owner business verdict.
    pub(crate) fn state(&self) -> PhysicalPublicationState {
        let phase = state(self.phase.load(Ordering::Acquire));
        if phase == PhysicalPublicationState::Recorded && self.recorded_observed_at.get().is_none()
        {
            PhysicalPublicationState::Publishing
        } else {
            phase
        }
    }
    #[allow(dead_code)] // Acquire historical evidence; final owner separately qualifies current guards.
    pub(crate) fn record(&self) -> Option<&PhysicalSendRecord> {
        let word = self.phase.load(Ordering::Acquire);
        if state(word) != PhysicalPublicationState::Recorded
            || self.recorded_observed_at.get().is_none()
        {
            return None;
        }
        self.record
            .get()
            .filter(|record| record.attempt_id == word >> 3)
    }

    /// A conservative upper bound observed after Recorded was published.
    /// An original read before this observation cannot inherit a later Full.
    pub(crate) fn recorded_observed_at(&self) -> Option<Instant> {
        (self.state() == PhysicalPublicationState::Recorded)
            .then(|| self.recorded_observed_at.get().copied())
            .flatten()
    }
    fn open(&self) -> Result<u64, PublicationFailure> {
        let old = self.phase.load(Ordering::Acquire);
        if !matches!(
            state(old),
            PhysicalPublicationState::Idle | PhysicalPublicationState::DefinitelyNotHanded
        ) {
            return Err(PublicationFailure::Occupied);
        }
        let previous = old >> 3;
        if previous == ID_MAX {
            let _ = self.phase.compare_exchange(
                old,
                packed(previous, PhysicalPublicationState::Exhausted),
                Ordering::AcqRel,
                Ordering::Acquire,
            );
            return Err(PublicationFailure::Exhausted);
        }
        let id = previous + 1;
        self.phase
            .compare_exchange(
                old,
                packed(id, PhysicalPublicationState::Open),
                Ordering::AcqRel,
                Ordering::Acquire,
            )
            .map(|_| id)
            .map_err(|_| PublicationFailure::Contended)
    }
    #[cfg(test)]
    pub(crate) fn original_reopen_is_occupied_for_test(&self) -> bool {
        // Calls the original owner/CAS, without a source or phase factory.
        matches!(self.open(), Err(PublicationFailure::Occupied))
    }
    fn terminal(&self, id: u64, terminal: PhysicalPublicationState) -> bool {
        self.phase
            .compare_exchange(
                packed(id, PhysicalPublicationState::Open),
                packed(id, terminal),
                Ordering::AcqRel,
                Ordering::Acquire,
            )
            .is_ok()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PublicationFailure {
    Retired,
    Occupied,
    Contended,
    Exhausted,
    MetadataFailed,
}
#[allow(dead_code)] // Compatibility intrinsic result; final guards are separate.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PhysicalInputQualification {
    PendingInjection,
    AcceptedInput,
    Expired,
    OriginalMismatch,
    Retired,
    UnknownOriginalAuthorization,
    UnknownUdpPublication,
    UnknownRelayPublication,
}

// Prepared under the original encryption epoch, before any Open/Publishing CAS.
// Visibility trusts crate call sites; it is not an adversarial crate boundary.
pub(crate) struct PreparedPhysicalPublication {
    full_observation: Option<crate::os_request_capture::OriginalFullObservation>,
    request: OriginalPhysicalInput,
    pub(super) peer_owner: Weak<PeerManager>,
    pub(super) binding: RequestBindingState,
    pub(super) encryption: OriginalEncryptionSource,
    pub(super) encryption_generation: u64,
    room_authorization: Option<crate::rooms::RoomSendPermit>,
    wire: (usize, Option<u64>, u64),
}
impl PreparedPhysicalPublication {
    pub(crate) fn capture_encryption_epoch(
        binding: &crate::request_carriage::RequestBinding,
        source: &OriginalEncryptionSource,
        peers: &PeerManager,
        transport: &crate::transport::WireGuardTransport,
        actual_generation: u64,
        packet: &crate::transport::EncryptedPeerPacket,
    ) -> Result<Option<Self>, PublicationFailure> {
        let mut rejected =
            crate::os_request_capture::FullRetentionLossReason::EncryptionCaptureFailed;
        let prepared = Self::capture_original(
            binding,
            source,
            peers,
            transport,
            actual_generation,
            packet,
            &mut rejected,
        );
        if !matches!(&prepared, Ok(Some(_))) {
            if let Some(read) = binding.token().kernel() {
                read.original_full_retention_lost(rejected);
            }
        }
        prepared
    }

    fn capture_original(
        binding: &crate::request_carriage::RequestBinding,
        source: &OriginalEncryptionSource,
        peers: &PeerManager,
        transport: &crate::transport::WireGuardTransport,
        actual_generation: u64,
        packet: &crate::transport::EncryptedPeerPacket,
        rejected: &mut crate::os_request_capture::FullRetentionLossReason,
    ) -> Result<Option<Self>, PublicationFailure> {
        use crate::os_request_capture::FullRetentionLossReason as Reason;
        let Some((request, peer_owner)) = OriginalPhysicalInput::capture(
            binding,
            peers,
            source.encrypted_at(),
            source.peer_id(),
            rejected,
        ) else {
            return Ok(None);
        };
        // The original caller already owns epoch. Match immutable first-read
        // identity to the actual crypto source here; never try to acquire that
        // same epoch again through a route-time current-identity observer.
        if let Some(read) = binding.token().kernel() {
            if !read.original_peer_matches_encryption(&peer_owner, actual_generation, source) {
                *rejected = Reason::PeerEncryptionMismatch;
                return Ok(None);
            }
            if !read.original_response_matches_encryption(source) {
                *rejected = Reason::ResponseEncryptionMismatch;
                return Ok(None);
            }
            // Route-time retention may defer only an epoch-preparation lock
            // contention. The actual held encryption epoch must still prove
            // the same current owner/generation/lifecycle, online/not-Closed
            // connection and virtual_ip target, and active membership before
            // any Full observation is armed or retained. Contended
            // connections/membership or any state drift rejects here.
            if let Some(reason) = read.original_peer_current_rejection(peers, source.encrypted_at())
            {
                *rejected = reason;
                return Ok(None);
            }
            if !read.original_room_matches_permit(packet.room_authorization.as_ref()) {
                *rejected = Reason::RoomPermitMismatch;
                return Ok(None);
            }
        }
        if !source.belongs_to(transport) {
            *rejected = Reason::CipherOwnerMismatch;
            return Ok(None);
        }
        // Copy may fail before Open. It cannot leave an orphan attempt.
        let encryption = source.try_copy_for_publication().map_err(|_| {
            *rejected = Reason::EncryptionCopyFailed;
            PublicationFailure::MetadataFailed
        })?;
        Ok(Some(Self {
            full_observation: binding
                .token()
                .kernel()
                .map(|read| read.original_full_observation()),
            request,
            peer_owner,
            binding: binding.state(),
            encryption,
            encryption_generation: actual_generation,
            room_authorization: packet.room_authorization.clone(),
            wire: (
                packet.wire_bytes.len(),
                crate::transport::wire_counter(&packet.wire_bytes),
                crate::transport::wire_fingerprint(&packet.wire_bytes),
            ),
        }))
    }
    pub(crate) fn open(mut self) -> Result<PhysicalRequestPublisher, PublicationFailure> {
        if let Some(observation) = &mut self.full_observation {
            observation.arm();
        }
        let request = self.request.upgrade().ok_or(PublicationFailure::Retired)?;
        let id = match request.publication().open() {
            Ok(id) => id,
            Err(reason) => {
                // The same read's existing winning producer still owns its
                // observation. A losing open must not cancel that producer.
                if matches!(
                    request.publication().state(),
                    PhysicalPublicationState::Open
                        | PhysicalPublicationState::Publishing
                        | PhysicalPublicationState::Recorded
                ) {
                    if let Some(observation) = &mut self.full_observation {
                        observation.complete();
                    }
                }
                return Err(reason);
            }
        };
        drop(request);
        Ok(PhysicalRequestPublisher {
            id,
            prepared: Some(self),
        })
    }
}

// The UDP variant is a fixed-size immutable fact. Keep it inline so sealing
// the original publication does not add a separate heap allocation.
#[allow(clippy::large_enum_variant)]
enum PhysicalTransportFact {
    Udp(UdpFullSendFact),
    Relay(Arc<RelayFullSendFact>),
}
impl PhysicalTransportFact {
    fn matches_wire(&self, wire: (usize, Option<u64>, u64), peer: &str) -> bool {
        match self {
            Self::Udp(fact) => fact.matches_wire(wire),
            Self::Relay(fact) => fact.matches_wire(wire, peer),
        }
    }
    fn source_is_live(&self) -> bool {
        match self {
            Self::Udp(fact) => fact.source_is_live(),
            Self::Relay(fact) => fact.source_is_live(),
        }
    }
}

pub(crate) struct PhysicalSendRecord {
    request: OriginalPhysicalInput,
    attempt_id: u64,
    peer_owner: Weak<PeerManager>,
    binding: RequestBindingState,
    encryption: OriginalEncryptionSource,
    encryption_generation: u64,
    room_authorization: Option<crate::rooms::RoomSendPermit>,
    transport: PhysicalTransportFact,
}
#[allow(dead_code)] // Read-only intrinsic evidence; current-owner guards are separate.
impl PhysicalSendRecord {
    pub(crate) fn matches_original_kernel_read(
        &self,
        read: &crate::os_request_capture::KernelReadBinding,
    ) -> bool {
        self.request.matches_kernel(read)
            && self.binding == RequestBindingState::RoutedExact
            && read.original_peer_owner_ptr_matches(&self.peer_owner)
            && read.original_peer_matches_encryption(
                &self.peer_owner,
                self.encryption_generation,
                &self.encryption,
            )
            && read.original_response_matches_encryption(&self.encryption)
            && read.original_room_matches_permit(self.room_authorization.as_ref())
            && read.peer_id() == self.encryption.peer_id()
            && read.read_at() <= self.encryption.encrypted_at()
            && self.encryption.authorized_peer_lifecycle().is_some()
            && self
                .full_completed_at()
                .is_some_and(|completed| self.encryption.encrypted_at() <= completed)
    }

    pub(crate) fn full_completed_at(&self) -> Option<Instant> {
        match &self.transport {
            PhysicalTransportFact::Udp(fact) => (self.encryption.encrypted_at()
                <= fact.syscall_started()
                && fact.syscall_started() <= fact.syscall_completed())
            .then_some(fact.syscall_completed()),
            PhysicalTransportFact::Relay(fact) => fact.original().and_then(|write| {
                (self.encryption.encrypted_at() <= write.write_started_at()
                    && write.write_started_at() <= write.completed_at())
                .then_some(write.completed_at())
            }),
        }
    }

    pub(crate) fn attempt_id(&self) -> u64 {
        self.attempt_id
    }
    pub(crate) fn encryption(&self) -> &OriginalEncryptionSource {
        &self.encryption
    }
    pub(crate) fn encryption_generation(&self) -> u64 {
        self.encryption_generation
    }
    pub(crate) fn room_authorization(&self) -> Option<&crate::rooms::RoomSendPermit> {
        self.room_authorization.as_ref()
    }
    pub(crate) fn udp(&self) -> Option<&UdpFullSendFact> {
        match &self.transport {
            PhysicalTransportFact::Udp(fact) => Some(fact),
            PhysicalTransportFact::Relay(_) => None,
        }
    }
    pub(crate) fn relay(&self) -> Option<&RelayFullSendFact> {
        match &self.transport {
            PhysicalTransportFact::Relay(fact) => Some(fact),
            PhysicalTransportFact::Udp(_) => None,
        }
    }
    pub(crate) fn qualify(
        &self,
        request: &CanonicalOverlayRequest,
        now: Instant,
    ) -> PhysicalInputQualification {
        if !self.request.matches_canonical(request) {
            return PhysicalInputQualification::OriginalMismatch;
        }
        if self.peer_owner.upgrade().is_none()
            || !self.encryption.owner_is_live()
            || !self.transport.source_is_live()
        {
            return PhysicalInputQualification::Retired;
        }
        if !in_original_window(request.sent_at, now) {
            return PhysicalInputQualification::Expired;
        }
        if self.binding != RequestBindingState::RoutedExact
            || request.generation != self.encryption_generation
            || request.peer_id != self.encryption.peer_id()
            || !in_original_window(request.sent_at, self.encryption.encrypted_at())
        {
            return PhysicalInputQualification::OriginalMismatch;
        }
        if !request.injection_accepted() {
            return PhysicalInputQualification::PendingInjection;
        }
        if self.encryption.authorized_peer_lifecycle().is_none()
            || request.expected_target_lifecycle().is_none()
        {
            return PhysicalInputQualification::UnknownOriginalAuthorization;
        }
        if request.expected_target_lifecycle() != self.encryption.authorized_peer_lifecycle() {
            return PhysicalInputQualification::OriginalMismatch;
        }
        match &self.transport {
            PhysicalTransportFact::Relay(_) => PhysicalInputQualification::UnknownRelayPublication,
            PhysicalTransportFact::Udp(fact) => {
                if fact.publication_owner().is_none_or(|owner| owner == 0) {
                    PhysicalInputQualification::UnknownUdpPublication
                } else {
                    PhysicalInputQualification::AcceptedInput
                }
            }
        }
    }

    /// Intrinsic original-input checks only. The final owner must additionally
    /// freeze current lifecycle, session and transport publications.
    pub(crate) fn matches_original_input(
        &self,
        request: &CanonicalOverlayRequest,
        now: Instant,
    ) -> bool {
        self.request.matches_canonical(request)
            && self.peer_owner.ptr_eq(&request.target.owner)
            && self.binding == RequestBindingState::RoutedExact
            && request.injection_accepted()
            && request.generation == self.encryption_generation
            && request.peer_id == self.encryption.peer_id()
            && request.expected_target_lifecycle().is_some()
            && request.expected_target_lifecycle() == self.encryption.authorized_peer_lifecycle()
            && in_original_window(request.sent_at, now)
            && in_original_window(request.sent_at, self.encryption.encrypted_at())
            && match &self.transport {
                PhysicalTransportFact::Udp(fact) => {
                    self.encryption.encrypted_at() <= fact.syscall_started()
                        && fact.syscall_started() <= fact.syscall_completed()
                        && in_original_window(request.sent_at, fact.syscall_completed())
                }
                PhysicalTransportFact::Relay(fact) => fact.original().is_some_and(|write| {
                    self.encryption.encrypted_at() <= write.write_started_at()
                        && write.write_started_at() <= write.completed_at()
                        && in_original_window(request.sent_at, write.completed_at())
                }),
            }
    }
}

// Sole attempt producer. Drop only cancels matching Open; it cannot overwrite a
// winning captured success or a distinct external terminal. No strong keeper.
pub(crate) struct PhysicalRequestPublisher {
    id: u64,
    prepared: Option<PreparedPhysicalPublication>,
}
impl PhysicalRequestPublisher {
    pub(crate) fn publish(&mut self, udp: UdpFullSendFact) -> Result<(), PublicationFailure> {
        self.publish_transport(PhysicalTransportFact::Udp(udp))
    }
    pub(crate) fn publish_relay(
        &mut self,
        relay: Arc<RelayFullSendFact>,
    ) -> Result<(), PublicationFailure> {
        self.publish_transport(PhysicalTransportFact::Relay(relay))
    }
    fn publish_transport(
        &mut self,
        transport: PhysicalTransportFact,
    ) -> Result<(), PublicationFailure> {
        let Some(prepared) = self.prepared.take() else {
            return Err(PublicationFailure::Occupied);
        };
        let request = prepared
            .request
            .upgrade()
            .ok_or(PublicationFailure::Retired)?;
        let publication = request.publication();
        if !transport.matches_wire(prepared.wire, prepared.encryption.peer_id()) {
            publication.terminal(self.id, PhysicalPublicationState::MetadataFailed);
            return Err(PublicationFailure::MetadataFailed);
        }
        let record = PhysicalSendRecord {
            request: prepared.request,
            attempt_id: self.id,
            peer_owner: prepared.peer_owner,
            binding: prepared.binding,
            encryption: prepared.encryption,
            encryption_generation: prepared.encryption_generation,
            room_authorization: prepared.room_authorization,
            transport,
        };
        publication
            .phase
            .compare_exchange(
                packed(self.id, PhysicalPublicationState::Open),
                packed(self.id, PhysicalPublicationState::Publishing),
                Ordering::AcqRel,
                Ordering::Acquire,
            )
            .map_err(|_| PublicationFailure::Contended)?;
        if publication.record.set(record).is_err() {
            publication.phase.store(
                packed(self.id, PhysicalPublicationState::MetadataFailed),
                Ordering::Release,
            );
            return Err(PublicationFailure::MetadataFailed);
        }
        publication.phase.store(
            packed(self.id, PhysicalPublicationState::Recorded),
            Ordering::Release,
        );
        // Native handoff guards ended and PhysicalAttempt released emit. Relay's
        // bounded future may retain policy snapshots; no current owner is leased.
        #[cfg(test)]
        {
            let hook = publication.recorded_observation_hook.lock().unwrap().take();
            if let Some(hook) = hook {
                hook();
            }
        }
        request.before_recorded();
        let _ = publication.recorded_observed_at.set(Instant::now());
        // Log only after the original observation exists. Logging must not
        // move that boundary or manufacture a fact for an earlier ACK read.
        request.recorded(self.id);
        if let Some(mut observation) = prepared.full_observation {
            observation.complete();
        }
        Ok(())
    }
    pub(crate) fn fail_metadata(&mut self) {
        if let Some(prepared) = self.prepared.take() {
            if let Some(request) = prepared.request.upgrade() {
                request
                    .publication()
                    .terminal(self.id, PhysicalPublicationState::MetadataFailed);
            }
        }
    }
    pub(crate) fn finish(&mut self, definitely_not_handed: bool) {
        if let Some(prepared) = self.prepared.take() {
            if let Some(request) = prepared.request.upgrade() {
                let terminal = request.publication().terminal(
                    self.id,
                    if definitely_not_handed {
                        PhysicalPublicationState::DefinitelyNotHanded
                    } else {
                        PhysicalPublicationState::CancelledOrUncertain
                    },
                );
                if definitely_not_handed && terminal {
                    if let Some(mut observation) = prepared.full_observation {
                        observation.complete();
                    }
                }
            }
        }
    }
}
impl Drop for PhysicalRequestPublisher {
    fn drop(&mut self) {
        self.finish(false);
    }
}

#[cfg(test)]
#[path = "send_publication/tests.rs"]
mod tests;

#[cfg(test)]
#[path = "send_publication/relay_tests.rs"]
mod relay_tests;
