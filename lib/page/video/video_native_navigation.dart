import 'package:zephyr/widgets/android_glass_plate.dart';
import 'package:zephyr/widgets/native_material_surface.dart';
import 'package:zephyr/widgets/native_view_occlusion.dart';
import 'package:zephyr/widgets/app_interface_style.dart';
import 'package:zephyr/widgets/breeze_navigation_bar.dart';
import 'package:zephyr/widgets/breeze_control_colors.dart';
import 'package:zephyr/widgets/breeze_control_motion.dart';
import 'package:zephyr/widgets/breeze_theme_colors.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show SemanticsRole, lerpDouble;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/config/global/navigation_appearance.dart';
import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';

/// The main tab host paints behind its native island. Scroll content reserves
/// this measured extent internally, without shortening the page viewport.
class NativeNavigationInset extends InheritedWidget {
  const NativeNavigationInset({
    super.key,
    required this.bottom,
    required super.child,
  });
  final double bottom;
  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<NativeNavigationInset>()
          ?.bottom ??
      0;
  static double scrollBottom(BuildContext context) {
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final island = of(context);
    return island > safeBottom ? island : safeBottom;
  }

  @override
  bool updateShouldNotify(NativeNavigationInset oldWidget) =>
      bottom != oldWidget.bottom;
}

/// Site navigation follows the app appearance independently of player controls.
/// Breeze uses the shared tab bar. In system style UIKit owns iOS tab semantics
/// and material. Android system style uses the shared glass island.
class VideoNativeNavigation extends StatefulWidget {
  const VideoNativeNavigation({
    super.key,
    required this.items,
    this.onHeightChanged,
    required this.symbols,
    this.selectedSymbols = const [],
    this.badgeValues = const [],
    required this.currentIndex,
    required this.onTap,
  });
  final List<BottomNavigationBarItem> items;
  final ValueChanged<double>? onHeightChanged;
  final List<String> symbols;
  final List<String?> selectedSymbols;
  final List<String?> badgeValues;
  final int currentIndex;
  final ValueChanged<int>? onTap;

  static const _androidHorizontalMargin = 19.0;
  static const _androidMinimumBottomClearance = 22.0;
  static const _androidSystemNavigationGap = 2.0;

  static double _androidBottomClearanceOf(BuildContext context) => math.max(
    _androidMinimumBottomClearance,
    MediaQuery.paddingOf(context).bottom + _androidSystemNavigationGap,
  );

  static double androidContentHeightOf(BuildContext context) =>
      58 + (MediaQuery.textScalerOf(context).scale(11) - 11).clamp(0, 48);

  static double androidFloatingHeightOf(BuildContext context) =>
      androidContentHeightOf(context) + _androidBottomClearanceOf(context);

  @override
  State<VideoNativeNavigation> createState() => _VideoNativeNavigationState();
}

class _VideoNativeNavigationState extends State<VideoNativeNavigation> {
  MethodChannel? _channel;
  Map<String, dynamic>? _sent;
  double? _nativeHeight;
  Map<String, dynamic> _arguments(BuildContext context) => {
    'selected': widget.currentIndex,
    'dark': Theme.of(context).brightness == Brightness.dark,
    'accent': Theme.of(context).colorScheme.primary.toARGB32(),
    'enabled': widget.onTap != null,
    if (widget.badgeValues.isNotEmpty) 'badges': widget.badgeValues,
    'items': [
      for (var i = 0; i < widget.items.length; i++)
        {
          'title': widget.items[i].label ?? '',
          'symbol': widget.symbols.elementAtOrNull(i) ?? 'circle',
          if (widget.selectedSymbols.elementAtOrNull(i) case final symbol?)
            'selectedSymbol': symbol,
        },
    ],
  };
  Future<void> _update(Map<String, dynamic> args) async {
    if (_channel == null ||
        const DeepCollectionEquality().equals(_sent, args)) {
      return;
    }
    _sent = args;
    try {
      await _channel!.invokeMethod<void>('update', args);
    } catch (_) {}
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    _channel = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AppInterfaceStyleScope.usesSystem(context)) {
      return BreezeNavigationBar(
        contentHeight: BreezeNavigationBar.contentHeightOf(context),
        selectedIndex: widget.currentIndex,
        destinations: [
          for (final item in widget.items)
            NavigationDestination(
              icon: item.icon,
              selectedIcon: item.activeIcon,
              label: item.label ?? '',
              tooltip: item.tooltip ?? item.label,
              enabled: widget.onTap != null,
            ),
        ],
        onSelected: (index) => widget.onTap?.call(index),
      );
    }
    if (AppInterfaceStyleScope.usesAndroidSystem(context)) {
      return _AndroidNavigationIsland(
        items: widget.items,
        badgeValues: widget.badgeValues,
        currentIndex: widget.currentIndex,
        onTap: widget.onTap,
      );
    }
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        items: widget.items,
        currentIndex: widget.currentIndex,
        onTap: widget.onTap,
      );
    }
    final args = _arguments(context);
    unawaited(_update(args));
    // UIKit's fitting height includes its own bottom accommodation. Wrapping
    // a short native bar in Flutter SafeArea compressed the glass platter and
    // left symbols outside it. Allocate the native height only once.
    return SizedBox(
      height: _nativeHeight ?? 49 + MediaQuery.viewPaddingOf(context).bottom,
      child: NativeViewOcclusion(
        child: UiKitView(
          viewType: 'breeze.video.navigation',
          creationParams: args,
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: (id) {
            if (!mounted) return;
            _channel?.setMethodCallHandler(null);
            _channel = MethodChannel('breeze.video.navigation.$id')
              ..setMethodCallHandler((call) async {
                if (!mounted) return;
                if (call.method == 'height' && call.arguments is num) {
                  final height = (call.arguments as num).toDouble();
                  if (height.isFinite &&
                      height >= 49 &&
                      height <= 160 &&
                      height != _nativeHeight) {
                    setState(() => _nativeHeight = height);
                    widget.onHeightChanged?.call(height);
                  }
                  return;
                }
                if (call.method != 'select' || call.arguments is! int) {
                  return;
                }
                final index = call.arguments as int;
                if (index >= 0 && index < widget.items.length) {
                  widget.onTap?.call(index);
                }
              });
            _sent = null;
            unawaited(_update(_arguments(context)));
          },
        ),
      ),
    );
  }
}

