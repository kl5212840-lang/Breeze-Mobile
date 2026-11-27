import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/widgets/toast.dart';

const _folderPicker = MethodChannel('breeze.local_comic.folder');

String localComicText(BuildContext context, String chinese, String english) =>
    Localizations.localeOf(context).languageCode == 'zh' ? chinese : english;

String localComicSourceTitle(BuildContext context) =>
    localComicText(context, '本地漫画', 'Local comics');

Future<void> showLocalComicImport(BuildContext context) async {
  final asDirectory = await showDialog<bool>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(t.bookshelf.importComic),
      children: [
        SimpleDialogOption(
          key: const ValueKey('local-comic.pick-folder'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(localComicText(context, '图片文件夹', 'Image folder')),
        ),
        SimpleDialogOption(
          key: const ValueKey('local-comic.pick-archive'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(localComicText(context, '漫画压缩包', 'Comic archive')),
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
      LocalComicInputError.noPages => localComicText(
        context,
        '没有找到可读图片',
        'No readable images found',
      ),
      LocalComicInputError.unsupportedArchive => localComicText(
        context,
        '此漫画压缩格式不可用',
        'This comic archive format is unavailable',
      ),
      LocalComicInputError.invalidImage => localComicText(
        context,
        '图片格式无效或文件已损坏',
        'Invalid or damaged image',
      ),
      LocalComicInputError.tooLarge => localComicText(
        context,
        '漫画文件超过导入大小限制',
        'Comic exceeds the import size limit',
      ),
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
