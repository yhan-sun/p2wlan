//! Data plane packet pump.
//!
//! This module is the seam between the virtual interface and the peer routing
//! table. It reads raw IP packets from TUN, resolves the destination virtual IP
//! to a peer, and emits outbound peer packets. The outbound side is intentionally
//! a channel today; the next layer can consume it with WireGuard + UDP/relay
//! transport without changing TUN packet handling.

use std::net::Ipv4Addr;
use std::sync::Arc;

use p2pnet_tun::{IpPacket, VirtualInterface};
use tokio::sync::mpsc;
use tokio::sync::RwLock;
use tracing::{debug, trace, warn};

use crate::acl::AclEngine;
use crate::error::{DaemonError, Result};
use crate::peer::PeerManager;
use crate::request_carriage::{RawOutboundSink, RawRequestDelivery, RequestBinding};

#[path = "dataplane/ingress_evidence.rs"]
mod ingress_evidence;
pub(crate) use ingress_evidence::PacketIngressEvidence;

include!("dataplane/core.rs");
include!("dataplane/subnet.rs");
#[cfg(test)]
#[path = "dataplane/subnet_tests.rs"]
mod subnet_tests;
include!("dataplane/normalization.rs");
include!("dataplane/logging.rs");
include!("dataplane/profiling.rs");

#[path = "dataplane/fast_profile.rs"]
mod fast_profile;
pub(crate) use fast_profile::{DeferredFastProfile, FastProfileStage};
#[path = "dataplane/crypto_profile.rs"]
mod crypto_profile;
pub(crate) use crypto_profile::{record_crypto_profile, CryptoProfileStage, DeferredCryptoProfile};
#[path = "dataplane/preparation_profile.rs"]
mod preparation_profile;
pub(crate) use preparation_profile::{
    DeferredOutboundPreparationProfile, OutboundPreparationStage,
};

#[cfg(test)]
mod tests {
    include!("dataplane/tests.rs");
}

#[cfg(test)]
mod room_connectivity_tests {
    include!("dataplane/room_connectivity_tests.rs");
}

#[cfg(test)]
mod resource_capture_admission_wait_tests {
    include!("dataplane/resource_capture_admission_wait_tests.rs");
}

#[cfg(test)]
#[path = "dataplane/resource_residency_tests.rs"]
mod resource_residency_tests;

#[cfg(test)]
#[path = "dataplane/rx_ownership_tests.rs"]
mod rx_ownership_tests;

#[cfg(test)]
#[path = "dataplane/fast_profile_test_gate.rs"]
pub(crate) mod fast_profile_test_gate;
