import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/config/global/navigation_appearance.dart';
import 'package:zephyr/widgets/android_navigation_glass.dart';
import 'package:zephyr/widgets/app_interface_style.dart';

enum AndroidGlassRole {
  toolbar,
  toolbarSelected,
  search,
  navigation,
  track,
  selection,
  panel,
}

/// Shared optical treatment for Android chrome. Navigation and search can
/// sample their backdrop. Small buttons use a single-pass light shader.
class AndroidGlassPlate extends StatelessWidget {
  const AndroidGlassPlate({
    super.key,
    required this.role,
    required this.corners,
    this.transparency,
    this.refractionStrength,
  });

  static const _highlightEnd = .76;

  final AndroidGlassRole role;
  final BorderRadius corners;
  final int? transparency;
  final int? refractionStrength;

  static bool enabledOf(BuildContext context, {bool? systemStyle}) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      (systemStyle ?? AppInterfaceStyleScope.usesSystem(context)) &&
      !MediaQuery.highContrastOf(context) &&
      !context.select<GlobalSettingCubit?, bool>(
        (cubit) => cubit?.state.eInkSetting.enabled ?? false,
      );

  static bool get supportsBackdropRefraction =>
      ImageFilter.isShaderFilterSupported;

  static int transparencyOf(BuildContext context) =>
      context.select<GlobalSettingCubit?, int>(
        (cubit) =>
            cubit?.state.navigationTransparency ??
            defaultNavigationTransparency,
      );

  static ({double thickness, double refractiveIndex}) refractionFor(
    int strength, {
    required bool navigation,
  }) {
    final fraction = normalizeGlassRefractionStrength(strength) / 100;
    final remaining = 1 - fraction;
    final thickness = (navigation ? 20.0 : 8.0) + 20 * fraction;
    // Spread the navigation bevel across more pixels, with a gentler peak
    // displacement so horizontal text doesn't bunch up against its edges.
    final reach = navigation
        ? 28 * (1 - remaining * remaining)
        : 19 * (1 - remaining * remaining * remaining);
    final refractiveIndex = 1 + reach * 3 / (8 * thickness);
    return (thickness: thickness, refractiveIndex: refractiveIndex);
  }

  ({double thickness, double refractiveIndex}) _refractionOf(
    BuildContext context, {
    required bool navigation,
  }) => refractionFor(
    refractionStrength ??
        context.select<GlobalSettingCubit?, int>(
          (cubit) =>
              cubit?.state.glassRefractionStrength ??
              defaultGlassRefractionStrength,
        ),
    navigation: navigation,
  );

  static Color track(ColorScheme colors) => Color.alphaBlend(
    colors.onSurface.withValues(
      alpha: colors.brightness == Brightness.dark ? .07 : .065,
    ),
    colors.surface,
  );

  static Color selected(ColorScheme colors, Color track) =>
      colors.brightness == Brightness.dark
      ? Color.alphaBlend(colors.onSurface.withValues(alpha: .15), track)
      : Color.lerp(track, Colors.white, .84)!;

  static double tintOpacity(
    AndroidGlassRole role,
    int transparency, {
    required Brightness brightness,
  }) {
    final tint = navigationGlassTintPercent(transparency) / 100;
    final dark = brightness == Brightness.dark;
    return switch (role) {
      AndroidGlassRole.toolbar ||
      AndroidGlassRole.toolbarSelected ||
      AndroidGlassRole.track => .68 + tint * .28,
      AndroidGlassRole.search => .50 + tint * .35,
      AndroidGlassRole.navigation => dark ? .34 + tint * .46 : .22 + tint * .54,
      AndroidGlassRole.selection => .78 + tint * .19,
      AndroidGlassRole.panel => .84 + tint * .14,
    };
  }

