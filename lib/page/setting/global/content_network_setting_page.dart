import 'package:zephyr/widgets/touch_hover_intent.dart';
import 'package:auto_route/auto_route.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/setting/common/setting_ui.dart';
import 'package:zephyr/widgets/interface_symbol.dart';
import 'package:zephyr/page/setting/global/widgets.dart';
import 'package:zephyr/page/setting/network/routing_rules_page.dart';
import 'package:zephyr/network/plugin_network_preferences.dart';
import 'package:zephyr/widgets/breeze_switch.dart';
import 'package:zephyr/widgets/short_alert.dart';
import 'package:zephyr/widgets/toast.dart';

@RoutePage()
class ContentNetworkSettingPage extends StatefulWidget {
  const ContentNetworkSettingPage({super.key});

  @override
  State<ContentNetworkSettingPage> createState() =>
      _ContentNetworkSettingPageState();
}

class _ContentNetworkSettingPageState extends State<ContentNetworkSettingPage> {
  static const _defaultEndpoints = {
    PluginNetworkPreferences.defaultEndpoint: 'Cloudflare',
    'https://dns.google/dns-query': 'Google',
  };
  bool _applying = false;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<GlobalSettingCubit>();
    final state = cubit.state;
    final network = PluginNetworkPreferences.current;

