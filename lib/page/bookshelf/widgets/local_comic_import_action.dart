import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/bookshelf/method/import_comic.dart'
    show ComicImportResult;
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/widgets/toast.dart';

const _folderPicker = MethodChannel('breeze.local_comic.folder');

Future<void> showLocalComicImport(BuildContext context) async {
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
  var scoped = false;
  try {
    final String? path;
    if (asDirectory) {
      if (Platform.isIOS) {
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
    if (path == null || !context.mounted) return;
    final result = await _importWithProgress(context, path, asDirectory);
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
      LocalComicInputError.tooLarge => t.localComics.comicTooLarge,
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

Future<ComicImportResult> _importWithProgress(
  BuildContext context,
  String path,
  bool asDirectory,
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
    return await importLocalComic(path, directory: asDirectory);
  } finally {
    timer.cancel();
    if (progress case final route? when navigator.mounted && route.isActive) {
      navigator.removeRoute(route);
    }
  }
}
