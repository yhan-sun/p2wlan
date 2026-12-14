//! Packet authorization for one opt-in, personal IPv4 subnet route.
use std::net::Ipv4Addr;
use std::sync::{Arc, Mutex};
use std::time::Instant;

use crate::rooms::{LiveSendScope, RoomSendPermit};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct SubnetPrefix {
    network: u32,
    mask: u32,
    bits: u32,
}

impl SubnetPrefix {
    pub(crate) fn private(value: &str, overlay: &str) -> Option<Self> {
        let prefix = Self::parse(value)?;
        if Self::parse(overlay)?.overlaps(prefix) {
            return None;
        }
        if Self::parse("10.21.0.0/16")?.overlaps(prefix) {
            return None;
        }
        ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
            .into_iter()
            .filter_map(Self::parse)
            .any(|block| prefix.bits >= block.bits && block.network == prefix.network & block.mask)
            .then_some(prefix)
    }

    fn parse(value: &str) -> Option<Self> {
        let (ip, bits) = value.split_once('/')?;
        let addr: Ipv4Addr = ip.parse().ok()?;
        let length: u32 = bits.parse().ok()?;
        if addr.to_string() != ip || length.to_string() != bits || length > 32 {
            return None;
        }
        let mask = u32::MAX.checked_shl(32 - length).unwrap_or(0);
        let network = u32::from(addr);
        (network & mask == network).then_some(Self {
            network,
            mask,
            bits: length,
        })
    }

    fn overlaps(self, other: Self) -> bool {
        let mask = self.mask & other.mask;
        self.network & mask == other.network & mask
    }

    fn contains(self, address: &str) -> bool {
        let Ok(ip) = address.parse::<Ipv4Addr>() else {
            return false;
        };
        u32::from(ip) & self.mask == self.network
    }

    fn unicast(self, address: &str) -> bool {
        address.parse::<Ipv4Addr>().is_ok_and(|addr| {
            let ip = u32::from(addr);
            ip & self.mask == self.network
                && (self.bits >= 31 || (ip != self.network && ip != (self.network | !self.mask)))
        })
    }
}

#[cfg_attr(
    not(any(test, all(target_os = "linux", not(target_env = "ohos")))),
    allow(dead_code)
)]
#[derive(Debug, Clone, Eq, PartialEq)]
pub(crate) enum SubnetRole {
    Client {
        gateway: String,
        registration_seq: u64,
    },
    Gateway,
}

#[derive(Debug)]
pub(crate) struct SubnetGrant {
    pub(crate) role: SubnetRole,
    pub(crate) deadline: Instant,
    pub(crate) scope: Arc<LiveSendScope>,
}

#[derive(Debug)]
pub(crate) struct SubnetPolicy {
    prefix: SubnetPrefix,
    client: bool,
    grant: Mutex<Option<SubnetGrant>>,
}

impl Drop for SubnetPolicy {
    fn drop(&mut self) {
        self.set(None);
    }
}

pub(crate) enum SubnetOutbound {
    /// Resolve destination by existing virtual IP rules.
    Overlay,
    /// Only this peer and registration may send for the selected prefix.
    Request {
        peer: String,
        seq: u64,
        permit: RoomSendPermit,
    },
    /// LAN reply; resolve destination by overlay virtual IP but preserve source.
    Reply(RoomSendPermit),
    Deny,
}

pub(crate) enum SubnetInbound {
    Overlay,
    Routed(RoomSendPermit),
    Deny,
}

impl SubnetPolicy {
    pub(crate) fn new(prefix: SubnetPrefix, client: bool) -> Self {
        Self {
            prefix,
            client,
            grant: Mutex::new(None),
        }
    }

    pub(crate) fn set(&self, next: Option<SubnetGrant>) {
        if let Ok(mut current) = self.grant.lock() {
            if let Some(old) = current.as_ref() {
                if next
                    .as_ref()
                    .is_none_or(|grant| !Arc::ptr_eq(&grant.scope, &old.scope))
                {
                    old.scope.invalidate();
                }
            }
            *current = next;
        }
    }

    fn permit(grant: &SubnetGrant) -> Option<RoomSendPermit> {
        let permit = RoomSendPermit::scoped(grant.scope.clone(), grant.deadline);
        permit.is_valid().then_some(permit)
    }

    pub(crate) fn outbound(&self, src: &str, dst: &str, local: &str) -> SubnetOutbound {
        use SubnetOutbound::*;
        let relevant = if self.client {
            self.prefix.contains(dst)
        } else {
            self.prefix.contains(src)
        };
        if !relevant {
            return Overlay;
        }
        let Ok(grant) = self.grant.lock() else {
            return Deny;
        };
        let Some(grant) = grant.as_ref() else {
            return Deny;
        };
        let Some(permit) = Self::permit(grant) else {
            return Deny;
        };
        match &grant.role {
            SubnetRole::Client {
                gateway,
                registration_seq,
            } if self.client && src == local && self.prefix.unicast(dst) => Request {
                peer: gateway.clone(),
                seq: *registration_seq,
                permit,
            },
            SubnetRole::Gateway if !self.client && self.prefix.unicast(src) && dst != local => {
                Reply(permit)
            }
            _ => Deny,
        }
    }

    pub(crate) fn inbound(
        &self,
        src: &str,
        dst: &str,
        local: &str,
        peer: &str,
        peer_ip: &str,
        peer_seq: u64,
    ) -> SubnetInbound {
        use SubnetInbound::*;
        let relevant = if self.client {
            self.prefix.contains(src)
        } else {
            self.prefix.contains(dst)
        };
        if !relevant {
            return Overlay;
        }
        let Ok(grant) = self.grant.lock() else {
            return Deny;
        };
        let Some(grant) = grant.as_ref() else {
            return Deny;
        };
        let Some(permit) = Self::permit(grant) else {
            return Deny;
        };
        match &grant.role {
            SubnetRole::Client {
                gateway,
                registration_seq,
            } if self.client
                && dst == local
                && self.prefix.unicast(src)
                && peer == gateway
                && peer_seq == *registration_seq =>
            {
                Routed(permit)
            }
            SubnetRole::Gateway
                if !self.client && self.prefix.unicast(dst) && src == peer_ip && src != local =>
            {
                Routed(permit)
            }
            _ => Deny,
        }
    }
}

#[cfg(test)]
#[path = "subnet_policy_tests.rs"]
mod tests;
