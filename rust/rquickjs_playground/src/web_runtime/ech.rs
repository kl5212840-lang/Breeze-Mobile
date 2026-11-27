//! Source and exact-host opt-in for authenticated, direct ECH.
use super::doh::{DohClient, PluginResolver, is_public_dns_name};
use super::http::wrap_http_client;
use anyhow::{Result, anyhow};
use reqwest::{Client, Url, redirect::Policy};
use reqwest_middleware::ClientWithMiddleware;
use rustls::{
    ClientConfig,
    client::EchConfig,
    crypto::aws_lc_rs::{default_provider, hpke::ALL_SUPPORTED_SUITES},
    pki_types::EchConfigListBytes,
};
use rustls_platform_verifier::BuilderVerifierExt;
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use url::Host;

type SourceHosts = BTreeMap<String, BTreeSet<String>>;
static ECH_HOSTS: Mutex<SourceHosts> = Mutex::new(BTreeMap::new());

pub fn configure_qjs_ech_hosts(hosts_by_source: HashMap<String, Vec<String>>) -> Result<()> {
    if hosts_by_source.len() > 64 {
        return Err(anyhow!("Too many encrypted TLS source rules"));
    }
    let mut rules = BTreeMap::new();
    for (source, hosts) in hosts_by_source {
        let source = source.trim();
        if source.is_empty()
            || source.len() > 200
            || source.contains(['@', '/', '\\'])
            || source.contains(".breeze-session.")
            || source.chars().any(char::is_control)
            || hosts.len() > 24
            || rules.contains_key(source)
        {
            return Err(anyhow!("Invalid encrypted TLS source rule"));
        }
        let rules_for_source = rules.entry(source.to_owned()).or_insert_with(BTreeSet::new);
        for host in hosts {
            let host = parse_host(&host)?;
            rules_for_source.insert(host);
        }
    }
    *ECH_HOSTS
        .lock()
        .map_err(|_| anyhow!("Encrypted TLS configuration lock poisoned"))? = rules;
    Ok(())
}

fn parse_host(value: &str) -> Result<String> {
    let host = value.trim();
    if host.len() > 253
        || !is_public_dns_name(host)
        || host
            .trim_end_matches('.')
            .rsplit('.')
            .next()
            .is_some_and(|label| label.bytes().all(|byte| byte.is_ascii_digit()))
    {
        return Err(anyhow!("Encrypted TLS requires an exact public hostname"));
    }
    Ok(host.trim_end_matches('.').to_ascii_lowercase())
}

pub(super) fn source_for_runtime(scope: &str) -> String {
    let scope = scope.trim().trim_start_matches('(').trim_end_matches(')');
    let source = scope.split_once('@').map_or(scope, |(source, _)| source);
    source
        .split_once(".breeze-session.")
        .map_or(source, |(source, _)| source)
        .to_owned()
}

pub(super) fn opted_host(source: &str, url: &Url) -> Option<String> {
    let Host::Domain(host) = url.host()? else {
        return None;
    };
    let host = parse_host(host).ok()?;
    let rules = ECH_HOSTS.lock().ok()?;
    rules
        .get(source)
        .is_some_and(|hosts| hosts.contains(&host))
        .then_some(host)
}

#[derive(Clone, Eq, Hash, PartialEq)]
pub(super) struct EchRoute {
    pub(super) host: String,
    pub(super) endpoint: Url,
    pub(super) allow_private: bool,
    pub(super) follow_redirects: bool,
}

#[derive(Default)]
pub(super) struct EchClients {
    cache: Mutex<HashMap<EchRoute, (Instant, ClientWithMiddleware)>>,
}

