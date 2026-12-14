use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::sync::watch;

use crate::config::{Config, SubnetConfig};
use crate::control::subnet::{SubnetHttp, SubnetLease, SubnetSession};
use crate::control::ControlClient;
use crate::peer::PeerManager;
use crate::rooms::{LiveSendScope, RoomSendPermit};
use crate::subnet_os::{SubnetOs, SubnetSpec};
use crate::subnet_policy::{SubnetGrant, SubnetPolicy, SubnetRole};
use crate::subnet_status::SubnetStatus;

const REFRESH: Duration = Duration::from_secs(3);

struct Runtime {
    config: Arc<Config>,
    control: ControlClient,
    peers: Arc<PeerManager>,
    policy: Arc<SubnetPolicy>,
    status: Arc<SubnetStatus>,
    shutdown: watch::Receiver<bool>,
    os: SubnetOs,
    revision: u64,
    last_generation: Option<u64>,
    client_installed: bool,
    last_grant: Option<(SubnetRole, u64, RoomSendPermit)>,
}

pub(crate) async fn run(
    config: Arc<Config>,
    control: ControlClient,
    peers: Arc<PeerManager>,
    policy: Arc<SubnetPolicy>,
    status: Arc<SubnetStatus>,
    tun: String,
    shutdown: watch::Receiver<bool>,
) {
    let Some(setup) = config.network.subnet.clone() else {
        return;
    };
    let mut runtime = Runtime {
        config,
        control,
        peers,
        policy,
        status,
        shutdown,
        os: SubnetOs::default(),
        revision: 0,
        last_generation: None,
        client_installed: false,
        last_grant: None,
    };
    let mut tick = tokio::time::interval(REFRESH);
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        if *runtime.shutdown.borrow() {
            break;
        }
        tokio::select! {
            biased;
            changed = runtime.shutdown.changed() => {
                if changed.is_err() || *runtime.shutdown.borrow() { break; }
            }
            _ = tick.tick() => runtime.refresh(&setup, &tun).await,
        }
    }
    runtime.clear("stale", "stopping");
    runtime.revoke_os().await;
    if matches!(setup, SubnetConfig::Gateway { .. }) {
        if let Some(session) = runtime.control.subnet_session() {
            if let Ok(http) = session.http(
                runtime.config.control.proxy_mode,
                &runtime.config.network.cidr,
            ) {
                let _ = http.withdraw().await;
            }
        }
    }
}

impl Runtime {
    fn clear(&mut self, state: &'static str, reason: &'static str) {
        self.policy.set(None);
        self.last_grant = None;
        self.status.mark(state, Some(reason));
    }

    async fn revoke_os(&mut self) {
        self.client_installed = false;
        self.revision = self.revision.saturating_add(1);
        if let Err(reason) = self.os.revoke(self.revision).await {
            self.status.mark("permission_error", Some(reason));
            tracing::warn!(event = "subnet_route_revoke_failed", reason);
        }
    }

    async fn refresh(&mut self, setup: &SubnetConfig, tun: &str) {
        let generation = self.peers.current_network_generation_sync();
        if self
            .last_generation
            .is_some_and(|previous| previous != generation)
        {
            self.clear("stale", "network_changed");
            self.revoke_os().await;
        }
        self.last_generation = Some(generation);
        let Some(session) = self.control.subnet_session() else {
            self.clear("waiting", "device_session_required");
            // Retain the selected consumer's TUN route while the current
            // physical generation is unchanged; packets fail at the policy.
            if let SubnetConfig::Client { prefix, .. } = setup {
                if self.client_installed {
                    self.revision = self.revision.saturating_add(1);
                    if let Err(reason) = self
                        .os
                        .apply(
                            self.revision,
                            SubnetSpec::Client {
                                tun: tun.into(),
                                prefix: prefix.clone(),
                                overlay: self.config.network.cidr.clone(),
                            },
                        )
                        .await
                    {
                        self.refresh_failed(setup, reason).await;
                    }
                }
            } else {
                self.revoke_os().await;
            }
            return;
        };
        let overlay = self.config.network.cidr.clone();
        let http = match session.http(self.config.control.proxy_mode, &overlay) {
            Ok(http) => http,
            Err(reason) => {
                self.clear("stale", reason);
                self.revoke_os().await;
                return;
            }
        };
        let result = match setup {
            SubnetConfig::Client {
                prefix,
                gateway_device_id,
            } => {
                self.refresh_client(&http, tun, prefix, gateway_device_id, &overlay)
                    .await
            }
            SubnetConfig::Gateway {
                prefix,
                lan_interface,
            } => {
                self.refresh_gateway(&http, &session, tun, prefix, lan_interface, &overlay)
                    .await
            }
        };
        match result {
            Ok((role, lease))
                if session.is_current()
                    && !*self.shutdown.borrow()
                    && self.peers.current_network_generation_sync() == generation =>
            {
                self.install_grant(role, lease, session, generation);
            }
            Ok(_) => {
                self.clear("stale", "network_changed");
                self.revoke_os().await;
            }
            Err(reason) => self.refresh_failed(setup, reason).await,
        }
    }

