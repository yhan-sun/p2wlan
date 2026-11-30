// Stateless IPv4 TCP MSS clamping to prevent Path MTU blackholes on tunnel paths.

const MIN_IPV4_HEADER_LEN: usize = 20;
const MIN_TCP_HEADER_LEN: usize = 20;
const MIN_CLAMPED_MSS: u16 = 536;
const RELAY_SAFE_IP_MTU: u16 = 1380;
const TCP_FLAG_SYN: u8 = 0x02;
const TCP_OPT_EOL: u8 = 0;
const TCP_OPT_NOP: u8 = 1;
const TCP_OPT_MSS: u8 = 2;
const TCP_OPT_MSS_LEN: usize = 4;

/// Clamp the IPv4 TCP SYN / SYN-ACK Maximum Segment Size option down to
/// `max_ip_mtu - 40` (or no lower than `MIN_CLAMPED_MSS`) with exact RFC 1624
/// checksum adjustment. Returns `true` if the packet was modified.
pub(crate) fn clamp_ipv4_tcp_mss(packet: &mut [u8], max_ip_mtu: u16) -> bool {
    if packet.len() < MIN_IPV4_HEADER_LEN + MIN_TCP_HEADER_LEN {
        return false;
    }
    if (packet[0] >> 4) != 4 {
        return false;
    }
    let ihl = ((packet[0] & 0x0f) as usize) * 4;
    if ihl < MIN_IPV4_HEADER_LEN {
        return false;
    }
    let ip_total_len = u16::from_be_bytes([packet[2], packet[3]]) as usize;
    if ip_total_len > packet.len() || ip_total_len < ihl + MIN_TCP_HEADER_LEN {
        return false;
    }
    // Skip non-initial fragments (fragment offset != 0) and non-TCP packets.
    let frag_field = u16::from_be_bytes([packet[6], packet[7]]);
    if (frag_field & 0x1fff) != 0 || packet[9] != 6 {
        return false;
    }
    let tcp = &mut packet[ihl..ip_total_len];
    let data_offset = ((tcp[12] >> 4) as usize) * 4;
    if data_offset < MIN_TCP_HEADER_LEN || data_offset > tcp.len() {
        return false;
    }
    if (tcp[13] & TCP_FLAG_SYN) == 0 {
        return false;
    }

    let max_mss = max_ip_mtu.saturating_sub((MIN_IPV4_HEADER_LEN + MIN_TCP_HEADER_LEN) as u16);
    if max_mss < MIN_CLAMPED_MSS {
        return false;
    }

    let opts = &tcp[MIN_TCP_HEADER_LEN..data_offset];
    let mut offset = 0usize;
    let mut mss_offset = None;
    let mut old_mss = 0u16;
    while offset < opts.len() {
        let kind = opts[offset];
        match kind {
            TCP_OPT_EOL => break,
            TCP_OPT_NOP => {
                offset += 1;
            }
            _ => {
                if offset + 1 >= opts.len() {
                    break;
                }
                let opt_len = opts[offset + 1] as usize;
                if opt_len < 2 || offset + opt_len > opts.len() {
                    break;
                }
                if kind == TCP_OPT_MSS && opt_len == TCP_OPT_MSS_LEN {
                    old_mss = u16::from_be_bytes([opts[offset + 2], opts[offset + 3]]);
                    mss_offset = Some(MIN_TCP_HEADER_LEN + offset + 2);
                    break;
                }
                offset += opt_len;
            }
        }
    }

    let Some(mss_offset) = mss_offset else {
        return false;
    };
    if old_mss <= max_mss {
        return false;
    }

    let new_bytes = max_mss.to_be_bytes();
    tcp[mss_offset] = new_bytes[0];
    tcp[mss_offset + 1] = new_bytes[1];

    let old_csum = u16::from_be_bytes([tcp[16], tcp[17]]);
    // RFC 1071 checksum words are 16-bit aligned from TCP header offset 0;
    // swap bytes when NOP padding shifted the 2-byte MSS value onto an odd offset.
    let new_csum = if (mss_offset & 1) == 0 {
        rfc1624_replace_u16(old_csum, old_mss, max_mss)
    } else {
        rfc1624_replace_u16(old_csum, old_mss.swap_bytes(), max_mss.swap_bytes())
    };
    let csum_bytes = new_csum.to_be_bytes();
    tcp[16] = csum_bytes[0];
    tcp[17] = csum_bytes[1];
    true
}