impl EchClients {
    pub(super) async fn client(&self, route: EchRoute) -> Result<ClientWithMiddleware> {
        if let Ok(cache) = self.cache.lock()
            && let Some((expiry, client)) = cache.get(&route)
            && *expiry > Instant::now()
        {
            return Ok(client.clone());
        }

        let records = DohClient::new(route.endpoint.clone())?
            .query_https_records(&route.host)
            .await?;
        let mut compatible: Vec<_> = records
            .into_iter()
            .filter_map(|(bytes, ttl)| parse_service_record(&bytes).map(|service| (service, ttl)))
            .collect();
        compatible.sort_by_key(|(service, _)| service.priority);
        let (mode, alpn, ttl) = compatible
            .into_iter()
            .find_map(|(service, ttl)| {
                EchConfig::new(
                    EchConfigListBytes::from(service.config),
                    ALL_SUPPORTED_SUITES,
                )
                .ok()
                .map(|mode| (mode, service.alpn, ttl))
            })
            .ok_or_else(|| anyhow!("Verified DNS has no supported encrypted TLS configuration"))?;

        let mut tls = ech_config_builder(mode)?
            .with_platform_verifier()?
            .with_no_client_auth();
        tls.alpn_protocols = alpn;
        let mut builder = Client::builder()
            .no_proxy()
            .https_only(true)
            .timeout(Duration::from_secs(30))
            .tls_backend_preconfigured(tls)
            .dns_resolver(Arc::new(
                PluginResolver::new(Some(route.endpoint.clone()), route.allow_private)?
                    .require_doh(),
            ));
        let host = route.host.clone();
        builder = builder.redirect(if route.follow_redirects {
            Policy::custom(move |attempt| {
                let target = attempt.url();
                if target.scheme() != "https"
                    || target.port_or_known_default() != Some(443)
                    || target
                        .host_str()
                        .and_then(|host| parse_host(host).ok())
                        .as_deref()
                        != Some(host.as_str())
                {
                    attempt.error("Encrypted TLS redirect changed the verified origin")
                } else if attempt.previous().len() >= 10 {
                    attempt.error("Too many redirects")
                } else {
                    attempt.follow()
                }
            })
        } else {
            Policy::none()
        });
        let client = wrap_http_client(builder.build()?);
        if ttl > 0
            && let Ok(mut cache) = self.cache.lock()
        {
            let now = Instant::now();
            cache.retain(|_, (expiry, _)| *expiry > now);
            if cache.len() < 32 {
                cache.insert(
                    route,
                    (
                        now + Duration::from_secs(u64::from(ttl.min(3600))),
                        client.clone(),
                    ),
                );
            }
        }
        Ok(client)
    }
}

fn ech_config_builder(
    mode: EchConfig,
) -> Result<rustls::ConfigBuilder<ClientConfig, rustls::WantsVerifier>> {
    Ok(ClientConfig::builder_with_provider(Arc::new(default_provider())).with_ech(mode.into())?)
}

struct ServiceRecord {
    priority: u16,
    config: Vec<u8>,
    alpn: Vec<Vec<u8>>,
}

