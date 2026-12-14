//! A single owner for opt-in Linux subnet routing. Selection does NOT confer
//! a peer authorization: the data plane must independently enforce its lease.
//! Prefer explicit revoke().await before TUN teardown. Dropping the handle
//! also closes the worker and triggers bounded best-effort cleanup.
mod route;
mod runner;

#[cfg(test)]
mod tests;

use rand::RngCore;
use runner::{Op, Runner};
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};

type OsResult<T> = Result<T, &'static str>;

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum SubnetSpec {
    Client {
        tun: String,
        prefix: String,
        overlay: String,
    },
    Gateway {
        tun: String,
        lan: String,
        prefix: String,
        overlay: String,
    },
}

impl SubnetSpec {
    fn fields(&self) -> (&str, Option<&str>, &str, &str) {
        match self {
            Self::Client {
                tun,
                prefix,
                overlay,
            } => (tun, None, prefix, overlay),
            Self::Gateway {
                tun,
                lan,
                prefix,
                overlay,
            } => (tun, Some(lan), prefix, overlay),
        }
    }
}

#[derive(Debug, Default)]
pub(crate) struct SubnetOs {
    sender: Option<mpsc::Sender<Request>>,
}

struct Request {
    generation: u64,
    desired: Option<SubnetSpec>,
    reply: oneshot::Sender<OsResult<()>>,
}

impl SubnetOs {
    pub(crate) async fn apply(&mut self, generation: u64, spec: SubnetSpec) -> OsResult<()> {
        self.submit(generation, Some(spec)).await
    }

    pub(crate) async fn revoke(&mut self, generation: u64) -> OsResult<()> {
        self.submit(generation, None).await
    }

    async fn submit(&mut self, generation: u64, desired: Option<SubnetSpec>) -> OsResult<()> {
        if self.sender.is_none() {
            self.sender = Some(start_worker(runner::Host)?);
        }
        let sender = self.sender.as_ref().ok_or("subnet_worker_unavailable")?;
        let (reply, receive) = oneshot::channel();
        let req = Request {
            generation,
            desired,
            reply,
        };
        tokio::time::timeout(Duration::from_secs(30), async {
            sender.send(req).await.map_err(|_| "subnet_worker_closed")?;
            receive.await.map_err(|_| "subnet_worker_closed")?
        })
        .await
        .map_err(|_| "subnet_worker_timeout")?
    }
}

// The actor outlives a cancelled caller so an interrupted apply cannot leave
// untracked state. No daemon lock is held during ip/nft I/O. One bounded queue,
// one thread only while a user has opted in, no mutation in the default role.
fn start_worker(mut host: impl Runner) -> OsResult<mpsc::Sender<Request>> {
    let (tx, mut rx) = mpsc::channel::<Request>(1);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "subnet_worker_runtime")?;
    std::thread::Builder::new()
        .name("p2wlan-subnet-os".into())
        .spawn(move || {
            runtime.block_on(async {
                let mut state = State::default();
                while let Some(request) = rx.recv().await {
                    let generation = request.generation;
                    let keep_guard = state.owns_gateway_for(&request.desired);
                    let result = state.reconcile(&mut host, &request).await;
                    if request.reply.send(result).is_err()
                        && generation == state.generation
                        && request.desired == state.desired
                        && !keep_guard
                    {
                        state.clear_or_warn(&mut host).await;
                    }
                }
                state.clear_or_warn(&mut host).await;
            });
        })
        .map_err(|_| "subnet_worker_start")?;
    Ok(tx)
}

#[derive(Default)]
struct State {
    generation: u64,
    desired: Option<SubnetSpec>,
    owned: Option<Owned>,
}

impl State {
    fn owns_gateway_for(&self, target: &Option<SubnetSpec>) -> bool {
        matches!(target, Some(SubnetSpec::Gateway { .. }))
            && self.owned.as_ref().map(|entry| &entry.spec) == target.as_ref()
    }

    async fn reconcile(&mut self, host: &mut impl Runner, request: &Request) -> OsResult<()> {
        if request.generation < self.generation
            || request.generation == 0
            || (request.generation == self.generation
                && request.desired.is_some()
                && self.desired != request.desired)
        {
            return Err("subnet_stale_generation");
        }
        self.generation = request.generation;
        self.desired.clone_from(&request.desired);
        if self.owned.as_ref().map(|x| &x.spec) != self.desired.as_ref() {
            self.clear(host).await?;
        }
        let Some(spec) = &self.desired else {
            return Ok(());
        };
        // Keep an already-live gateway guard while the caller invalidates its
        // grant. Only the subsequent explicit revoke can remove it. Fresh
        // installations have no published grant yet and can be rolled back.
        let keep_guard = self.owns_gateway_for(&self.desired);
        let result = synchronize(host, spec, &mut self.owned, &request.reply).await;
        if result.is_err() && !keep_guard {
            self.clear(host).await?;
        }
        result
    }

    async fn clear(&mut self, host: &mut impl Runner) -> OsResult<()> {
        if let Some(active) = &self.owned {
            active.remove(host).await?;
            self.owned = None;
        }
        Ok(())
    }

    async fn clear_or_warn(&mut self, host: &mut impl Runner) {
        if let Err(reason) = self.clear(host).await {
            tracing::warn!(reason, "Subnet cleanup could not be verified");
        }
    }
}

