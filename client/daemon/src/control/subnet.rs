//! Personal subnet leases use the registration owner's device credential only.
//! They are not evidence that a gateway is currently reachable or authorized:
//! the data path must also check the exact peer identity and lease deadline.

use std::net::{IpAddr, Ipv4Addr};
use std::time::{Duration, Instant};

use reqwest::{Method, Response, StatusCode, Url};
use serde::Deserialize;
use tokio::sync::watch;

use super::http::{control_http_client_for_server, with_registration_sequence};
use super::{normalize_http_base_url, ControlClient, CriticalControlAuth};
use crate::config::ControlProxyMode;

const REQUEST_TIMEOUT: Duration = Duration::from_secs(3);
const BODY_LIMIT: usize = 16 * 1024;
const MAX_ROUTES: usize = 32;
const MAX_TTL: u64 = 30;
const SESSION: &str = "subnet_invalid_session";
const CATALOG: &str = "subnet_invalid_catalog";
const PREFIX: &str = "subnet_invalid_prefix";
const UNAVAILABLE: &str = "subnet_unavailable";
const INSECURE: &str = "subnet_insecure_control";

type Result<T> = std::result::Result<T, &'static str>;

/// A watch version, not a second source of authentication. Reject even an
/// A -> None -> A replacement with identical strings and sequence number.
#[derive(Clone)]
pub(crate) struct SubnetSession {
    registration: watch::Receiver<Option<CriticalControlAuth>>,
    shutdown: watch::Receiver<bool>,
    node_id: String,
    registration_seq: u64,
}

impl ControlClient {
    pub(crate) fn subnet_session(&self) -> Option<SubnetSession> {
        SubnetSession::capture(
            self.registration_rx.clone(),
            self.shutdown_lifecycle.as_ref()?.requested.subscribe(),
        )
    }
}

impl SubnetSession {
    fn capture(
        mut registration: watch::Receiver<Option<CriticalControlAuth>>,
        shutdown: watch::Receiver<bool>,
    ) -> Option<Self> {
        let (node_id, registration_seq) = {
            let current = registration.borrow_and_update();
            let auth = current.as_ref()?;
            if !auth.wake_device_credential
                || auth.token.trim().is_empty()
                || !valid_id(&auth.self_node_id)
            {
                return None;
            }
            let seq = auth.registration_seq.filter(|seq| valid_seq(*seq))?;
            (auth.self_node_id.clone(), seq)
        };
        let session = Self {
            registration,
            shutdown,
            node_id,
            registration_seq,
        };
        session.is_current().then_some(session)
    }

    pub(crate) fn node_id(&self) -> &str {
        &self.node_id
    }

    pub(crate) fn registration_seq(&self) -> u64 {
        self.registration_seq
    }

    fn with_auth<T>(&self, action: impl FnOnce(&CriticalControlAuth) -> T) -> Option<T> {
        let stopped = self.shutdown.borrow();
        let current = self.registration.borrow();
        if *stopped
            || self.shutdown.has_changed().is_err()
            || !matches!(self.registration.has_changed(), Ok(false))
        {
            return None;
        }
        Some(action(current.as_ref()?))
    }

    /// Synchronous, non-blocking commit only. Do not perform I/O here.
    pub(crate) fn with_current<T>(&self, action: impl FnOnce() -> T) -> Option<T> {
        self.with_auth(|_| action())
    }

    pub(crate) fn is_current(&self) -> bool {
        self.with_current(|| ()).is_some()
    }

    pub(crate) async fn changed(&self) {
        let mut registration = self.registration.clone();
        let mut shutdown = self.shutdown.clone();
        if !self.is_current() {
            return;
        }
        tokio::select! {
            _ = registration.changed() => {},
            _ = shutdown.changed() => {},
        }
    }

