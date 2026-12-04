//! Bind the same expectation at the original two-lock grant, before caller
//! profiling or generation checks. No identity mutation is admitted here.
use super::*;
use crate::peer::PeerConnection;
use std::collections::HashMap;
use std::time::Instant;

pub(crate) struct IdentityPreparationGrant<'g> {
    // Release the writer before retiring the view and unlocking the epoch.
    connections: ConnectionsWriteGuard<'g>,
    scope: IdentityPreparationEpoch<'g>,
    acquired: Instant,
}

impl<'g> IdentityPreparationGrant<'g> {
    pub(crate) fn acquired_at(&self) -> Instant {
        self.acquired
    }
    pub(crate) fn current_generation(&self) -> u64 {
        self.scope.owner.current_network_generation_sync()
    }
    pub(crate) fn effective_local_endpoint(
        &self,
        udp: Option<&crate::udp::UdpTransport>,
    ) -> Option<SocketAddr> {
        udp.and_then(|udp| udp.local_addr().ok())
    }

    pub(crate) fn commit_with_connections<R>(
        self,
        operation: impl FnOnce(&mut HashMap<String, PeerConnection>) -> R,
    ) -> (IdentityPreparationEpoch<'g>, R) {
        let Self {
            mut connections,
            scope,
            ..
        } = self;
        let result = operation(&mut connections);
        drop(connections);
        (scope, result)
    }
}

impl<'g> IdentityPreparationGrant<'g> {
    fn prepare_scope(&mut self, peer: &str) {
        if self
            .scope
            .prepared
            .as_ref()
            .is_some_and(|prepared| prepared.peer != peer)
        {
            drop(self.scope.view.take());
        }
        self.scope.note_outbound_phase(OutboundEpochPhase::Path);
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn select(
        mut self,
        peer: &str,
        prefer_direct: bool,
        relay_available: bool,
        local_endpoint: Option<SocketAddr>,
        generation: u64,
        force_relay: bool,
        deferred_log: Option<&mut DeferredPathSelectionLog>,
    ) -> (IdentityPreparationEpoch<'g>, PathSelection) {
        self.prepare_scope(peer);
        let Self {
            mut connections,
            scope,
            ..
        } = self;
        let selection = scope
            .owner
            .select_path_for_data_with_local_endpoint_in_epoch_with_conns(
                &mut connections,
                peer,
                prefer_direct,
                relay_available,
                local_endpoint,
                generation,
                force_relay,
                deferred_log,
            );
        drop(connections);
        (scope, selection)
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn select_handoff(
        mut self,
        peer: &str,
        prefer_direct: bool,
        relay_available: bool,
        local_endpoint: Option<SocketAddr>,
        generation: u64,
        force_relay: bool,
        original_relay_echo: bool,
        deferred_log: Option<&mut DeferredPathSelectionLog>,
    ) -> (IdentityPreparationEpoch<'g>, bool, PathSelection) {
        self.prepare_scope(peer);
        let Self {
            mut connections,
            scope,
            ..
        } = self;
        let (relay_peer_confirmed, selection) = if original_relay_echo {
            let relay_peer_confirmed = generation == scope.owner.current_network_generation_sync()
                && connections.get_mut(peer).is_some_and(|conn| {
                    conn.advance_direct_first_deadline(generation);
                    PeerManager::relay_business_admitted_in_conn(conn, generation)
                });
            (
                relay_peer_confirmed,
                PathSelection::relay(
                    "original_relay_echo_return",
                    "sealed Relay REQUEST echo retains its original return writer",
                ),
            )
        } else {
            let selection = scope
                .owner
                .select_path_for_data_with_local_endpoint_in_epoch_with_conns(
                    &mut connections,
                    peer,
                    prefer_direct,
                    relay_available,
                    local_endpoint,
                    generation,
                    force_relay,
                    deferred_log,
                );
            let relay_peer_confirmed = generation == scope.owner.current_network_generation_sync()
                && connections.get(peer).is_some_and(|conn| {
                    PeerManager::relay_business_admitted_in_conn(conn, generation)
                });
            (relay_peer_confirmed, selection)
        };
        drop(connections);
        (scope, relay_peer_confirmed, selection)
    }
}

impl PeerManager {
    #[track_caller]
    pub(crate) fn lock_original_identity_preparation(
        &self,
        prepared: Option<Arc<PreparedReadView>>,
    ) -> impl std::future::Future<Output = IdentityPreparationGrant<'_>> + '_ {
        self.lock_epoch_and_connections_write_with(move |mut epoch, connections| {
            let acquired = Instant::now();
            let view = prepared.as_ref().and_then(|prepared| {
                if !self.capture_original_kernel_read_view_values(
                    &mut epoch,
                    &connections,
                    prepared,
                ) {
                    return None;
                }
                self.publish_original_kernel_read_value(&mut epoch, prepared)?;
                Some(ActiveView(prepared.clone()))
            });
            epoch.note_outbound_phase(OutboundEpochPhase::Generation);
            IdentityPreparationGrant {
                connections,
                scope: IdentityPreparationEpoch {
                    view,
                    epoch,
                    owner: self,
                    prepared,
                },
                acquired,
            }
        })
    }
}
