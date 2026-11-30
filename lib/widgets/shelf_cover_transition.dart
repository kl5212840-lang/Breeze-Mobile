import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/page/video/video_native_navigation.dart';
import 'package:zephyr/platform/eink/eink_page_transitions.dart';
import 'package:zephyr/widgets/breeze_control_motion.dart';
import 'package:zephyr/widgets/collection_cover_privacy.dart';
import 'package:zephyr/widgets/comic_simplify_entry/comic_simplify_entry_info.dart';
import 'package:zephyr/widgets/soft_cover_background.dart';

/// Public information already displayed by the tapped work card.
class ShelfComicPreview {
  const ShelfComicPreview({required this.info, this.cover});

  final ComicSimplifyEntryInfo info;
  final ShelfCoverTransition? cover;
}

/// Serializes the asynchronous plug-in check and route push.
class ShelfCoverNavigation {
  ShelfCoverNavigation(this._available);

  final bool Function() _available;
  bool _opening = false;

  bool get available => _available();

  Future<void> open(Future<void> Function() push) async {
    if (_opening || !available) return;
    _opening = true;
    try {
      await push();
    } finally {
      _opening = false;
    }
  }
}

/// Identifies one mounted cover, even when the same work is in multiple panes.
class ShelfCoverAnchor {
  ShelfCoverAnchor({ShelfCoverAnchor? previous}) : _sharedTag = previous?._tag;

  final Object? _sharedTag;
  Object get _tag => _sharedTag ?? this;
  final coverKey = GlobalKey();
  final _contentKey = GlobalKey();
  ModalRoute<dynamic>? _route;
  _CoverTransitionSourceHostState? _sourcePlane;
  bool _enabled = false;

  Size? get coverSize {
    final box = coverKey.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box.size : null;
  }

  Rect? get _visibleSlice => _coverSlice(
    coverKey.currentContext,
    rootContext: _route?.subtreeContext,
    source: true,
  );
  bool get isVisible => _visibleSlice != null;
  bool get _canFly => _enabled && isVisible;
  bool get canCapture => _canFly;

  static bool isEnabledOf(BuildContext context) =>
      context.select<GlobalSettingCubit?, bool>(
        (cubit) => cubit?.state.coverTransitionEnabled ?? true,
      ) &&
      motionEnabledOf(context);

  static bool motionEnabledOf(BuildContext context) =>
      !MediaQuery.disableAnimationsOf(context) &&
      Theme.of(context).pageTransitionsTheme != einkPageTransitionsTheme;

  Widget buildHero({
    required Widget child,
    required bool enabled,
    bool buildHero = true,
  }) => Builder(
    builder: (context) {
      _enabled = enabled && isEnabledOf(context);
      _route = ModalRoute.of(context);
      _sourcePlane = context
          .getInheritedWidgetOfExactType<_CoverFlightScope>()
          ?.host;
      if (!buildHero) return child;
      // Keep the source discoverable so Flutter can clear its retained
      // placeholder when a returning route has no matching endpoint.
      return Hero(
        tag: _tag,
        transitionOnUserGestures: true,
        curve: _CoverTravelCurve(Navigator.maybeOf(context)),
        createRectTween: _straightCoverTween,
        placeholderBuilder: _keepCoverMounted,
        child: KeyedSubtree(key: _contentKey, child: child),
      );
    },
  );
}

/// Gives each visible work card a stable anchor across rebuilds.
class CoverTransitionSource extends StatefulWidget {
  const CoverTransitionSource({
    super.key,
    this.previous,
    required this.builder,
  });

  final ShelfCoverAnchor? previous;
  final Widget Function(BuildContext, ShelfCoverAnchor) builder;

  @override
  State<CoverTransitionSource> createState() => _CoverTransitionSourceState();
}

class _CoverTransitionSourceState extends State<CoverTransitionSource> {
  late final _anchor = ShelfCoverAnchor(previous: widget.previous);

  @override
  Widget build(BuildContext context) => widget.builder(context, _anchor);
}

/// Paints the moving cover in the source page as it is revealed on iOS.
class CoverTransitionSourceHost extends StatefulWidget {
  const CoverTransitionSourceHost({super.key, required this.child});

  final Widget child;

