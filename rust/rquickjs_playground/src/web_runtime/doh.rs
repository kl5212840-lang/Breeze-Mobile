//! Device-configured, direct HTTPS DNS with a bounded system fallback.
use super::http::{is_http_requests_blocked, is_private_or_local_ip};
use anyhow::{Result, anyhow};
use reqwest::{
    Client, Response, Url,
    dns::{Addrs, Name, Resolve, Resolving},
    redirect::Policy,
};
use serde::Deserialize;
use std::{
    collections::HashMap,
    io::{Error, ErrorKind},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::{net::lookup_host, time::timeout};
use url::Host;

const MAX_REPLY: usize = 65_535;
const LOOKUP_TIMEOUT: Duration = Duration::from_secs(4);
static ENDPOINT: Mutex<Option<Url>> = Mutex::new(None);

pub fn configure_dns_over_https(endpoint: Option<String>) -> Result<()> {
    let parsed = endpoint
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(parse_endpoint)
        .transpose()?;
    *ENDPOINT
        .lock()
        .map_err(|_| anyhow!("DoH configuration lock poisoned"))? = parsed;
    Ok(())
}

pub(super) fn current_endpoint() -> Option<Url> {
    ENDPOINT.lock().ok()?.clone()
}

fn parse_endpoint(value: &str) -> Result<Url> {
    let url = Url::parse(value)?;
    let authority = value
        .split_once("://")
        .map(|(_, rest)| rest.split(['/', '?', '#']).next().unwrap_or_default());
    let public = match url.host() {
        Some(Host::Domain(host)) => is_public_dns_name(host),
        Some(Host::Ipv4(ip)) => !is_private_or_local_ip(ip.into()),
        Some(Host::Ipv6(ip)) => !is_private_or_local_ip(ip.into()),
        None => false,
    };
    if value
        .bytes()
        .any(|byte| byte.is_ascii_whitespace() || byte.is_ascii_control())
        || value.contains('\\')
        || authority.is_none_or(|authority| authority.is_empty() || authority.contains('@'))
        || !public
        || url.scheme() != "https"
        || url.port_or_known_default().is_none_or(|port| port == 0)
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(anyhow!("Invalid HTTPS DNS endpoint"));
    }
    Ok(url)
}

pub(super) fn is_public_dns_name(host: &str) -> bool {
    !is_local_hostname(host)
        && host
            .strip_suffix('.')
            .unwrap_or(host)
            .split('.')
            .all(|label| {
                !label.is_empty()
                    && label.len() <= 63
                    && !label.starts_with('-')
                    && !label.ends_with('-')
                    && label
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
            })
}

pub(super) fn is_local_hostname(host: &str) -> bool {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    !host.contains('.')
        || ["localhost", "local", "internal", "intranet", "home.arpa"]
            .iter()
            .any(|suffix| host == *suffix || host.ends_with(&format!(".{suffix}")))
}

pub(super) struct PluginResolver {
    endpoint: Option<Arc<DohClient>>,
    allow_private: bool,
    require_doh: bool,
}

impl PluginResolver {
    pub(super) fn new(endpoint: Option<Url>, allow_private: bool) -> Result<Self> {
        let endpoint = endpoint.map(DohClient::new).transpose()?.map(Arc::new);
        Ok(Self {
            endpoint,
            allow_private,
            require_doh: false,
        })
    }

    pub(super) fn require_doh(mut self) -> Self {
        self.require_doh = true;
        self
    }
}

impl Resolve for PluginResolver {
    fn resolve(&self, name: Name) -> Resolving {
        let endpoint = self.endpoint.clone();
        let allow_private = self.allow_private;
        let require_doh = self.require_doh;
        let host = name.as_str().to_owned();
        Box::pin(async move {
            if is_http_requests_blocked() {
                return Err(
                    Error::new(ErrorKind::PermissionDenied, "HTTP requests blocked").into(),
                );
            }
            let addresses = if let Some(endpoint) = endpoint.filter(|_| !is_local_hostname(&host))
                && let Some(addresses) = endpoint.lookup(&host).await
            {
                checked_addresses(addresses, allow_private)?
            } else if require_doh {
                return Err(
                    Error::new(ErrorKind::NotFound, "Encrypted DNS address unavailable").into(),
                );
            } else {
                resolve_system(&host, allow_private).await?
            };
            Ok(Box::new(addresses.into_iter()) as Addrs)
        })
    }
}

