/// Offer-ingress deduplication and per-peer rate limiting.
///
/// A duplicate or rate-limited offer must not touch candidate state (no
/// candidate apply, no fresh-prediction transaction, no punch trigger): the
/// exact-duplicate fingerprint within the dedup window is the strongest
/// "nothing changed" signal, and the apply-rate window bounds how often a
/// churning peer (including an old client retransmitting every few seconds)
/// can drive candidate-plane work.  Handshake-carrying offers are still
/// answered: a crossing rekey must never be dropped by the rate limiter.
const OFFER_INGRESS_DEDUP_WINDOW: Duration = Duration::from_secs(2);
const OFFER_INGRESS_APPLY_WINDOW: Duration = Duration::from_secs(5);
const OFFER_INGRESS_MAX_APPLIES: u32 = 4;
// Initial HH offers/answers have their own bounded allowance: ordinary
// startup gathers must not spend the rendezvous admission before it arrives.
const OFFER_INGRESS_MAX_HARD_HARD_APPLIES: u32 = 2;

/// Per-peer offer-ingress record.
struct OfferIngressRecord {
    /// Payload fingerprint (candidates + sources + expiry).
    fingerprint: [u8; 32],
    /// Sender-identity fingerprint: two offers with an identical payload but
    /// a DIFFERENT sender public key are never duplicates (a key change is a
    /// new incarnation).
    sender_fingerprint: [u8; 32],
    /// Last seen time of any offer (dedup window).
    last_seen_at: Instant,
    /// Candidate-plane applies within the current apply window.
    apply_count: u32,
    hard_hard_apply_count: u32,
    apply_window_started_at: Instant,
    /// Whether the last offer was admitted (for diagnostics ordering).
    last_verdict: &'static str,
    /// Whether any offer was recorded before: the first offer of a payload is
    /// never a duplicate, even when its age would be zero.
    seen_once: bool,
}

/// Verdict for an incoming offer, decided BEFORE any candidate-plane state is
/// touched.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum OfferIngressVerdict {
    /// The offer may apply candidates and start a punch session.
    Apply,
    /// Byte-identical payload seen within the dedup window: no candidate
    /// apply, no fresh transaction, no punch (the running session already
    /// covers it).  The handshake part is still handled.
    Duplicate,
    /// The peer exceeded the per-window apply rate: candidate apply and
    /// punch are suppressed; the handshake part is still handled.
    RateLimited,
}

impl Daemon {
    /// Decide whether an offer may touch candidate-plane state.
    ///
    /// Runs before `fresh_prediction_transaction` and before the responder
    /// worker enqueue: repeated/old offers from a churning peer can no longer
    /// trigger candidate applies or fresh-prediction transactions.
    async fn offer_ingress_verdict(&self, offer: &PendingPeerOffer) -> OfferIngressVerdict {
        let now = Instant::now();
        let fingerprint = crate::peer::fresh_payload_hash(
            &offer.candidates,
            &offer.candidate_sources,
            offer.candidates_expires_at_ms,
        );
        let sender_fingerprint = offer
            .sender_public_key
            .as_deref()
            .map(|key| crate::peer::fresh_payload_hash(&[key.to_string()], &HashMap::new(), None))
            .unwrap_or([0u8; 32]);
        let coordinated = hard_hard_candidate_priority(offer, hard_hard_now_ms()).is_some()
            && matches!(
                fresh_prediction_from_sources(&offer.candidate_sources),
                FreshPredictionSources::Valid(_)
            );
        let mut ingress = self
            .offer_ingress
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let record = ingress
            .entry(offer.from_node_id.clone())
            .or_insert(OfferIngressRecord {
                fingerprint,
                sender_fingerprint,
                last_seen_at: now,
                apply_count: 0,
                hard_hard_apply_count: 0,
                apply_window_started_at: now,
                last_verdict: "apply",
                seen_once: false,
            });
        if record.seen_once
            && record.fingerprint == fingerprint
            && record.sender_fingerprint == sender_fingerprint
            && now.duration_since(record.last_seen_at) <= OFFER_INGRESS_DEDUP_WINDOW
        {
            record.last_seen_at = now;
            record.last_verdict = "duplicate";
            return OfferIngressVerdict::Duplicate;
        }
        if now.duration_since(record.apply_window_started_at) > OFFER_INGRESS_APPLY_WINDOW {
            record.apply_count = 0;
            record.hard_hard_apply_count = 0;
            record.apply_window_started_at = now;
        }
        let (count, limit) = if coordinated {
            (
                &mut record.hard_hard_apply_count,
                OFFER_INGRESS_MAX_HARD_HARD_APPLIES,
            )
        } else {
            (&mut record.apply_count, OFFER_INGRESS_MAX_APPLIES)
        };
        if *count >= limit {
            record.last_seen_at = now;
            record.last_verdict = "rate_limited";
            return OfferIngressVerdict::RateLimited;
        }
        *count = count.saturating_add(1);
        record.fingerprint = fingerprint;
        record.sender_fingerprint = sender_fingerprint;
        record.last_seen_at = now;
        record.seen_once = true;
        record.last_verdict = "apply";
        OfferIngressVerdict::Apply
    }

    /// Enforce configured peer-trust rules before dispatching roster events.
    /// Keeps canonical `PeerLeft` cleanup even for direct event injection.
    fn enforce_peer_trust_on_control_event(&self, event: ControlEvent) -> ControlEvent {
        match event {
            ControlEvent::PeerJoined(info) | ControlEvent::PeerUpdated(info)
                if !self.config.network.peer_identity_allowed(
                    &info.node_id,
                    &info.public_key,
                    &info.virtual_ip,
                ) =>
            {
                warn!(
                    reason_code = "peer_identity_untrusted",
                    "Peer roster event rejected by local policy"
                );
                ControlEvent::PeerLeft(info.node_id)
            }
            event => event,
        }
    }
}

fn control_event_kind(event: &control::ControlEvent) -> &'static str {
    match event {
        control::ControlEvent::DeliveredSignal { event, .. } => control_event_kind(event),
        control::ControlEvent::Registered { .. } => "registered",
        control::ControlEvent::PeerJoined(_) => "peer_joined",
        control::ControlEvent::PeerUpdated(_) => "peer_updated",
        control::ControlEvent::PeerLeft(_) => "peer_left",
        control::ControlEvent::PeerOffer { .. } => "peer_offer",
        control::ControlEvent::PeerAnswer { .. } => "peer_answer",
        control::ControlEvent::PeerReflexive { .. } => "peer_reflexive",
        control::ControlEvent::PeerRejected { .. } => "peer_rejected",
        control::ControlEvent::TunnelCreated { .. } => "tunnel_created",
        control::ControlEvent::ServerError { .. } => "server_error",
        control::ControlEvent::Disconnected => "disconnected",
        control::ControlEvent::ReauthRequired { .. } => "reauth_required",
        control::ControlEvent::ControlRecovered { .. } => "control_recovered",
        control::ControlEvent::ControlHealthy => "control_healthy",
    }
}

fn log_control_event_phase(kind: &'static str, phase: &'static str) {
    if kind == "control_healthy" {
        debug!(
            event = "control_event_phase",
            phase, kind, "control_event_phase phase={} kind={}", phase, kind
        );
    } else {
        info!(
            event = "control_event_phase",
            phase, kind, "control_event_phase phase={} kind={}", phase, kind
        );
    }
}
