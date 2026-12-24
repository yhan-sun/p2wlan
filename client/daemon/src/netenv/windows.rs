//! Read-only IP Helper snapshots. No callback, socket binding or connection
//! state lives here. The existing cached snapshot and lifecycle debounce own
//! sampling, so Windows uses the same recovery path as other desktop hosts.

use std::mem::{size_of, MaybeUninit};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::ptr;

use windows_sys::Win32::Foundation::{ERROR_BUFFER_OVERFLOW, ERROR_SUCCESS};
use windows_sys::Win32::NetworkManagement::IpHelper::{
    FreeMibTable, GetAdaptersAddresses, GetIpForwardTable2, GAA_FLAG_SKIP_ANYCAST,
    GAA_FLAG_SKIP_DNS_SERVER, GAA_FLAG_SKIP_MULTICAST, IF_TYPE_PROP_VIRTUAL,
    IF_TYPE_SOFTWARE_LOOPBACK, IF_TYPE_TUNNEL, IP_ADAPTER_ADDRESSES_LH,
    IP_ADAPTER_UNICAST_ADDRESS_LH, MIB_IPFORWARD_ROW2, MIB_IPFORWARD_TABLE2,
};
use windows_sys::Win32::NetworkManagement::Ndis::IfOperStatusUp;
use windows_sys::Win32::Networking::WinSock::{
    AF_INET, AF_INET6, AF_UNSPEC, SOCKADDR_IN, SOCKADDR_IN6, SOCKADDR_INET, SOCKET_ADDRESS,
};

use super::network_signature::{self, WindowsAdapter, WindowsDefaultRoute};

const MAX_ADAPTER_BYTES: usize = 1024 * 1024;
const MAX_ADAPTERS: usize = 256;
const MAX_ADDRESSES: usize = 4096;
const MAX_ROUTES: usize = 16384;

pub(super) fn network_signature(excluded: &[String]) -> Option<Vec<String>> {
    let adapters = adapters()?;
    let routes = default_routes()?;
    Some(network_signature::windows_signature(
        &adapters, &routes, excluded,
    ))
}

// Using the native structure as allocation element preserves its alignment on
// every Windows target. Vec owns and frees the buffer on every return path.
struct AdapterBuffer {
    storage: Vec<MaybeUninit<IP_ADAPTER_ADDRESSES_LH>>,
    bytes: usize,
}

impl AdapterBuffer {
    fn new(bytes: usize) -> Option<Self> {
        if bytes == 0 || bytes > MAX_ADAPTER_BYTES {
            return None;
        }
        let elements = bytes.div_ceil(size_of::<IP_ADAPTER_ADDRESSES_LH>());
        let mut storage = Vec::new();
        storage.try_reserve_exact(elements).ok()?;
        storage.resize_with(elements, MaybeUninit::zeroed);
        Some(Self { storage, bytes })
    }

    fn pointer(&mut self) -> *mut IP_ADAPTER_ADDRESSES_LH {
        self.storage.as_mut_ptr().cast()
    }

    // Only called for the native integer/pointer structures filled by IP
    // Helper, or u16. Copying avoids creating references into a linked buffer.
    fn read<T: Copy>(&self, pointer: *const T) -> Option<T> {
        let offset = (pointer as usize).checked_sub(self.storage.as_ptr() as usize)?;
        if offset.checked_add(size_of::<T>())? > self.bytes {
            return None;
        }
        // SAFETY: the pointer lies entirely in our initialized owned buffer;
        // every caller uses a native structure with no invalid bit patterns.
        Some(unsafe { ptr::read_unaligned(pointer) })
    }

    fn name(&self, pointer: *const u16) -> Option<String> {
        let mut name = Vec::new();
        for offset in 0..257 {
            let codepoint = self.read(pointer.wrapping_add(offset))?;
            if codepoint == 0 {
                return Some(String::from_utf16_lossy(&name));
            }
            name.push(codepoint);
        }
        None
    }

