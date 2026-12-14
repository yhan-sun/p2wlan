use super::*;
use serde_json::{json, Value};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::time::timeout;

const OVERLAY: &str = "10.20.0.0/16";
const LAN: &str = "192.168.50.0/24";

fn wire() -> Value {
    json!({
        "gateway_device_id": "node-a", "registration_seq": 7,
        "prefix": LAN, "expires_at": 1_800_000_000_i64, "remaining_seconds": 12
    })
}

fn decode(rows: Vec<Value>, started: Instant, now: Instant) -> Result<Vec<SubnetLease>> {
    decode_catalog(
        &serde_json::to_vec(&json!({"routes":rows})).unwrap(),
        Cidr::parse(OVERLAY).unwrap(),
        started,
        now,
    )
}

#[test]
fn deadline_accounts_for_whole_second_rounding_and_latency() {
    let start = Instant::now();
    let leases = decode(vec![wire()], start, start + Duration::from_secs(2)).unwrap();
    assert_eq!(leases.len(), 1);
    let lease = &leases[0];
    assert_eq!(lease.gateway_device_id, "node-a");
    assert_eq!(lease.prefix, LAN);
    assert_eq!(lease.registration_seq, 7);
    let deadline = start + Duration::from_secs(11);
    assert_eq!(lease.deadline, deadline);
    assert!(!lease.valid_at(deadline));
    assert!(decode(vec![wire()], start, deadline).unwrap().is_empty());
    let mut row = wire();
    row["remaining_seconds"] = json!(1);
    assert!(decode(vec![row], start, start).unwrap().is_empty());
}

#[test]
fn malformed_ambiguous_and_overlapping_catalogs_fail_closed() {
    let now = Instant::now();
    for (key, value) in [
        ("gateway_device_id", json!("")),
        ("gateway_device_id", json!("node\na")),
        ("registration_seq", json!(0)),
        ("registration_seq", json!(u64::MAX)),
        ("remaining_seconds", json!(0)),
        ("remaining_seconds", json!(31)),
        ("expires_at", json!(0)),
    ] {
        let mut row = wire();
        row[key] = value;
        assert_eq!(decode(vec![row], now, now), Err(CATALOG));
    }
    for prefix in [
        "0.0.0.0/0",
        "192.168.0.0/15",
        "192.168.1.2/24",
        "10.20.0.2/32",
        "10.21.0.0/24",
        "172.15.0.0/16",
        "172.16.0.0/012",
        "::1/128",
        "127.0.0.1/32",
        "169.254.0.0/16",
        "10.16.0.0/12",
    ] {
        let mut row = wire();
        row["prefix"] = json!(prefix);
        assert_eq!(decode(vec![row], now, now), Err(CATALOG), "{prefix}");
    }
    let mut another = wire();
    another["prefix"] = json!("192.168.51.0/24");
    assert_eq!(
        decode(vec![wire(), another.clone()], now, now),
        Err(CATALOG)
    );
    another["gateway_device_id"] = json!("node-b");
    assert_eq!(
        decode(vec![wire(), another.clone()], now, now)
            .unwrap()
            .len(),
        2
    );
    another["prefix"] = json!("192.168.50.11/32");
    assert_eq!(decode(vec![wire(), another], now, now), Err(CATALOG));
    assert_eq!(decode(vec![wire(); MAX_ROUTES + 1], now, now), Err(CATALOG));
    assert_eq!(
        decode_catalog(
            br#"{"routes":null}"#,
            Cidr::parse(OVERLAY).unwrap(),
            now,
            now
        ),
        Err(CATALOG)
    );
}

#[test]
fn credential_transport_is_https_or_loopback_only() {
    for bad in [
        "http://control.example.com",
        "https://example.com?x=1",
        "https://example.com#fragment",
        "https://user@example.com",
        "ftp://127.0.0.1",
    ] {
        assert_eq!(control_endpoint(bad), Err(INSECURE));
    }
    for good in [
        "https://control.example.com",
        "http://127.0.0.1:123",
        "http://[::1]",
    ] {
        assert!(control_endpoint(good).is_ok());
    }
}

fn auth(base: &str) -> CriticalControlAuth {
    CriticalControlAuth {
        wake_device_credential: true,
        wake_proxy_v1: false,
        accepted_peer_capabilities: Default::default(),
        base_url: base.to_string(),
        token: "fixture-device".into(),
        self_node_id: "node-a".into(),
        registration_seq: Some(7),
        signal_signing_identity: None,
    }
}