/// The resolver endpoint itself is bootstrap-resolved using public system IPs.
struct PublicSystemResolver;

impl Resolve for PublicSystemResolver {
    fn resolve(&self, name: Name) -> Resolving {
        Box::pin(async move {
            let found = resolve_system(name.as_str(), false).await?;
            Ok(Box::new(found.into_iter()) as Addrs)
        })
    }
}

async fn resolve_system(host: &str, allow_private: bool) -> Result<Vec<SocketAddr>> {
    let found = lookup_host((host, 0))
        .await?
        .map(|addr| addr.ip())
        .collect();
    checked_addresses(found, allow_private)
}

fn checked_addresses(ips: Vec<IpAddr>, allow_private: bool) -> Result<Vec<SocketAddr>> {
    if !allow_private && ips.iter().any(|ip| is_private_or_local_ip(*ip)) {
        return Err(anyhow!("Blocked private network resolution"));
    }
    if ips.is_empty() {
        return Err(anyhow!("DNS reply had no addresses"));
    }
    Ok(ips.into_iter().map(|ip| SocketAddr::new(ip, 0)).collect())
}

struct CachedAnswer {
    ips: Vec<IpAddr>,
    expires_at: Instant,
}

pub(super) struct DohClient {
    endpoint: Url,
    client: Client,
    cache: Mutex<HashMap<String, CachedAnswer>>,
}

impl DohClient {
    pub(super) fn new(endpoint: Url) -> Result<Self> {
        let client = Client::builder()
            .no_proxy()
            .https_only(true)
            .redirect(Policy::none())
            .timeout(LOOKUP_TIMEOUT)
            .dns_resolver(Arc::new(PublicSystemResolver))
            .build()?;
        Ok(Self {
            endpoint,
            client,
            cache: Mutex::default(),
        })
    }

    async fn lookup(&self, host: &str) -> Option<Vec<IpAddr>> {
        let host = host.trim_end_matches('.').to_ascii_lowercase();
        if let Ok(cache) = self.cache.lock()
            && let Some(answer) = cache.get(&host)
            && answer.expires_at > Instant::now()
        {
            return Some(answer.ips.clone());
        }
        let (v4, v6) = tokio::join!(
            timeout(LOOKUP_TIMEOUT, self.query(&host, 1)),
            timeout(LOOKUP_TIMEOUT, self.query(&host, 28)),
        );
        let mut ips = Vec::new();
        let mut ttl = u32::MAX;
        for (found, expiry) in [v4, v6]
            .into_iter()
            .filter_map(|reply| reply.ok().and_then(Result::ok))
        {
            if !found.is_empty() {
                ttl = ttl.min(expiry);
                ips.extend(found);
            }
        }
        if ips.is_empty() {
            return None;
        }
        if let Ok(mut cache) = self.cache.lock() {
            let now = Instant::now();
            cache.retain(|_, item| item.expires_at > now);
            if cache.len() < 128 && ttl != 0 {
                cache.insert(
                    host,
                    CachedAnswer {
                        ips: ips.clone(),
                        expires_at: now + Duration::from_secs(u64::from(ttl.min(3600))),
                    },
                );
            }
        }
        Some(ips)
    }

    async fn query(&self, host: &str, kind: u16) -> Result<(Vec<IpAddr>, u32)> {
        // Some public providers use a JSON-only /resolve path. Standard
        // endpoints always try the RFC 8484 wire format first.
        if self.endpoint.path().ends_with("/resolve") {
            return self.query_json(host, kind).await;
        }
        let result = self
            .query_wire(host, kind)
            .await
            .and_then(|(request, reply)| parse_wire(&request, &reply, kind));
        match result {
            Ok(reply) => Ok(reply),
            Err(_) => self.query_json(host, kind).await,
        }
    }