    fn address(&self, address: SOCKET_ADDRESS) -> Option<IpAddr> {
        let length = usize::try_from(address.iSockaddrLength).ok()?;
        let family = self.read(address.lpSockaddr.cast::<u16>())?;
        match family {
            AF_INET if length >= size_of::<SOCKADDR_IN>() => {
                let value = self.read(address.lpSockaddr.cast::<SOCKADDR_IN>())?;
                // SAFETY: AF_INET identifies the IPv4 address union member.
                Some(IpAddr::V4(Ipv4Addr::from(
                    unsafe { value.sin_addr.S_un.S_addr }.to_ne_bytes(),
                )))
            }
            AF_INET6 if length >= size_of::<SOCKADDR_IN6>() => {
                let value = self.read(address.lpSockaddr.cast::<SOCKADDR_IN6>())?;
                // SAFETY: AF_INET6 identifies the IPv6 byte representation.
                Some(IpAddr::V6(Ipv6Addr::from(unsafe {
                    value.sin6_addr.u.Byte
                })))
            }
            _ => None,
        }
    }
}

fn adapters() -> Option<Vec<WindowsAdapter>> {
    let mut bytes = 15 * 1024;
    // DHCP can change the required buffer between calls. Bound both memory
    // and retries instead of blocking a lifecycle sampler indefinitely.
    for _ in 0..3 {
        let mut buffer = AdapterBuffer::new(bytes)?;
        let mut supplied = bytes as u32;
        // SAFETY: writable aligned allocation of supplied bytes; no callback
        // or pointer escapes this synchronous IP Helper invocation.
        let result = unsafe {
            GetAdaptersAddresses(
                AF_UNSPEC as u32,
                GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER,
                ptr::null(),
                buffer.pointer(),
                &mut supplied,
            )
        };
        if result == ERROR_BUFFER_OVERFLOW {
            bytes = supplied as usize;
            continue;
        }
        if result != ERROR_SUCCESS {
            return None;
        }
        buffer.bytes = buffer.bytes.min(supplied as usize);
        return read_adapters(&mut buffer);
    }
    None
}

fn read_adapters(buffer: &mut AdapterBuffer) -> Option<Vec<WindowsAdapter>> {
    let mut result = Vec::new();
    let mut current = buffer.pointer();
    let mut address_count = 0;
    let mut adapter_count = 0;
    while !current.is_null() {
        if adapter_count >= MAX_ADAPTERS {
            return None;
        }
        adapter_count += 1;
        let adapter = buffer.read(current)?;
        let name = buffer.name(adapter.FriendlyName)?;
        let mut addresses = Vec::new();
        let mut address = adapter.FirstUnicastAddress;
        while !address.is_null() {
            address_count += 1;
            if address_count > MAX_ADDRESSES {
                return None;
            }
            let unicast: IP_ADAPTER_UNICAST_ADDRESS_LH = buffer.read(address)?;
            if let Some(ip) = buffer.address(unicast.Address) {
                addresses.push((ip, unicast.OnLinkPrefixLength));
            }
            address = unicast.Next;
        }
        let network = adapter.NetworkGuid;
        result.push(WindowsAdapter {
            name,
            // SAFETY: Value is the documented full-width LUID representation.
            luid: unsafe { adapter.Luid.Value },
            up: adapter.OperStatus == IfOperStatusUp,
            tunnel: matches!(
                adapter.IfType,
                IF_TYPE_PROP_VIRTUAL | IF_TYPE_SOFTWARE_LOOPBACK | IF_TYPE_TUNNEL
            ),
            network_id: format!(
                "{:08x}-{:04x}-{:04x}-{}",
                network.data1,
                network.data2,
                network.data3,
                hex::encode(network.data4)
            ),
            ipv4_metric: adapter.Ipv4Metric,
            ipv6_metric: adapter.Ipv6Metric,
            addresses,
        });
        current = adapter.Next;
    }
    Some(result)
}

struct RouteTable(*mut MIB_IPFORWARD_TABLE2);

impl Drop for RouteTable {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: GetIpForwardTable2 allocated this table; this guard is
            // its sole owner and outlives every copied row.
            unsafe { FreeMibTable(self.0.cast()) };
        }
    }
}

