// Subnet dispatch retains the existing queue-to-socket revocation token.
use crate::subnet_policy::{SubnetInbound, SubnetOutbound, SubnetPolicy};

impl<T: VirtualInterface + Send + 'static> DataPlane<T> {
    pub(crate) fn with_subnet_policy(mut self, policy: Arc<SubnetPolicy>) -> Self {
        self.subnet_policy = Some(policy);
        self
    }

    async fn resolve_outbound(
        &self,
        src: &str,
        dst: &str,
    ) -> Option<(String, Option<crate::rooms::RoomSendPermit>, Option<String>)> {
        let route = self
            .subnet_policy
            .as_ref()
            .map_or(SubnetOutbound::Overlay, |rule| {
                rule.outbound(src, dst, self.tun.address())
            });
        match route {
            SubnetOutbound::Deny => None,
            SubnetOutbound::Overlay => {
                Some((self.peers.resolve_virtual_ip(dst).await?, None, None))
            }
            SubnetOutbound::Request { peer, seq, permit } => {
                let connection = self.peers.packet_peer_address(&peer).await?;
                (connection.registration_seq == seq && permit.is_valid()).then_some((
                    peer,
                    Some(permit),
                    Some(connection.virtual_ip),
                ))
            }
            SubnetOutbound::Reply(permit) => {
                let peer = self.peers.resolve_virtual_ip(dst).await?;
                permit.is_valid().then_some((peer, Some(permit), None))
            }
        }
    }

    async fn write_subnet_checked(
        &mut self,
        bytes: &[u8],
        permit: &crate::rooms::RoomSendPermit,
    ) -> Result<Option<usize>> {
        use std::future::Future;
        let mut write = std::pin::pin!(self.tun.write(bytes));
        std::future::poll_fn(|cx| {
            if !permit.is_valid() {
                return std::task::Poll::Ready(Ok(None));
            }
            write.as_mut().poll(cx).map(|result| {
                result
                    .map(Some)
                    .map_err(|e| DaemonError::Network(format!("subnet TUN write failed: {e}")))
            })
        })
        .await
    }

    fn classify_subnet_inbound(
        &self,
        src: &str,
        dst: &str,
        packet: &InboundPacket,
        peer: &crate::peer::PacketPeerAddress,
    ) -> SubnetInbound {
        let decision = self
            .subnet_policy
            .as_ref()
            .map_or(SubnetInbound::Overlay, |rule| {
                rule.inbound(
                    src,
                    dst,
                    self.tun.address(),
                    &packet.peer_id,
                    &peer.virtual_ip,
                    peer.registration_seq,
                )
            });
        if matches!(decision, SubnetInbound::Routed(_))
            && (packet.session_instance.is_none() || packet.from_previous_session)
        {
            SubnetInbound::Deny
        } else {
            decision
        }
    }
}
