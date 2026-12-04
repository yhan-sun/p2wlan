#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
impl RouteManager {
    pub fn add_cidr_route(&self, cidr: &str) -> crate::Result<()> {
        if std::env::var("P2WLAN_DISABLE_TUN").as_deref() == Ok("1") {
            return Ok(());
        }

        let ownership_key = parse_cidr_to_ip_mask(cidr)
            .ok_or_else(|| crate::DaemonError::Network(format!("invalid IPv4 route: {cidr}")))?;
        let interface = self.interface();
        let route_line = self.runner.route_show(cidr)?;
        match linux_route_state(cidr, &route_line) {
            LinuxRoute::Direct(dev) if dev == interface => return Ok(()),
            LinuxRoute::Missing => {}
            _ => {
                return Err(crate::DaemonError::Network(format!(
                    "routing conflict: existing route for {cidr} is not a direct route on {interface}: {route_line}"
                )));
            }
        }

        info!("Adding route for {cidr} via {}", interface);
        let success = self.runner.route_add(cidr, &interface)?;

        if !success {
            return Err(crate::DaemonError::Network(format!(
                "ip route add failed for {cidr}"
            )));
        }

        // Only after a successful `ip route add` do we record ownership.
        if let Ok(mut added) = self.routes_added.lock() {
            if !added.contains(&ownership_key) {
                added.push(ownership_key);
            }
        }

        Ok(())
    }

    pub fn cleanup(&self) {
        if std::env::var("P2WLAN_DISABLE_TUN").as_deref() == Ok("1") {
            return;
        }

        for (ip, mask) in self.owned_routes() {
            self.remove_cidr_route(&format!("{}/{}", ip, ip_mask_to_prefix(mask)));
        }
    }

    /// Read the live system routing table for `cidr` and report its state.
    pub fn describe_overlay_route(&self, cidr: &str) -> RouteObservation {
        let expected = self.interface();
        let (state, actual) = match self
            .runner
            .route_show(cidr)
            .as_deref()
            .map(|line| linux_route_state(cidr, line))
        {
            Ok(LinuxRoute::Missing) => (RouteState::Missing, None),
            Ok(LinuxRoute::Direct(dev)) if dev == expected => {
                (RouteState::Installed, Some(dev.to_string()))
            }
            Ok(LinuxRoute::Direct(dev)) => (RouteState::Conflict, Some(dev.to_string())),
            Ok(LinuxRoute::Other) => (RouteState::Conflict, None),
            Err(_) => (RouteState::Unknown, None),
        };
        RouteObservation {
            cidr: cidr.to_string(),
            expected_interface: expected,
            actual_interface: actual,
            state,
            owned: self.owns_cidr(cidr),
        }
    }

    /// Remove only this process's owned route for `cidr`.
    pub fn remove_cidr_route(&self, cidr: &str) {
        if std::env::var("P2WLAN_DISABLE_TUN").as_deref() == Ok("1") {
            return;
        }
        if !self.owns_cidr(cidr) {
            return;
        }
        let interface = self.interface();
        let route = match self.runner.route_show(cidr) {
            Ok(line) => line,
            Err(error) => {
                tracing::warn!("Could not verify owned route {cidr} before cleanup: {error}");
                return;
            }
        };
        match linux_route_state(cidr, &route) {
            LinuxRoute::Direct(dev) if dev == interface => {
                if !matches!(self.runner.route_del(cidr, &interface), Ok(true)) {
                    tracing::warn!("Could not remove owned route {cidr} via {interface}");
                    return;
                }
            }
            // Do not send a delete for a route replaced or moved by another owner.
            LinuxRoute::Missing | LinuxRoute::Direct(_) => {}
            LinuxRoute::Other => return,
        }
        if let Some(key) = parse_cidr_to_ip_mask(cidr) {
            if let Ok(mut added) = self.routes_added.lock() {
                added.retain(|owned| *owned != key);
            }
        }
    }
}

#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
#[derive(Debug, PartialEq, Eq)]
enum LinuxRoute<'a> {
    Missing,
    Direct(&'a str),
    Other,
}

/// Linux and OpenWrt do not share a universally available JSON output mode.
/// Accept only one direct IPv4 route and a single exact `dev` field.
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
fn linux_route_state<'a>(cidr: &str, output: &'a str) -> LinuxRoute<'a> {
    let mut lines = output.lines().filter(|line| !line.trim().is_empty());
    let Some(line) = lines.next() else {
        return LinuxRoute::Missing;
    };
    if lines.next().is_some() {
        return LinuxRoute::Other;
    }
    let mut fields = line.split_whitespace();
    let prefix = match fields.next() {
        Some("unicast") => fields.next(),
        prefix => prefix,
    };
    let route_key = prefix.and_then(|value| {
        parse_cidr_to_ip_mask(value).or_else(|| {
            value
                .parse::<Ipv4Addr>()
                .ok()
                .map(|ip| (ip, Ipv4Addr::BROADCAST))
        })
    });
    if route_key.is_none() || route_key != parse_cidr_to_ip_mask(cidr) {
        return LinuxRoute::Other;
    }
    let mut dev = None;
    while let Some(field) = fields.next() {
        match field {
            "dev" if dev.is_none() => {
                dev = fields.next();
                if dev.is_none() {
                    return LinuxRoute::Other;
                }
            }
            "dev" | "via" | "nexthop" | "nhid" => return LinuxRoute::Other,
            _ => {}
        }
    }
    dev.map_or(LinuxRoute::Other, LinuxRoute::Direct)
}