  static double navigationBodyLift(int transparency, Brightness brightness) {
    if (!supportsBackdropRefraction || brightness == Brightness.dark) return 0;
    final tint = navigationGlassTintPercent(transparency) / 100;
    final opacity = tintOpacity(
      AndroidGlassRole.navigation,
      transparency,
      brightness: brightness,
    );
    // Add a neutral contribution that fades linearly across the tint control.
    return .29 * (1 - tint) / (1 - opacity);
  }

  static Color _plateHighlight(bool dark) =>
      Colors.white.withValues(alpha: dark ? .07 : .18);

  static Color tint(ColorScheme colors, AndroidGlassRole role) {
    final dark = colors.brightness == Brightness.dark;
    final controlSurface = dark
        ? colors.surfaceBright
        : colors.surfaceContainerLowest;
    return switch (role) {
      AndroidGlassRole.toolbar || AndroidGlassRole.search => controlSurface,
      AndroidGlassRole.toolbarSelected => Color.lerp(
        controlSurface,
        colors.primaryContainer,
        .56,
      )!,
      AndroidGlassRole.navigation =>
        dark
            ? colors.surfaceBright
            : Color.alphaBlend(
                colors.primary.withValues(alpha: .065),
                colors.surface,
              ),
      AndroidGlassRole.track => track(colors),
      AndroidGlassRole.selection => selected(colors, track(colors)),
      AndroidGlassRole.panel => colors.surfaceContainerLow,
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final currentTransparency = transparency ?? transparencyOf(context);
    final opacity = tintOpacity(
      role,
      currentTransparency,
      brightness: colors.brightness,
    );
    final body = tint(colors, role).withValues(alpha: opacity);
    if (role == AndroidGlassRole.navigation) {
      final tintFactor = navigationGlassTintPercent(currentTransparency) / 100;
      final refraction = supportsBackdropRefraction;
      final optics = refraction
          ? _refractionOf(context, navigation: true)
          : null;
      final preset = dark
          ? glass.LiquidGlassSettings.ios27Dark
          : glass.LiquidGlassSettings.ios27Light;
      final settings = preset.copyWith(
        // Let the clear end keep more of the refracted backdrop detail.
        bodyMode: glass.GlassBodyMode.clear,
        glassColor: body,
        shadow: const [],
        blur: refraction ? .6 + .2 * tintFactor : 4,
        frost: refraction ? 7 : 0,
        frostOpacity: lerpDouble(dark ? .34 : .28, .56, tintFactor)!,
        whitenStrength: navigationBodyLift(
          currentTransparency,
          colors.brightness,
        ),
        whitenGated: false,
        saturation: dark ? 1.15 : 1.35,
        thickness: optics?.thickness ?? 12,
        refractiveIndex: optics?.refractiveIndex ?? 1,
        rimShade: refraction ? (dark ? .16 : .27) : 0,
        lightAngle: refraction ? preset.lightAngle + .30 : preset.lightAngle,
        rimLight: dark ? .73 : .82,
      );
      final shape = glass.LiquidRoundedRectangle(
        borderRadius: corners.topLeft.x,
      );
      if (refraction) {
        return AndroidNavigationGlass(shape: shape, settings: settings);
      }
      return glass.AdaptiveGlass(
        shape: shape,
        settings: settings.copyWith(
          lightIntensity: .23,
          ambientStrength: .13,
          fresnelStrength: .6,
        ),
        child: const SizedBox.expand(),
      );
    }
    if (role == AndroidGlassRole.toolbar ||
        role == AndroidGlassRole.toolbarSelected ||
        role == AndroidGlassRole.search) {
      return _controlGlass(context, body, dark: dark);
    }
    return CustomPaint(
      painter: role == AndroidGlassRole.track
          ? _ChromePlatePainter(
              corners: corners,
              body: body,
              light: dark ? colors.onSurface : colors.surfaceContainerLowest,
              shade: colors.onSurface,
              dark: dark,
            )
          : _GlassPlatePainter(
              corners: corners,
              body: body,
              role: role,
              dark: dark,
            ),
      child: const SizedBox.expand(),
    );
  }

  Widget _controlGlass(BuildContext context, Color body, {required bool dark}) {
    final search = role == AndroidGlassRole.search;
    final refractsBackdrop = search && supportsBackdropRefraction;
    final optics = refractsBackdrop
        ? _refractionOf(context, navigation: false)
        : null;
    final preset = dark
        ? glass.LiquidGlassSettings.ios27Dark
        : glass.LiquidGlassSettings.ios27Light;
    return glass.AdaptiveGlass(
      shape: glass.LiquidRoundedRectangle(borderRadius: corners.topLeft.x),
      quality: refractsBackdrop
          ? glass.GlassQuality.premium
          : glass.GlassQuality.standard,
      settings: preset.copyWith(
        bodyMode: glass.GlassBodyMode.clear,
        glassColor: body,
        thickness: optics?.thickness ?? (search ? 22 : 15),
        refractiveIndex: optics?.refractiveIndex ?? 1,
        blur: refractsBackdrop ? 1.3 : 0,
        frost: refractsBackdrop ? 5 : 0,
        frostOpacity: .32,
        saturation: 1.12,
        lightIntensity: search ? .14 : .32,
        ambientStrength: search ? .055 : .11,
        fresnelStrength: search ? 0 : .72,
        rimShade: 0,
        rimLight: search ? .24 : .58,
        bodyShade: 0,
        shadow: const [],
      ),
      child: const SizedBox.expand(),
    );
  }
}

/// A soft edge on segmented tracks and dense labels without backdrop capture.
class _ChromePlatePainter extends CustomPainter {
  const _ChromePlatePainter({
    required this.corners,
    required this.body,
    required this.light,
    required this.shade,
    required this.dark,
  });