    async fn query_wire(&self, host: &str, kind: u16) -> Result<(Vec<u8>, Vec<u8>)> {
        let request = encode_question(host, kind)?;
        let response = self
            .client
            .post(self.endpoint.clone())
            .header("Accept", "application/dns-message")
            .header("Content-Type", "application/dns-message")
            .body(request.clone())
            .send()
            .await?;
        Ok((request, read_response(response).await?))
    }

    pub(super) async fn query_https_records(&self, host: &str) -> Result<Vec<(Vec<u8>, u32)>> {
        let (request, reply) = self.query_wire(host, 65).await?;
        Ok(parse_wire_records(&request, &reply)?
            .into_iter()
            .filter(|record| record.kind == 65 && record.class == 1)
            .map(|record| (record.data.to_vec(), record.ttl))
            .collect())
    }

    async fn query_json(&self, host: &str, kind: u16) -> Result<(Vec<IpAddr>, u32)> {
        let reply = self
            .client
            .get(self.endpoint.clone())
            .header("Accept", "application/dns-json")
            .query(&[
                ("name", host),
                ("type", if kind == 1 { "A" } else { "AAAA" }),
            ])
            .send()
            .await?;
        let reply: JsonReply = serde_json::from_slice(&read_response(reply).await?)?;
        if reply.status != 0 {
            return Err(anyhow!("DNS server could not resolve the hostname"));
        }
        let mut ttl = u32::MAX;
        let mut ips = Vec::new();
        for answer in reply
            .answer
            .into_iter()
            .filter(|answer| answer.kind == kind)
        {
            if let Ok(ip) = answer.data.parse::<IpAddr>()
                && ip.is_ipv4() == (kind == 1)
            {
                ttl = ttl.min(answer.ttl);
                ips.push(ip);
            }
        }
        Ok((ips, ttl))
    }
}

#[derive(Deserialize)]
struct JsonReply {
    #[serde(rename = "Status")]
    status: u16,
    #[serde(rename = "Answer", default)]
    answer: Vec<JsonResource>,
}

#[derive(Deserialize)]
struct JsonResource {
    #[serde(rename = "type")]
    kind: u16,
    #[serde(rename = "TTL", default)]
    ttl: u32,
    data: String,
}

async fn read_response(mut response: Response) -> Result<Vec<u8>> {
    response = response.error_for_status()?;
    if response
        .content_length()
        .is_some_and(|length| length > MAX_REPLY as u64)
    {
        return Err(anyhow!("DNS reply exceeds limit"));
    }
    let mut content = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        if content.len().saturating_add(chunk.len()) > MAX_REPLY {
            return Err(anyhow!("DNS reply exceeds limit"));
        }
        content.extend_from_slice(&chunk);
    }
    Ok(content)
}

fn encode_question(host: &str, kind: u16) -> Result<Vec<u8>> {
    if host.is_empty() || host.len() > 253 {
        return Err(anyhow!("Invalid DNS hostname"));
    }
    // DNS-over-HTTPS has one matching reply per request. RFC 8484
    // recommends ID 0 to help properly configured HTTP caches.
    let mut request = vec![0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0];
    for label in host.split('.') {
        if label.is_empty() || label.len() > 63 || !label.is_ascii() {
            return Err(anyhow!("Invalid DNS label"));
        }
        request.push(label.len() as u8);
        request.extend_from_slice(label.as_bytes());
    }
    request.push(0);
    request.extend_from_slice(&kind.to_be_bytes());
    request.extend_from_slice(&1u16.to_be_bytes());
    Ok(request)
}