  @override
  State<CoverTransitionSourceHost> createState() =>
      _CoverTransitionSourceHostState();
}

class _CoverTransitionSourceHostState extends State<CoverTransitionSourceHost> {
  final _flight = ValueNotifier<_ShelfCoverFlight?>(null);

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform != TargetPlatform.iOS) return widget.child;
    final route = ModalRoute.of(context);
    final ancestor = context.getInheritedWidgetOfExactType<_CoverFlightScope>();
    if (ancestor != null && identical(ancestor.route, route)) {
      return widget.child;
    }
    return _CoverFlightScope(
      host: this,
      route: route,
      child: _CoverFlightPlane(flight: _flight, child: widget.child),
    );
  }

  @override
  void dispose() {
    _flight.dispose();
    super.dispose();
  }
}

class _CoverFlightScope extends InheritedWidget {
  const _CoverFlightScope({
    required this.host,
    required this.route,
    required super.child,
  });

  final _CoverTransitionSourceHostState host;
  final ModalRoute<dynamic>? route;

  @override
  bool updateShouldNotify(_CoverFlightScope oldWidget) => false;
}

/// Keeps the decode and the mirrored flight scoped to a destination route.
class CoverTransitionHost extends StatefulWidget {
  const CoverTransitionHost({
    super.key,
    required this.transition,
    required this.child,
  });

  final ShelfCoverTransition? transition;
  final Widget child;

  @override
  State<CoverTransitionHost> createState() => _CoverTransitionHostState();
}

class _CoverTransitionHostState extends State<CoverTransitionHost>
    with TickerProviderStateMixin {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(CoverTransitionHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transition != widget.transition) {
      oldWidget.transition?.unbind();
      _bind();
    }
  }

  void _bind() => widget.transition?.bind(
    this,
    ModalRoute.of(context)?.animation,
    ShelfCoverAnchor.motionEnabledOf(context),
  );

  @override
  void dispose() {
    widget.transition?.unbind();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final transition = widget.transition;
    return CoverTransitionSourceHost(
      child:
          transition == null || Theme.of(context).platform != TargetPlatform.iOS
          ? widget.child
          : _CoverFlightPlane(
              flight: transition._flight,
              destination: true,
              child: widget.child,
            ),
    );
  }
}

class _CoverFlightPlane extends StatelessWidget {
  const _CoverFlightPlane({
    required this.flight,
    required this.child,
    this.destination = false,
  });

  final ValueListenable<_ShelfCoverFlight?> flight;
  final Widget child;
  final bool destination;