fn rfc1624_replace_u16(old_checksum: u16, old_val: u16, new_val: u16) -> u16 {
    let sum = (!old_checksum as u32) + ((!old_val) as u16 as u32) + (new_val as u32);
    let folded = (sum & 0xffff) + (sum >> 16);
    let folded = (folded & 0xffff) + (folded >> 16);
    !(folded as u16)
}

#[cfg(test)]
mod mss_tests {
    use super::clamp_ipv4_tcp_mss;

    fn tcp_checksum(packet: &[u8]) -> u16 {
        let ihl = ((packet[0] & 0x0f) as usize) * 4;
        let total = u16::from_be_bytes([packet[2], packet[3]]) as usize;
        let tcp = &packet[ihl..total];
        let mut sum = 0u32;
        sum += u16::from_be_bytes([packet[12], packet[13]]) as u32;
        sum += u16::from_be_bytes([packet[14], packet[15]]) as u32;
        sum += u16::from_be_bytes([packet[16], packet[17]]) as u32;
        sum += u16::from_be_bytes([packet[18], packet[19]]) as u32;
        sum += 6u32;
        sum += tcp.len() as u32;
        let mut i = 0usize;
        while i + 1 < tcp.len() {
            sum += u16::from_be_bytes([tcp[i], tcp[i + 1]]) as u32;
            i += 2;
        }
        if i < tcp.len() {
            sum += (tcp[i] as u32) << 8;
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xffff) + (sum >> 16);
        }
        !(sum as u16)
    }

    fn build_ipv4_tcp_syn(flags: u8, options: &[u8]) -> Vec<u8> {
        let mut padded_opts = options.to_vec();
        while !padded_opts.len().is_multiple_of(4) {
            padded_opts.push(0);
        }
        let tcp_len = 20 + padded_opts.len();
        let total_len = 20 + tcp_len;
        let mut pkt = vec![0u8; total_len];
        pkt[0] = 0x45;
        pkt[2..4].copy_from_slice(&(total_len as u16).to_be_bytes());
        pkt[8] = 64;
        pkt[9] = 6;
        pkt[12..16].copy_from_slice(&[10, 20, 0, 1]);
        pkt[16..20].copy_from_slice(&[10, 20, 0, 2]);
        let tcp = &mut pkt[20..];
        tcp[0..2].copy_from_slice(&40000u16.to_be_bytes());
        tcp[2..4].copy_from_slice(&443u16.to_be_bytes());
        tcp[12] = ((tcp_len / 4) as u8) << 4;
        tcp[13] = flags;
        tcp[14..16].copy_from_slice(&65535u16.to_be_bytes());
        tcp[20..].copy_from_slice(&padded_opts);
        let csum = tcp_checksum(&pkt);
        pkt[36..38].copy_from_slice(&csum.to_be_bytes());
        pkt
    }

    #[test]
    fn clamps_even_and_odd_offset_mss_and_preserves_valid_checksum() {
        let mut syn = build_ipv4_tcp_syn(0x02, &[2, 4, 0x05, 0xb4]); // MSS = 1460
        assert!(clamp_ipv4_tcp_mss(&mut syn, 1380));
        assert_eq!(u16::from_be_bytes([syn[42], syn[43]]), 1340);
        assert_eq!(tcp_checksum(&syn), 0);

        let mut odd_syn_ack = build_ipv4_tcp_syn(0x12, &[1, 2, 4, 0x05, 0xb4]); // NOP + MSS at odd offset
        assert!(clamp_ipv4_tcp_mss(&mut odd_syn_ack, 1380));
        assert_eq!(u16::from_be_bytes([odd_syn_ack[43], odd_syn_ack[44]]), 1340);
        assert_eq!(tcp_checksum(&odd_syn_ack), 0);
    }

    #[test]
    fn leaves_smaller_mss_and_non_syn_packets_untouched() {
        let mut small_syn = build_ipv4_tcp_syn(0x02, &[2, 4, 0x05, 0x00]); // MSS = 1280
        let orig = small_syn.clone();
        assert!(!clamp_ipv4_tcp_mss(&mut small_syn, 1380));
        assert_eq!(small_syn, orig);

        let mut ack_only = build_ipv4_tcp_syn(0x10, &[2, 4, 0x05, 0xb4]);
        let ack_orig = ack_only.clone();
        assert!(!clamp_ipv4_tcp_mss(&mut ack_only, 1380));
        assert_eq!(ack_only, ack_orig);
    }
}