class _AndroidNavigationIsland extends StatelessWidget {
  const _AndroidNavigationIsland({
    required this.items,
    required this.badgeValues,
    required this.currentIndex,
    required this.onTap,
  });

  final List<BottomNavigationBarItem> items;
  final List<String?> badgeValues;
  final int currentIndex;
  final ValueChanged<int>? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final eInk = context.select<GlobalSettingCubit?, bool>(
      (cubit) => cubit?.state.eInkSetting.enabled ?? false,
    );
    final highContrast = MediaQuery.highContrastOf(context) || eInk;
    final selection = BreezeControlColors.androidNavigationSelection(
      colors,
      highContrast: highContrast,
    );
    final blurSelection =
        !highContrast && AndroidGlassPlate.supportsBackdropRefraction;
    final dark = colors.brightness == Brightness.dark;
    final selectionBase = dark
        ? colors.surfaceDim
        : Color.alphaBlend(
            colors.onSurfaceVariant.withValues(alpha: .18),
            colors.surface,
          );
    final selectionFill = switch ((highContrast, dark, blurSelection)) {
      (true, _, _) => selection.fill,
      (false, false, true) => colors.onSurface.withValues(alpha: .14),
      _ => selectionBase.withValues(alpha: blurSelection ? .64 : .79),
    };
    final active = BreezeThemeColors.readableOn(
      selection.foreground,
      Color.alphaBlend(selectionFill, selection.track),
    );
    final idle = BreezeThemeColors.readableOn(
      colors.onSurface,
      selection.track,
    );
    final height = VideoNativeNavigation.androidContentHeightOf(context);
    final labels = MaterialLocalizations.of(context);
    final enabled = onTap != null;
    return SafeArea(
      top: false,
      minimum: EdgeInsets.only(
        bottom: VideoNativeNavigation._androidBottomClearanceOf(context),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: VideoNativeNavigation._androidHorizontalMargin,
        ),
        child: RepaintBoundary(
          child: NativeMaterialSurface(
            radius: height / 2,
            androidRole: AndroidGlassRole.navigation,
            floating: true,
            readableContent: true,
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Stack(
                  children: [
                    if (items.isNotEmpty)
                      Positioned.fill(
                        child: _AndroidNavigationSelection(
                          count: items.length,
                          index: currentIndex,
                          color: selectionFill,
                          blurBackdrop: blurSelection,
                          duration:
                              eInk || MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 150),
                        ),
                      ),
                    Semantics(
                      role: SemanticsRole.tabBar,
                      container: true,
                      explicitChildNodes: true,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (index, item) in items.indexed)
                            Expanded(
                              child: BreezeNavigationTab(
                                key: ValueKey('android-navigation-tab-$index'),
                                tab: NavigationDestination(
                                  icon: item.icon,
                                  selectedIcon: item.activeIcon,
                                  label: item.label ?? '',
                                  tooltip: item.tooltip ?? item.label,
                                  enabled: enabled,
                                ),
                                selected: index == currentIndex,
                                foreground: enabled
                                    ? (index == currentIndex ? active : idle)
                                    : colors.onSurface.withValues(alpha: .38),
                                glass: true,
                                semanticsLabel: [
                                  if (badgeValues.elementAtOrNull(index)
                                      case final value?)
                                    value,
                                  item.label ?? '',
                                  labels.tabLabel(
                                    tabIndex: index + 1,
                                    tabCount: items.length,
                                  ),
                                ].join('\n'),
                                onTap: enabled ? () => onTap!(index) : null,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AndroidNavigationSelection extends StatelessWidget {
  const _AndroidNavigationSelection({
    required this.count,
    required this.index,
    required this.color,
    required this.blurBackdrop,
    required this.duration,
  });

  final int count, index;
  final Color color;
  final bool blurBackdrop;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    const corners = BorderRadius.all(Radius.circular(80));
    final blurSigma = blurBackdrop
        ? lerpDouble(
            3.2,
            4.5,
            navigationGlassTintPercent(
                  AndroidGlassPlate.transparencyOf(context),
                ) /
                100,
          )!
        : 0.0;
    return IgnorePointer(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var tabIndex = 0; tabIndex < count; tabIndex++)
            Expanded(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    left: -4,
                    right: -4,
                    top: 4,
                    bottom: 4,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: tabIndex == index ? 1 : 0),
                      duration: duration,
                      curve: BreezeControlMotion.curve,
                      builder: (context, progress, _) {
                        final selected = tabIndex == index;
                        final plate = DecoratedBox(
                          key: selected
                              ? const ValueKey('android-navigation-selection')
                              : null,
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: color.a * progress),
                            borderRadius: corners,
                          ),
                        );
                        final sigma = blurSigma * progress;
                        if (!selected || sigma < .3) return plate;
                        return ClipRRect(
                          borderRadius: corners,
                          child: BackdropFilter(
                            filterConfig: ImageFilterConfig.blur(
                              sigmaX: sigma,
                              sigmaY: sigma,
                              bounded: true,
                            ),
                            child: plate,
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