  @override
  Widget build(
    BuildContext context,
  ) => ValueListenableBuilder<_ShelfCoverFlight?>(
    valueListenable: flight,
    child: child,
    builder: (context, flight, child) => Stack(
      fit: StackFit.passthrough,
      children: [
        child!,
        if (flight != null)
          Positioned.fill(
            bottom: destination ? 0 : flight.sourceBottomInset,
            child: IgnorePointer(
              // The source-plane copy belongs below its floating navigation.
              child: ClipRect(
                child: ExcludeSemantics(
                  key: ValueKey(
                    destination
                        ? 'shelf-cover.route-paint'
                        : 'shelf-cover.source-paint',
                  ),
                  child: flight.transition._artwork(
                    context,
                    flight.detailRadius,
                    flight: flight,
                    mirror: true,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

RectTween _straightCoverTween(Rect? begin, Rect? end) =>
    RectTween(begin: begin, end: end);

class _CoverTravelCurve extends Curve {
  const _CoverTravelCurve(this.navigator);

  final NavigatorState? navigator;
  static const _settle = Cubic(.25, .29, .56, 1);

  @override
  double transformInternal(double t) =>
      navigator?.userGestureInProgress == true ? t : _settle.transform(t);
}

const _fullCover = Rect.fromLTRB(0, 0, 1, 1);

/// Keeps the clicked card's cover and crop until the detail image can take over.
class ShelfCoverTransition {
  ShelfCoverTransition({
    required this.anchor,
    required this.image,
    required this.size,
    required this.fit,
    required this.softBackground,
    required this.filterQuality,
    required this.shelfRadius,
    required this.privacyEnabled,
    required this.replacementFit,
    this.cachedPath,
    this.forceBlur = false,
    this.restoreProtection = false,
  });

  final ShelfCoverAnchor anchor;
  final ImageProvider? image;
  final Size size;
  final BoxFit fit;
  final bool softBackground;
  final FilterQuality filterQuality;
  final double shelfRadius;
  final bool privacyEnabled;
  final BoxFit replacementFit;
  final String? cachedPath;
  final bool forceBlur;
  final bool restoreProtection;
  final _flight = ValueNotifier<_ShelfCoverFlight?>(null);
  final _images = _ShelfCoverImages();
  final _destinationKey = GlobalKey();
  final _destinationContentKey = GlobalKey();
  bool get isDetailArtworkSettled => _images.isSettled;
  Listenable get detailArtworkChanges => _images;
  Listenable get flightChanges => _flight;
  bool get isFlying => _flight.value != null;

  void bind(TickerProvider vsync, Animation<double>? route, bool motion) =>
      _images.bind(vsync, route, motion);

  void decodeCached(ImageProvider provider, ImageConfiguration configuration) =>
      _images.load(provider, configuration);

  void decodeDetail(
    ImageProvider provider,
    ImageConfiguration configuration, {
    required ValueChanged<Object> onError,
  }) => _images.load(provider, configuration, onError: onError);

  void allowDetailRetry() => _images.allowRetry();

  void unbind() => _images.unbind();

  Widget preview(BuildContext context, double radius) =>
      _artwork(context, radius);

  Widget _artwork(
    BuildContext context,
    double radius, {
    _ShelfCoverFlight? flight,
    bool mirror = false,
  }) => _ShelfCoverArtwork(
    key: ObjectKey(flight ?? this),
    transition: this,
    radius: radius,
    flight: flight,
    mirror: mirror,
    background: flight?.background ?? Theme.of(context).scaffoldBackgroundColor,
    child:
        flight?.shelfArtwork ??
        _shelfArtwork(context, protected: privacyEnabled || restoreProtection),
  );

  Widget _shelfArtwork(BuildContext context, {required bool protected}) {
    final cover = image;
    return CollectionCoverPrivacyScope(
      enabled: protected,
      replacementFit: replacementFit,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: CollectionCoverPrivacy(
          fit: fit,
          image: cover,
          forceBlur: forceBlur,
          child: cover == null
              ? const SizedBox.expand()
              : SoftCoverBackground(
                  image: cover,
                  enabled: softBackground,
                  child: Image(
                    image: cover,
                    fit: fit,
                    filterQuality: filterQuality,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => const SizedBox.expand(),
                  ),
                ),
        ),
      ),
    );
  }

  Widget destination(
    BuildContext context,
    double radius, {
    Widget? child,
    ShelfCoverAnchor? onwardAnchor,
  }) {
    final route = ModalRoute.of(context);
    return _CoverHeroMode(
      enabled: ShelfCoverAnchor.motionEnabledOf(context),
      visible: () {
        final continuesAbove =
            onwardAnchor?._canFly == true &&
            route?.secondaryAnimation?.isDismissed == false;
        return (anchor._canFly || continuesAbove) &&
            _coverSlice(
                  _destinationKey.currentContext,
                  rootContext: route?.subtreeContext,
                ) ==
                _fullCover;
      },
      child: _CoverEndpoint(
        cover: this,
        radius: radius,
        child: Hero(
          key: _destinationKey,
          tag: onwardAnchor?._tag ?? anchor._tag,
          transitionOnUserGestures: true,
          curve: _CoverTravelCurve(Navigator.maybeOf(context)),
          createRectTween: _straightCoverTween,
          placeholderBuilder: _keepCoverMounted,
          flightShuttleBuilder: _buildCoverShuttle,
          child: KeyedSubtree(
            key: _destinationContentKey,
            child: child ?? preview(context, radius),
          ),
        ),
      ),
    );
  }

  Widget _shuttle(
    BuildContext flightContext,
    BuildContext detailContext,
    Animation<double> animation,
    double radius,
  ) {
    final source = _shelfArtwork(detailContext, protected: privacyEnabled);
    // When an unprotected detail heads back to a protected collection, its
    // resting preview must already follow the destination's protection.
    final restore =
        restoreProtection &&
        CollectionCoverPrivacyController.instance.state.value.enabled;
    final artwork = restore
        ? Stack(
            fit: StackFit.expand,
            children: [
              source,
              FadeTransition(
                opacity: animation.drive(
                  CurveTween(
                    curve: const Interval(
                      .25,
                      .74,
                      curve: BreezeControlMotion.curve,
                    ),
                  ),
                ),
                child: _shelfArtwork(detailContext, protected: true),
              ),
            ],
          )
        : source;
    final sourceContext = anchor.coverKey.currentContext;
    final sourceBottomInset = _nativeBottomInset(sourceContext);
    final sourceScreen = sourceContext
        ?.getInheritedWidgetOfExactType<MediaQuery>()
        ?.data
        .size;
    final flight = _ShelfCoverFlight(
      transition: this,
      animation: animation,
      sourceSlice: anchor._visibleSlice ?? _fullCover,
      sourceBottomInset: sourceBottomInset,
      sourceChromeEdge: sourceBottomInset > 0 && sourceScreen != null
          ? sourceScreen.height - sourceBottomInset
          : null,
      detailRadius: radius,
      background: Theme.of(detailContext).scaffoldBackgroundColor,
      shelfArtwork: artwork,
    );
    return _TrackShelfCoverFlight(
      owner: _flight,
      flight: flight,
      child: _artwork(flightContext, radius, flight: flight),
    );
  }
}

/// Consecutive routes can share a tag. The deeper route owns each flight.
Widget _buildCoverShuttle(
  BuildContext context,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext from,
  BuildContext to,
) {
  final detail = direction == HeroFlightDirection.push ? to : from;
  final endpoint = detail.getInheritedWidgetOfExactType<_CoverEndpoint>()!;
  return endpoint.cover._shuttle(context, detail, animation, endpoint.radius);
}

class _CoverEndpoint extends InheritedWidget {
  const _CoverEndpoint({
    required this.cover,
    required this.radius,
    required super.child,
  });

  final ShelfCoverTransition cover;
  final double radius;

  @override
  bool updateShouldNotify(_CoverEndpoint oldWidget) => false;
}

class _ShelfCoverFlight {
  _ShelfCoverFlight({
    required this.transition,
    required this.animation,
    required this.sourceSlice,
    required this.sourceBottomInset,
    required this.sourceChromeEdge,
    required this.detailRadius,
    required this.background,
    required this.shelfArtwork,
  });

  RenderBox? shuttle;
  final ShelfCoverTransition transition;
  final Animation<double> animation;
  final Rect sourceSlice;
  final double sourceBottomInset;
  final double? sourceChromeEdge;
  final double detailRadius;
  final Color background;
  final Widget shelfArtwork;

  Rect clipFor(Size size, double progress) {
    final t = const Interval(
      0,
      .38,
      curve: BreezeControlMotion.curve,
    ).transform(progress);
    final slice = Rect.lerp(sourceSlice, _fullCover, t)!;
    final bounds = Rect.fromLTRB(
      slice.left * size.width,
      slice.top * size.height,
      slice.right * size.width,
      slice.bottom * size.height,
    );
    // The navigator's own shuttle can also paint above the source island.
    // Clip every copy while the artwork is still crossing that edge.
    final edge = sourceChromeEdge;
    final movingCover = shuttle;
    if (edge == null || progress >= .38 || movingCover == null) return bounds;
    final visibleBottom = movingCover.globalToLocal(Offset(0, edge)).dy;
    return visibleBottom.isFinite
        ? Rect.fromLTRB(
            bounds.left,
            bounds.top,
            bounds.right,
            math.min(bounds.bottom, visibleBottom),
          )
        : bounds;
  }
}

class _TrackShelfCoverFlight extends StatefulWidget {
  const _TrackShelfCoverFlight({
    required this.owner,
    required this.flight,
    required this.child,
  });

  final ValueNotifier<_ShelfCoverFlight?> owner;
  final _ShelfCoverFlight flight;
  final Widget child;

  @override
  State<_TrackShelfCoverFlight> createState() => _TrackShelfCoverFlightState();
}

class _TrackShelfCoverFlightState extends State<_TrackShelfCoverFlight> {
  late final _source = widget.flight.transition.anchor._sourcePlane;

  @override
  void initState() {
    super.initState();
    final source = _source;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.owner.value = widget.flight;
      if (source != null && source.mounted) {
        source._flight.value = widget.flight;
      }
    });
  }

  @override
  void dispose() {
    final owner = widget.owner;
    final flight = widget.flight;
    final source = _source;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(owner.value, flight)) owner.value = null;
      if (source != null &&
          source.mounted &&
          identical(source._flight.value, flight)) {
        source._flight.value = null;
      }
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    key: const ValueKey('shelf-cover.flight'),
    child: widget.child,
  );
}

class _ShelfCoverArtwork extends SingleChildRenderObjectWidget {
  const _ShelfCoverArtwork({
    super.key,
    required this.transition,
    required this.radius,
    required this.flight,
    required this.mirror,
    required this.background,
    required super.child,
  });

  final ShelfCoverTransition transition;
  final double radius;
  final _ShelfCoverFlight? flight;
  final bool mirror;
  final Color background;

  @override
  _RenderShelfCoverArtwork createRenderObject(BuildContext context) =>
      _RenderShelfCoverArtwork(transition, flight, mirror, radius, background);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderShelfCoverArtwork renderObject,
  ) {
    renderObject.updateAppearance(radius, background);
  }
}

class _RenderShelfCoverArtwork extends RenderProxyBox {
  _RenderShelfCoverArtwork(
    this.transition,
    this.flight,
    this.mirror,
    this._radius,
    this._background,
  );

  final ShelfCoverTransition transition;
  final _ShelfCoverFlight? flight;
  final bool mirror;
  double _radius;
  Color _background;

  void updateAppearance(double radius, Color background) {
    if (_radius == radius && _background == background) return;
    _radius = radius;
    _background = background;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (!mirror) flight?.shuttle = this;
    transition._images.addListener(markNeedsPaint);
    flight?.animation.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    if (identical(flight?.shuttle, this)) flight?.shuttle = null;
    transition._images.removeListener(markNeedsPaint);
    flight?.animation.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    child!.layout(BoxConstraints.tight(transition.size));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final moving = flight;
    if (!mirror) {
      _paintCover(context, offset, size);
      return;
    }
    final target = moving?.shuttle;
    if (target == null || !target.attached || !target.hasSize) return;
    final transform = target.getTransformTo(this);
    if (!MatrixUtils.transformRect(
      transform,
      Offset.zero & target.size,
    ).isFinite) {
      return;
    }
    // Paint in each page's own plane. A native view can partition the
    // navigator overlay where the two sliding pages meet.
    context.pushTransform(
      needsCompositing,
      offset,
      transform,
      (context, offset) => _paintCover(context, offset, target.size),
    );
  }

  void _paintCover(PaintingContext context, Offset offset, Size coverSize) {
    if (coverSize.isEmpty) return;
    final bounds = Offset.zero & coverSize;
    final moving = flight;
    final motion = moving?.animation.value ?? transition._images.travel;
    final clip = moving?.clipFor(coverSize, motion) ?? bounds;
    if (clip.isEmpty) return;
    final radius = moving == null
        ? _radius
        : lerpDouble(transition.shelfRadius, moving.detailRadius, motion)!;
    void paintClipped(PaintingContext context, Offset offset) {
      context.pushClipRRect(
        needsCompositing,
        offset,
        bounds,
        RRect.fromRectAndRadius(bounds, Radius.circular(radius)),
        (context, offset) {
          final reveal = transition._images.opacity(
            flightProgress: moving?.animation.value,
          );
          if (reveal < 1) {
            // Preserve the shelf artwork's proportions as the slot changes aspect ratio.
            final source = transition.size;
            final scale = math.max(
              coverSize.width / source.width,
              coverSize.height / source.height,
            );
            final left = (coverSize.width - source.width * scale) / 2;
            final top = (coverSize.height - source.height * scale) / 2;
            final transform = Matrix4.diagonal3Values(scale, scale, 1)
              ..setTranslationRaw(left, top, 0);
            context.pushTransform(
              needsCompositing,
              offset,
              transform,
              super.paint,
            );
          }
          if (reveal > 0) {
            transition._images.paint(
              context.canvas,
              offset & coverSize,
              _background,
              reveal,
            );
          }
        },
      );
    }

    if (clip == bounds) {
      paintClipped(context, offset);
    } else {
      context.pushClipRect(needsCompositing, offset, clip, paintClipped);
    }
  }
}

/// One decode and blend for the shuttle, its in-page paint, and the landing
/// slot. A late frame starts the same short fade from its actual readiness.
class _ShelfCoverImages extends ChangeNotifier {
  Animation<double>? _route;
  AnimationController? _fade;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ImageProvider? _requested, _shown;
  ValueChanged<Object>? _onError;
  Object? _earlyError;
  ImageInfo? _current, _previous, _pending;
  bool _motion = true;
  bool _arrived = false;
  bool _detailRequested = false;
  bool _failed = false;

  double get travel => _motion ? (_route?.value ?? 1).clamp(0.0, 1.0) : 1;
  bool get isSettled =>
      _shown == _requested && _previous == null && opacity() == 1;

  void bind(TickerProvider vsync, Animation<double>? route, bool motion) {
    _fade ??= AnimationController(vsync: vsync)
      ..addListener(notifyListeners)
      ..addStatusListener(_finishBlend);
    if (!identical(_route, route)) {
      _route?.removeListener(_routeChanged);
      _route = route;
      route?.addListener(_routeChanged);
    }
    if (_motion != motion) {
      _motion = motion;
      if (!motion && _current != null) _fade!.value = 1;
    }
    _routeChanged();
  }

  void _routeChanged() {
    _arrived = _arrived || _route == null || _route!.isCompleted;
    notifyListeners();
  }

  double opacity({double? flightProgress}) {
    if (_current == null) return 0;
    final ready = _previous == null ? _fade!.value : 1.0;
    final travelOpacity = flightProgress != null || !_arrived
        ? const Interval(
            .33,
            .88,
            curve: BreezeControlMotion.curve,
          ).transform(flightProgress ?? travel)
        : 1.0;
    return math.min(ready, travelOpacity);
  }

  void load(
    ImageProvider provider,
    ImageConfiguration configuration, {
    ValueChanged<Object>? onError,
  }) {
    if (_fade == null || (_detailRequested && onError == null)) return;
    if (onError != null) _detailRequested = true;
    if (_requested == provider) {
      if (onError != null) {
        _onError = onError;
        final earlyError = _earlyError;
        _earlyError = null;
        final listener = _listener;
        if (earlyError != null) {
          Future.microtask(() {
            if (identical(_listener, listener)) onError(earlyError);
          });
        }
      }
      return;
    }
    _removeListener();
    _pending?.dispose();
    _pending = null;
    _requested = provider;
    _onError = onError;
    _earlyError = null;
    _failed = false;
    final stream = provider.resolve(configuration);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (frame, _) {
        if (!identical(_listener, listener)) {
          frame.dispose();
        } else if (_shown == provider) {
          _current?.dispose();
          _current = frame;
          notifyListeners();
        } else if (_current != null && _fade!.isAnimating) {
          _pending?.dispose();
          _pending = frame;
        } else {
          _show(frame, provider);
        }
      },
      onError: (error, _) {
        if (!identical(_listener, listener)) return;
        _failed = true;
        // The cached file is just a hint. The detail's PictureBloc owns retry
        // and invalidation once it resolves that provider.
        final report = _onError;
        if (report == null) {
          _earlyError = error;
        } else {
          Future.microtask(() {
            if (identical(_listener, listener)) report(error);
          });
        }
      },
    );
    _stream = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  void _show(ImageInfo frame, ImageProvider provider) {
    _previous = _current;
    _current = frame;
    _shown = provider;
    if (_motion) {
      _fade!.value = 0;
      _fade!.animateTo(
        1,
        duration: const Duration(milliseconds: 140),
        curve: BreezeControlMotion.curve,
      );
    } else {
      _fade!.value = 1;
      _finishBlend(AnimationStatus.completed);
      notifyListeners();
    }
  }

  void _finishBlend(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _previous?.dispose();
    _previous = null;
    final next = _pending;
    _pending = null;
    if (next != null) _show(next, _requested!);
  }

  void paint(Canvas canvas, Rect rect, Color background, double opacity) {
    // Fade an opaque surface as a unit, including transparent cover files.
    final fading = opacity < 1;
    if (fading) {
      canvas.saveLayer(
        rect,
        Paint()..color = Colors.white.withValues(alpha: opacity),
      );
    }
    canvas.drawRect(rect, Paint()..color = background);
    final previous = _previous;
    if (previous != null) {
      paintImage(
        canvas: canvas,
        rect: rect,
        image: previous.image,
        fit: BoxFit.cover,
      );
    }
    paintImage(
      canvas: canvas,
      rect: rect,
      image: _current!.image,
      fit: BoxFit.cover,
      opacity: previous == null ? 1 : _fade!.value,
    );
    if (fading) canvas.restore();
  }

  void _removeListener() {
    final listener = _listener;
    _listener = null;
    if (listener != null) _stream?.removeListener(listener);
    _stream = null;
  }

  void allowRetry() {
    if (!_detailRequested || !_failed) return;
    _removeListener();
    _requested = null;
    _onError = null;
  }

  void unbind() {
    _removeListener();
    _route?.removeListener(_routeChanged);
    _route = null;
    _fade?.dispose();
    _fade = null;
    _current?.dispose();
    _previous?.dispose();
    _pending?.dispose();
    _current = _previous = _pending = null;
    _requested = _shown = null;
    _onError = null;
    _earlyError = null;
    _arrived = _detailRequested = _failed = false;
  }
}

// Retain the source's privacy surface and let the detail cover decode while
// only the shuttle provides pixels, hit testing and semantics stay offstage.
Widget _keepCoverMounted(BuildContext context, Size size, Widget child) =>
    SizedBox.fromSize(
      size: size,
      child: Offstage(child: TickerMode(enabled: false, child: child)),
    );

// Hero discovery for the iOS edge gesture may run before a widget rebuild.
// Check the current render bounds here, including cards in the sliver cache.
class _CoverHeroMode extends HeroMode {
  const _CoverHeroMode({
    required this.visible,
    required super.enabled,
    required super.child,
  });

  final bool Function() visible;

  @override
  bool get enabled => super.enabled && visible();
}

Rect? _coverSlice(
  BuildContext? context, {
  BuildContext? rootContext,
  bool source = false,
}) {
  if (context == null || !context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  final root = rootContext?.mounted == true
      ? rootContext?.findRenderObject()
      : null;
  final routeBox = root is RenderBox && root.attached && root.hasSize
      ? root
      : null;
  final rect = MatrixUtils.transformRect(
    box.getTransformTo(routeBox),
    Offset.zero & box.size,
  );
  if (!rect.isFinite || rect.isEmpty) return null;
  final screen =
      routeBox?.size ??
      context.getInheritedWidgetOfExactType<MediaQuery>()?.data.size;
  final inset = source ? _nativeBottomInset(context) : 0.0;
  var visible = screen == null
      ? rect
      : rect.intersect(
          Rect.fromLTWH(0, 0, screen.width, screen.height - inset),
        );
  // A horizontal carousel can itself sit inside a vertical work list.
  for (
    var parent = box.parent;
    parent != null && parent != routeBox;
    parent = parent.parent
  ) {
    if (parent is RenderAbstractViewport) {
      visible = visible.intersect(
        MatrixUtils.transformRect(
          parent.getTransformTo(routeBox),
          parent.paintBounds,
        ),
      );
    }
  }
  if (visible.isEmpty) return null;

  // The bottom bar clips the launch surface, not the whole flight.
  double portion(double clipped, double extent) =>
      clipped <= .5 ? 0 : clipped / extent;
  return Rect.fromLTRB(
    portion(visible.left - rect.left, rect.width),
    portion(visible.top - rect.top, rect.height),
    1 - portion(rect.right - visible.right, rect.width),
    1 - portion(rect.bottom - visible.bottom, rect.height),
  );
}

double _nativeBottomInset(BuildContext? context) => context?.mounted == true
    ? context!.getInheritedWidgetOfExactType<NativeNavigationInset>()?.bottom ??
          0
    : 0;
