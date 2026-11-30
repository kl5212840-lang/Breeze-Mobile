import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/widgets/android_glass_plate.dart';
import 'package:zephyr/widgets/app_interface_style.dart';
import 'package:zephyr/widgets/native_material_surface.dart';

/// The avatar photo and the decorative material are separate layers.
class PluginAccountAvatarFrame extends StatelessWidget {
  const PluginAccountAvatarFrame({
    super.key,
    required this.size,
    required this.child,
    this.hasAccount = true,
    this.glassRim = false,
  });

  static const _rimThicknessRatio = 0.06;
  static const _photoDiameterRatio = 1 - 2 * _rimThicknessRatio;

  static double diameterWithRim(double photoDiameter) =>
      photoDiameter / _photoDiameterRatio;

  static final _frostedBlur = ImageFilter.blur(sigmaX: 6, sigmaY: 6);

  final double size;
  final Widget child;
  final bool hasAccount, glassRim;

  @override
  Widget build(BuildContext context) {
    final system = AppInterfaceStyleScope.usesSystem(context);
    final eInk = context.select<GlobalSettingCubit?, bool>(
      (cubit) => cubit?.state.eInkSetting.enabled ?? false,
    );
    final highContrast = MediaQuery.highContrastOf(context);
    final colors = Theme.of(context).colorScheme;
    final native =
        hasAccount &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        system &&
        !eInk;
    final breezeRim = glassRim && hasAccount && !system;
    final android = hasAccount && AndroidGlassPlate.enabledOf(context);
    final photoDiameter = glassRim || native || android
        ? size * _photoDiameterRatio
        : size;
    final frostedBase = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: eInk || highContrast
            ? colors.surfaceContainerHighest
            : colors.surfaceContainerHighest.withValues(alpha: .64),
        border: Border.all(
          color: eInk || highContrast ? colors.outline : colors.outlineVariant,
        ),
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (native || android)
            Positioned.fill(
              child: NativeMaterialSurface(
                radius: size / 2,
                androidRole: AndroidGlassRole.track,
                child: const SizedBox.expand(),
              ),
            )
          else if (breezeRim)
            Positioned.fill(
              child: IgnorePointer(
                child: ClipOval(
                  child: eInk || highContrast
                      ? frostedBase
                      : BackdropFilter(
                          filter: _frostedBlur,
                          child: frostedBase,
                        ),
                ),
              ),
            ),
          Center(
            child: SizedBox.square(
              dimension: photoDiameter,
              child: ClipOval(
                key: const ValueKey('account-avatar.photo'),
                // Keep transparent images opaque where they cover the base.
                child: native || breezeRim || android
                    ? ColoredBox(
                        color: colors.surface.withAlpha(255),
                        child: child,
                      )
                    : child,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
