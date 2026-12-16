use std::sync::{Arc, Mutex};
use std::time::Instant;

use serde::{Deserialize, Serialize};

use crate::config::SubnetConfig;
use crate::rooms::RoomSendPermit;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SubnetStatusView {
    state: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    role: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    prefix: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    gateway_device_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    remaining_seconds: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reason: Option<String>,
}

pub(crate) struct SubnetStatus {
    view: SubnetStatusView,
    live: Mutex<LiveStatus>,
}

struct LiveStatus {
    state: &'static str,
    reason: Option<&'static str>,
    active: Option<(RoomSendPermit, Instant)>,
}

impl SubnetStatus {
    pub(crate) fn new(config: Option<&SubnetConfig>, supported: bool) -> Arc<Self> {
        let state = if !supported {
            "unsupported"
        } else if config.is_some() {
            "waiting"
        } else {
            "off"
        };
        Arc::new(Self {
            view: SubnetStatusView {
                state: state.into(),
                role: config.map(|value| value.role().into()),
                prefix: config.map(|value| value.prefix().into()),
                gateway_device_id: config.and_then(|config| match config {
                    SubnetConfig::Client {
                        gateway_device_id, ..
                    } => Some(gateway_device_id.clone()),
                    SubnetConfig::Gateway { .. } => None,
                }),
                remaining_seconds: None,
                reason: None,
            },
            live: Mutex::new(LiveStatus {
                state,
                reason: None,
                active: None,
            }),
        })
    }

    pub(crate) fn mark(&self, state: &'static str, reason: Option<&'static str>) {
        if let Ok(mut live) = self.live.lock() {
            *live = LiveStatus {
                state,
                reason,
                active: None,
            };
        }
    }

    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
    pub(crate) fn active(&self, permit: RoomSendPermit, deadline: Instant) {
        if let Ok(mut live) = self.live.lock() {
            *live = LiveStatus {
                state: "active",
                reason: None,
                active: Some((permit, deadline)),
            };
        }
    }

    pub(crate) fn view(&self) -> SubnetStatusView {
        let mut view = self.view.clone();
        if let Ok(live) = self.live.lock() {
            view.state = live.state.into();
            view.reason = live.reason.map(str::to_owned);
            if let Some((permit, deadline)) = &live.active {
                let remaining = deadline.saturating_duration_since(Instant::now()).as_secs();
                if remaining > 0 && permit.is_valid() {
                    view.remaining_seconds = Some(remaining.min(30));
                } else {
                    view.state = "stale".into();
                }
            }
        } else {
            view.state = "stale".into();
        }
        view
    }
}