#[tokio::test]
async fn session_fences_user_credentials_shutdown_and_identical_republication() {
    let (tx, rx) = watch::channel(None);
    let (stop, stopped) = watch::channel(false);
    let capture = || SubnetSession::capture(rx.clone(), stopped.clone());
    assert!(capture().is_none());
    let mut state = auth("https://control.example.com");
    state.wake_device_credential = false;
    tx.send_replace(Some(state.clone()));
    assert!(capture().is_none());
    state.wake_device_credential = true;
    state.registration_seq = None;
    tx.send_replace(Some(state.clone()));
    assert!(capture().is_none());
    state.registration_seq = Some(7);
    tx.send_replace(Some(state.clone()));
    let previous = capture().unwrap();
    assert_eq!(previous.node_id(), "node-a");
    assert_eq!(previous.with_current(|| 1), Some(1));
    tx.send_replace(None);
    tx.send_replace(Some(state));
    timeout(Duration::from_secs(1), previous.changed())
        .await
        .unwrap();
    assert_eq!(previous.with_current(|| 2), None);
    let current = capture().unwrap();
    assert!(current.is_current());
    stop.send_replace(true);
    timeout(Duration::from_secs(1), current.changed())
        .await
        .unwrap();
    assert!(!current.is_current());
    assert!(capture().is_none());
}

async fn fixture_request(listener: &TcpListener, method: &str) -> TcpStream {
    let (mut stream, _) = listener.accept().await.unwrap();
    let mut reader = BufReader::new(&mut stream);
    let mut line = String::new();
    reader.read_line(&mut line).await.unwrap();
    assert_eq!(line, format!("{method} /api/v1/subnet-routes HTTP/1.1\r\n"));
    let mut headers = Vec::new();
    let mut content_len = 0;
    loop {
        line.clear();
        assert!(reader.read_line(&mut line).await.unwrap() > 0);
        if line == "\r\n" {
            break;
        }
        let field = line.trim().to_ascii_lowercase();
        if let Some(len) = field.strip_prefix("content-length: ") {
            content_len = len.parse::<usize>().unwrap();
        }
        headers.push(field);
    }
    assert!(headers.iter().any(|h| h == "x-p2wlan-registration-seq: 7"));
    assert!(headers
        .iter()
        .any(|h| h == "authorization: bearer fixture-device"));
    if method == "PUT" {
        assert!(content_len < 512);
        let mut body = vec![0u8; content_len];
        reader.read_exact(&mut body).await.unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&body).unwrap(),
            json!({"prefix": LAN})
        );
    } else {
        assert_eq!(content_len, 0);
    }
    stream
}

async fn reply(listener: &TcpListener, method: &str, status: u16, body: &str) {
    let mut stream = fixture_request(listener, method).await;
    let response = format!("HTTP/1.1 {status} Test\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
    stream.write_all(response.as_bytes()).await.unwrap();
}

#[tokio::test]
async fn current_device_session_obeys_http_contract_and_response_limits() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let (_tx, rx) = watch::channel(Some(auth(&base)));
    let (_stop, shutdown) = watch::channel(false);
    let session = SubnetSession::capture(rx, shutdown).unwrap();
    let client = session.http(ControlProxyMode::Direct, OVERLAY).unwrap();
    let server = tokio::spawn(async move {
        reply(&listener, "PUT", 204, "").await;
        reply(
            &listener,
            "GET",
            200,
            &json!({"routes":[wire()]}).to_string(),
        )
        .await;
        reply(&listener, "DELETE", 204, "").await;
        reply(&listener, "GET", 200, &"x".repeat(BODY_LIMIT + 1)).await;
        reply(
            &listener,
            "PUT",
            409,
            r#"{"error_code":"subnet_overlap_or_limit"}"#,
        )
        .await;
        reply(
            &listener,
            "GET",
            409,
            r#"{"error_code":"registration_lifecycle_conflict"}"#,
        )
        .await;
    });
    assert_eq!(client.publish("10.21.0.0/24").await, Err(PREFIX));
    client.publish(LAN).await.unwrap();
    let leases = client.catalog().await.unwrap();
    assert_eq!(leases.len(), 1);
    assert_eq!(leases[0].prefix, LAN);
    client.withdraw().await.unwrap();
    assert_eq!(client.catalog().await, Err(CATALOG));
    assert_eq!(client.publish(LAN).await, Err("subnet_conflict"));
    assert_eq!(client.catalog().await, Err(SESSION));
    server.await.unwrap();
}

#[tokio::test]
async fn invalidation_cancels_inflight_catalog() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let (tx, rx) = watch::channel(Some(auth(&base)));
    let (_stop, shutdown) = watch::channel(false);
    let session = SubnetSession::capture(rx, shutdown).unwrap();
    let client = session.http(ControlProxyMode::Direct, OVERLAY).unwrap();
    let server = async {
        let stream = fixture_request(&listener, "GET").await;
        tx.send_replace(None);
        stream
    };
    let (result, _stream) = timeout(Duration::from_secs(3), async {
        tokio::join!(client.catalog(), server)
    })
    .await
    .unwrap();
    assert_eq!(result, Err(SESSION));
    assert_eq!(client.withdraw().await, Err(SESSION));
}
