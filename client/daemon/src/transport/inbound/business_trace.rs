//! Presentation of already qualified business ingress facts, never admission.
use super::{wire_fingerprint, Ipv4Packet};
use crate::connection_timeline::ConnectionTimeline;
use crate::peer::{HardHardBusinessAttributionIdentity, NetworkPath};
use std::cell::OnceCell;

pub(super) struct FirstBusinessTrace<'a> {
    pub(super) peer_id: &'a str,
    pub(super) generation: u64,
    pub(super) path: NetworkPath,
    pub(super) ingress_label: &'a str,
    pub(super) relay_id: Option<&'a str>,
    pub(super) relay_connection_id: Option<u64>,
    pub(super) counter: Option<u64>,
    pub(super) bytes: &'a [u8],
    pub(super) usable: bool,
    pub(super) attribution: Option<HardHardBusinessAttributionIdentity>,
}

impl FirstBusinessTrace<'_> {
    pub(super) fn publish(self, timeline: &ConnectionTimeline) {
        let scope = format!("peer:{}:{}", self.peer_id, self.generation);
        let path = match self.path {
            NetworkPath::Relay => "relay",
            NetworkPath::TcpDirect => "tcp_direct",
            NetworkPath::Direct => "direct",
        };
        let relay_key = self
            .relay_connection_id
            .map_or_else(|| "none".to_owned(), |id| id.to_string());
        let key = format!(
            "path={path} relay_connection_id={relay_key} business_identity={:?} usable={}",
            self.attribution, self.usable
        );
        // The two milestones retain their independent original identities and
        // ordering. Share only this packet's formatted detail, not first state.
        let detail = OnceCell::<String>::new();
        let render = || self.render(&relay_key);
        timeline.emit_first_scoped_with_lazy_detail(
            &scope,
            &key,
            "business_ingress_observed",
            Some(path),
            Some(if self.usable {
                "first_usable_recorded"
            } else {
                "first_usable_not_recorded"
            }),
            || Some(detail.get_or_init(render).clone()),
            self.attribution,
        );
        timeline.emit_first_scoped_with_lazy_detail(
            &scope,
            "first_real_business_ingress",
            "first_real_business_ingress",
            Some(path),
            (!self.usable).then_some("first_usable_gate_rejected"),
            || Some(detail.into_inner().unwrap_or_else(render)),
            None,
        );
    }

    fn render(&self, relay_key: &str) -> String {
        #[cfg(test)]
        let _ = super::FIRST_BUSINESS_DETAIL_CALLS
            .try_with(|calls| calls.fetch_add(1, std::sync::atomic::Ordering::Relaxed));
        let ip = Ipv4Packet::new(self.bytes)
            .map(|packet| {
                format!(
                    "protocol={} src={} dst={}",
                    packet.protocol(),
                    packet.src_addr(),
                    packet.dst_addr()
                )
            })
            .unwrap_or_else(|_| "protocol=unknown src=unknown dst=unknown".to_owned());
        format!(
            "peer={} generation={} path_id={} relay_id={} relay_connection_id={relay_key} counter={} bytes={} {ip} overlay_fp={:016x} usable_recorded={}",
            self.peer_id, self.generation, self.ingress_label, self.relay_id.unwrap_or("none"),
            self.counter.map_or_else(|| "none".to_owned(), |counter| counter.to_string()),
            self.bytes.len(), wire_fingerprint(self.bytes), self.usable,
        )
    }
}
