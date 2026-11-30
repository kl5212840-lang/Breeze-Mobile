import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/bookshelf/method/comic_archive_existing_download.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/widgets/short_alert.dart';
import 'package:zephyr/widgets/toast.dart';

const _folderPicker = MethodChannel('breeze.local_comic.folder');

enum _ExistingDownloadAction { open, saveCopy }

Future<void> showLocalComicImport(
  BuildContext context, {
  required Future<void> Function(String source, String comicId) openExisting,
}) async {
  const choicePadding = EdgeInsets.symmetric(horizontal: 24, vertical: 16);
  final asDirectory = await showDialog<bool>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(t.bookshelf.importComic),
      children: [
        SimpleDialogOption(
          key: const ValueKey('local-comic.pick-folder'),
          padding: choicePadding,
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.localComics.imageFolder),
        ),
        SimpleDialogOption(
          key: const ValueKey('local-comic.pick-archive'),
          padding: choicePadding,
          onPressed: () => Navigator.pop(context, false),
          child: Text(t.localComics.comicArchive),
        ),
        SimpleDialogOption(
          padding: choicePadding,
          onPressed: () => Navigator.pop(context),
          child: Text(t.common.cancel),
        ),
      ],
    ),
  );
  if (asDirectory == null || !context.mounted) return;
  final androidFolder = asDirectory && Platform.isAndroid;
  var scoped = false;
  try {
    final String? path;
    if (asDirectory) {
      if (Platform.isIOS || androidFolder) {
        path = await _folderPicker.invokeMethod<String>('pick');
        scoped = path != null;
      } else {
        path = await getDirectoryPath();
      }
    } else {
      // iOS does not have a public UTI for every comic extension. The service
      // checks the actual extension and decoder after the Files picker returns.
      path = (await openFile(
        acceptedTypeGroups: Platform.isIOS || Platform.isAndroid
            ? const []
            : const [
                XTypeGroup(
                  label: 'Comic archive',
                  extensions: localComicArchiveExtensions,
                ),
              ],
      ))?.path;
    }
    final selectedPath = path;
    if (selectedPath == null || !context.mounted) return;
    if (!asDirectory) {
      final existing = await _withImportProgress(
        context,
        () => findExistingComicForArchive(selectedPath),
      );
      if (!context.mounted) return;
      if (existing != null) {
        final action = await _chooseExistingDownload(context, existing.title);
        if (!context.mounted || action == null) return;
        if (action == _ExistingDownloadAction.open) {
          final readable = await findReadableComicDownload(
            existing.source,
            existing.comicId,
          );
          if (!context.mounted) return;
          if (readable != null) {
            await openExisting(readable.source, readable.comicId);
            return;
          }
          final saveCopy = await confirmShortAlert(
            context: context,
            title: Text(t.download.fileUnavailable),
            confirmLabel: t.localComics.saveLocalCopy,
            adaptiveRoute: true,
          );
          if (!context.mounted || saveCopy != true) return;
        }
      }
    }
    final result = await _withImportProgress(context, () async {
      if (!androidFolder) {
        return importLocalComic(selectedPath, directory: asDirectory);
      }
      final prepared = await _folderPicker
          .invokeMapMethod<String, String>('prepare', {
            'extensions': localComicImageExtensions,
            'maxPages': localComicMaxPages,
            'maxDepth': localComicMaxDirectoryDepth,
            'maxEntries': localComicMaxDirectoryEntries,
            'maxImageBytes': localComicMaxImageBytes,
            'maxBookBytes': localComicMaxBookBytes,
          });
      if (prepared?['path'] == null || prepared?['title'] == null) {
        throw const FileSystemException('Comic folder unavailable');
      }
      return importLocalComic(
        prepared!['path']!,
        directory: true,
        displayName: prepared['title'],
      );
    });
    if (context.mounted) {
      showSuccessToast(t.bookshelf.importCompleted(title: result.title));
    }
  } on LocalComicDuplicate catch (error) {
    if (context.mounted) {
      showErrorToast(
        t.bookshelf.importComicExistsUncovered(title: error.title),
      );
    }
  } catch (error) {
    if (!context.mounted) return;
    final message = switch (error) {
      LocalComicInputError.noPages => t.localComics.noPages,
      LocalComicInputError.unsupportedArchive =>
        t.localComics.unsupportedArchive,
      LocalComicInputError.invalidImage => t.localComics.damagedImage,
      LocalComicInputError.tooLarge ||
      PlatformException(code: 'TOO_LARGE') => t.localComics.comicTooLarge,
      _ => t.error.loadFailed,
    };
    showErrorToast(t.error.importFailed(error: message));
  } finally {
    if (scoped) {
      // If the Flutter engine was torn down, the native owner also releases
      // the lease in deinit.
      try {
        await _folderPicker.invokeMethod<void>('release');
      } on PlatformException {
        // File publication has already completed or rolled back.
      }
    }
  }
}

Future<_ExistingDownloadAction?> _chooseExistingDownload(
  BuildContext context,
  String title,
) => showShortAlert<_ExistingDownloadAction>(
  context: context,
  builder: (dialog) => ShortAlert(
    title: Text(t.localComics.downloadAlreadyAvailable),
    content: Text(t.localComics.useExistingOrCopy(title: title)),
    actions: [
      ShortAlertAction(
        onPressed: () => Navigator.of(dialog).pop(),
        child: Text(t.common.cancel),
      ),
      ShortAlertAction(
        onPressed: () =>
            Navigator.of(dialog).pop(_ExistingDownloadAction.saveCopy),
        child: Text(t.localComics.saveLocalCopy),
      ),
      ShortAlertAction(
        filled: true,
        isDefaultAction: true,
        onPressed: () => Navigator.of(dialog).pop(_ExistingDownloadAction.open),
        child: Text(t.localComics.openExistingDownload),
      ),
    ],
  ),
);

Future<T> _withImportProgress<T>(
  BuildContext context,
  Future<T> Function() run,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  DialogRoute<void>? progress;
  final timer = Timer(const Duration(milliseconds: 400), () {
    if (!context.mounted || !navigator.mounted) return;
    final route = DialogRoute<void>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 16),
              Flexible(child: Text(t.bookshelf.importStarted)),
            ],
          ),
        ),
      ),
    );
    progress = route;
    unawaited(navigator.push(route));
  });
  try {
    return await run();
  } finally {
    timer.cancel();
    if (progress case final route? when navigator.mounted && route.isActive) {
      navigator.removeRoute(route);
    }
  }
}
