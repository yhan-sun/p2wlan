//! IPv4-first DNS resolver for reqwest-based Control/telemetry HTTP clients.
//!
//! reqwest's default `GaiResolver` uses `getaddrinfo(AF_UNSPEC)`. On IPv4-only
//! NAS networks an AAAA lookup can stall ~5 seconds, tripping the control
//! signal poll and path telemetry timeouts. Using the shared IPv4-first
//! resolver removes that stall while still following dynamic DNS changes.

use reqwest::dns::{Addrs, Name, Resolve, Resolving};

#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct Ipv4FirstResolver;

impl Resolve for Ipv4FirstResolver {
    fn resolve(&self, name: Name) -> Resolving {
        let host = name.as_str().to_owned();
        Box::pin(async move {
            let addrs = p2pnet_netbind::resolve::resolve_host_ipv4_first(&host, 0).await?;
            Ok(Box::new(addrs.into_iter()) as Addrs)
        })
    }
}