  final BorderRadius corners;
  final Color body, light, shade;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final shape = corners.toRRect(rect);
    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.alphaBlend(light.withValues(alpha: dark ? .028 : .17), body),
          body,
          Color.alphaBlend(shade.withValues(alpha: .013), body),
        ],
        stops: const [0, .56, 1],
      ).createShader(rect);
    canvas.drawRRect(shape, paint);

    if (size.shortestSide <= 1.5) return;
    paint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        light.withValues(alpha: dark ? .15 : .82),
        Colors.transparent,
        shade.withValues(alpha: dark ? .025 : .085),
      ],
      stops: const [0, .53, 1],
    ).createShader(rect);
    canvas.drawDRRect(shape, shape.deflate(.75), paint);
  }

  @override
  bool shouldRepaint(_ChromePlatePainter oldDelegate) =>
      corners != oldDelegate.corners ||
      body != oldDelegate.body ||
      light != oldDelegate.light ||
      shade != oldDelegate.shade ||
      dark != oldDelegate.dark;
}

class _GlassPlatePainter extends CustomPainter {
  const _GlassPlatePainter({
    required this.corners,
    required this.body,
    required this.role,
    required this.dark,
  });

  final BorderRadius corners;
  final Color body;
  final AndroidGlassRole role;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = corners.toRRect(rect);
    final floating = role == AndroidGlassRole.panel;
    final highlight = AndroidGlassPlate._plateHighlight(dark);
    final paint = Paint();
    if (role == AndroidGlassRole.selection) {
      paint.color = body;
    } else {
      paint.shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color.alphaBlend(highlight, body), body],
        stops: const [0, AndroidGlassPlate._highlightEnd],
      ).createShader(rect);
    }
    canvas.drawRRect(shape, paint);

    if (!floating) return;
    paint.shader = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Colors.white.withValues(alpha: dark ? .23 : .68),
        Colors.white.withValues(alpha: dark ? .07 : .20),
        Colors.transparent,
      ],
      stops: const [0, .50, 1],
    ).createShader(rect);
    canvas.drawDRRect(shape, shape.deflate(.65), paint);
  }

  @override
  bool shouldRepaint(_GlassPlatePainter oldDelegate) =>
      corners != oldDelegate.corners ||
      body != oldDelegate.body ||
      role != oldDelegate.role ||
      dark != oldDelegate.dark;
}
