use super::*;
use rustls::pki_types::PrivatePkcs8KeyDer;
use std::path::PathBuf;
use std::time::Duration;
use tokio::net::TcpListener;

const LIMIT: Duration = Duration::from_secs(5);

fn test_roots(bundled: bool, ca_path: Option<&PathBuf>) -> rustls::RootCertStore {
    // Do not modify SSL_CERT_FILE/SSL_CERT_DIR or the host keychain. Simulate
    // the Android native-loader result deterministically on every CI host.
    relay_roots(
        rustls_native_certs::CertificateResult::default(),
        bundled,
        ca_path,
    )
    .unwrap()
}

#[test]
fn bundled_public_roots_cover_empty_android_store_without_changing_desktop() {
    assert!(test_roots(false, None).is_empty());
    let android = test_roots(true, None);
    assert_eq!(android.roots, webpki_roots::TLS_SERVER_ROOTS);
    assert!(!android.is_empty());
    let config = client_config(android);
    assert!(quinn::crypto::rustls::QuicClientConfig::try_from(config).is_ok());
}

struct CaFile {
    directory: PathBuf,
    path: PathBuf,
}

impl CaFile {
    fn create(pem: &str) -> Self {
        let directory = std::env::temp_dir().join(format!(
            "p2wlan-relay-trust-test-{}-{:016x}",
            std::process::id(),
            rand::random::<u64>()
        ));
        std::fs::create_dir(&directory).unwrap();
        let owned = Self {
            path: directory.join("ca.pem"),
            directory,
        };
        std::fs::write(&owned.path, pem).unwrap();
        owned
    }
}

impl Drop for CaFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.directory);
    }
}

#[test]
fn bundled_roots_preserve_native_and_explicit_private_cas() {
    let native = rcgen::generate_simple_self_signed(vec!["native.example.invalid".into()]).unwrap();
    let explicit =
        rcgen::generate_simple_self_signed(vec!["explicit.example.invalid".into()]).unwrap();
    let ca_file = CaFile::create(&explicit.cert.pem());
    for bundled in [false, true] {
        let mut native_result = rustls_native_certs::CertificateResult::default();
        native_result.certs.push(native.cert.der().clone());
        let combined = relay_roots(native_result, bundled, Some(&ca_file.path)).unwrap();

        let mut expected = test_roots(bundled, None);
        expected.add(native.cert.der().clone()).unwrap();
        expected.add(explicit.cert.der().clone()).unwrap();
        assert_eq!(combined.roots, expected.roots);
    }
}

#[test]
fn unreadable_or_invalid_explicit_ca_remains_a_configuration_error() {
    let invalid =
        CaFile::create("-----BEGIN CERTIFICATE-----\nINVALID!\n-----END CERTIFICATE-----\n");
    let missing = invalid.directory.join("missing.pem");
    for path in [&invalid.path, &missing] {
        assert!(matches!(
            relay_roots(
                rustls_native_certs::CertificateResult::default(),
                true,
                Some(path),
            ),
            Err(RelayError::TlsError(_))
        ));
    }
}

fn identity(host: &str, from: i32, until: i32) -> (CaFile, rustls::ServerConfig) {
    let mut root = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
    root.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
    root.key_usages = vec![
        rcgen::KeyUsagePurpose::KeyCertSign,
        rcgen::KeyUsagePurpose::CrlSign,
    ];
    let issuer =
        rcgen::CertifiedIssuer::self_signed(root, rcgen::KeyPair::generate().unwrap()).unwrap();
    let mut leaf = rcgen::CertificateParams::new(vec![host.into()]).unwrap();
    leaf.not_before = rcgen::date_time_ymd(from, 1, 1);
    leaf.not_after = rcgen::date_time_ymd(until, 1, 1);
    leaf.extended_key_usages = vec![rcgen::ExtendedKeyUsagePurpose::ServerAuth];
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = leaf.signed_by(&key, &issuer).unwrap();
    let config = rustls::ServerConfig::builder_with_protocol_versions(&[&rustls::version::TLS13])
        .with_no_client_auth()
        .with_single_cert(
            vec![cert.der().clone()],
            PrivatePkcs8KeyDer::from(key.serialize_der()).into(),
        )
        .unwrap();
    (CaFile::create(&issuer.pem()), config)
}