fn default_routes() -> Option<Vec<WindowsDefaultRoute>> {
    let mut table = RouteTable(ptr::null_mut());
    // SAFETY: output pointer is valid and starts null; RouteTable frees the
    // IP Helper allocation on success and every later early return.
    if unsafe { GetIpForwardTable2(AF_UNSPEC, &mut table.0) } != ERROR_SUCCESS || table.0.is_null()
    {
        return None;
    }
    // SAFETY: a successful IP Helper result contains NumEntries rows. Use a
    // raw field address so a zero-row table never creates a one-row reference.
    let count = unsafe { (*table.0).NumEntries as usize };
    if count > MAX_ROUTES {
        return None;
    }
    let rows = unsafe { ptr::addr_of!((*table.0).Table).cast::<MIB_IPFORWARD_ROW2>() };
    let mut result = Vec::new();
    for index in 0..count {
        // SAFETY: index is inside the API's row count, bounded above, and the
        // allocation remains owned by table throughout this loop.
        let row = unsafe { ptr::read(rows.add(index)) };
        if row.DestinationPrefix.PrefixLength != 0 || row.Loopback != 0 {
            continue;
        }
        let Some((next_hop, scope)) = route_address(row.NextHop) else {
            continue;
        };
        result.push(WindowsDefaultRoute {
            // SAFETY: Value is the documented full-width LUID representation.
            luid: unsafe { row.InterfaceLuid.Value },
            index: row.InterfaceIndex,
            next_hop,
            scope,
            metric: row.Metric,
        });
    }
    Some(result)
}

