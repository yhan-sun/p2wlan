//! Explicit user-selected routes, owned by one daemon and scoped to its TUN.
use std::sync::Arc;

use crate::config::{Config, SubnetConfig};
use crate::subnet_policy::{SubnetPolicy, SubnetPrefix};
use crate::subnet_status::SubnetStatus;

pub(crate) struct PreparedSubnet {
    pub(crate) status: Arc<SubnetStatus>,
    pub(crate) policy: Option<Arc<SubnetPolicy>>,
}

impl PreparedSubnet {
    pub(crate) fn prepare(
        config: &Config,
        system_tun: bool,
        diagnostic_capture: bool,
    ) -> Option<Self> {
        if config.network.network_id != "default" {
            return None;
        }
        let setup = config.network.subnet.as_ref();
        let supported = cfg!(all(target_os = "linux", not(target_env = "ohos")))
            && system_tun
            && !config.network.manual
            && config.network.tcp_direct.is_none()
            && !diagnostic_capture;
        let status = SubnetStatus::new(setup, supported);
        let policy = setup.filter(|_| supported).and_then(|setup| {
            let prefix = SubnetPrefix::private(setup.prefix(), &config.network.cidr);
            if prefix.is_none() {
                status.mark("conflict", Some("invalid_prefix"));
            }
            if let SubnetConfig::Client {
                gateway_device_id, ..
            } = setup
            {
                if gateway_device_id.is_empty()
                    || gateway_device_id == &config.node.node_id
                    || gateway_device_id.len() > 128
                {
                    status.mark("conflict", Some("invalid_gateway"));
                    return None;
                }
            }
            prefix.map(|prefix| {
                Arc::new(SubnetPolicy::new(
                    prefix,
                    matches!(setup, SubnetConfig::Client { .. }),
                ))
            })
        });
        Some(Self { status, policy })
    }
}

#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
#[path = "subnet_runtime/linux.rs"]
mod linux;
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
pub(crate) use linux::run;