fn parse_service_record(bytes: &[u8]) -> Option<ServiceRecord> {
    // Only HTTPS ServiceMode records for the original host are supported.
    let priority = u16::from_be_bytes(bytes.get(..2)?.try_into().ok()?);
    if priority == 0 || bytes.get(2) != Some(&0) {
        return None;
    }
    let mut params = BTreeMap::new();
    let mut data = bytes.get(3..)?;
    let mut previous = None;
    while !data.is_empty() {
        let key = u16::from_be_bytes(data.get(..2)?.try_into().ok()?);
        let len = u16::from_be_bytes(data.get(2..4)?.try_into().ok()?) as usize;
        if previous.is_some_and(|previous| key <= previous) {
            return None;
        }
        previous = Some(key);
        params.insert(key, data.get(4..4 + len)?);
        data = data.get(4 + len..)?;
    }

    if let Some(mandatory) = params.get(&0) {
        if mandatory.is_empty()
            || mandatory.len() % 2 != 0
            || mandatory.chunks_exact(2).any(|key| {
                let key = u16::from_be_bytes([key[0], key[1]]);
                !matches!(key, 1 | 2 | 3 | 5) || !params.contains_key(&key)
            })
        {
            return None;
        }
    }
    if params
        .get(&3)
        .is_some_and(|port| *port != 443u16.to_be_bytes())
    {
        return None;
    }
    if params
        .get(&2)
        .is_some_and(|flag| !flag.is_empty() || !params.contains_key(&1))
    {
        return None;
    }
    let config = params.get(&5)?;
    if config.is_empty() || config.len() > 4096 {
        return None;
    }
    let alpn = match params.get(&1) {
        Some(protocols) => {
            let mut data = *protocols;
            let mut allowed = Vec::new();
            while !data.is_empty() {
                let length = usize::from(data[0]);
                if length == 0 {
                    return None;
                }
                let value = data.get(1..1 + length)?;
                if value == b"h2" || value == b"http/1.1" {
                    allowed.push(value.to_vec());
                }
                data = data.get(1 + length..)?;
            }
            if allowed.is_empty() {
                return None;
            }
            allowed
        }
        None => vec![b"h2".to_vec(), b"http/1.1".to_vec()],
    };
    Some(ServiceRecord {
        priority,
        config: config.to_vec(),
        alpn,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encrypted_tls_input_and_https_service_record_are_constrained() {
        assert_eq!(parse_host("EXAMPLE.org.").unwrap(), "example.org");
        for host in [
            "*.example.org",
            "localhost",
            "1.1.1.1",
            "[::1]",
            "example.org:443",
            "https://example.org",
        ] {
            assert!(parse_host(host).is_err(), "{host}");
        }
        assert_eq!(
            source_for_runtime("(fixture@net.breeze-session.1)"),
            "fixture"
        );
        assert_eq!(source_for_runtime("some.src.breeze-session.3"), "some.src");

        // Priority 1, same host, ALPN h2, a syntactically present ECH field.
        let record = [0, 1, 0, 0, 1, 0, 3, 2, b'h', b'2', 0, 5, 0, 1, 0];
        let parsed = parse_service_record(&record).unwrap();
        assert_eq!(parsed.alpn, vec![b"h2".to_vec()]);
        assert_eq!(parsed.priority, 1);
        assert!(parse_service_record(&record[..record.len() - 1]).is_none());
        let mut alias = record;
        alias[1] = 0;
        assert!(parse_service_record(&alias).is_none());
        let mut other_origin = record;
        other_origin[2] = 1;
        assert!(parse_service_record(&other_origin).is_none());
    }

    #[tokio::test]
    #[ignore = "local handshake fixture requires OpenSSL 4"]
    async fn openssl_fixture_verifies_ech_acceptance_rejection_and_certificates() {
        use base64::{Engine, engine::general_purpose::STANDARD};
        use rustls::{RootCertStore, pki_types::CertificateDer};
        use std::{
            fs,
            net::{SocketAddr, TcpListener},
            path::{Path, PathBuf},
            process::{Child, Command, Stdio},
        };

        struct Temp(PathBuf);
        impl Drop for Temp {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        struct Server(Child);
        impl Drop for Server {
            fn drop(&mut self) {
                let _ = self.0.kill();
                let _ = self.0.wait();
            }
        }
        fn openssl(dir: &Path, args: &[&str]) {
            let output = Command::new("openssl")
                .current_dir(dir)
                .args(args)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "{args:?}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
        }
        async fn server(dir: &Path, ech: bool) -> (Server, SocketAddr) {
            let reservation = TcpListener::bind("127.0.0.1:0").unwrap();
            let addr = reservation.local_addr().unwrap();
            drop(reservation);
            let mut command = Command::new("openssl");
            command.current_dir(dir).args([
                "s_server",
                "-accept",
                &addr.to_string(),
                "-cert",
                "server.pem",
                "-key",
                "server-key.pem",
                "-tls1_3",
                "-www",
            ]);
            if ech {
                command.args(["-ech_key", "echkey.pem"]);
            }
            let running = Server(
                command
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .spawn()
                    .unwrap(),
            );
            tokio::time::timeout(Duration::from_secs(3), async {
                loop {
                    if tokio::net::TcpStream::connect(addr).await.is_ok() {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            (running, addr)
        }

        let dir =
            Temp(std::env::temp_dir().join(format!("breeze-ech-test-{}", uuid::Uuid::new_v4())));
        fs::create_dir(&dir.0).unwrap();
        openssl(
            &dir.0,
            &[
                "req",
                "-x509",
                "-newkey",
                "ec",
                "-pkeyopt",
                "ec_paramgen_curve:P-256",
                "-nodes",
                "-subj",
                "/CN=Breeze ECH Fixture Root",
                "-days",
                "1",
                "-addext",
                "basicConstraints=critical,CA:TRUE",
                "-out",
                "root.pem",
                "-keyout",
                "root-key.pem",
            ],
        );
        openssl(
            &dir.0,
            &[
                "req",
                "-new",
                "-newkey",
                "ec",
                "-pkeyopt",
                "ec_paramgen_curve:P-256",
                "-nodes",
                "-subj",
                "/CN=inner.breeze.test",
                "-keyout",
                "server-key.pem",
                "-out",
                "server.csr",
            ],
        );
        fs::write(
            dir.0.join("extensions"),
            "subjectAltName=DNS:inner.breeze.test,DNS:outer.breeze.test\nextendedKeyUsage=serverAuth",
        ).unwrap();
        openssl(
            &dir.0,
            &[
                "x509",
                "-req",
                "-in",
                "server.csr",
                "-CA",
                "root.pem",
                "-CAkey",
                "root-key.pem",
                "-CAcreateserial",
                "-extfile",
                "extensions",
                "-days",
                "1",
                "-out",
                "server.pem",
            ],
        );
        openssl(
            &dir.0,
            &[
                "x509", "-in", "root.pem", "-outform", "DER", "-out", "root.der",
            ],
        );
        openssl(
            &dir.0,
            &[
                "ech",
                "-public_name",
                "outer.breeze.test",
                "-out",
                "echkey.pem",
            ],
        );
        let pem = fs::read_to_string(dir.0.join("echkey.pem")).unwrap();
        let config64 = pem
            .split("-----BEGIN ECHCONFIG-----")
            .nth(1)
            .unwrap()
            .split("-----END ECHCONFIG-----")
            .next()
            .unwrap()
            .chars()
            .filter(|ch| !ch.is_whitespace())
            .collect::<String>();
        let parsed = STANDARD.decode(config64).unwrap();
        let root = fs::read(dir.0.join("root.der")).unwrap();
        let (_accept, accepting) = server(&dir.0, true).await;
        let (_reject, rejecting) = server(&dir.0, false).await;
        for (address, name, trust_fixture, failure) in [
            (accepting, "inner.breeze.test", true, None),
            (
                rejecting,
                "inner.breeze.test",
                true,
                Some("ServerRejectedEncryptedClientHello"),
            ),
            (accepting, "inner.breeze.test", false, Some("UnknownIssuer")),
            (
                accepting,
                "wrong.breeze.test",
                true,
                Some("certificate not valid for name"),
            ),
        ] {
            let mode = EchConfig::new(
                EchConfigListBytes::from(parsed.clone()),
                ALL_SUPPORTED_SUITES,
            )
            .unwrap();
            let mut roots = RootCertStore::empty();
            if trust_fixture {
                roots.add(CertificateDer::from(root.clone())).unwrap();
            }
            // Only this test trusts its ephemeral fixture CA and pins loopback.
            let tls = ech_config_builder(mode)
                .unwrap()
                .with_root_certificates(roots)
                .with_no_client_auth();
            let client = Client::builder()
                .no_proxy()
                .https_only(true)
                .timeout(Duration::from_secs(4))
                .tls_backend_preconfigured(tls)
                .resolve(name, address)
                .build()
                .unwrap();
            let result = client
                .get(format!("https://{name}:{}/", address.port()))
                .send()
                .await;
            match failure {
                None => assert!(result.unwrap().status().is_success()),
                Some(expected) => {
                    let error = result.unwrap_err();
                    let mut diagnostic = String::new();
                    let mut cause: Option<&dyn std::error::Error> = Some(&error);
                    while let Some(error) = cause {
                        diagnostic.push_str(&error.to_string());
                        cause = error.source();
                    }
                    assert!(diagnostic.contains(expected), "{diagnostic}");
                }
            }
        }
    }
}
