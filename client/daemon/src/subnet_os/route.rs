//! Strict IPv4 prefix and Linux iproute2 text inventory parsing.
//! OpenWrt's ip-full build is not guaranteed to provide JSON output.
use super::{OsResult, SubnetSpec};
use std::net::Ipv4Addr;

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
struct Net {
    start: u32,
    end: u32,
}

impl Net {
    fn parse(value: &str) -> Option<Self> {
        let (address, bits) = value.split_once('/').unwrap_or((value, "32"));
        let start = u32::from(address.parse::<Ipv4Addr>().ok()?);
        let count = bits.parse::<u32>().ok()?;
        if count > 32 || bits != count.to_string() {
            return None;
        }
        let host = u32::MAX.checked_shr(count).unwrap_or(0);
        (start & host == 0).then_some(Self {
            start,
            end: start | host,
        })
    }

    fn overlaps(self, other: Self) -> bool {
        self.start <= other.end && other.start <= self.end
    }

    fn covers(self, other: Self) -> bool {
        self.start <= other.start && self.end >= other.end
    }

    fn is_private(self) -> bool {
        ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
            .into_iter()
            .filter_map(Self::parse)
            .any(|net| net.covers(self))
    }
}

fn valid_interface(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 15
        && name != "lo"
        && name.as_bytes()[0].is_ascii_alphanumeric()
        && name
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-' | b'.'))
}

pub(super) fn validate(spec: &SubnetSpec) -> OsResult<()> {
    let (tun, lan, prefix, overlay) = spec.fields();
    if !valid_interface(tun) || lan.is_some_and(|n| n == tun || !valid_interface(n)) {
        return Err("subnet_invalid_interface");
    }
    let net = Net::parse(prefix).ok_or("subnet_invalid_prefix")?;
    let vpn = Net::parse(overlay).ok_or("subnet_invalid_overlay")?;
    if !prefix.contains('/')
        || !overlay.contains('/')
        || !net.is_private()
        || !vpn.is_private()
        || net.overlaps(vpn)
        || ["10.21.0.0/16", "10.20.0.0/16"]
            .into_iter()
            .filter_map(Net::parse)
            .any(|n| n.overlaps(net))
    {
        return Err("subnet_invalid_prefix");
    }
    Ok(())
}

#[derive(Debug)]
struct Route<'a> {
    net: Net,
    local: bool,
    direct: bool,
    dev: Option<&'a str>,
    proto: Option<&'a str>,
    metric: Option<u32>,
    link: bool,
}

impl<'a> Route<'a> {
    fn parse(line: &'a str) -> Option<Self> {
        let mut words = line.split_ascii_whitespace();
        let first = words.next()?;
        let local = matches!(first, "local" | "broadcast" | "multicast" | "anycast");
        let special = local
            || matches!(
                first,
                "blackhole" | "unreachable" | "prohibit" | "throw" | "nat"
            );
        let dst = if special || first == "unicast" {
            words.next()?
        } else {
            first
        };
        let net = Net::parse(if dst == "default" { "0.0.0.0/0" } else { dst })?;
        let mut result = Self {
            net,
            local,
            direct: !special,
            dev: None,
            proto: None,
            metric: None,
            link: false,
        };
        while let Some(word) = words.next() {
            match word {
                "via" | "nhid" | "nexthop" | "linkdown" | "dead" | "encap" => result.direct = false,
                "table" if !matches!(words.next()?, "main" | "254") => result.direct = false,
                "dev" if result.dev.is_none() => result.dev = Some(words.next()?),
                "dev" => result.direct = false,
                "scope" => result.link = words.next()? == "link",
                "proto" => result.proto = Some(words.next()?),
                "metric" => result.metric = Some(words.next()?.parse().ok()?),
                _ => {}
            }
        }
        Some(result)
    }

    fn is_owned(&self, target: Net, tun: &str, metric: u32) -> bool {
        self.direct
            && self.net == target
            && self.dev == Some(tun)
            && self.proto == Some("static")
            && self.metric == Some(metric)
    }
}

pub(super) fn owns_route(inventory: &str, prefix: &str, tun: &str, metric: u32) -> OsResult<bool> {
    let target = Net::parse(prefix).ok_or("subnet_invalid_prefix")?;
    let mut count = 0;
    for line in inventory.lines().filter(|s| !s.trim().is_empty()) {
        let entry = Route::parse(line).ok_or("subnet_unknown_route")?;
        if entry.is_owned(target, tun, metric) {
            count += 1;
        }
    }
    match count {
        0 => Ok(false),
        1 => Ok(true),
        _ => Err("subnet_route_ambiguous"),
    }
}

pub(super) fn preflight(
    spec: &SubnetSpec,
    inventory: &str,
    owned_metric: Option<u32>,
) -> OsResult<()> {
    let (tun, lan, prefix, _) = spec.fields();
    let target = Net::parse(prefix).ok_or("subnet_invalid_prefix")?;
    let mut direct_lan = false;
    let mut owned = false;
    for line in inventory.lines().filter(|s| !s.trim().is_empty()) {
        let entry = Route::parse(line).ok_or("subnet_unknown_route")?;
        if entry.net.end == u32::MAX && entry.net.start == 0 || !entry.net.overlaps(target) {
            continue;
        }
        if let Some(lan) = lan {
            if entry.dev == Some(lan) {
                if entry.local && entry.net != target {
                    // INPUT denies all local addresses inside a whole-LAN publication.
                    continue;
                }
                if entry.direct
                    && entry.link
                    && entry.proto == Some("kernel")
                    && entry.net.covers(target)
                {
                    direct_lan = true;
                    continue;
                }
            }
        } else if !owned && owned_metric.is_some_and(|m| entry.is_owned(target, tun, m)) {
            owned = true;
            continue;
        }
        return Err("subnet_route_conflict");
    }
    if lan.is_some() && !direct_lan {
        return Err("subnet_lan_not_connected");
    }
    if owned_metric.is_some() && !owned {
        return Err("subnet_route_lost");
    }
    Ok(())
}

// A policy table containing only a default would bypass a more-specific
// route in main. A forwarding decision using fwmark/uid/source selectors
// cannot be proven from a single route-get lookup, so fail closed on any
// nonstandard rule before the ordinary local -> main path.
pub(super) fn check_rules(rules: &str) -> OsResult<()> {
    let mut rows = rules.lines().filter(|row| !row.trim().is_empty());
    for (priority, name, number) in [("0:", "local", "255"), ("32766:", "main", "254")] {
        let row = rows.next().ok_or("subnet_policy_conflict")?;
        let mut words = row.split_ascii_whitespace();
        if !words
            .by_ref()
            .take(4)
            .eq([priority, "from", "all", "lookup"])
            || !words
                .next()
                .is_some_and(|value| value == name || value == number)
            || words.next().is_some()
        {
            return Err("subnet_policy_conflict");
        }
    }
    Ok(())
}
