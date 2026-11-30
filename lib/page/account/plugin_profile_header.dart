import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/account/plugin_account_avatar_frame.dart';
import 'package:zephyr/service/local_appearance_images.dart';
import 'package:zephyr/widgets/collection_toolbar_metrics.dart';

/// A source's own profile supplies its portrait, verified details, and actions.
class PluginProfileHeader extends StatelessWidget {
  const PluginProfileHeader({
    super.key,
    required this.source,
    required this.compactAvatarSize,
    required this.portraitBuilder,
    required this.details,
    this.trailing,
    this.onWallpaperPressed,
    this.wallpaperEnabled = true,
    this.wallpaperActionKey,
  });

  static const wallpaperAspectRatio = 2.2;
  static const pageInsets = EdgeInsets.fromLTRB(24, 20, 24, 0);
  static const _wallpaperRadius = BorderRadius.all(Radius.circular(12));
  static const _bannerPhotoDiameter = 78.0;

  final String source;
  final double compactAvatarSize;
  final Widget Function(double size) portraitBuilder;
  final Widget details;
  final Widget? trailing;
  final VoidCallback? onWallpaperPressed;
  final bool wallpaperEnabled;
  final Key? wallpaperActionKey;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final key = LocalAppearanceImages.profileWallpaperKey(source);
    final canEdit = key != null && onWallpaperPressed != null;
    final edit = wallpaperEnabled ? onWallpaperPressed : null;
    final actionExtent = CollectionToolbarMetrics.actionExtentOf(context);
    final inset = CollectionToolbarMetrics.contentPaddingOf(context, inset: 0);
    return ValueListenableBuilder<Map<String, String>>(
      valueListenable: LocalAppearanceImages.instance.paths,
      builder: (context, paths, _) {
        final path = paths[key];
        final hasBanner = path != null || canEdit;
        final avatarSize = hasBanner
            ? PluginAccountAvatarFrame.diameterWithRim(_bannerPhotoDiameter)
            : compactAvatarSize;
        return LayoutBuilder(
          builder: (context, bounds) {
            final maxHeight =
                MediaQuery.orientationOf(context) == Orientation.landscape
                ? 128.0
                : 192.0;
            final height = hasBanner
                ? (bounds.maxWidth / wallpaperAspectRatio).clamp(0.0, maxHeight)
                : 0.0;
            final avatarTop = hasBanner ? height - avatarSize / 2 : 0.0;
            final detailsTop = hasBanner ? height + 8 : 0.0;
            return Stack(
              children: [
                if (hasBanner)
                  SizedBox(
                    width: double.infinity,
                    height: height,
                    child: ClipRRect(
                      borderRadius: _wallpaperRadius,
                      child: path == null
                          ? _emptyWallpaper(context, colors, edit)
                          : ColoredBox(
                              color: colors.surfaceContainer,
                              child: Image.file(
                                File(path),
                                fit: BoxFit.cover,
                                excludeFromSemantics: true,
                                errorBuilder: (_, _, _) =>
                                    const SizedBox.shrink(),
                              ),
                            ),
                    ),
                  ),
                Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    inset.start + avatarSize + 12,
                    detailsTop,
                    inset.end,
                    hasBanner ? 4 : 0,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: (avatarSize + avatarTop - detailsTop).clamp(
                        canEdit ? actionExtent : 0.0,
                        double.infinity,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: details),
                        ?trailing,
                        if (canEdit)
                          SizedBox.square(
                            dimension: actionExtent,
                            child: path == null
                                ? null
                                : IconButton(
                                    key: wallpaperActionKey,
                                    tooltip: t.coverPrivacy.changeWallpaper,
                                    color: colors.onSurfaceVariant,
                                    onPressed: edit,
                                    icon: const Icon(
                                      Icons.wallpaper_outlined,
                                      size: 20,
                                    ),
                                  ),
                          ),
                      ],
                    ),
                  ),
                ),
                PositionedDirectional(
                  start: inset.start,
                  top: avatarTop,
                  child: portraitBuilder(avatarSize),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _emptyWallpaper(
    BuildContext context,
    ColorScheme colors,
    VoidCallback? edit,
  ) => Material(
    color: colors.surfaceContainer,
    child: InkWell(
      key: wallpaperActionKey,
      onTap: edit,
      child: Center(
        child: Wrap(
          spacing: 8,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(
              Icons.wallpaper_outlined,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
            Text(
              t.coverPrivacy.setWallpaper,
              style: Theme.of(
                context,
              ).textTheme.labelLarge?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    ),
  );
}
