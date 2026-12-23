//! Real loopback UDP, synthetic NAT allocation/readiness. Requests only go to
//! sockets owned by this fixture. This isolates candidate reachability; it does
//! not certify signaling, daemon handshakes, real NAT mappings or a WAN path.
use p2pnet_nat::mapping::{
    build_model, immediate::predict_peer_ports, predict_ports_with_learning,
};
use std::collections::{HashMap, HashSet};
use std::net::{SocketAddr, UdpSocket};
use std::time::Duration;

fn socket() -> UdpSocket {
    let s = UdpSocket::bind(("127.0.0.1", 0)).unwrap();
    // Only a deadlock guard for expected deliveries. No test infers loss from time.
    s.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
    s
}

fn send(s: &UdpSocket, to: SocketAddr, byte: u8) {
    assert!(to.ip().is_loopback());
    assert_eq!(s.send_to(&[byte], to).unwrap(), 1);
}

fn receive(s: &UdpSocket, expected: u8) -> SocketAddr {
    let mut buf = [0; 2];
    let (size, source) = s.recv_from(&mut buf).unwrap();
    assert_eq!(&buf[..size], &[expected]);
    source
}

// Preserve the allocator's virtual port order independently of how the host
// chooses ephemeral ports; each distinct alias owns a distinct UDP socket.
#[derive(Default)]
struct Wire(HashMap<u16, UdpSocket>);

impl Wire {
    fn binding(&mut self, port: u16) -> &UdpSocket {
        self.0.entry(port).or_insert_with(socket)
    }
    fn observed(&self, source: SocketAddr) -> u16 {
        *self
            .0
            .iter()
            .find(|(_, s)| s.local_addr().unwrap() == source)
            .unwrap()
            .0
    }
}

struct EndpointDependent {
    bindings: HashMap<SocketAddr, u16>,
    advances: std::array::IntoIter<u16, 5>,
    cursor: u16,
}

impl EndpointDependent {
    fn new(hidden_step: u16) -> Self {
        Self {
            bindings: HashMap::new(),
            advances: [0, 2, 3, 1, hidden_step].into_iter(),
            cursor: 30_000,
        }
    }
    fn outbound(&mut self, wire: &mut Wire, to: SocketAddr, byte: u8) {
        let port = *self.bindings.entry(to).or_insert_with(|| {
            self.cursor += self.advances.next().expect("unplanned fixture destination");
            self.cursor
        });
        send(wire.binding(port), to, byte);
    }
}

// No scenario assumes that an endpoint with stable mappings necessarily also
// accepts unsolicited inbound traffic, or that its application was listening.
#[derive(Copy, Clone, Debug)]
enum Stable {
    Late,
    ReadyPortRestricted,
    ReadyOpenCone,
}

fn candidates(sample: &[u16], amended: bool) -> Vec<u16> {
    let last = *sample.last().unwrap();
    let model = build_model(sample, None, 0);
    if amended {
        predict_peer_ports(&model, last, 100, 1, Some(2), false)
    } else {
        predict_ports_with_learning(&model, last, 100, 1, Some(2), false)
            .into_iter()
            .map(|p| p.port)
            .collect()
    }
}

fn scenario(hidden: u16, stable: Stable, amended: bool) -> (bool, bool, usize) {
    let (mut wire, mut nat) = (Wire::default(), EndpointDependent::new(hidden));
    let observers = [socket(), socket(), socket(), socket()];
    let responder = socket();
    let stable_addr = responder.local_addr().unwrap();
    let mut sample = Vec::new();
    for s in &observers {
        nat.outbound(&mut wire, s.local_addr().unwrap(), 0x40);
        sample.push(wire.observed(receive(s, 0x40)));
    }
    let candidates = candidates(&sample, amended);

    let mut early = false;
    for _ in 0..2 {
        nat.outbound(&mut wire, stable_addr, 0x41);
        let observed = receive(&responder, 0x41);
        if matches!(stable, Stable::ReadyOpenCone) {
            send(&responder, observed, 0x42);
            assert_eq!(
                receive(wire.binding(nat.bindings[&stable_addr]), 0x42),
                stable_addr
            );
            early = true;
        }
        // Otherwise the pre-offer packet is consumed by the simulated NAT:
        // no listener yet, or a filter with no prior outbound permission.
    }

    // Publication follows the first two hard-side sends. Dispatch each actual
    // candidate datagram synchronously: inactive bindings and wrong sources
    // drop in the virtual NAT, not because a receive timed out. Positives must
    // return to the responder from the same bound socket it sent to.
    let mut opened = HashSet::new();
    let mut via_offer = false;
    for port in &candidates {
        let bound = wire.binding(*port);
        let dest = bound.local_addr().unwrap();
        assert!(opened.insert(dest));
        send(&responder, dest, 0x43);
        let source = receive(bound, 0x43);
        if nat.bindings.get(&source) != Some(port) {
            continue;
        }
        send(bound, source, 0x44);
        let from = receive(&responder, 0x44);
        assert_eq!(from, dest);
        assert!(opened.contains(&from));
        via_offer = true;
    }
    (early, via_offer, opened.len())
}

#[test]
fn ordinary_fresh_udp_balances_measured_steps_without_more_targets() {
    for stable in [
        Stable::Late,
        Stable::ReadyPortRestricted,
        Stable::ReadyOpenCone,
    ] {
        let early = matches!(stable, Stable::ReadyOpenCone);
        for (step, legacy, revised) in [
            (1, false, true),
            (3, false, true),    // Previously observed, off-stride.
            (2, true, true),     // Same top choice.
            (24, true, false),   // Same budget trades away an old tail guess.
            (101, false, false), // Neither window can cover arbitrary drift.
        ] {
            assert_eq!(
                scenario(step, stable, false),
                (early, legacy, 13),
                "{stable:?}, legacy, step={step}"
            );
            assert_eq!(
                scenario(step, stable, true),
                (early, revised, 13),
                "{stable:?}, current, step={step}"
            );
        }
    }
}
