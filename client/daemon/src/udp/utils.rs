fn socket_pool_is_eligible(report: &CandidateGatherReport) -> bool {
    let profile = &report.nat_profile;
    let pool_only_mapping = profile.mapping_behavior == MappingBehavior::Unknown
        && profile.public_endpoint.is_some()
        && profile
            .observations
            .iter()
            .all(|obs| obs.mapped_address.is_none());
    !profile.udp_blocked
        && (profile.mapping_behavior == MappingBehavior::AddressOrPortDependent
            || pool_only_mapping)
}

fn pool_stun_servers(
    stun_servers: &[SocketAddr],
    local_addr: Option<SocketAddr>,
) -> Vec<SocketAddr> {
    let Some(local_addr) = local_addr else {
        return Vec::new();
    };
    stun_servers
        .iter()
        .copied()
        .filter(|server| server.is_ipv4() == local_addr.is_ipv4())
        .take(SOCKET_POOL_STUN_OBSERVERS_PER_SOCKET)
        .collect()
}

fn is_ignorable_udp_receive_error(error: &std::io::Error) -> bool {
    if matches!(
        error.kind(),
        std::io::ErrorKind::ConnectionReset
            | std::io::ErrorKind::ConnectionRefused
            | std::io::ErrorKind::ConnectionAborted
    ) {
        return true;
    }

    #[cfg(target_os = "windows")]
    {
        // Unconnected UDP sockets receive async ICMP/route errors as per-datagram
        // WSA errors (10051..10065, 10040); clearing the error leaves the socket usable.
        matches!(
            error.raw_os_error(),
            Some(10040 | 10051 | 10052 | 10053 | 10054 | 10061 | 10064 | 10065)
        )
    }

    #[cfg(unix)]
    {
        // Async ICMP/NDP/PMTU failures on an unconnected multi-peer UDP socket
        // (for example macOS EHOSTUNREACH errno 65) affect one peer probe/send,
        // not the bound file descriptor itself.
        matches!(
            error.raw_os_error(),
            Some(
                libc::ECONNRESET
                    | libc::ECONNREFUSED
                    | libc::ECONNABORTED
                    | libc::EHOSTUNREACH
                    | libc::ENETUNREACH
                    | libc::EHOSTDOWN
                    | libc::ENETRESET
                    | libc::EMSGSIZE
                    | libc::EPROTO
            )
        )
    }

    #[cfg(all(not(unix), not(target_os = "windows")))]
    {
        let _ = error;
        false
    }
}

#[cfg(test)]
mod receive_error_tests {
    use super::is_ignorable_udp_receive_error;

    #[test]
    fn transient_udp_receive_errors_are_ignored_while_fd_errors_remain_fatal() {
        #[cfg(unix)]
        {
            for errno in [
                libc::EHOSTUNREACH,
                libc::ENETUNREACH,
                libc::EHOSTDOWN,
                libc::ENETRESET,
                libc::ECONNRESET,
                libc::ECONNREFUSED,
                libc::EMSGSIZE,
                libc::EPROTO,
            ] {
                let err = std::io::Error::from_raw_os_error(errno);
                assert!(
                    is_ignorable_udp_receive_error(&err),
                    "expected errno {errno} ({err}) to be ignored"
                );
            }
            for fatal in [libc::EBADF, libc::EINVAL, libc::ENOTSOCK] {
                let err = std::io::Error::from_raw_os_error(fatal);
                assert!(
                    !is_ignorable_udp_receive_error(&err),
                    "expected fatal errno {fatal} ({err}) not to be ignored"
                );
            }
        }
        let reset = std::io::Error::from(std::io::ErrorKind::ConnectionReset);
        assert!(is_ignorable_udp_receive_error(&reset));
        let other = std::io::Error::other("unexpected");
        assert!(!is_ignorable_udp_receive_error(&other));
    }
}

fn is_authenticated_punch_candidate(data: &[u8]) -> bool {
    data.len() >= 5
        && data.starts_with(&[0x50, 0x4e, 0x43, 0x48])
        && matches!(data[4], 2 | OPAQUE_PUNCH_VERSION)
}

fn stun_transaction_id(data: &[u8]) -> Option<StunTransactionId> {
    if data.len() < 20 || data[0] & 0xc0 != 0 {
        return None;
    }
    if u32::from_be_bytes(data[4..8].try_into().ok()?) != MAGIC_COOKIE {
        return None;
    }
    let declared_len = u16::from_be_bytes(data[2..4].try_into().ok()?) as usize;
    if data.len() < 20 + declared_len {
        return None;
    }
    data[8..20].try_into().ok()
}
