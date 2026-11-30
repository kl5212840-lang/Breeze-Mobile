import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:zephyr/widgets/breeze_control_motion.dart';
import 'package:zephyr/widgets/collection_cover_privacy.dart';
import 'package:zephyr/widgets/shelf_cover_transition.dart';

typedef OpenVideoWithCover = FutureOr<void> Function(ShelfCoverTransition?);
typedef VideoCoverImageReady =
    void Function(
      ImageProvider image,
      ImageConfiguration configuration,
      bool protected,
    );

typedef _CoverSample = ({
  BuildContext context,
  ImageProvider image,
  BoxFit fit,
  bool soft,
  bool forceBlur,
  FilterQuality filterQuality,
});

/// Owns the mounted poster that the user actually selected.
class VideoCoverSource extends StatefulWidget {
  const VideoCoverSource({
    super.key,
    required this.radius,
    required this.builder,
    this.previous,
  });

  final double radius;
  final ShelfCoverAnchor? previous;
  final Widget Function(VideoCoverOrigin) builder;

  @override
  State<VideoCoverSource> createState() => _VideoCoverSourceState();
}

class _VideoCoverSourceState extends State<VideoCoverSource> {
  late final _origin = VideoCoverOrigin._(this);

  @override
  Widget build(BuildContext context) => widget.builder(_origin);
}

class VideoCoverOrigin {
  VideoCoverOrigin._(this._owner);

  final _VideoCoverSourceState _owner;
  late final anchor = ShelfCoverAnchor(previous: _owner.widget.previous);
  _CoverSample? _image;
  bool _capturing = false;

  Widget poster(Widget child) => anchor.buildHero(
    buildHero: _owner.widget.previous == null,
    enabled: true,
    child: KeyedSubtree(
      key: anchor.coverKey,
      child: _VideoCoverImageScope(origin: this, child: child),
    ),
  );

  void open(OpenVideoWithCover action) async {
    if (_capturing) return;
    final route = ModalRoute.of(_owner.context);
    if (route?.isCurrent == false) return;
    _capturing = true;
    try {
      final sample = _image;
      final context = anchor.coverKey.currentContext;
      final transition =
          sample != null &&
              sample.context.mounted &&
              context != null &&
              anchor.canCapture
          ? await _capture(context, sample)
          : null;
      if (_owner.mounted && route?.isCurrent != false) {
        await action(transition);
      }
    } finally {
      _capturing = false;
    }
  }

  Future<ShelfCoverTransition?> _capture(
    BuildContext context,
    _CoverSample sample,
  ) async {
    final status = await sample.image.obtainCacheStatus(
      configuration: createLocalImageConfiguration(context),
    );
    if (!context.mounted || !_owner.mounted || sample != _image) {
      return null;
    }
    final size = anchor.coverSize;
    if (size == null || size.isEmpty || !anchor.canCapture) return null;
    final privacy = CollectionCoverPrivacyScope.of(context);
    final controller = CollectionCoverPrivacyController.instance;
    final settings = controller.state.value;
    final hasCustom =
        privacy?.enabled == true &&
        !sample.forceBlur &&
        settings.ready &&
        settings.enabled &&
        settings.style == CollectionCoverStyle.custom &&
        (controller.localImagePath.value?.isNotEmpty ?? false);
    final decoded =
        status != null && !status.pending && (status.keepAlive || status.live);
    if (!decoded && !hasCustom) return null;
    return ShelfCoverTransition(
      anchor: anchor,
      image: decoded ? sample.image : null,
      size: size,
      fit: sample.fit,
      softBackground: sample.soft,
      filterQuality: sample.filterQuality,
      shelfRadius: _owner.widget.radius,
      privacyEnabled: privacy?.enabled ?? false,
      replacementFit: privacy?.replacementFit ?? BoxFit.cover,
      forceBlur: sample.forceBlur,
    );
  }
}

