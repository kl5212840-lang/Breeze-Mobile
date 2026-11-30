import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/video/video_playback_preferences.dart';

Map<VideoPictureSize, String> videoPictureSizeLabels() => {
  VideoPictureSize.fit: t.videoPlayback.pictureFit,
  VideoPictureSize.stretch: t.videoPlayback.pictureStretch,
  VideoPictureSize.fill: t.videoPlayback.pictureFill,
  VideoPictureSize.wide: '16:9',
  VideoPictureSize.standard: '4:3',
};

/// Fits only the media surface within the player's unchanged viewport.
class VideoPictureFrame extends StatelessWidget {
  const VideoPictureFrame({
    super.key,
    required this.size,
    required this.mediaSize,
    required this.child,
  });

  final VideoPictureSize size;
  final Size mediaSize;
  final Widget child;

  static BoxFit _fit(VideoPictureSize mode) => switch (mode) {
    VideoPictureSize.fit => BoxFit.contain,
    VideoPictureSize.fill => BoxFit.cover,
    _ => BoxFit.fill,
  };

  static Size _aperture(Size viewport, VideoPictureSize mode) {
    final ratio = switch (mode) {
      VideoPictureSize.wide => 16 / 9,
      VideoPictureSize.standard => 4 / 3,
      _ => null,
    };
    if (ratio == null) return viewport;
    final width = math.min(viewport.width, viewport.height * ratio);
    return Size(width, width / ratio);
  }

  static Rect visibleBounds(Size viewport, Size media, VideoPictureSize mode) =>
      Alignment.center.inscribe(
        applyBoxFit(_fit(mode), media, _aperture(viewport, mode)).destination,
        Offset.zero & viewport,
      );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final aperture = _aperture(constraints.biggest, size);
      return Center(
        child: SizedBox.fromSize(
          size: aperture,
          child: FittedBox(
            fit: _fit(size),
            clipBehavior: Clip.hardEdge,
            child: SizedBox.fromSize(size: mediaSize, child: child),
          ),
        ),
      );
    },
  );
}