    return SettingPageShell(
      grouped: true,
      title: t.settings.contentAndNetwork,
      child: SettingListView(
        children: [
          settingSectionTitle(
            context,
            t.settings.content,
            icon: Icons.filter_alt_outlined,
          ),
          editMaskedKeywords(context),
          _chineseConvertMode(state, cubit),

          const SizedBox(height: 8),
          const Divider(height: 1, thickness: 0.3),
          settingSectionTitle(
            context,
            t.settings.network,
            icon: Icons.wifi_outlined,
          ),
          TouchHoverIntent(
            identity: 'content_network_setting_page:0',
            builder: (context, hover) => ListTile(
              hoverColor: hover.hoverColor(),
              leading: const InterfaceSymbol(
                symbol: 'arrow.triangle.branch',
                fallback: Icons.alt_route_rounded,
              ),
              title: Text(t.routingRules.title),
              subtitle: Text(t.routingRules.entryHint),
              trailing: const InterfaceSymbol(
                symbol: 'chevron.right',
                fallback: Icons.chevron_right,
              ),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(builder: (_) => const RoutingRulesPage()),
              ),
            ),
          ),
          proxyToggle(
            context,
            enabled: state.proxySetting.enabled,
            type: state.proxySetting.type,
            currentProxy: state.proxySetting.address,
            title: t.routingRules.internalProxy,
          ),
          BreezeSwitchListTile(
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.dns_outlined),
              title: Text(t.settings.dohEnabled),
              subtitle: Text(t.settings.dohSubtitle),
              thumbIcon: settingSwitchThumbIcon(context),
              value: network.dnsOverHttpsEnabled,
              onChanged: _applying
                  ? null
                  : (enabled) => _setDoh(
                      enabled: enabled,
                      endpoint: network.dnsOverHttpsEndpoint,
                    ),
            ),
          ),
          if (network.dnsOverHttpsEnabled) ..._dohEndpoints(network),
          BreezeSwitchListTile(
            SwitchListTile.adaptive(
              secondary: const Icon(Icons.lan_outlined),
              title: Text(t.settings.allowPluginPrivateNetwork),
              subtitle: Text(t.settings.allowPluginPrivateNetworkSubtitle),
              thumbIcon: settingSwitchThumbIcon(context),
              value: network.allowPluginPrivateNetwork,
              onChanged: _applying
                  ? null
                  : (allow) => _apply(
                      network.copyWith(allowPluginPrivateNetwork: allow).save,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _dohEndpoints(PluginNetworkPreferences state) {
    final current = state.dnsOverHttpsEndpoint;
    final endpoints = {
      ..._defaultEndpoints,
      for (final url in state.dnsOverHttpsCustomEndpoints) url: url,
    };
    return [
      SettingChoiceTile<String>(
        title: t.settings.dohEndpoint,
        description: current,
        value: current,
        items: endpoints,
        enabled: !_applying,
        onChanged: (endpoint) => _setDoh(enabled: true, endpoint: endpoint),
      ),
      ListTile(
        leading: const Icon(Icons.add),
        title: Text(t.settings.dohAddEndpoint),
        enabled: !_applying,
        onTap: _addEndpoint,
      ),
      if (state.dnsOverHttpsCustomEndpoints.contains(current))
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: Text(t.settings.dohRemoveEndpoint),
          enabled: !_applying,
          onTap: () => _removeEndpoint(current),
        ),
    ];
  }

  Future<void> _addEndpoint() async {
    String? validEndpoint;
    final endpoint = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(t.settings.dohAddEndpoint),
          content: TextField(
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: t.settings.dohEndpoint,
              hintText: 'https://resolver.example/dns-query',
            ),
            onChanged: (text) {
              final uri = Uri.tryParse(text.trim());
              setDialogState(() {
                validEndpoint =
                    uri != null &&
                        uri.scheme == 'https' &&
                        uri.host.isNotEmpty &&
                        uri.userInfo.isEmpty &&
                        !uri.hasFragment &&
                        !uri.hasQuery
                    ? uri.toString()
                    : null;
              });
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(t.common.cancel),
            ),
            TextButton(
              onPressed: validEndpoint == null
                  ? null
                  : () => Navigator.of(dialogContext).pop(validEndpoint),
              child: Text(t.common.save),
            ),
          ],
        ),
      ),
    );
    if (endpoint == null || !mounted) return;
    await _setDoh(
      enabled: true,
      endpoint: endpoint,
      custom: {
        ...PluginNetworkPreferences.current.dnsOverHttpsCustomEndpoints,
        if (!_defaultEndpoints.containsKey(endpoint)) endpoint,
      }.toList(),
    );
  }

  Future<void> _removeEndpoint(String endpoint) async {
    final confirmed = await confirmShortAlert(
      context: context,
      title: Text(t.settings.dohRemoveEndpoint),
      content: Text(endpoint),
      confirmLabel: t.common.delete,
      destructive: true,
      adaptiveRoute: true,
    );
    if (confirmed != true || !mounted) return;
    final current = PluginNetworkPreferences.current;
    await _setDoh(
      enabled: current.dnsOverHttpsEnabled,
      endpoint: current.dnsOverHttpsEndpoint == endpoint
          ? _defaultEndpoints.keys.first
          : current.dnsOverHttpsEndpoint,
      custom: current.dnsOverHttpsCustomEndpoints
          .where((url) => url != endpoint)
          .toList(),
    );
  }

  Future<void> _setDoh({
    required bool enabled,
    required String endpoint,
    List<String>? custom,
  }) => _apply(
    PluginNetworkPreferences.current
        .copyWith(
          dnsOverHttpsEnabled: enabled,
          dnsOverHttpsEndpoint: endpoint,
          dnsOverHttpsCustomEndpoints: custom,
        )
        .save,
  );

  Future<void> _apply(Future<void> Function() save) async {
    if (_applying) return;
    setState(() => _applying = true);
    try {
      await save();
    } catch (_) {
      if (mounted) {
        showErrorToast(t.settings.networkPreferenceFailed, context: context);
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Widget _chineseConvertMode(
    GlobalSettingState state,
    GlobalSettingCubit cubit,
  ) {
    final chineseConvertItems = <ChineseConvertMode, String>{
      ChineseConvertMode.off: t.settings.chineseConvertOff,
      ChineseConvertMode.simplified: t.settings.chineseConvertSimplified,
      ChineseConvertMode.traditional: t.settings.chineseConvertTraditional,
    };

    return SettingChoiceTile<ChineseConvertMode>(
      leading: const InterfaceSymbol(
        symbol: 'character.bubble',
        fallback: Icons.translate_outlined,
      ),
      title: t.settings.chineseConvert,
      description: t.settings.chineseConvertSubtitle,
      value: state.chineseConvertMode,
      items: chineseConvertItems,
      onChanged: (ChineseConvertMode value) {
        if (value == state.chineseConvertMode) return;
        cubit.updateState(
          (current) => current.copyWith(chineseConvertMode: value),
        );
      },
    );
  }

  // Widget _updateAccelerate(GlobalSettingState state, GlobalSettingCubit cubit) {
  //   return SwitchListTile.adaptive(
  //     secondary: const Icon(Icons.rocket_launch_outlined),
  //     title: Text(t.settings.updateAccelerate),
  //     subtitle: Text(t.settings.updateAccelerateSubtitle),
  //     thumbIcon: kSettingSwitchThumbIcon,
  //     value: state.updateAccelerate,
  //     onChanged: (bool value) {
  //       cubit.updateState(
  //         (current) => current.copyWith(updateAccelerate: value),
  //       );
  //     },
  //   );
  // }
}