/// Keeps the source pixels visible until the destination image can paint.
class VideoCoverDestination extends StatefulWidget {
  const VideoCoverDestination({
    super.key,
    required this.transition,
    required this.radius,
    required this.builder,
    this.imageIdentity,
    this.onwardAnchor,
    this.blendDecodedImage = false,
  });

  final ShelfCoverTransition? transition;
  final double radius;
  final Widget Function(VideoCoverImageReady?) builder;
  final Object? imageIdentity;
  final ShelfCoverAnchor? onwardAnchor;
  final bool blendDecodedImage;

  @override
  State<VideoCoverDestination> createState() => _VideoCoverDestinationState();
}

class _VideoCoverDestinationState extends State<VideoCoverDestination> {
  bool _ready = false;
  bool _scheduled = false;
  bool _usesDecodedArtwork = false;
  int _revision = 0;

  @override
  void didUpdateWidget(covariant VideoCoverDestination oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageIdentity != widget.imageIdentity ||
        oldWidget.transition != widget.transition) {
      _ready = false;
      _scheduled = false;
      _usesDecodedArtwork = false;
      _revision++;
    }
  }

  void _imageReady(
    ImageProvider image,
    ImageConfiguration configuration,
    bool protected,
  ) {
    if (_ready || _scheduled) return;
    _scheduled = true;
    final revision = _revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _revision) return;
      final transition = widget.transition!;
      final blend =
          widget.blendDecodedImage && !protected && !transition.forceBlur;
      if (blend) transition.decodeCached(image, configuration);
      setState(() {
        _ready = true;
        _usesDecodedArtwork = blend;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final transition = widget.transition;
    if (transition == null) return widget.builder(null);
    final animation = ModalRoute.of(context)?.animation;
    return AnimatedBuilder(
      animation: Listenable.merge([animation, transition.detailArtworkChanges]),
      child: widget.builder(_imageReady),
      builder: (context, child) {
        final reveal =
            _ready &&
            (animation == null ||
                animation.status == AnimationStatus.completed ||
                animation.status == AnimationStatus.reverse) &&
            (!_usesDecodedArtwork || transition.isDetailArtworkSettled);
        return transition.destination(
          context,
          widget.radius,
          onwardAnchor: widget.onwardAnchor,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: reveal ? 1 : 0),
            duration: _usesDecodedArtwork || animation?.isCompleted == false
                ? Duration.zero
                : const Duration(milliseconds: 140),
            curve: BreezeControlMotion.curve,
            child: child,
            builder: (context, opacity, child) => Stack(
              fit: StackFit.expand,
              children: [
                if (opacity < 1) transition.preview(context, widget.radius),
                Opacity(opacity: opacity, child: child),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _VideoCoverImageScope extends InheritedWidget {
  const _VideoCoverImageScope({required this.origin, required super.child});

  final VideoCoverOrigin origin;

  @override
  bool updateShouldNotify(_VideoCoverImageScope oldWidget) =>
      origin != oldWidget.origin;
}

/// Registers the same provider and treatment used by the displayed poster.
void registerVideoCoverImage(
  BuildContext context, {
  required ImageProvider? image,
  required BoxFit fit,
  required bool softBackground,
  required bool forceBlur,
  FilterQuality filterQuality = FilterQuality.medium,
}) {
  final origin = context
      .getInheritedWidgetOfExactType<_VideoCoverImageScope>()
      ?.origin;
  if (origin == null) return;
  final old = origin._image;
  if (image == null) {
    if (old?.context == context) origin._image = null;
    return;
  }
  if (old?.context == context &&
      old?.image == image &&
      old?.fit == fit &&
      old?.soft == softBackground &&
      old?.forceBlur == forceBlur &&
      old?.filterQuality == filterQuality) {
    return;
  }
  origin._image = (
    context: context,
    image: image,
    fit: fit,
    soft: softBackground,
    forceBlur: forceBlur,
    filterQuality: filterQuality,
  );
}
