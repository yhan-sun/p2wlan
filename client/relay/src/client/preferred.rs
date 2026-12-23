//! Bound the optional datagram preference within the caller's original selection.
//! A completed registration, never just a successful dial, selects a transport.

use super::{quic, ReadInput, ReadOptions, RelayClient, RelayClientConfig, RelayError, Result};
use std::time::Duration;
use tokio::time::{timeout, timeout_at, Instant};

pub(super) async fn connect(
    host: &str,
    port: u16,
    server_name: &str,
    node: &str,
    config: &RelayClientConfig,
    options: &ReadOptions,
    candidate_deadline: Option<Instant>,
) -> Result<Option<(RelayClient, ReadInput)>> {
    if !config.prefer_datagrams || config.relay_ticket.is_none() {
        return Ok(None);
    }
    let now = Instant::now();
    // Ticket acquisition and route inspection may have used most of the deadline.
    // Keep up to one dial window for TLS; in short windows split what is left.
    let udp_deadline = candidate_deadline.map(|deadline| {
        let remaining = deadline.saturating_duration_since(now);
        deadline - (remaining / 2).min(quic::CONNECT_BUDGET)
    });
    let mut dial_budget = config.connect_timeout.min(quic::CONNECT_BUDGET);
    if let Some(deadline) = udp_deadline {
        dial_budget = dial_budget.min(deadline.saturating_duration_since(now));
    }
    if dial_budget.is_zero() {
        return Ok(None);
    }
    let dial = quic::dial(host, port, server_name, config);
    let Ok(Ok(stream)) = timeout(dial_budget, dial).await else {
        return Ok(None);
    };
    let mut udp_config = config.clone();
    // Registration has its own limit. A slow but healthy QUIC registration can
    // still win after the dial budget, provided the original selection permits.
    udp_config.register_timeout = udp_config.register_timeout.min(Duration::from_secs(2));
    let register =
        RelayClient::finish_connect_with_read_options(stream, node, udp_config, options.clone());
    let result = match udp_deadline {
        Some(deadline) => match timeout_at(deadline, register).await {
            Ok(result) => result,
            Err(_) => return Ok(None),
        },
        None => register.await,
    };
    match result {
        Ok((mut client, rx)) => {
            client.udp = true;
            Ok(Some((client, rx)))
        }
        Err(RelayError::Timeout(_) | RelayError::Io(_) | RelayError::Closed(_)) => Ok(None),
        Err(error) => Err(error),
    }
}
