import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:zephyr/network/http/plugin/qjs_download_runtime.dart';
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/page/download/models/unified_comic_download.dart';
import 'package:zephyr/service/download/download_asset_store.dart';
import 'package:zephyr/service/download/download_task_repository.dart';
import 'package:zephyr/src/rust/api/comic_archive.dart';
import 'package:zephyr/type/enum.dart';
import 'package:zephyr/util/get_path.dart';

/// Source information is a hint for finding a local copy. It is never used
/// as the identity of a newly imported work.
Future<UnifiedComicDownload?> findExistingComicForArchive(String path) async {
  final extension = p.extension(path).toLowerCase();
  if (extension != '.zip' && extension != '.cbz') return null;
  final ComicArchiveDownloadIdentity? identity;
  try {
    identity = await probeComicArchiveDownload(archivePath: path);
  } catch (_) {
    // Missing, damaged or unrecognized metadata leaves archive validation
    // to the normal importer.
    return null;
  }
  if (identity == null) return null;
  return findReadableComicDownload(identity.source, identity.comicId);
}

Future<UnifiedComicDownload?> findReadableComicDownload(
  String source,
  String comicId,
) async {
  source = normalizePluginId(source);
  comicId = comicId.trim();
  final record = const DownloadTaskRepository().findDownloadRecord(
    source,
    comicId,
  );
  if (record == null ||
      record.deleted ||
      normalizePluginId(record.source) != source ||
      record.comicId.trim() != comicId) {
    return null;
  }

  try {
    final root = await getDownloadPath();
    for (final chapter in resolveDownloadChapters(record)) {
      File? firstPage;
      for (final image in chapter.images) {
        if (image.path.trim().isEmpty ||
            image.extern['downloadSkipped'] == true) {
          firstPage = null;
          break;
        }
        final asset = await DownloadAssetStore(
          from: record.source,
          path: image.path,
          cartoonId: record.comicId,
          chapterId: chapter.id,
          storageChapterId: chapter.effectiveStorageId,
          pictureType: PictureType.page,
          downloadRoot: root,
        ).findExistingDownload();
        if (asset == null) {
          firstPage = null;
          break;
        }
        firstPage ??= File(asset.path);
      }
      if (firstPage == null) continue;
      try {
        await readLocalComicImage(firstPage);
        return record;
      } on LocalComicInputError {
        continue;
      } on FileSystemException {
        continue;
      }
    }
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
  return null;
}
