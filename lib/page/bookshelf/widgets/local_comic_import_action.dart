import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/widgets/toast.dart';

const _folderPicker = MethodChannel('breeze.local_comic.folder');

Future<void> showLocalComicImport(BuildContext context) async {
  final asDirectory = await showDialog<bool>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(t.bookshelf.importComic),
      children: [
        SimpleDialogOption(
          key: const ValueKey('local-comic.pick-folder'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.localComics.imageFolder),
        ),
        SimpleDialogOption(
          key: const ValueKey('local-comic.pick-archive'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(t.localComics.comicArchive),
        ),
        SimpleDialogOption(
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
    showInfoToast(t.bookshelf.importStarted);
    final result = await importLocalComic(path, directory: asDirectory);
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
