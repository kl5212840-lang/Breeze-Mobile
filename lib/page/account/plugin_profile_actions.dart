import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/account/plugin_profile_header.dart';
import 'package:zephyr/page/video/video_interaction.dart';
import 'package:zephyr/service/local_appearance_images.dart';
import 'package:zephyr/widgets/local_appearance_image_picker.dart';
import 'package:zephyr/widgets/toast.dart';

Future<T?> showPluginProfileActions<T>({
  required BuildContext context,
  required String title,
  required List<Widget> Function(BuildContext) rows,
}) => showVideoTaskSheet<T>(
  context: context,
  builder: (sheetContext) => SingleChildScrollView(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          title: Text(title),
          trailing: IconButton(
            tooltip: t.common.close,
            icon: const Icon(Icons.close),
            onPressed: () => _closeActionSheet(sheetContext),
          ),
        ),
        ...rows(sheetContext),
        const SizedBox(height: 12),
      ],
    ),
  ),
);

void _closeActionSheet<T>(BuildContext context, [T? value]) {
  if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context, value);
}

enum _WallpaperAction { choose, remove }

Future<void> editPluginProfileWallpaper({
  required BuildContext context,
  required String source,
  required bool Function() canCommit,
  LocalAppearanceImages? storage,
}) async {
  final key = LocalAppearanceImages.profileWallpaperKey(source);
  if (key == null || !canCommit()) return;
  final images = storage ?? LocalAppearanceImages.instance;
  final path = images.paths.value[key];
  final action = await showPluginProfileActions<_WallpaperAction>(
    context: context,
    title: t.coverPrivacy.wallpaper,
    rows: (sheetContext) => [
      ListTile(
        leading: const Icon(Icons.image_outlined),
        title: Text(
          path == null
              ? t.coverPrivacy.chooseImage
              : t.coverPrivacy.changeWallpaper,
        ),
        onTap: () => _closeActionSheet(sheetContext, _WallpaperAction.choose),
      ),
      if (path != null)
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: Text(t.coverPrivacy.wallpaperRemove),
          onTap: () => _closeActionSheet(sheetContext, _WallpaperAction.remove),
        ),
    ],
  );
  if (action == null || !context.mounted || !canCommit()) return;
  if (action == _WallpaperAction.choose) {
    await pickLocalAppearanceImage(
      context,
      imageKey: key,
      title: t.coverPrivacy.wallpaper,
      aspectRatio: PluginProfileHeader.wallpaperAspectRatio,
      notice: '',
      canCommit: canCommit,
      save: images.save,
    );
  } else if (path != null) {
    final confirmed = await confirmLocalAppearanceImageRemoval(
      context,
      title: t.coverPrivacy.wallpaperRemoveConfirmTitle,
      description: t.coverPrivacy.wallpaperRemoveConfirm,
    );
    if (!confirmed || !context.mounted || !canCommit()) return;
    try {
      await images.removeIfUnchanged(key, path);
    } catch (_) {
      if (context.mounted && canCommit())
        showErrorToast(t.coverPrivacy.imageSaveFailed);
    }
  }
}
