import 'dart:ui' show FragmentShader;

import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show LiquidGlassSettings, LiquidShape;
// The pinned renderer loads a fixed shader asset. Keep its geometry and
// backdrop passes, substituting only the navigation shader.
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/liquid_glass.dart';
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/liquid_glass_layer.dart';
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/liquid_glass_render_scope.dart';
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/multi_shader_builder.dart';
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/rendering/liquid_glass_render_object.dart';

class AndroidNavigationGlass extends StatefulWidget {
  const AndroidNavigationGlass({
    super.key,
    required this.shape,
    required this.settings,
  });

  final LiquidShape shape;
  final LiquidGlassSettings settings;

  @override
  State<AndroidNavigationGlass> createState() => _AndroidNavigationGlassState();
}

class _AndroidNavigationGlassState extends State<AndroidNavigationGlass> {
  final _link = GeometryRenderLink();
  final _backdropKey = BackdropKey();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BackdropGroup(
    backdropKey: _backdropKey,
    child: RepaintBoundary(
      child: LiquidGlassRenderScope(
        settings: widget.settings,
        child: InheritedGeometryRenderLink(
          link: _link,
          child: ShaderBuilder(
            (_, shader, child) => _GlassLayer(
              shader: shader,
              link: _link,
              backdropKey: _backdropKey,
              settings: widget.settings,
              child: child!,
            ),
            assetKey: 'asset/shader/android_navigation/glass.frag',
            child: LiquidGlass(
              shape: widget.shape,
              clipBehavior: Clip.antiAlias,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    ),
  );
}

class _GlassLayer extends SingleChildRenderObjectWidget {
  const _GlassLayer({
    required this.shader,
    required this.link,
    required this.backdropKey,
    required this.settings,
    required super.child,
  });

  final FragmentShader shader;
  final GeometryRenderLink link;
  final BackdropKey backdropKey;
  final LiquidGlassSettings settings;

  @override
  RenderLiquidGlassLayer createRenderObject(BuildContext context) =>
      RenderLiquidGlassLayer(
        renderShader: shader,
        link: link,
        backdropKey: backdropKey,
        settings: settings,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        shadows: const [],
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderLiquidGlassLayer renderObject,
  ) {
    renderObject
      ..link = link
      ..backdropKey = backdropKey
      ..settings = settings
      ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
  }
}