async fn tcp_handshake(
    config: rustls::ClientConfig,
    server: rustls::ServerConfig,
    host: &str,
) -> Result<(), RelayError> {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(server));
    let connector = TlsConnector::from(Arc::new(config));
    let serv = async {
        let (tcp, _) = listener.accept().await.unwrap();
        acceptor.accept(tcp).await
    };
    let client = async {
        let tcp = TcpStream::connect(addr).await.unwrap();
        tls_connect(tcp, host, &connector).await
    };
    let (server, client) = tokio::time::timeout(LIMIT, async { tokio::join!(serv, client) })
        .await
        .unwrap();
    assert_eq!(server.is_ok(), client.is_ok());
    client.map(drop)
}

async fn quic_handshake(
    mut config: rustls::ClientConfig,
    mut server: rustls::ServerConfig,
    host: &str,
) -> bool {
    const ALPN: &[u8] = b"p2wlan-relay-dgram/1";
    config.alpn_protocols = vec![ALPN.to_vec()];
    server.alpn_protocols = vec![ALPN.to_vec()];
    let server_crypto = quinn::crypto::rustls::QuicServerConfig::try_from(server).unwrap();
    let server_config = quinn::ServerConfig::with_crypto(Arc::new(server_crypto));
    let server = quinn::Endpoint::server(server_config, "127.0.0.1:0".parse().unwrap()).unwrap();
    let mut client = quinn::Endpoint::client("127.0.0.1:0".parse().unwrap()).unwrap();
    let client_crypto = quinn::crypto::rustls::QuicClientConfig::try_from(config).unwrap();
    client.set_default_client_config(quinn::ClientConfig::new(Arc::new(client_crypto)));
    let addr = server.local_addr().unwrap();
    let connect = client.connect(addr, host).unwrap();
    let result = tokio::time::timeout(LIMIT, async {
        let accept = async { server.accept().await.unwrap().await };
        let (server_conn, client_conn) = tokio::join!(accept, connect);
        assert_eq!(server_conn.is_ok(), client_conn.is_ok());
        client_conn.is_ok()
    })
    .await
    .unwrap();
    client.close(0u32.into(), b"test done");
    server.close(0u32.into(), b"test done");
    tokio::time::timeout(LIMIT, async {
        tokio::join!(client.wait_idle(), server.wait_idle());
    })
    .await
    .unwrap();
    result
}

#[tokio::test]
async fn android_bundled_roots_keep_tls_and_quic_validation_strict() {
    let (ca, valid) = identity("relay.example.invalid", 2020, 2050);
    let cases = [
        (Some(&ca.path), "relay.example.invalid", true),
        (None, "relay.example.invalid", false),
        (Some(&ca.path), "wrong.example.invalid", false),
    ];
    for (ca_path, host, accepted) in cases {
        let roots = test_roots(true, ca_path);
        assert_eq!(
            tcp_handshake(client_config(roots.clone()), valid.clone(), host)
                .await
                .is_ok(),
            accepted
        );
        assert_eq!(
            quic_handshake(client_config(roots), valid.clone(), host).await,
            accepted
        );
    }
    let (expired_ca, expired) = identity("relay.example.invalid", 2000, 2001);
    let roots = test_roots(true, Some(&expired_ca.path));
    assert!(tcp_handshake(
        client_config(roots.clone()),
        expired.clone(),
        "relay.example.invalid",
    )
    .await
    .is_err());
    assert!(!quic_handshake(client_config(roots), expired, "relay.example.invalid").await);
}

mod fallback_budget;
