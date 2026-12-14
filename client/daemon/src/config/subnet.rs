use serde::{Deserialize, Serialize};

/// Opt-in only; the unconfigured daemon never installs a physical LAN route.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "role", rename_all = "snake_case", deny_unknown_fields)]
pub enum SubnetConfig {
    Client {
        prefix: String,
        gateway_device_id: String,
    },
    Gateway {
        prefix: String,
        lan_interface: String,
    },
}

impl SubnetConfig {
    pub(crate) fn prefix(&self) -> &str {
        match self {
            Self::Client { prefix, .. } | Self::Gateway { prefix, .. } => prefix,
        }
    }

    pub(crate) fn role(&self) -> &'static str {
        match self {
            Self::Client { .. } => "client",
            Self::Gateway { .. } => "gateway",
        }
    }
}