fn parse_wire(request: &[u8], reply: &[u8], kind: u16) -> Result<(Vec<IpAddr>, u32)> {
    let mut ttl = u32::MAX;
    let mut ips = Vec::new();
    for record in parse_wire_records(request, reply)? {
        if record.kind != kind || record.class != 1 {
            continue;
        }
        let address = match kind {
            1 => <[u8; 4]>::try_from(record.data)
                .ok()
                .map(|bytes| IpAddr::V4(Ipv4Addr::from(bytes))),
            28 => <[u8; 16]>::try_from(record.data)
                .ok()
                .map(|bytes| IpAddr::V6(Ipv6Addr::from(bytes))),
            _ => None,
        };
        if let Some(address) = address {
            ips.push(address);
            ttl = ttl.min(record.ttl);
        }
    }
    Ok((ips, ttl))
}

struct DnsRecord<'a> {
    kind: u16,
    class: u16,
    ttl: u32,
    data: &'a [u8],
}

fn parse_wire_records<'a>(request: &[u8], reply: &'a [u8]) -> Result<Vec<DnsRecord<'a>>> {
    let header = reply
        .get(..12)
        .ok_or_else(|| anyhow!("Truncated DNS reply"))?;
    let flags = u16::from_be_bytes([header[2], header[3]]);
    let count = u16::from_be_bytes([header[6], header[7]]);
    if header[..2] != request[..2]
        || flags & 0xfa0f != 0x8000
        || header[4..6] != [0, 1]
        || count > 256
        || !reply
            .get(12..request.len())
            .is_some_and(|question| question.eq_ignore_ascii_case(&request[12..]))
    {
        return Err(anyhow!("Invalid DNS reply"));
    }
    let mut offset = request.len();
    let mut records = Vec::with_capacity(usize::from(count));
    for _ in 0..count {
        skip_name(reply, &mut offset)?;
        let fields = take(reply, &mut offset, 10)?;
        let record_kind = u16::from_be_bytes([fields[0], fields[1]]);
        let class = u16::from_be_bytes([fields[2], fields[3]]);
        let expiry = u32::from_be_bytes(fields[4..8].try_into().unwrap());
        let length = u16::from_be_bytes([fields[8], fields[9]]);
        let data = take(reply, &mut offset, usize::from(length))?;
        records.push(DnsRecord {
            kind: record_kind,
            class,
            ttl: expiry,
            data,
        });
    }
    Ok(records)
}

fn take<'a>(message: &'a [u8], offset: &mut usize, len: usize) -> Result<&'a [u8]> {
    let end = offset
        .checked_add(len)
        .ok_or_else(|| anyhow!("Invalid DNS length"))?;
    let part = message
        .get(*offset..end)
        .ok_or_else(|| anyhow!("Truncated DNS reply"))?;
    *offset = end;
    Ok(part)
}

