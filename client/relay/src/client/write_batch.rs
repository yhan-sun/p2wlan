use super::*;

pub(super) const MAX_COALESCED_WRITE_COMMANDS: usize = 16;
pub(super) const MAX_COALESCED_WRITE_BYTES: usize = 64 * 1024;

/// Write one buffer unless the connection has been invalidated. A shutdown
/// signal racing `write_all` is classified as delivery-uncertain: the frame(s)
/// may have been partially accepted by the kernel, so callers must consume
/// their WireGuard counters and must not retry old ciphertexts.
pub(super) async fn write_all_or_shutdown<W>(
    writer: &mut W,
    bytes: &[u8],
    close_rx: &mut watch::Receiver<bool>,
) -> std::result::Result<(), RelayError>
where
    W: tokio::io::AsyncWrite + Unpin,
{
    tokio::select! {
        result = writer.write_all(bytes) => result.map_err(RelayError::from),
        changed = close_rx.changed() => {
            let _ = changed;
            Err(RelayError::WriteUncertain(
                "writer interrupted after command acceptance".into(),
            ))
        }
    }
}

struct PreparedDataWrite {
    dst: String,
    data_len: usize,
    encoded_len: usize,
    write_started: Instant,
    write_observer: Option<WriteObserver>,
    completion: oneshot::Sender<Result<()>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum WriteBatchOutcome {
    Continue,
    CloseLocalWriteFailed,
}

/// Coalesce `first` with up to `MAX_COALESCED_WRITE_COMMANDS - 1` ready
/// commands from `cmd_rx`, evaluate each `SendData` write boundary before
/// touching the socket, and issue one merged `write_all_or_shutdown`.
pub(super) async fn execute_coalesced_commands<W>(
    writer: &mut W,
    first: ClientCommand,
    cmd_rx: &mut mpsc::Receiver<ClientCommand>,
    close_rx: &mut watch::Receiver<bool>,
    ping_expectations: &SharedPingExpectations,
    write_origin: &mpsc::WeakSender<ClientCommand>,
    max_payload: usize,
    label: &'static str,
) -> WriteBatchOutcome
where
    W: tokio::io::AsyncWrite + Unpin,
{
    let mut batch = Vec::with_capacity(MAX_COALESCED_WRITE_COMMANDS);
    batch.push(first);
    while batch.len() < MAX_COALESCED_WRITE_COMMANDS {
        match cmd_rx.try_recv() {
            Ok(cmd) => batch.push(cmd),
            Err(_) => break,
        }
    }

    let mut coalesced = Vec::new();
    let mut pending_data = Vec::new();
    let mut pending_pings = Vec::new();

    for (idx, cmd) in batch.into_iter().enumerate() {
        match cmd {
            ClientCommand::SendFrame(frame) => {
                if frame.payload.len() > max_payload {
                    warn!("{label}: frame payload exceeds max limit");
                    continue;
                }
                coalesced.extend_from_slice(&frame.encode());
            }
            ClientCommand::SendData {
                dst,
                data,
                write_boundary,
                write_observer,
                completion,
            } => {
                let data_len = data.len();
                debug!(
                    event = "relay_write_dequeued",
                    peer_id = %dst,
                    bytes = data_len,
                    "relay writer dequeued an accepted data command"
                );
                let encoded = match Frame::forward(&dst, &data) {
                    Ok(frame) if frame.payload.len() > max_payload => {
                        let err = RelayError::FrameTooLarge(frame.payload.len(), max_payload);
                        warn!(
                            event = "relay_write_failed",
                            peer_id = %dst,
                            bytes = data_len,
                            reason_code = "relay_write_uncertain_or_failed",
                            error = ?err,
                            "relay frame rejected before socket write"
                        );
                        let _ = completion.send(Err(err));
                        return WriteBatchOutcome::CloseLocalWriteFailed;
                    }
                    Ok(frame) => frame.encode(),
                    Err(err) => {
                        warn!(
                            event = "relay_write_failed",
                            peer_id = %dst,
                            bytes = data_len,
                            reason_code = "relay_write_uncertain_or_failed",
                            error = ?err,
                            "relay frame encoding failed before socket write"
                        );
                        let _ = completion.send(Err(err));
                        return WriteBatchOutcome::CloseLocalWriteFailed;
                    }
                };
                let write_started = Instant::now();
                let boundary_accepted = write_boundary.map(|hook| hook(write_started)).unwrap_or(true);
                if !boundary_accepted {
                    debug!(
                        event = "relay_write_boundary_rejected",
                        peer_id = %dst,
                        bytes = data_len,
                        "relay frame rejected at the writer boundary before write_all"
                    );
                    let _ = completion.send(Err(RelayError::WriteBoundaryRejected));
                    continue;
                }
                debug!(
                    event = "relay_write_started",
                    peer_id = %dst,
                    bytes = data_len,
                    "relay writer passed the write-boundary guard and is entering write_all"
                );
                let encoded_len = encoded.len();
                coalesced.extend_from_slice(&encoded);
                pending_data.push(PreparedDataWrite {
                    dst,
                    data_len,
                    encoded_len,
                    write_started,
                    write_observer,
                    completion,
                });
            }
            ClientCommand::Ping => {
                let (ping_token, frame) = begin_ping(ping_expectations);
                coalesced.extend_from_slice(&frame.encode());
                pending_pings.push(ping_token);
            }
        }

        if idx + 1 < MAX_COALESCED_WRITE_COMMANDS && coalesced.len() >= MAX_COALESCED_WRITE_BYTES {
            // Note: we already pulled up to MAX_COALESCED_WRITE_COMMANDS into `batch`,
            // so breaking early isn't needed; every dequeued command is processed here.
        }
    }

    if coalesced.is_empty() {
        return WriteBatchOutcome::Continue;
    }

    match write_all_or_shutdown(writer, &coalesced, close_rx).await {
        Ok(()) => {
            let completed_at = Instant::now();
            for entry in pending_data {
                if let Some(observer) = entry.write_observer {
                    let fact = OriginalRelayWriteFact::completed(
                        write_origin,
                        entry.dst.clone(),
                        entry.data_len,
                        entry.encoded_len,
                        entry.write_started,
                        completed_at,
                    );
                    observer(fact);
                }
                debug!(
                    event = "relay_write_completed",
                    peer_id = %entry.dst,
                    bytes = entry.data_len,
                    "relay writer completed write_all; this is not a peer-delivery acknowledgement"
                );
                let _ = entry.completion.send(Ok(()));
            }
            WriteBatchOutcome::Continue
        }
        Err(err) => {
            for ping_token in pending_pings {
                cancel_ping(ping_expectations, ping_token);
            }
            if pending_data.is_empty() {
                warn!("{label} write error: {err}");
            } else {
                let single = pending_data.len() == 1;
                let shared_msg = err.to_string();
                let mut err_opt = Some(err);
                for entry in pending_data {
                    let entry_err = if single {
                        err_opt
                            .take()
                            .unwrap_or_else(|| RelayError::WriteUncertain(shared_msg.clone()))
                    } else {
                        RelayError::WriteUncertain(shared_msg.clone())
                    };
                    warn!(
                        event = "relay_write_failed",
                        peer_id = %entry.dst,
                        bytes = entry.data_len,
                        reason_code = "relay_write_uncertain_or_failed",
                        error = ?entry_err,
                        "relay writer failed after command acceptance; ciphertext delivery is uncertain"
                    );
                    let _ = entry.completion.send(Err(entry_err));
                }
            }
            WriteBatchOutcome::CloseLocalWriteFailed
        }
    }
}
