use super::Config;
use serde::{Deserialize, Serialize};
use std::num::NonZeroU32;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AutomaticMtu {
    Auto,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum MtuMode {
    Auto(AutomaticMtu),
    Fixed(FixedMtu),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct FixedMtu(u16);

impl TryFrom<u16> for FixedMtu {
    type Error = &'static str;

    fn try_from(value: u16) -> Result<Self, Self::Error> {
        if (576..=65503).contains(&value) {
            Ok(Self(value))
        } else {
            Err("fixed MTU must be between 576 and 65503")
        }
    }
}

impl From<FixedMtu> for u16 {
    fn from(value: FixedMtu) -> Self {
        value.0
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FecMode {
    #[default]
    Auto,
    Off,
    Light,
    Strong,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CompressionMode {
    #[default]
    Auto,
    Off,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RelayTransportMode {
    #[default]
    AutoUdpFirst,
    TlsOnly,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct TransportConfig {
    pub mtu_mode: MtuMode,
    pub enable_mss_clamping: bool,
    pub fec_mode: FecMode,
    pub compression: CompressionMode,
    pub enable_qos: bool,
    pub max_tx_mbps: Option<NonZeroU32>,
    pub relay_transport: RelayTransportMode,
}

impl Default for TransportConfig {
    fn default() -> Self {
        Self {
            mtu_mode: MtuMode::Auto(AutomaticMtu::Auto),
            enable_mss_clamping: true,
            fec_mode: FecMode::default(),
            compression: CompressionMode::default(),
            enable_qos: true,
            max_tx_mbps: None,
            relay_transport: RelayTransportMode::default(),
        }
    }
}

impl Config {
    /// Apply explicit, non-persistent launch preferences. Re-registration can
    /// persist assigned IP/credentials during this process, but that save
    /// must retain the original profile's selected transport preferences.
    pub fn apply_runtime_transport_overrides(
        &mut self,
        fec: Option<FecMode>,
        compression: Option<CompressionMode>,
        qos: Option<bool>,
    ) {
        if let Some(mode) = fec {
            self.runtime_transport_original
                .0
                .get_or_insert(self.transport.fec_mode);
            self.transport.fec_mode = mode;
        }
        if let Some(mode) = compression {
            self.runtime_transport_original
                .1
                .get_or_insert(self.transport.compression);
            self.transport.compression = mode;
        }
        if let Some(enabled) = qos {
            self.runtime_transport_original
                .2
                .get_or_insert(self.transport.enable_qos);
            self.transport.enable_qos = enabled;
        }
    }

    pub(super) fn restore_profile_transport_values(&mut self) {
        let (fec, compression, qos) = std::mem::take(&mut self.runtime_transport_original);
        if let Some(mode) = fec {
            self.transport.fec_mode = mode;
        }
        if let Some(mode) = compression {
            self.transport.compression = mode;
        }
        if let Some(enabled) = qos {
            self.transport.enable_qos = enabled;
        }
    }

    pub fn tun_mtu(&self) -> u32 {
        match self.transport.mtu_mode {
            MtuMode::Auto(_) => self.network.mtu,
            MtuMode::Fixed(value) => u32::from(value.0),
        }
    }
}