fn skip_name(message: &[u8], offset: &mut usize) -> Result<()> {
    loop {
        let size = take(message, offset, 1)?[0];
        match size {
            0 => return Ok(()),
            1..=63 => {
                take(message, offset, usize::from(size))?;
            }
            192..=255 => {
                let low = take(message, offset, 1)?[0];
                let pointer = u16::from_be_bytes([size & 63, low]);
                if usize::from(pointer) >= *offset - 2 {
                    return Err(anyhow!("Invalid DNS compression pointer"));
                }
                return Ok(());
            }
            _ => return Err(anyhow!("Invalid DNS labels")),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn local_doh_transport_exercises_wire_json_fallback_and_ttl_cache() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        use tiny_http::{Header, Method, Response as FixtureResponse, Server};

        let server = Server::http("127.0.0.1:0").unwrap();
        let requests = Arc::new(AtomicUsize::new(0));
        let observed = Arc::clone(&requests);
        let endpoint = Url::parse(&format!("http://{}/dns-query", server.server_addr())).unwrap();
        let worker = std::thread::spawn(move || {
            for _ in 0..3 {
                let Some(mut request) = server.recv_timeout(Duration::from_secs(3)).unwrap() else {
                    break;
                };
                observed.fetch_add(1, Ordering::SeqCst);
                match request.method() {
                    Method::Post => {
                        assert!(request.headers().iter().any(|header| {
                            header.field.equiv("Content-Type")
                                && header.value.as_str() == "application/dns-message"
                        }));
                        let mut payload = Vec::new();
                        request.as_reader().read_to_end(&mut payload).unwrap();
                        assert!(
                            payload.ends_with(&[0, 1, 0, 1]) || payload.ends_with(&[0, 28, 0, 1])
                        );
                        if payload.ends_with(&[0, 1, 0, 1]) {
                            payload[2] = 0x81;
                            payload[3] = 0x80;
                            payload[7] = 1;
                            payload.extend_from_slice(&[
                                0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 1, 1, 1, 1,
                            ]);
                            request
                                .respond(FixtureResponse::from_data(payload))
                                .unwrap();
                        } else {
                            request.respond(FixtureResponse::empty(415)).unwrap();
                        }
                    }
                    Method::Get => {
                        assert!(request.url().ends_with("?name=fixture.example&type=AAAA"));
                        let body = r#"{"Status":0,"Answer":[{"type":28,"TTL":30,"data":"2606:4700:4700::1111"}]}"#;
                        request
                            .respond(FixtureResponse::from_string(body).with_header(
                                Header::from_bytes("Content-Type", "application/dns-json").unwrap(),
                            ))
                            .unwrap();
                    }
                    _ => panic!("unexpected fixture method"),
                }
            }
        });
        // Keep the production endpoint's TLS/private-bootstrap enforcement
        // intact and inject a plain loopback transport for this wire fixture.
        let client = DohClient {
            endpoint,
            client: Client::builder()
                .no_proxy()
                .timeout(Duration::from_secs(3))
                .build()
                .unwrap(),
            cache: Mutex::default(),
        };
        let expected: Vec<IpAddr> = vec![
            "1.1.1.1".parse().unwrap(),
            "2606:4700:4700::1111".parse().unwrap(),
        ];
        assert_eq!(client.lookup("fixture.example").await.unwrap(), expected);
        assert_eq!(client.lookup("fixture.example").await.unwrap(), expected);
        worker.join().unwrap();
        assert_eq!(requests.load(Ordering::SeqCst), 3);
    }

    #[test]
    fn endpoint_and_answers_preserve_public_route_boundary() {
        assert!(parse_endpoint("https://dns.google/resolve").is_ok());
        assert!(parse_endpoint("https://dns.google:8443/dns-query").is_ok());
        for value in [
            "http://dns.google",
            "https://@dns.google",
            "https://user:secret@dns.google",
            "https://dns.google/dns-query?name=example.net",
            "https://dns.google/#fragment",
            "https://[::ffff:127.0.0.1]/dns-query",
            "https://[ff02::1]/dns-query",
            "https://224.0.0.1/dns-query",
            "https://local-resolver.local/dns-query",
            "https://dns.google:0/dns-query",
            "https:///dns.google/dns-query",
            "https://dns.google../dns-query",
            "https://dns.go\nogle/",
        ] {
            assert!(parse_endpoint(value).is_err(), "{value:?}");
        }
        let mut answer = encode_question("fixture.example", 1).unwrap();
        let request = answer.clone();
        answer[2] = 0x81;
        answer[3] = 0x80;
        answer[7] = 1;
        answer.extend_from_slice(&[0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 15, 0, 4, 1, 1, 1, 1]);
        assert_eq!(
            parse_wire(&request, &answer, 1).unwrap(),
            (vec!["1.1.1.1".parse().unwrap()], 15)
        );
        assert!(parse_wire(&request, &answer[..answer.len() - 1], 1).is_err());
        assert!(checked_addresses(vec!["127.0.0.1".parse().unwrap()], false).is_err());
        assert!(checked_addresses(vec!["127.0.0.1".parse().unwrap()], true).is_ok());
    }
}