    pub(crate) fn http(&self, mode: ControlProxyMode, overlay: &str) -> Result<SubnetHttp<'_>> {
        let base = self
            .with_auth(|auth| normalize_http_base_url(&auth.base_url))
            .ok_or(SESSION)?;
        let endpoint = control_endpoint(&base)?;
        let overlay = Cidr::parse(overlay).ok_or(PREFIX)?;
        // Plain HTTP was admitted only for numeric loopback. An environment
        // proxy would defeat that exception by sending the token off-host.
        let mode = if endpoint.scheme() == "http" {
            ControlProxyMode::Direct
        } else {
            mode
        };
        let client = control_http_client_for_server(mode, Some(&base)).map_err(|_| UNAVAILABLE)?;
        self.with_current(|| SubnetHttp {
            client,
            endpoint,
            overlay,
            session: self,
        })
        .ok_or(SESSION)
    }
}

fn control_endpoint(base: &str) -> Result<Url> {
    let url = Url::parse(base).map_err(|_| INSECURE)?;
    let host = url.host_str().ok_or(INSECURE)?;
    let loopback = host
        .trim_matches(['[', ']'])
        .parse::<IpAddr>()
        .is_ok_and(|ip| ip.is_loopback());
    if !(url.scheme() == "https" || (url.scheme() == "http" && loopback))
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(INSECURE);
    }
    Url::parse(&format!("{base}/api/v1/subnet-routes")).map_err(|_| INSECURE)
}

pub(crate) struct SubnetHttp<'a> {
    client: reqwest::Client,
    endpoint: Url,
    overlay: Cidr,
    session: &'a SubnetSession,
}

impl SubnetHttp<'_> {
    pub(crate) async fn publish(&self, prefix: &str) -> Result<()> {
        self.overlay.validate_subnet(prefix).ok_or(PREFIX)?;
        self.exchange(Method::PUT, Some(prefix)).await.map(|_| ())
    }

    pub(crate) async fn withdraw(&self) -> Result<()> {
        self.exchange(Method::DELETE, None).await.map(|_| ())
    }

    pub(crate) async fn catalog(&self) -> Result<Vec<SubnetLease>> {
        let started = Instant::now();
        let body = self.exchange(Method::GET, None).await?;
        let leases = decode_catalog(&body, self.overlay, started, Instant::now())?;
        self.session.with_current(|| leases).ok_or(SESSION)
    }

    async fn exchange(&self, method: Method, prefix: Option<&str>) -> Result<Vec<u8>> {
        let expected = if method == Method::GET {
            StatusCode::OK
        } else {
            StatusCode::NO_CONTENT
        };
        let mut request = self
            .session
            .with_auth(|auth| {
                with_registration_sequence(
                    self.client
                        .request(method, self.endpoint.clone())
                        .timeout(REQUEST_TIMEOUT)
                        .bearer_auth(&auth.token),
                    Some(self.session.registration_seq()),
                )
            })
            .ok_or(SESSION)?;
        if let Some(prefix) = prefix {
            request = request.json(&serde_json::json!({"prefix": prefix}));
        }
        tokio::select! {
            biased;
            _ = self.session.changed() => Err(SESSION),
            result = async {
                let response = request.send().await.map_err(|_| UNAVAILABLE)?;
                response_bytes(response, expected).await
            } => self.session.with_current(|| result).ok_or(SESSION)?,
        }
    }
}

async fn response_bytes(response: Response, expected: StatusCode) -> Result<Vec<u8>> {
    let status = response.status();
    if status == expected {
        return if status == StatusCode::NO_CONTENT {
            Ok(Vec::new())
        } else {
            read_body(response).await
        };
    }
    match status {
        StatusCode::BAD_REQUEST => Err(PREFIX),
        StatusCode::UNAUTHORIZED => Err(SESSION),
        StatusCode::FORBIDDEN => Err("subnet_forbidden"),
        StatusCode::NOT_FOUND | StatusCode::METHOD_NOT_ALLOWED => Err("subnet_unsupported"),
        StatusCode::CONFLICT => {
            #[derive(Deserialize)]
            struct Conflict {
                error_code: String,
            }
            let bytes = read_body(response).await?;
            match serde_json::from_slice::<Conflict>(&bytes)
                .map(|e| e.error_code)
                .as_deref()
            {
                Ok("subnet_overlap_or_limit") => Err("subnet_conflict"),
                Ok("subnet_gateway_offline") => Err("subnet_gateway_offline"),
                _ => Err(SESSION),
            }
        }
        _ => Err(UNAVAILABLE),
    }
}