    async fn refresh_client(
        &mut self,
        http: &SubnetHttp<'_>,
        tun: &str,
        prefix: &str,
        gateway: &str,
        overlay: &str,
    ) -> Result<(SubnetRole, SubnetLease), &'static str> {
        let catalog = http.catalog().await;
        // Check route collisions even while a previously selected route is stale.
        if self.client_installed
            || catalog.as_ref().is_ok_and(|leases| {
                leases
                    .iter()
                    .any(|lease| lease.prefix == prefix && lease.gateway_device_id == gateway)
            })
        {
            self.revision = self.revision.saturating_add(1);
            self.os
                .apply(
                    self.revision,
                    SubnetSpec::Client {
                        tun: tun.into(),
                        prefix: prefix.into(),
                        overlay: overlay.into(),
                    },
                )
                .await?;
            self.client_installed = true;
        }
        let lease = catalog?
            .into_iter()
            .find(|lease| lease.prefix == prefix && lease.gateway_device_id == gateway)
            .ok_or("gateway_offline")?;
        if !self
            .peers
            .get_connection(gateway)
            .await
            .is_some_and(|p| p.registration_seq == lease.registration_seq)
        {
            return Err("gateway_offline");
        }
        Ok((
            SubnetRole::Client {
                gateway: gateway.into(),
                registration_seq: lease.registration_seq,
            },
            lease,
        ))
    }

    #[allow(clippy::too_many_arguments)]
    async fn refresh_gateway(
        &mut self,
        http: &SubnetHttp<'_>,
        session: &SubnetSession,
        tun: &str,
        prefix: &str,
        lan: &str,
        overlay: &str,
    ) -> Result<(SubnetRole, SubnetLease), &'static str> {
        self.revision = self.revision.saturating_add(1);
        self.os
            .apply(
                self.revision,
                SubnetSpec::Gateway {
                    tun: tun.into(),
                    lan: lan.into(),
                    prefix: prefix.into(),
                    overlay: overlay.into(),
                },
            )
            .await?;
        http.publish(prefix).await?;
        let lease = http
            .catalog()
            .await?
            .into_iter()
            .find(|lease| {
                lease.gateway_device_id == session.node_id()
                    && lease.prefix == prefix
                    && lease.registration_seq == session.registration_seq()
            })
            .ok_or("gateway_offline")?;
        Ok((SubnetRole::Gateway, lease))
    }

    fn install_grant(
        &mut self,
        role: SubnetRole,
        lease: SubnetLease,
        session: SubnetSession,
        generation: u64,
    ) {
        if !lease.valid_at(Instant::now()) {
            self.clear("stale", "lease_expired");
            return;
        }
        let scope = if let Some((_, _, permit)) =
            self.last_grant
                .as_ref()
                .filter(|(old_role, old_gen, permit)| {
                    old_role == &role && *old_gen == generation && permit.is_valid()
                }) {
            permit.scope()
        } else {
            let peers = Arc::downgrade(&self.peers);
            let shutdown = self.shutdown.clone();
            let fenced_gateway = match &role {
                SubnetRole::Client {
                    gateway,
                    registration_seq,
                } => Some((gateway.clone(), *registration_seq)),
                SubnetRole::Gateway => None,
            };
            Arc::new(LiveSendScope::guarded(move || {
                !*shutdown.borrow()
                    && session.is_current()
                    && peers.upgrade().is_some_and(|peers| {
                        peers.current_network_generation_sync() == generation
                            && fenced_gateway
                                .as_ref()
                                .is_none_or(|(id, seq)| peers.subnet_peer_current(id, *seq))
                    })
            }))
        };
        let deadline = lease.deadline;
        let permit = RoomSendPermit::scoped(scope.clone(), deadline);
        self.policy.set(Some(SubnetGrant {
            role: role.clone(),
            deadline,
            scope,
        }));
        self.last_grant = Some((role, generation, permit.clone()));
        self.status.active(permit, deadline);
    }

    async fn refresh_failed(&mut self, setup: &SubnetConfig, reason: &'static str) {
        let gateway = matches!(setup, SubnetConfig::Gateway { .. });
        let reason = match reason {
            "subnet_route_conflict" => "local_conflict",
            "subnet_route_ambiguous" | "subnet_policy_conflict" => "vpn_conflict",
            value => value,
        };
        let (state, retain_client) = match reason {
            "subnet_unavailable"
            | "subnet_unsupported"
            | "subnet_invalid_catalog"
            | "gateway_offline" => ("stale", true),
            "local_conflict" | "vpn_conflict" | "subnet_conflict" | "subnet_invalid_prefix" => {
                ("conflict", false)
            }
            _ => ("permission_error", false),
        };
        self.clear(state, reason);
        if gateway || !retain_client {
            self.revoke_os().await;
        }
    }
}
