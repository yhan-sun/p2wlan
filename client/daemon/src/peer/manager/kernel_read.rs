// Immutable expectation captured by the original system-read observer.
// It retains no peer owner and grants no current-owner or once permission.
pub(crate) struct OriginalKernelReadPeer {
    owner: std::sync::Weak<PeerManager>,
    peer: String,
    target: std::net::Ipv4Addr,
    generation: u64,
    lifecycle: PeerSessionGeneration,
    observed_at: Instant,
}

// This marker satisfies only the peer expectation for retaining actual read
// bytes. It is never accepted by a native/current-owner/once transaction.
#[cfg(any(target_os = "linux", all(unix, test)))]
pub(crate) struct ReadRetentionIdentity {
    _private: (),
}

impl OriginalKernelReadPeer {
    #[cfg(unix)]
    pub(crate) fn generation(&self) -> u64 {
        self.generation
    }

    #[cfg(unix)]
    pub(crate) fn lifecycle(&self) -> PeerSessionGeneration {
        self.lifecycle
    }

    pub(crate) fn matches_original_encryption(
        &self,
        owner: &std::sync::Weak<PeerManager>,
        generation: u64,
        encryption: &crate::transport::OriginalEncryptionSource,
    ) -> bool {
        self.owner.ptr_eq(owner)
            && self.generation == generation
            && self.peer == encryption.peer_id()
            && Some(self.lifecycle) == encryption.authorized_peer_lifecycle()
            && self.observed_at <= encryption.encrypted_at()
    }

    pub(crate) fn matches_original_ingress(
        &self,
        source: &crate::transport::OriginalOverlayIngressSource,
        before: Instant,
    ) -> bool {
        Some(self.generation) == source.network_generation()
            && self.peer == source.session().peer_id()
            && Some(self.lifecycle) == source.session().authorized_peer_lifecycle()
            && source.session().original_role() == crate::transport::OriginalSessionRole::Active
            && source.session().authenticated_at() <= before
            && before <= self.observed_at
    }

    #[cfg(any(target_os = "linux", all(unix, test)))]
    pub(crate) fn matches_original_response(
        &self,
        source: &crate::transport::OriginalOverlayIngressSource,
    ) -> bool {
        Some(self.generation) == source.network_generation()
            && self.peer == source.session().peer_id()
            && Some(self.lifecycle) == source.session().authorized_peer_lifecycle()
            && source.session().original_role() == crate::transport::OriginalSessionRole::Active
            && self.observed_at <= source.session().authenticated_at()
    }

    /// A synchronous identity observation only; callers must still perform the
    /// sole final transaction after every handoff before granting any credit.
    pub(crate) fn try_identity_at(
        &self,
        peers: &PeerManager,
        at: Instant,
    ) -> std::result::Result<(), OverlayCreditOutcome> {
        self.try_identity_at_inner(
            peers,
            at,
            #[cfg(any(target_os = "linux", all(unix, test)))]
            None,
        )
    }

    /// Final current-state proof for publication/retention while the caller
    /// still owns the original encryption epoch. It deliberately does not
    /// reacquire the epoch (that would be a retry); it reads the frozen
    /// connections/membership once and fails closed on contention or drift.
    #[cfg(any(target_os = "linux", all(unix, test)))]
    pub(crate) fn try_retention_identity_without_epoch(
        &self,
        peers: &PeerManager,
        at: Instant,
    ) -> std::result::Result<(), OverlayCreditOutcome> {
        use OverlayCreditOutcome::Stale;
        if !std::ptr::eq(self.owner.as_ptr(), peers) || at < self.observed_at {
            return Err(Stale(CreditStale::Identity));
        }
        let (generation, lifecycle) = peers
            .try_kernel_read_peer_values_without_epoch(&self.peer, self.target)?;
        if generation != self.generation {
            return Err(Stale(CreditStale::Generation));
        }
        if lifecycle != self.lifecycle {
            return Err(Stale(CreditStale::Lifecycle));
        }
        Ok(())
    }

    #[cfg(any(target_os = "linux", all(unix, test)))]
    pub(crate) fn try_identity_at_observed(
        &self,
        peers: &PeerManager,
        at: Instant,
        context: Option<crate::peer::EpochTryContext>,
    ) -> std::result::Result<(), OverlayCreditOutcome> {
        if context.is_none() {
            return self.try_identity_at(peers, at);
        }
        self.try_identity_at_inner(peers, at, context)
    }

