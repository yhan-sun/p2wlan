enum RelayAttemptError {
    Relay(p2pnet_relay::RelayError),
    Daemon(DaemonError),
}

impl RelayAttemptError {
    fn error_code(&self) -> String {
        match self {
            RelayAttemptError::Relay(error) => error
                .error_code()
                .map(|code| code.to_snake_case().to_string())
                .unwrap_or_else(|| error.to_snake_case().to_string()),
            RelayAttemptError::Daemon(error) => match error {
                DaemonError::Auth(_) => "permanent_auth".to_string(),
                DaemonError::ControlPlane(message) if message.contains("permanent auth") => {
                    "permanent_auth".to_string()
                }
                DaemonError::ControlPlane(_) => "ticket_fetch_failed".to_string(),
                _ => "connect_failed".to_string(),
            },
        }
    }
}

impl fmt::Display for RelayAttemptError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            RelayAttemptError::Relay(error) => write!(f, "{error}"),
            RelayAttemptError::Daemon(error) => write!(f, "{error}"),
        }
    }
}

/// Stable relay error-code labels that mean the relay rejected the presented
/// credential permanently (until local configuration/credentials change).
/// These must not be reported as an unreachable relay or retried at the
/// unreachable retry cadence; the detailed server error remains in the
/// candidate's `error` text and `error_code` for diagnostics.
pub(crate) fn is_permanent_relay_auth_error_code(code: &str) -> bool {
    matches!(
        code,
        "permanent_auth"
            | "auth_required"
            | "invalid_ticket"
            | "audience_mismatch"
            | "identity_mismatch"
            | "network_mismatch"
            | "unknown_ticket_key"
    )
}

/// Relay ticket rejections that a fresh Control-issued ticket can resolve.
/// The selection path drops the cached credential so the next attempt fetches
/// a fresh one instead of retrying the same rejected ticket at a 30s cadence.
pub(crate) fn is_refreshable_relay_ticket_error_code(code: &str) -> bool {
    matches!(code, "ticket_expired" | "ticket_not_yet_valid")
}

/// Relay authentication rejections, including the temporary rate-limit code.
/// Used only to classify user-visible failure text; permanent-auth retry
/// pacing is governed by [`is_permanent_relay_auth_error_code`].
pub(crate) fn is_relay_auth_rejection_error_code(code: &str) -> bool {
    is_permanent_relay_auth_error_code(code)
        || code == "auth_rate_limited"
        || is_refreshable_relay_ticket_error_code(code)
}

fn parse_candidate(
    index: usize,
    spec: &RelayCandidateConfig,
    preferred_regions: &[String],
) -> std::result::Result<RelayCandidate, String> {
    let raw_endpoint = spec.endpoint.trim();
    if raw_endpoint.is_empty() {
        return Err("empty relay candidate".to_string());
    }

    let (region, endpoint) = if spec.region.trim().is_empty() {
        match raw_endpoint.split_once('@') {
            Some((region, endpoint)) if !region.trim().is_empty() => {
                (region.trim().to_string(), endpoint.trim())
            }
            Some(_) => {
                return Err(format!(
                    "relay candidate '{}' has an empty region",
                    spec.endpoint
                ))
            }
            None => ("default".to_string(), raw_endpoint),
        }
    } else {
        (spec.region.trim().to_string(), raw_endpoint)
    };

    // Endpoints now support tls://host:port, tcp://host:port, or bare host:port.
    // Validation is done by the relay client's endpoint parser.
    if endpoint.is_empty() {
        return Err(format!(
            "relay candidate '{}' has an empty endpoint",
            spec.endpoint
        ));
    }

    let audience = spec
        .audience
        .as_ref()
        .map(|audience| audience.trim().to_string())
        .filter(|audience| !audience.is_empty());

    let preference_rank = preferred_regions
        .iter()
        .position(|preferred| preferred.eq_ignore_ascii_case(&region))
        .unwrap_or(preferred_regions.len());

    Ok(RelayCandidate {
        index,
        region,
        audience,
        endpoint: endpoint.to_string(),
        preference_rank,
    })
}