struct Owned {
    spec: SubnetSpec,
    metric: u32,
    table: String,
    snapshot: Option<String>,
}

impl Owned {
    fn new(spec: &SubnetSpec) -> OsResult<Self> {
        let mut bytes = [0u8; 16];
        rand::rngs::OsRng
            .try_fill_bytes(&mut bytes)
            .map_err(|_| "subnet_entropy")?;
        let id = u128::from_le_bytes(bytes);
        Ok(Self {
            spec: spec.clone(),
            metric: (id as u32) | (1 << 30),
            table: format!("p2wlan_s_{id:032x}"),
            snapshot: None,
        })
    }

    async fn remove(&self, host: &mut impl Runner) -> OsResult<()> {
        let (tun, lan, prefix, _) = self.spec.fields();
        if lan.is_some() {
            let tables = host.run(Op::Tables).await?;
            if !tables.lines().any(|s| {
                s.split_whitespace()
                    .eq(["table", "ip", self.table.as_str()])
            }) {
                return Ok(());
            }
            if let Some(original) = &self.snapshot {
                if host.run(Op::Snapshot(&self.table)).await? != *original {
                    return Err("subnet_firewall_replaced");
                }
            }
            host.run(Op::Firewall(&format!("delete table ip {}\n", self.table)))
                .await?;
        } else if route::owns_route(&host.run(Op::Inventory).await?, prefix, tun, self.metric)? {
            host.run(Op::Route {
                add: false,
                prefix,
                tun,
                metric: self.metric,
            })
            .await?;
        }
        Ok(())
    }
}

async fn synchronize(
    host: &mut impl Runner,
    spec: &SubnetSpec,
    owned: &mut Option<Owned>,
    reply: &oneshot::Sender<OsResult<()>>,
) -> OsResult<()> {
    route::validate(spec)?;
    let (tun, lan, prefix, overlay) = spec.fields();
    host.run(Op::VerifyTun(tun)).await?;
    if lan.is_some() {
        host.run(Op::VerifyForwarding).await?;
    }
    route::check_rules(&host.run(Op::PolicyRules).await?)?;
    let metric = owned
        .as_ref()
        .filter(|_| lan.is_none())
        .map(|entry| entry.metric);
    route::preflight(spec, &host.run(Op::Inventory).await?, metric)?;
    if let Some(active) = owned {
        if lan.is_some() {
            let live = host.run(Op::Snapshot(&active.table)).await?;
            if active.snapshot.as_ref() != Some(&live) {
                return Err("subnet_firewall_replaced");
            }
        }
        return Ok(());
    }
    if reply.is_closed() {
        return Err("subnet_cancelled");
    }
    let active = Owned::new(spec)?;
    let result = if let Some(lan) = lan {
        let script = rules(&active.table, tun, lan, prefix, overlay);
        host.run(Op::Firewall(&script)).await
    } else {
        host.run(Op::Route {
            add: true,
            prefix,
            tun,
            metric: active.metric,
        })
        .await
    };
    // A definite rejected add must never adopt a foreign route or table.
    // Uncertain results (e.g. timeout after a netlink commit) are reconciled
    // by their fresh owner identifier, never by destination alone.
    if matches!(
        result,
        Err("subnet_ip_failed"
            | "subnet_nft_failed"
            | "subnet_tool_missing"
            | "subnet_command_spawn")
    ) {
        return result.map(drop);
    }
    let active = owned.insert(active);
    result?;
    if lan.is_some() {
        let snapshot = host.run(Op::Snapshot(&active.table)).await?;
        if snapshot.trim().is_empty() {
            return Err("subnet_firewall_unverified");
        }
        active.snapshot = Some(snapshot);
    }
    route::check_rules(&host.run(Op::PolicyRules).await?)?;
    route::preflight(
        spec,
        &host.run(Op::Inventory).await?,
        lan.is_none().then_some(active.metric),
    )
}

// nft applies this whole input atomically. Bind numeric interface identities
// (iif/oif, not name wildcards), leave other base chains and their default
// policies alone, and never allow router-local services through the LAN grant.
// Existing fw4/host policies must separately permit the same forwarded flow.
fn rules(table: &str, tun: &str, lan: &str, prefix: &str, overlay: &str) -> String {
    format!(
        r#"create table ip {table}
add chain ip {table} input_guard {{ type filter hook input priority -5; policy accept; }}
add rule ip {table} input_guard iif "{tun}" ip daddr {prefix} drop
add rule ip {table} input_guard iif "{tun}" ct original ip daddr {prefix} drop
add chain ip {table} forward_guard {{ type filter hook forward priority -5; policy accept; }}
add rule ip {table} forward_guard iif "{tun}" ct status dnat drop
add rule ip {table} forward_guard iif "{tun}" oif "{lan}" ip saddr {overlay} ip daddr {prefix} ct direction original ct state {{ new, established }} accept
add rule ip {table} forward_guard iif "{tun}" drop
add rule ip {table} forward_guard iif "{lan}" oif "{tun}" ip saddr {prefix} ip daddr {overlay} ct direction reply ct status snat ct state established accept
add rule ip {table} forward_guard oif "{tun}" drop
add chain ip {table} restricted_nat {{ type nat hook postrouting priority 99; policy accept; }}
add rule ip {table} restricted_nat iif "{tun}" oif "{lan}" ip saddr {overlay} ip daddr {prefix} masquerade
"#
    )
}