    /// Retention keeps the same one real identity try. A view observed before
    /// that try may cover only its metadata expectation while the same actual
    /// epoch guard owns identity-preserving preparation. Final native identity
    /// and once admission continue to use the strict entry points above.
    #[cfg(any(target_os = "linux", all(unix, test)))]
    pub(crate) fn try_read_retention_identity_at_observed(
        &self,
        peers: &PeerManager,
        at: Instant,
        context: Option<crate::peer::EpochTryContext>,
    ) -> std::result::Result<ReadRetentionIdentity, OverlayCreditOutcome> {
        let preobserved = peers.kernel_read_views.observe(&self.peer, self.target);
        match self.try_identity_at_observed(peers, at, context) {
            Ok(()) => Ok(ReadRetentionIdentity { _private: () }),
            Err(error @ OverlayCreditOutcome::Contended(CreditLock::Epoch)) => {
                let compatible = preobserved.is_some_and(|(view, generation, lifecycle)| {
                    generation == self.generation
                        && lifecycle == self.lifecycle
                        && view.is_live(Instant::now())
                });
                if compatible {
                    Ok(ReadRetentionIdentity { _private: () })
                } else {
                    Err(error)
                }
            }
            Err(error) => Err(error),
        }
    }

    fn try_identity_at_inner(
        &self,
        peers: &PeerManager,
        at: Instant,
        #[cfg(any(target_os = "linux", all(unix, test)))] context: Option<
            crate::peer::EpochTryContext,
        >,
    ) -> std::result::Result<(), OverlayCreditOutcome> {
        use OverlayCreditOutcome::Stale;
        if !std::ptr::eq(self.owner.as_ptr(), peers) || at < self.observed_at {
            return Err(Stale(CreditStale::Identity));
        }
        let (generation, lifecycle) = peers.try_kernel_read_peer_values(
            &self.peer,
            self.target,
            #[cfg(any(target_os = "linux", all(unix, test)))]
            context,
        )?;
        if generation != self.generation {
            return Err(Stale(CreditStale::Generation));
        }
        if lifecycle != self.lifecycle {
            return Err(Stale(CreditStale::Lifecycle));
        }
        Ok(())
    }
}

impl PeerManager {
    #[cfg(all(unix, test))]
    pub(crate) fn with_original_kernel_peer_connections_held_for_test<R>(
        &self,
        operation: impl FnOnce() -> R,
    ) -> R {
        let _held = self.connections.try_write().unwrap();
        operation()
    }

    #[cfg(all(unix, test))]
    pub(crate) fn with_original_kernel_peer_membership_held_for_test<R>(
        &self,
        operation: impl FnOnce() -> R,
    ) -> R {
        let _held = self.peer_membership.try_write().unwrap();
        operation()
    }

    #[cfg(all(unix, test))]
    pub(crate) async fn test_mutate_original_kernel_peer_connection(
        &self,
        peer: &str,
        online: bool,
        closed: bool,
        virtual_ip: Option<&str>,
    ) {
        let mut connections = self.connections.write().await;
        if let Some(connection) = connections.get_mut(peer) {
            connection.online = online;
            if closed {
                connection.state = ConnectionState::Closed;
            }
            if let Some(virtual_ip) = virtual_ip {
                connection.virtual_ip = virtual_ip.to_string();
            }
        }
    }

    pub(crate) fn try_capture_original_kernel_read_peer(
        self: &Arc<Self>,
        peer: &str,
        target: std::net::Ipv4Addr,
        #[cfg(any(target_os = "linux", all(unix, test)))] context: Option<
            crate::peer::EpochTryContext,
        >,
    ) -> std::result::Result<OriginalKernelReadPeer, OverlayCreditOutcome> {
        let preobserved = self.kernel_read_views.observe(peer, target);
        // Only the same single-publication view seen *before* the real try is
        // eligible. If its scope expired or its owner retired in the meantime,
        // fail closed. Never look the peer up again after a refusal.
        let seal_refusal = |_| {
            let (view, generation, lifecycle) = preobserved.as_ref()?;
            let observed_at = Instant::now();
            view.is_live(observed_at)
                .then_some((*generation, *lifecycle, observed_at))
        };
        #[cfg(any(target_os = "linux", all(unix, test)))]
        let epoch = self
            .network_epoch_gate
            .try_lock_original_with_refusal(context, seal_refusal);
        #[cfg(not(any(target_os = "linux", all(unix, test))))]
        let epoch = self.network_epoch_gate.try_lock().map_err(seal_refusal);

        let (generation, lifecycle, observed_at) = match epoch {
            Ok(guard) => {
                let values = self.try_kernel_read_peer_values_in_epoch(
                    &guard,
                    peer,
                    target,
                    #[cfg(any(target_os = "linux", all(unix, test)))]
                    context,
                );
                drop(guard);
                let (generation, lifecycle) = values?;
                (generation, lifecycle, Instant::now())
            }
            Err(sealed) => sealed.ok_or(OverlayCreditOutcome::Contended(CreditLock::Epoch))?,
        };
        Ok(OriginalKernelReadPeer {
            owner: Arc::downgrade(self),
            peer: peer.to_owned(),
            target,
            generation,
            lifecycle,
            observed_at,
        })
    }