fn route_address(address: SOCKADDR_INET) -> Option<(IpAddr, u32)> {
    // SAFETY: IP Helper initializes this tagged union; inspect its family
    // before reading the matching IPv4/IPv6 representation.
    unsafe {
        match address.si_family {
            AF_INET => Some((
                IpAddr::V4(Ipv4Addr::from(
                    address.Ipv4.sin_addr.S_un.S_addr.to_ne_bytes(),
                )),
                0,
            )),
            AF_INET6 => Some((
                IpAddr::V6(Ipv6Addr::from(address.Ipv6.sin6_addr.u.Byte)),
                address.Ipv6.Anonymous.sin6_scope_id,
            )),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::mem::align_of;
    use std::ptr;
    use windows_sys::Win32::NetworkManagement::Ndis::NET_LUID_LH;
    use windows_sys::Win32::Networking::WinSock::{
        IN6_ADDR, IN6_ADDR_0, IN_ADDR, IN_ADDR_0, SOCKADDR_IN6_0,
    };

    fn zeroed<T>() -> T {
        // SAFETY: every synthetic native struct here is a C/union layout of
        // integers and raw pointers; all-zero is a valid initialized value.
        unsafe { std::mem::zeroed() }
    }

    fn write_value<T>(buffer: &mut AdapterBuffer, offset: usize, value: T) -> *mut T {
        assert!(offset + size_of::<T>() <= buffer.bytes);
        let pointer = unsafe {
            buffer
                .storage
                .as_mut_ptr()
                .cast::<u8>()
                .add(offset)
                .cast::<T>()
        };
        // SAFETY: offset is checked inside the initialized owned allocation;
        // write_unaligned works for synthetic structures at any offset.
        unsafe { ptr::write_unaligned(pointer, value) };
        pointer
    }

    fn write_utf16(buffer: &mut AdapterBuffer, offset: usize, text: &str) -> *mut u16 {
        let mut units: Vec<u16> = text.encode_utf16().collect();
        units.push(0);
        assert!(offset + units.len() * size_of::<u16>() <= buffer.bytes);
        let pointer = unsafe {
            buffer
                .storage
                .as_mut_ptr()
                .cast::<u8>()
                .add(offset)
                .cast::<u16>()
        };
        for (index, unit) in units.into_iter().enumerate() {
            // SAFETY: each unit is inside the owned initialized buffer.
            unsafe { ptr::write_unaligned(pointer.add(index), unit) };
        }
        pointer
    }

    fn sockaddr_in(address: [u8; 4]) -> SOCKADDR_IN {
        SOCKADDR_IN {
            sin_family: AF_INET,
            sin_port: 0,
            sin_addr: IN_ADDR {
                S_un: IN_ADDR_0 {
                    S_addr: u32::from_ne_bytes(address),
                },
            },
            sin_zero: [0; 8],
        }
    }

    fn sockaddr_in6(address: [u8; 16], scope: u32) -> SOCKADDR_IN6 {
        SOCKADDR_IN6 {
            sin6_family: AF_INET6,
            sin6_port: 0,
            sin6_flowinfo: 0,
            sin6_addr: IN6_ADDR {
                u: IN6_ADDR_0 { Byte: address },
            },
            Anonymous: SOCKADDR_IN6_0 {
                sin6_scope_id: scope,
            },
        }
    }

    fn adapter_buffer_for_test(bytes: usize) -> AdapterBuffer {
        let mut buffer = AdapterBuffer::new(bytes).expect("test buffer");
        assert_eq!(
            (buffer.pointer() as usize) % align_of::<IP_ADAPTER_ADDRESSES_LH>(),
            0,
            "native adapter allocation must satisfy native alignment"
        );
        buffer
    }

    fn test_adapter(
        name: *mut u16,
        next: *mut IP_ADAPTER_ADDRESSES_LH,
        unicast: *mut IP_ADAPTER_UNICAST_ADDRESS_LH,
    ) -> IP_ADAPTER_ADDRESSES_LH {
        let mut adapter: IP_ADAPTER_ADDRESSES_LH = zeroed();
        adapter.FriendlyName = name;
        adapter.Next = next;
        adapter.FirstUnicastAddress = unicast;
        adapter.IfType = 6;
        adapter.OperStatus = IfOperStatusUp;
        adapter.Luid = NET_LUID_LH {
            Value: 0x0102_0304_0506_0708,
        };
        adapter.NetworkGuid = windows_sys::core::GUID {
            data1: 0x0102_0304,
            data2: 0x0506,
            data3: 0x0708,
            data4: [0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10],
        };
        adapter.Ipv4Metric = 20;
        adapter.Ipv6Metric = 30;
        adapter
    }

    #[test]
    fn adapter_buffer_name_and_read_respect_bounds_and_limit() {
        let mut buffer = adapter_buffer_for_test(1024);
        let pointer = write_utf16(&mut buffer, 0, "Ethernet");
        assert_eq!(buffer.name(pointer), Some("Ethernet".to_string()));
        let max_name = "a".repeat(256);
        let pointer = write_utf16(&mut buffer, 0, &max_name);
        assert_eq!(buffer.name(pointer), Some(max_name));
        // 257 non-NUL code units must be rejected rather than reading past 256.
        let pointer = unsafe { buffer.storage.as_mut_ptr().cast::<u16>() };
        for index in 0..257 {
            // SAFETY: 514 bytes fit in the 1024-byte owned buffer.
            unsafe { ptr::write_unaligned(pointer.add(index), 0x41) };
        }
        assert_eq!(buffer.name(pointer), None);
        assert_eq!(buffer.name(ptr::null()), None);
        let outside = unsafe {
            buffer
                .pointer()
                .cast::<u8>()
                .add(buffer.bytes)
                .cast::<u16>()
        };
        assert_eq!(buffer.name(outside), None);
        assert_eq!(buffer.read(ptr::null::<u16>()), None);
        let mut read_buffer = adapter_buffer_for_test(64);
        let unaligned = unsafe { read_buffer.storage.as_mut_ptr().cast::<u8>().add(1) };
        assert_eq!(read_buffer.read(unaligned.cast::<u16>()), Some(0));
        assert!(AdapterBuffer::new(0).is_none());
        assert!(AdapterBuffer::new(MAX_ADAPTER_BYTES).is_some());
    }

    #[test]
    fn adapter_buffer_address_rejects_invalid_lengths_and_tags_union() {
        let mut buffer = adapter_buffer_for_test(256);
        let ipv4 = write_value(&mut buffer, 0, sockaddr_in([192, 0, 2, 1]));
        let ipv4_socket = SOCKET_ADDRESS {
            lpSockaddr: ipv4.cast(),
            iSockaddrLength: size_of::<SOCKADDR_IN>() as i32,
        };
        assert_eq!(
            buffer.address(ipv4_socket),
            Some("192.0.2.1".parse().unwrap())
        );
        let short = SOCKET_ADDRESS {
            iSockaddrLength: (size_of::<SOCKADDR_IN>() - 1) as i32,
            ..ipv4_socket
        };
        assert_eq!(buffer.address(short), None);
        let negative = SOCKET_ADDRESS {
            iSockaddrLength: -1,
            ..ipv4_socket
        };
        assert_eq!(buffer.address(negative), None);
        let null = SOCKET_ADDRESS {
            lpSockaddr: ptr::null_mut(),
            iSockaddrLength: size_of::<SOCKADDR_IN>() as i32,
        };
        assert_eq!(buffer.address(null), None);

        let ipv6 = write_value(
            &mut buffer,
            64,
            sockaddr_in6([0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1], 7),
        );
        let ipv6_socket = SOCKET_ADDRESS {
            lpSockaddr: ipv6.cast(),
            iSockaddrLength: size_of::<SOCKADDR_IN6>() as i32,
        };
        assert_eq!(
            buffer.address(ipv6_socket),
            Some("fe80::1".parse().unwrap())
        );
        let unsupported = SOCKET_ADDRESS {
            lpSockaddr: unsafe { buffer.pointer().cast::<u8>().add(128).cast() },
            iSockaddrLength: size_of::<SOCKADDR_IN6>() as i32,
        };
        // AF_UNSPEC/zeroed family at offset 128 is not an address family.
        assert_eq!(buffer.address(unsupported), None);
    }

    #[test]
    fn read_adapters_parses_synthetic_linked_list_and_guid_luid() {
        let mut buffer = adapter_buffer_for_test(4096);
        let name_ptr = write_utf16(&mut buffer, 2048, "Ethernet");
        let sockaddr = write_value(&mut buffer, 1024, sockaddr_in([198, 51, 100, 2]));
        let mut unicast: IP_ADAPTER_UNICAST_ADDRESS_LH = zeroed();
        unicast.Address = SOCKET_ADDRESS {
            lpSockaddr: sockaddr.cast(),
            iSockaddrLength: size_of::<SOCKADDR_IN>() as i32,
        };
        unicast.OnLinkPrefixLength = 24;
        let unicast = write_value(&mut buffer, 512, unicast);
        let adapter = test_adapter(name_ptr, ptr::null_mut(), unicast);
        let adapter = write_value(&mut buffer, 0, adapter);
        let adapters = read_adapters(&mut buffer).expect("synthetic adapter list");
        assert_eq!(adapters.len(), 1);
        let parsed = &adapters[0];
        assert_eq!(parsed.name, "Ethernet");
        assert_eq!(parsed.luid, 0x0102_0304_0506_0708);
        assert!(parsed.up);
        assert!(!parsed.tunnel);
        assert_eq!(parsed.ipv4_metric, 20);
        assert_eq!(parsed.ipv6_metric, 30);
        assert_eq!(
            parsed.addresses,
            vec![("198.51.100.2".parse().unwrap(), 24)]
        );
        assert_eq!(parsed.network_id, "01020304-0506-0708-090a0b0c0d0e0f10");
        let _ = adapter;

        // A cyclic adapter chain is bounded and degrades to None, never loops forever.
        let mut cyclic = adapter_buffer_for_test(4096);
        let name_ptr = write_utf16(&mut cyclic, 2048, "Loop");
        let adapter_ptr = write_value(
            &mut cyclic,
            0,
            test_adapter(name_ptr, ptr::null_mut(), ptr::null_mut()),
        );
        unsafe { (*adapter_ptr).Next = adapter_ptr };
        assert!(read_adapters(&mut cyclic).is_none());

        // A cyclic unicast chain is bounded by MAX_ADDRESSES and degrades to None.
        let mut unicast_cycle = adapter_buffer_for_test(4096);
        let name_ptr = write_utf16(&mut unicast_cycle, 2048, "AddressLoop");
        let sockaddr = write_value(&mut unicast_cycle, 1024, sockaddr_in([192, 0, 2, 9]));
        let mut unicast: IP_ADAPTER_UNICAST_ADDRESS_LH = zeroed();
        unicast.Address = SOCKET_ADDRESS {
            lpSockaddr: sockaddr.cast(),
            iSockaddrLength: size_of::<SOCKADDR_IN>() as i32,
        };
        let unicast_ptr = write_value(&mut unicast_cycle, 512, unicast);
        unsafe { (*unicast_ptr).Next = unicast_ptr };
        let adapter = write_value(
            &mut unicast_cycle,
            0,
            test_adapter(name_ptr, ptr::null_mut(), unicast_ptr),
        );
        let _ = adapter;
        assert!(read_adapters(&mut unicast_cycle).is_none());

        // A pointer outside the owned buffer must fail closed, not read memory.
        let mut out_of_bounds = adapter_buffer_for_test(4096);
        let outside = unsafe {
            out_of_bounds
                .pointer()
                .cast::<u8>()
                .add(out_of_bounds.bytes)
                .cast::<u16>()
        };
        let adapter = write_value(
            &mut out_of_bounds,
            0,
            test_adapter(outside, ptr::null_mut(), ptr::null_mut()),
        );
        let _ = adapter;
        assert!(read_adapters(&mut out_of_bounds).is_none());
    }

    #[test]
    fn read_adapters_allows_exactly_max_adapters_and_rejects_one_more() {
        fn chain(count: usize) -> Option<Vec<WindowsAdapter>> {
            let stride = size_of::<IP_ADAPTER_ADDRESSES_LH>();
            let name_offset = stride * count;
            let needed = name_offset + 32;
            assert!(needed <= MAX_ADAPTER_BYTES);
            let mut buffer = adapter_buffer_for_test(needed);
            let base = buffer.storage.as_mut_ptr().cast::<u8>();
            let name_ptr = write_utf16(&mut buffer, name_offset, "Ethernet");
            for index in 0..count {
                let next = if index + 1 < count {
                    unsafe {
                        base.add((index + 1) * stride)
                            .cast::<IP_ADAPTER_ADDRESSES_LH>()
                    }
                } else {
                    ptr::null_mut()
                };
                write_value(
                    &mut buffer,
                    index * stride,
                    test_adapter(name_ptr, next, ptr::null_mut()),
                );
            }
            read_adapters(&mut buffer)
        }
        assert_eq!(
            chain(MAX_ADAPTERS).map(|items| items.len()),
            Some(MAX_ADAPTERS)
        );
        assert!(chain(MAX_ADAPTERS + 1).is_none());
    }

    #[test]
    fn route_address_rejects_unknown_families() {
        assert_eq!(
            route_address(SOCKADDR_INET {
                si_family: AF_UNSPEC
            }),
            None
        );
        assert_eq!(route_address(SOCKADDR_INET { si_family: 0xffff }), None);
    }

    #[test]
    fn adapter_buffer_rejects_oversized_allocation_and_out_of_bounds_reads() {
        assert!(AdapterBuffer::new(MAX_ADAPTER_BYTES + 1).is_none());
        let mut buffer = AdapterBuffer::new(1024).unwrap();
        let pointer = buffer.pointer().cast::<u8>();
        assert_eq!(buffer.read(pointer), Some(0));
        assert_eq!(buffer.read(pointer.wrapping_add(1023)), Some(0));
        assert_eq!(buffer.read(pointer.wrapping_add(1024)), None);
        assert_eq!(buffer.read(pointer.wrapping_add(1023).cast::<u16>()), None);
        assert_eq!(buffer.read(ptr::null::<u16>()), None);
    }

    #[test]
    fn route_address_preserves_network_order_and_ipv6_scope() {
        let ipv4 = SOCKADDR_INET {
            Ipv4: SOCKADDR_IN {
                sin_family: AF_INET,
                sin_port: 0,
                sin_addr: IN_ADDR {
                    S_un: IN_ADDR_0 {
                        S_addr: u32::from_ne_bytes([192, 0, 2, 1]),
                    },
                },
                sin_zero: [0; 8],
            },
        };
        assert_eq!(route_address(ipv4), Some(("192.0.2.1".parse().unwrap(), 0)));
        let ipv6 = SOCKADDR_INET {
            Ipv6: SOCKADDR_IN6 {
                sin6_family: AF_INET6,
                sin6_port: 0,
                sin6_flowinfo: 0,
                sin6_addr: IN6_ADDR {
                    u: IN6_ADDR_0 {
                        Byte: "fe80::1".parse::<Ipv6Addr>().unwrap().octets(),
                    },
                },
                Anonymous: SOCKADDR_IN6_0 { sin6_scope_id: 7 },
            },
        };
        assert_eq!(route_address(ipv6), Some(("fe80::1".parse().unwrap(), 7)));
    }
}
