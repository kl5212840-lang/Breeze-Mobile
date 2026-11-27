use std::{
    hash::{DefaultHasher, Hash, Hasher},
    sync::{LazyLock, Mutex},
    time::{Duration, Instant},
};

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub(super) struct SystemProxyState {
    pub(super) signature: u64,
    pub(super) active: bool,
}

/// reqwest reads system proxies when constructing a client. Poll at most once
/// per second so existing requests keep their connection while new ones move
/// to the current route.
pub(super) fn system_proxy_state() -> SystemProxyState {
    static CACHE: LazyLock<Mutex<Option<(Instant, SystemProxyState)>>> =
        LazyLock::new(|| Mutex::new(None));
    let mut cache = CACHE.lock().unwrap_or_else(|error| error.into_inner());
    if let Some((read_at, state)) = *cache
        && read_at.elapsed() < Duration::from_secs(1)
    {
        return state;
    }
    let mut hash = DefaultHasher::new();
    let mut active = false;
    for key in [
        "http_proxy",
        "HTTP_PROXY",
        "https_proxy",
        "HTTPS_PROXY",
        "all_proxy",
        "ALL_PROXY",
        "no_proxy",
        "NO_PROXY",
    ] {
        let value = std::env::var_os(key);
        value.hash(&mut hash);
        if !key.eq_ignore_ascii_case("no_proxy") {
            active |= value.is_some_and(|value| !value.is_empty());
        }
    }
    active |= platform_proxy_state(&mut hash);
    let state = SystemProxyState {
        signature: hash.finish(),
        active,
    };
    *cache = Some((Instant::now(), state));
    state
}

#[cfg(windows)]
fn platform_proxy_state(hash: &mut DefaultHasher) -> bool {
    use windows_registry::CURRENT_USER;
    let Ok(settings) =
        CURRENT_USER.open(r"Software\Microsoft\Windows\CurrentVersion\Internet Settings")
    else {
        return false;
    };
    let enabled = settings.get_u32("ProxyEnable").unwrap_or(0);
    let server = settings.get_string("ProxyServer").unwrap_or_default();
    enabled.hash(hash);
    server.hash(hash);
    settings.get_string("ProxyOverride").ok().hash(hash);
    enabled != 0 && !server.trim().is_empty()
}

#[cfg(target_os = "macos")]
fn platform_proxy_state(hash: &mut DefaultHasher) -> bool {
    use system_configuration::core_foundation::{
        base::CFType,
        dictionary::CFDictionary,
        number::CFNumber,
        string::{CFString, CFStringRef},
    };
    use system_configuration::dynamic_store::SCDynamicStoreBuilder;
    use system_configuration::sys::schema_definitions::{
        kSCPropNetProxiesExceptionsList, kSCPropNetProxiesExcludeSimpleHostnames,
        kSCPropNetProxiesHTTPEnable, kSCPropNetProxiesHTTPPort, kSCPropNetProxiesHTTPProxy,
        kSCPropNetProxiesHTTPSEnable, kSCPropNetProxiesHTTPSPort, kSCPropNetProxiesHTTPSProxy,
        kSCPropNetProxiesSOCKSEnable, kSCPropNetProxiesSOCKSPort, kSCPropNetProxiesSOCKSProxy,
    };
    fn enabled(proxies: &CFDictionary<CFString, CFType>, key: CFStringRef) -> bool {
        proxies
            .find(key)
            .and_then(|value| value.downcast::<CFNumber>())
            .and_then(|value| value.to_i32())
            == Some(1)
    }
    let Some(proxies) = SCDynamicStoreBuilder::new("Breeze")
        .build()
        .and_then(|store| store.get_proxies())
    else {
        return false;
    };
    let active = unsafe {
        let mut active = false;
        for (enable_key, host_key, port_key) in [
            (
                kSCPropNetProxiesHTTPEnable,
                kSCPropNetProxiesHTTPProxy,
                kSCPropNetProxiesHTTPPort,
            ),
            (
                kSCPropNetProxiesHTTPSEnable,
                kSCPropNetProxiesHTTPSProxy,
                kSCPropNetProxiesHTTPSPort,
            ),
            (
                kSCPropNetProxiesSOCKSEnable,
                kSCPropNetProxiesSOCKSProxy,
                kSCPropNetProxiesSOCKSPort,
            ),
        ] {
            let enabled = enabled(&proxies, enable_key);
            enabled.hash(hash);
            if enabled {
                active = true;
                proxies
                    .find(host_key)
                    .and_then(|host| host.downcast::<CFString>())
                    .map(|host| host.to_string())
                    .hash(hash);
                proxies
                    .find(port_key)
                    .and_then(|port| port.downcast::<CFNumber>())
                    .and_then(|port| port.to_i32())
                    .hash(hash);
            }
        }
        proxies
            .find(kSCPropNetProxiesExceptionsList)
            .map(|list| format!("{list:?}"))
            .hash(hash);
        enabled(&proxies, kSCPropNetProxiesExcludeSimpleHostnames).hash(hash);
        active
    };
    active
}

#[cfg(not(any(windows, target_os = "macos")))]
fn platform_proxy_state(_: &mut DefaultHasher) -> bool {
    false
}