    fn try_kernel_read_peer_values(
        &self,
        peer: &str,
        target: std::net::Ipv4Addr,
        #[cfg(any(target_os = "linux", all(unix, test)))] context: Option<
            crate::peer::EpochTryContext,
        >,
    ) -> std::result::Result<(u64, PeerSessionGeneration), OverlayCreditOutcome> {
        use OverlayCreditOutcome::Contended;
        #[cfg(any(target_os = "linux", all(unix, test)))]
        let _epoch = self
            .network_epoch_gate
            .try_lock_original(context)
            .map_err(|_| Contended(CreditLock::Epoch))?;
        #[cfg(not(any(target_os = "linux", all(unix, test))))]
        let _epoch = self
            .network_epoch_gate
            .try_lock()
            .map_err(|_| Contended(CreditLock::Epoch))?;
        self.try_kernel_read_peer_values_in_epoch(
            &_epoch,
            peer,
            target,
            #[cfg(any(target_os = "linux", all(unix, test)))]
            context,
        )
    }

    #[cfg(any(target_os = "linux", all(unix, test)))]
    pub(crate) fn try_kernel_read_peer_values_without_epoch(
        &self,
        peer: &str,
        target: std::net::Ipv4Addr,
    ) -> std::result::Result<(u64, PeerSessionGeneration), OverlayCreditOutcome> {
        use OverlayCreditOutcome::Contended;
        // The caller already holds the original encryption epoch. Do not
        // retry or reacquire it; make one fail-closed read of the frozen
        // connections/membership state.
        let connections = self
            .connections
            .try_read_original(None)
            .map_err(|_| Contended(CreditLock::Connections))?;
        self.try_kernel_read_peer_values_from_connections(&connections, peer, target)
    }

    #[cfg(all(unix, test))]
    pub(crate) fn remove_original_kernel_peer_membership_for_test(&self, peer: &str) {
        self.peer_membership
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(peer);
    }

    fn try_kernel_read_peer_values_in_epoch(
        &self,
        _epoch: &tokio::sync::MutexGuard<'_, ()>,
        peer: &str,
        target: std::net::Ipv4Addr,
        #[cfg(any(target_os = "linux", all(unix, test)))] context: Option<
            crate::peer::EpochTryContext,
        >,
    ) -> std::result::Result<(u64, PeerSessionGeneration), OverlayCreditOutcome> {
        use OverlayCreditOutcome::Contended;
        #[cfg(any(target_os = "linux", all(unix, test)))]
        let connections = self.connections.try_read_original(context);
        #[cfg(not(any(target_os = "linux", all(unix, test))))]
        let connections = self.connections.try_read();
        let connections = connections.map_err(|_| Contended(CreditLock::Connections))?;
        self.try_kernel_read_peer_values_from_connections(&connections, peer, target)
    }

    // Both callers retain the actual original connection grant throughout
    // this copy. Only its epoch-fenced generation/lifecycle/route are frozen.
    fn try_kernel_read_peer_values_from_connections(
        &self,
        connections: &HashMap<String, PeerConnection>,
        peer: &str,
        target: std::net::Ipv4Addr,
    ) -> std::result::Result<(u64, PeerSessionGeneration), OverlayCreditOutcome> {
        use OverlayCreditOutcome::{Contended, Stale};
        let membership = self
            .peer_membership
            .try_read()
            .map_err(|_| Contended(CreditLock::Membership))?;
        let lifecycle = membership
            .active_generation(peer)
            .filter(|value| *value != PeerSessionGeneration::UNBOUND)
            .ok_or(Stale(CreditStale::Lifecycle))?;
        connections
            .get(peer)
            .filter(|connection| {
                connection.online
                    && connection.state != ConnectionState::Closed
                    && connection.virtual_ip.parse::<std::net::Ipv4Addr>() == Ok(target)
            })
            .ok_or(Stale(CreditStale::PeerState))?;
        Ok((self.current_network_generation_sync(), lifecycle))
    }
}
