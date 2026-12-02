use super::*;

pub(super) const MAX_COALESCED_WRITE_COMMANDS: usize = 16;
// Keep coalesced batches below a single 16 KiB TLS plaintext record so earlier
// frames are not transmitted on the socket ahead of later partial writes.
pub(super) const MAX_COALESCED_WRITE_BYTES: usize = 14 * 1024;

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
    completion: Option<oneshot::Sender<Result<()>>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum WriteBatchOutcome {
    Continue,
    CloseLocalWriteFailed,
}

fn command_approx_len(cmd: &ClientCommand) -> usize {
    match cmd {
        ClientCommand::SendFrame(frame) => frame.payload.len() + 8,
        ClientCommand::SendData { data, .. } => data.len() + 32,
        ClientCommand::Ping => 8,
    }
}

fn log_data_completion(
    dst: &str,
    data_len: usize,
    diagnostic: &super::data_completion::Diagnostic,
) {
    if !diagnostic.failed {
        debug!(
            event = "relay_write_completed",
            peer_id = %dst,
            bytes = data_len,
            "relay writer completed write_all; this is not a peer-delivery acknowledgement"
        );
    } else if diagnostic.boundary_rejected {
        debug!(
            event = "relay_write_boundary_rejected",
            peer_id = %dst,
            bytes = data_len,
            "relay frame rejected at the writer boundary before write_all"
        );
    } else {
        warn!(
            event = "relay_write_failed",
            peer_id = %dst,
            bytes = data_len,
            reason_code = "relay_write_uncertain_or_failed",
            error = %diagnostic.error.as_deref().unwrap_or("None"),
            "relay writer failed after command acceptance; ciphertext delivery is uncertain"
        );
    }
}

fn finish_data_completion(
    completion: oneshot::Sender<Result<()>>,
    dst: &str,
    data_len: usize,
    result: Result<()>,
) {
    let _ = super::data_completion::finish(completion, result, |diagnostic| {
        log_data_completion(dst, data_len, &diagnostic);
    });
}

pub(super) struct WriteBatchContext<'a> {
    pub(super) ping_expectations: &'a SharedPingExpectations,
    pub(super) write_origin: &'a mpsc::WeakSender<ClientCommand>,
    pub(super) max_payload: usize,
    pub(super) label: &'static str,
}

fn abort_pending_batch(
    pending_pings: Vec<u64>,
    pending_data: Vec<PreparedDataWrite>,
    ping_expectations: &SharedPingExpectations,
) {
    for ping_token in pending_pings {
        cancel_ping(ping_expectations, ping_token);
    }
    for entry in pending_data {
        if let Some(completion) = entry.completion {
            finish_data_completion(
                completion,
                &entry.dst,
                entry.data_len,
                Err(RelayError::WriterStoppedBeforeWrite),
            );
        }
    }
}

/// Coalesce `first` with up to `MAX_COALESCED_WRITE_COMMANDS - 1` ready
/// commands from `cmd_rx`, evaluate each `SendData` write boundary before
/// touching the socket, and issue one merged `write_all_or_shutdown`.
pub(super) async fn execute_coalesced_commands<W>(
    writer: &mut W,
    first: ClientCommand,
    cmd_rx: &mut mpsc::Receiver<ClientCommand>,
    close_rx: &mut watch::Receiver<bool>,
    ctx: &WriteBatchContext<'_>,
) -> WriteBatchOutcome
where
    W: tokio::io::AsyncWrite + Unpin,
{
    let mut approx_bytes = command_approx_len(&first);
    let mut batch = Vec::with_capacity(MAX_COALESCED_WRITE_COMMANDS);
    batch.push(first);
    while batch.len() < MAX_COALESCED_WRITE_COMMANDS && approx_bytes < MAX_COALESCED_WRITE_BYTES {
        match cmd_rx.try_recv() {
            Ok(cmd) => {
                approx_bytes += command_approx_len(&cmd);
                batch.push(cmd);
            }
            Err(_) => break,
        }
    }

    let mut coalesced = Vec::new();
    let mut pending_data: Vec<PreparedDataWrite> = Vec::new();
    let mut pending_pings = Vec::new();

    for cmd in batch {
        match cmd {
            ClientCommand::SendFrame(frame) => {
                if frame.payload.len() > ctx.max_payload {
                    warn!("{}: frame payload exceeds max limit", ctx.label);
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
                let frame_result = match Frame::forward(&dst, &data) {
                    Ok(frame) if frame.payload.len() > ctx.max_payload => Err(
                        RelayError::FrameTooLarge(frame.payload.len(), ctx.max_payload),
                    ),
                    other => other,
                };
                let encoded = match frame_result {
                    Ok(frame) => frame.encode(),
                    Err(err) => {
                        finish_data_completion(completion, &dst, data_len, Err(err));
                        abort_pending_batch(pending_pings, pending_data, ctx.ping_expectations);
                        return WriteBatchOutcome::CloseLocalWriteFailed;
                    }
                };
                let write_started = Instant::now();
                let boundary_accepted = write_boundary
                    .map(|hook| hook(write_started))
                    .unwrap_or(true);
                if !boundary_accepted {
                    finish_data_completion(
                        completion,
                        &dst,
                        data_len,
                        Err(RelayError::WriteBoundaryRejected),
                    );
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
                    completion: Some(completion),
                });
            }
            ClientCommand::Ping => {
                let (ping_token, frame) = begin_ping(ctx.ping_expectations);
                coalesced.extend_from_slice(&frame.encode());
                pending_pings.push(ping_token);
            }
        }
    }

    if coalesced.is_empty() {
        return WriteBatchOutcome::Continue;
    }

    match write_all_or_shutdown(writer, &coalesced, close_rx).await {
        Ok(()) => {
            let completed_at = Instant::now();
            // Dispatch every original write fact and caller completion before
            // emitting per-entry debug logs so formatting does not delay
            // publication of earlier frames behind an echoed ACK.
            for entry in &mut pending_data {
                if let Some(observer) = entry.write_observer.take() {
                    let fact = OriginalRelayWriteFact::completed(
                        ctx.write_origin,
                        entry.dst.clone(),
                        entry.data_len,
                        entry.encoded_len,
                        entry.write_started,
                        completed_at,
                    );
                    observer(fact);
                }
                if let Some(completion) = entry.completion.take() {
                    let _ = completion.send(Ok(()));
                }
            }
            let ok_diagnostic = super::data_completion::Diagnostic {
                failed: false,
                boundary_rejected: false,
                error: None,
            };
            for entry in pending_data {
                log_data_completion(&entry.dst, entry.data_len, &ok_diagnostic);
            }
            WriteBatchOutcome::Continue
        }
        Err(err) => {
            for ping_token in pending_pings {
                cancel_ping(ctx.ping_expectations, ping_token);
            }
            if pending_data.is_empty() {
                warn!("{} write error: {err}", ctx.label);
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
                    if let Some(completion) = entry.completion {
                        finish_data_completion(
                            completion,
                            &entry.dst,
                            entry.data_len,
                            Err(entry_err),
                        );
                    }
                }
            }
            WriteBatchOutcome::CloseLocalWriteFailed
        }
    }
}
