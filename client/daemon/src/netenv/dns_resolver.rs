//! Multi-address DNS resolver for reqwest-based Control/telemetry clients.
//!
//! The default reqwest resolver uses `getaddrinfo(AF_UNSPEC)`, which can wait
//! for a stalled AAAA query on IPv4-only networks and trip Control/telemetry
//! request timeouts. This resolver keeps IPv4 preferred, includes IPv6 when it
//! resolves promptly, and retains IPv6 fallback when IPv4 is unavailable.

use reqwest::dns::{Addrs, Name, Resolve, Resolving};

#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct MultiAddressResolver;

impl Resolve for MultiAddressResolver {
    fn resolve(&self, name: Name) -> Resolving {
        let host = name.as_str().to_owned();
        Box::pin(async move {
            let addresses = p2pnet_netbind::resolve::resolve_host_addresses(&host, 0).await?;
            Ok(Box::new(addresses.into_iter()) as Addrs)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::MultiAddressResolver;
    use reqwest::dns::{Name, Resolve};
    use std::str::FromStr;

    #[tokio::test]
    async fn resolver_keeps_ipv4_first_with_multi_address_support() {
        let addrs = MultiAddressResolver
            .resolve(Name::from_str("localhost").unwrap())
            .await
            .unwrap()
            .collect::<Vec<_>>();
        assert!(!addrs.is_empty());
        if let Some(first_v6) = addrs.iter().position(|addr| addr.is_ipv6()) {
            let first_v4 = addrs
                .iter()
                .position(|addr| addr.is_ipv4())
                .expect("IPv4 address should remain when IPv6 is present");
            assert!(first_v4 < first_v6);
        }
    }
}