async fn read_body(mut response: Response) -> Result<Vec<u8>> {
    if response
        .content_length()
        .is_some_and(|size| size > BODY_LIMIT as u64)
    {
        return Err(CATALOG);
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| UNAVAILABLE)? {
        if chunk.len() > BODY_LIMIT - bytes.len() {
            return Err(CATALOG);
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct SubnetLease {
    pub(crate) prefix: String,
    pub(crate) gateway_device_id: String,
    pub(crate) registration_seq: u64,
    pub(crate) deadline: Instant,
}

impl SubnetLease {
    pub(crate) fn valid_at(&self, now: Instant) -> bool {
        now < self.deadline
    }
}

#[derive(Deserialize)]
struct Catalog {
    routes: Vec<WireLease>,
}

#[derive(Deserialize)]
struct WireLease {
    prefix: String,
    gateway_device_id: String,
    registration_seq: u64,
    expires_at: i64,
    remaining_seconds: u64,
}

fn decode_catalog(
    body: &[u8],
    overlay: Cidr,
    started: Instant,
    now: Instant,
) -> Result<Vec<SubnetLease>> {
    let catalog: Catalog = serde_json::from_slice(body).map_err(|_| CATALOG)?;
    if catalog.routes.len() > MAX_ROUTES {
        return Err(CATALOG);
    }
    let mut checked = Vec::<(Cidr, String)>::new();
    let mut routes = Vec::new();
    for row in catalog.routes {
        let subnet = overlay.validate_subnet(&row.prefix).ok_or(CATALOG)?;
        if !valid_id(&row.gateway_device_id)
            || !valid_seq(row.registration_seq)
            || !(1..=MAX_TTL).contains(&row.remaining_seconds)
            || row.expires_at <= row.remaining_seconds as i64
            || checked
                .iter()
                .any(|(other, owner)| other.overlaps(subnet) || owner == &row.gateway_device_id)
        {
            return Err(CATALOG);
        }
        checked.push((subnet, row.gateway_device_id.clone()));
        // Control uses integer unixepoch() seconds. Subtract the fractional
        // second we cannot observe as well as the elapsed request duration.
        let deadline = started
            .checked_add(Duration::from_secs(row.remaining_seconds - 1))
            .ok_or(CATALOG)?;
        let lease = SubnetLease {
            prefix: row.prefix,
            gateway_device_id: row.gateway_device_id,
            registration_seq: row.registration_seq,
            deadline,
        };
        if lease.valid_at(now) {
            routes.push(lease);
        }
    }
    Ok(routes)
}

fn valid_seq(seq: u64) -> bool {
    seq > 0 && seq <= i64::MAX as u64
}

fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

#[derive(Clone, Copy)]
struct Cidr {
    network: u32,
    mask: u32,
}

impl Cidr {
    fn parse(raw: &str) -> Option<Self> {
        let (host, bits) = raw.split_once('/')?;
        let host: Ipv4Addr = host.parse().ok()?;
        let bits: u32 = bits.parse().ok()?;
        if !(1..=32).contains(&bits) || raw != format!("{host}/{bits}") {
            return None;
        }
        let mask = u32::MAX << (32 - bits);
        let network = u32::from(host);
        (network & mask == network).then_some(Self { network, mask })
    }

    fn overlaps(self, other: Self) -> bool {
        let shared = self.mask & other.mask;
        self.network & shared == other.network & shared
    }

    fn validate_subnet(self, raw: &str) -> Option<Self> {
        let candidate = Self::parse(raw)?;
        let rooms = Self {
            network: u32::from(Ipv4Addr::new(10, 21, 0, 0)),
            mask: 0xffff_0000,
        };
        let start = Ipv4Addr::from(candidate.network);
        let end = Ipv4Addr::from(candidate.network | !candidate.mask);
        (start.is_private()
            && end.is_private()
            && !self.overlaps(candidate)
            && !rooms.overlaps(candidate))
        .then_some(candidate)
    }
}

#[cfg(test)]
mod tests;
