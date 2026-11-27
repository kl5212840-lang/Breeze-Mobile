import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:zephyr/src/rust/api/http.dart'
    show configureQjsDoh, configureQjsEchHosts, configureQjsPrivateNetwork;

/// Device-local transport preferences. Portable backups and sync do not
/// restore the permission to connect to this device's local network.
class PluginNetworkPreferences {
  const PluginNetworkPreferences({
    this.dnsOverHttpsEnabled = false,
    this.dnsOverHttpsEndpoint = defaultEndpoint,
    this.dnsOverHttpsCustomEndpoints = const [],
    this.allowPluginPrivateNetwork = false,
    this.echHostsBySource = const {},
  });

  static const defaultEndpoint = 'https://cloudflare-dns.com/dns-query';
  static const _key = 'breeze.plugin.network.v1';
  static PluginNetworkPreferences _current = const PluginNetworkPreferences();
  static bool _saving = false;

  static PluginNetworkPreferences get current => _current;

  final bool dnsOverHttpsEnabled;
  final String dnsOverHttpsEndpoint;
  final List<String> dnsOverHttpsCustomEndpoints;
  final bool allowPluginPrivateNetwork;
  final Map<String, List<String>> echHostsBySource;

  void _applyEncryptedDns() {
    if (dnsOverHttpsEnabled) {
      configureQjsDoh(endpoint: dnsOverHttpsEndpoint);
      configureQjsEchHosts(hostsBySource: echHostsBySource);
    } else {
      configureQjsEchHosts(hostsBySource: const {});
      configureQjsDoh();
    }
  }

  static Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final ech = data['echHostsBySource'] as Map<String, dynamic>? ?? const {};
    final settings = PluginNetworkPreferences(
      dnsOverHttpsEnabled: data['dnsOverHttpsEnabled'] == true,
      dnsOverHttpsEndpoint:
          data['dnsOverHttpsEndpoint'] as String? ?? defaultEndpoint,
      dnsOverHttpsCustomEndpoints: List.unmodifiable(
        (data['dnsOverHttpsCustomEndpoints'] as List? ?? [])
            .whereType<String>(),
      ),
      allowPluginPrivateNetwork: data['allowPluginPrivateNetwork'] == true,
      echHostsBySource: Map.unmodifiable({
        for (final entry in ech.entries)
          entry.key: List<String>.unmodifiable(
            (entry.value as List).whereType<String>(),
          ),
      }),
    );
    try {
      settings._applyEncryptedDns();
    } catch (_) {
      _current._applyEncryptedDns();
      rethrow;
    }
    configureQjsPrivateNetwork(allow: settings.allowPluginPrivateNetwork);
    _current = settings;
  }

  PluginNetworkPreferences copyWith({
    bool? dnsOverHttpsEnabled,
    String? dnsOverHttpsEndpoint,
    List<String>? dnsOverHttpsCustomEndpoints,
    bool? allowPluginPrivateNetwork,
    Map<String, List<String>>? echHostsBySource,
  }) => PluginNetworkPreferences(
    dnsOverHttpsEnabled: dnsOverHttpsEnabled ?? this.dnsOverHttpsEnabled,
    dnsOverHttpsEndpoint: dnsOverHttpsEndpoint ?? this.dnsOverHttpsEndpoint,
    dnsOverHttpsCustomEndpoints: dnsOverHttpsCustomEndpoints == null
        ? this.dnsOverHttpsCustomEndpoints
        : List.unmodifiable(dnsOverHttpsCustomEndpoints),
    allowPluginPrivateNetwork:
        allowPluginPrivateNetwork ?? this.allowPluginPrivateNetwork,
    echHostsBySource: echHostsBySource == null
        ? this.echHostsBySource
        : Map.unmodifiable(echHostsBySource),
  );

  Future<void> save() async {
    if (_saving) throw StateError('Another network preference is being saved');
    _saving = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        _applyEncryptedDns();
        final saved = await prefs.setString(
          _key,
          jsonEncode({
            'dnsOverHttpsEnabled': dnsOverHttpsEnabled,
            'dnsOverHttpsEndpoint': dnsOverHttpsEndpoint,
            'dnsOverHttpsCustomEndpoints': dnsOverHttpsCustomEndpoints,
            'allowPluginPrivateNetwork': allowPluginPrivateNetwork,
            'echHostsBySource': echHostsBySource,
          }),
        );
        if (!saved) throw StateError('Could not save network preferences');
      } catch (_) {
        _current._applyEncryptedDns();
        rethrow;
      }
      configureQjsPrivateNetwork(allow: allowPluginPrivateNetwork);
      _current = this;
    } finally {
      _saving = false;
    }
  }
}
