import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:zephyr/network/plugin_network_preferences.dart';
import 'package:zephyr/plugin/bridge/plugin_session_write_fence.dart';

final _networkClock = Stopwatch()..start();
int _interfacesAt = -3000;
Future<List<String>>? _interfaces;

Future<List<String>> _localNetwork(bool refresh) {
  final cached = _interfaces;
  final now = _networkClock.elapsedMilliseconds;
  if (!refresh && cached != null && now - _interfacesAt < 3000) {
    return cached;
  }
  _interfacesAt = now;
  return _interfaces = _readLocalNetwork();
}

Future<List<String>> _readLocalNetwork() async {
  try {
    final interfaces = await NetworkInterface.list();
    return [
      for (final interface in interfaces)
        for (final address in interface.addresses)
          '${interface.name}:${address.address}',
    ]..sort();
  } on SocketException {
    return const [];
  }
}

/// Only the digest leaves the host. A source route and session are independent:
/// refreshing an account on the same network does not age its public probes.
Future<String?> lineMeasurementScope(
  String source,
  String runtime, {
  required bool refresh,
}) async {
  final route = pluginSessionBaseRuntime(runtime);
  if (!route.startsWith('$source@net.')) return null;
  final interfaces = await _localNetwork(refresh);
  if (interfaces.isEmpty) return null;
  final preferences = PluginNetworkPreferences.current;
  final input = [
    route,
    interfaces,
    preferences.allowPluginPrivateNetwork,
    if (preferences.dnsOverHttpsEnabled) ...[
      preferences.dnsOverHttpsEndpoint,
      [...?preferences.echHostsBySource[source]]..sort(),
    ],
  ];
  return sha256.convert(utf8.encode(jsonEncode(input))).toString();
}
