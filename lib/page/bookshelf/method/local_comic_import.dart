import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageDescriptor, ImmutableBuffer;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/network/sync/sync_service.dart'
    show runExclusiveStorageOperation;
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/object_box/objectbox.g.dart';
import 'package:zephyr/page/bookshelf/method/import_comic.dart';
import 'package:zephyr/page/bookshelf/service/comic_link_service.dart';
import 'package:zephyr/service/download/download_asset_store.dart';
import 'package:zephyr/src/rust/api/comic_archive.dart';
import 'package:zephyr/src/rust/api/simple.dart';
import 'package:zephyr/type/enum.dart';
import 'package:zephyr/util/get_path.dart';

const localComicSource = 'zephyr_local_comic';
const localComicArchiveExtensions = [
  'cbz',
  'cbr',
  'cb7',
  'cbt',
  'zip',
  'rar',
  '7z',
  'tar',
];
const localComicImageExtensions = [
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'avif',
  'bmp',
];
const _pendingImport = '.breeze-incomplete-import';
const localComicMaxPages = 20000;
const localComicMaxDirectoryDepth = 24;
const localComicMaxDirectoryEntries = localComicMaxPages + 2000;
const localComicMaxImageBytes = 128 * 1024 * 1024;
const localComicMaxBookBytes = 4 * 1024 * 1024 * 1024;

class LocalComicDuplicate implements Exception {
  const LocalComicDuplicate(this.title);
  final String title;
}

enum LocalComicInputError implements Exception {
  noPages,
  unsupportedArchive,
  invalidImage,
  tooLarge,
}

typedef LocalComicChapterInput = ({
  String title,
  String group,
  List<File> images,
});

Future<List<LocalComicChapterInput>> scanLocalComicDirectory(
  Directory root, {
  required String title,
}) async {
  if (await FileSystemEntity.type(root.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const FileSystemException('Comic folder unavailable');
  }
  final chapters = <LocalComicChapterInput>[];
  var directories = 0;
  var entries = 0;
  var pages = 0;
  Future<void> walk(Directory directory, List<String> names) async {
    if (++directories > localComicMaxPages ||
        names.length > localComicMaxDirectoryDepth) {
      throw LocalComicInputError.tooLarge;
    }
    final images = <File>[];
    final children = <Directory>[];
    await for (final entry in directory.list(followLinks: false)) {
      if (++entries > localComicMaxDirectoryEntries) {
        throw LocalComicInputError.tooLarge;
      }
      final name = p.basename(entry.path);
      if (name.startsWith('.') || name == '__MACOSX') continue;
      if (entry is File &&
          localComicImageExtensions.contains(
            p.extension(name).toLowerCase().substringOrEmpty,
          )) {
        if (++pages > localComicMaxPages) throw LocalComicInputError.tooLarge;
        images.add(entry);
      } else if (entry is Directory) {
        children.add(entry);
      }
    }
    int naturalOrder(FileSystemEntity a, FileSystemEntity b) =>
        compareLocalComicNames(p.basename(a.path), p.basename(b.path));
    images.sort(naturalOrder);
    children.sort(naturalOrder);
    if (images.isNotEmpty) {
      chapters.add((
        title: names.isEmpty ? title : names.last,
        group: names.length > 1 ? names.take(names.length - 1).join(' / ') : '',
        images: images,
      ));
    }
    for (final child in children) {
      await walk(child, [...names, p.basename(child.path)]);
    }
  }

  await walk(root, []);
  if (chapters.isEmpty) throw LocalComicInputError.noPages;
  return chapters;
}

extension on String {
  String get substringOrEmpty => isEmpty ? '' : substring(1);
}

int compareLocalComicNames(String first, String second) {
  final pieces = RegExp(r'[0-9]+|[^0-9]+');
  final left = pieces.allMatches(first.toLowerCase()).iterator;
  final right = pieces.allMatches(second.toLowerCase()).iterator;
  while (left.moveNext()) {
    if (!right.moveNext()) return 1;
    final a = left.current.group(0)!;
    final b = right.current.group(0)!;
    final n = BigInt.tryParse(a);
    final m = BigInt.tryParse(b);
    final order = n != null && m != null ? n.compareTo(m) : a.compareTo(b);
    if (order != 0) return order;
  }
  return right.moveNext() ? -1 : first.compareTo(second);
}

Future<ComicImportResult> importLocalComic(
  String sourcePath, {
  required bool directory,
  String? displayName,
}) async {
  final title =
      (displayName ??
              (directory
                  ? p.basename(sourcePath)
                  : p.basenameWithoutExtension(sourcePath)))
          .trim();
  if (title.isEmpty) throw LocalComicInputError.noPages;
  if (directory) {
    final chapters = await scanLocalComicDirectory(
      Directory(sourcePath),
      title: title,
    );
    return _persistComic(title, chapters);
  }
  final extension = p.extension(sourcePath).toLowerCase().substringOrEmpty;
  if (!localComicArchiveExtensions.contains(extension)) {
    throw LocalComicInputError.unsupportedArchive;
  }
  final working = await Directory.systemTemp.createTemp(
    'breeze_comic_archive_',
  );
  try {
    await extractComicArchive(
      archivePath: sourcePath,
      extractDir: working.path,
    );
    final chapters = await scanLocalComicDirectory(working, title: title);
    return await _persistComic(title, chapters);
  } finally {
    await removeLocalComicTemporaryDirectory(working);
  }
}

Future<void> removeLocalComicTemporaryDirectory(Directory directory) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
  } on FileSystemException catch (error) {
    logger.w('Could not remove temporary comic files', error: error);
  }
}

Future<({String extension, int length})> readLocalComicImage(File file) async {
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
      FileSystemEntityType.file)
    throw LocalComicInputError.invalidImage;
  final input = await file.open();
  try {
    final length = await input.length();
    if (length > localComicMaxImageBytes) throw LocalComicInputError.tooLarge;
    final bytes = await input.read(32);
    final extension = _imageExtension(bytes);
    if (extension == null) throw LocalComicInputError.invalidImage;
    final buffer = await ImmutableBuffer.fromFilePath(file.path);
    try {
      final ImageDescriptor descriptor;
      try {
        descriptor = await ImageDescriptor.encoded(buffer);
      } catch (_) {
        throw LocalComicInputError.invalidImage;
      }
      try {
        if (descriptor.width <= 0 || descriptor.height <= 0) {
          throw LocalComicInputError.invalidImage;
        }
        if (descriptor.width * descriptor.height > 150000000) {
          throw LocalComicInputError.tooLarge;
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
    return (extension: extension, length: length);
  } finally {
    await input.close();
  }
}

String? _imageExtension(Uint8List b) {
  bool at(int start, List<int> bytes) =>
      b.length >= start + bytes.length &&
      Iterable<int>.generate(
        bytes.length,
      ).every((i) => b[start + i] == bytes[i]);
  if (at(0, [255, 216, 255])) return 'jpg';
  if (at(0, [137, 80, 78, 71, 13, 10, 26, 10])) return 'png';
  if (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) return 'webp';
  if (at(0, 'GIF87a'.codeUnits) || at(0, 'GIF89a'.codeUnits)) return 'gif';
  if (at(4, 'ftyp'.codeUnits) &&
      (at(8, 'avif'.codeUnits) || at(8, 'avis'.codeUnits)))
    return 'avif';
  if (at(0, 'BM'.codeUnits) && b.length >= 26) return 'bmp';
  return null;
}

Future<ComicImportResult> _persistComic(
  String title,
  List<LocalComicChapterInput> inputs,
) async {
  final downloadRoot = await getDownloadPath();
  final staging = await Directory(downloadRoot).createTemp('.comic-import-');
  try {
    final copied =
        <List<({File file, String name, String ext, Digest digest})>>[];
    File? coverFile;
    var totalBytes = 0;
    for (final (chapterIndex, input) in inputs.indexed) {
      final copiedImages =
          <({File file, String name, String ext, Digest digest})>[];
      for (final (imageIndex, source) in input.images.indexed) {
        final data = await readLocalComicImage(source);
        totalBytes += data.length;
        if (totalBytes > localComicMaxBookBytes) {
          throw LocalComicInputError.tooLarge;
        }
        final copy = await source.copy(
          p.join(staging.path, '${chapterIndex}_$imageIndex'),
        );
        final copiedData = await readLocalComicImage(copy);
        if (copiedData != data) throw LocalComicInputError.invalidImage;
        final digest = await sha256.bind(copy.openRead()).first;
        copiedImages.add((
          file: copy,
          name: p.basename(source.path),
          ext: data.extension,
          digest: digest,
        ));
        if (inputs.length == 1 || chapterIndex == 0) {
          if (p.basenameWithoutExtension(source.path).toLowerCase() ==
              'cover') {
            coverFile = copy;
          }
        }
      }
      copied.add(copiedImages);
    }

    final identity = sha256.convert(
      utf8.encode(
        jsonEncode([
          for (final chapter in copied)
            [for (final image in chapter) image.digest.toString()],
        ]),
      ),
    );
    final comicId = 'local_$identity';
    final key = '$localComicSource:$comicId';
    final now = DateTime.now().toUtc();
    final managedRoot = p.join(
      downloadRoot,
      encodePath(path: localComicSource),
      encodePath(path: comicId),
    );
    final stagedComic = p.join(
      staging.path,
      encodePath(path: localComicSource),
      encodePath(path: comicId),
    );
    final selectedCover = coverFile ?? copied.first.first.file;
    final cover = await stageLocalComicCover(
      selectedCover,
      source: localComicSource,
      comicId: comicId,
      downloadRoot: staging.path,
    );
    final chapters = <Map<String, dynamic>>[];
    for (final (index, input) in inputs.indexed) {
      final chapterId = 'local:${const Uuid().v4()}';
      final images = <Map<String, dynamic>>[];
      for (final (imageIndex, image) in copied[index].indexed) {
        final id = 'page-${imageIndex + 1}';
        final asset = DownloadAssetStore(
          from: localComicSource,
          path: '$id.${image.ext}',
          cartoonId: comicId,
          chapterId: chapterId,
          pictureType: PictureType.page,
          downloadRoot: staging.path,
        );
        final path = (await asset.canonicalDownloadCandidate()).path;
        await DownloadAssetStore.ensureParentDirectory(path);
        await image.file.rename(path);
        images.add({
          'id': id,
          'name': image.name,
          'path': '$id.${image.ext}',
          'url': '',
          'extern': {'local': true},
        });
      }
      chapters.add({
        'id': chapterId,
        'name': input.title,
        'order': index + 1,
        'logicalKey': chapterId,
        'taskChapterId': chapterId,
        'storageChapterId': chapterId,
        'groupTitle': input.group,
        'images': images,
      });
    }
    final detail = rebuildLocalComicDetail(
      const {},
      comicId: comicId,
      source: localComicSource,
      title: title,
      cover: cover,
      chapters: chapters,
    );
    final record = UnifiedComicDownload(
      uniqueKey: key,
      source: localComicSource,
      comicId: comicId,
      title: title,
      description: '',
      cover: jsonEncode(cover),
      creator: '{}',
      titleMeta: '[]',
      metadata: '[]',
      totalViews: 0,
      totalLikes: 0,
      totalComments: 0,
      isFavourite: false,
      isLiked: false,
      allowComment: false,
      allowLike: false,
      allowFavorite: false,
      allowDownload: false,
      chapters: jsonEncode(chapters),
      detailJson: jsonEncode(detail),
      storageRoot: managedRoot,
      createdAt: now,
      updatedAt: now,
      downloadedAt: now,
      deleted: false,
      schemaVersion: 2,
    );
    await File(
      p.join(stagedComic, _pendingImport),
    ).writeAsString(key, flush: true);
    return await runExclusiveStorageOperation(() async {
      final current = findLocalComicDownload(key);
      if (current != null && !current.deleted)
        throw LocalComicDuplicate(current.title);
      final parent = p.dirname(managedRoot);
      await validateManagedComicPath(downloadRoot, parent);
      final kind = await FileSystemEntity.type(managedRoot, followLinks: false);
      if (kind != FileSystemEntityType.notFound) {
        // A terminated import can leave a published directory but no DB
        // record. Only a matching, app-authored pending marker gives ownership.
        final previousMarker = File(p.join(managedRoot, _pendingImport));
        if (kind != FileSystemEntityType.directory ||
            await FileSystemEntity.type(
                  previousMarker.path,
                  followLinks: false,
                ) !=
                FileSystemEntityType.file ||
            await previousMarker.length() != key.length ||
            await previousMarker.readAsString() != key) {
          throw const FileSystemException('Managed comic path already exists');
        }
        await Directory(managedRoot).delete(recursive: true);
      }
      await DownloadAssetStore.ensureParentDirectory(managedRoot);
      final published = await Directory(stagedComic).rename(managedRoot);
      try {
        objectbox.store.runInTransaction(TxMode.write, () {
          record.id = current?.id ?? 0;
          objectbox.unifiedDownloadBox.put(record);
          ComicLinkService.addComic(key, null, ComicFolderType.download);
        });
      } catch (_) {
        await removeLocalComicTemporaryDirectory(published);
        rethrow;
      }
      try {
        await File(p.join(published.path, _pendingImport)).delete();
      } on FileSystemException {
        // The committed record takes precedence over a stale marker.
      }
      return ComicImportResult(
        comicId: comicId,
        title: title,
        source: localComicSource,
      );
    });
  } finally {
    await removeLocalComicTemporaryDirectory(staging);
  }
}

/// Refuse links inside the configured storage root. New managed assets have
/// only encoded path parts, and no external path is a destination or cleanup target.
Future<void> validateManagedComicPath(String root, String directory) async {
  if (!p.isWithin(root, directory)) {
    throw const FileSystemException('Comic asset is outside Downloads');
  }
  var current = root;
  for (final component in p.split(p.relative(directory, from: root))) {
    current = p.join(current, component);
    final type = await FileSystemEntity.type(current, followLinks: false);
    if (type != FileSystemEntityType.directory &&
        type != FileSystemEntityType.notFound) {
      throw const FileSystemException('Managed comic directory is unavailable');
    }
  }
}

UnifiedComicDownload? findLocalComicDownload(String key) {
  final query = objectbox.unifiedDownloadBox
      .query(UnifiedComicDownload_.uniqueKey.equals(key))
      .build();
  try {
    return query.findFirst();
  } finally {
    query.close();
  }
}

Future<Map<String, dynamic>> stageLocalComicCover(
  File file, {
  required String source,
  required String comicId,
  required String downloadRoot,
}) async {
  final image = await readLocalComicImage(file);
  final id = 'cover-${const Uuid().v4()}';
  final name = '$id.${image.extension}';
  final store = DownloadAssetStore(
    from: source,
    path: name,
    cartoonId: comicId,
    chapterId: '',
    pictureType: PictureType.cover,
    downloadRoot: downloadRoot,
  );
  final target = (await store.canonicalDownloadCandidate()).path;
  await store.copyFileAtomically(sourcePath: file.path, finalPath: target);
  return {
    'id': id,
    'name': name,
    'path': name,
    'url': '',
    'extern': {'path': name, 'local': true},
  };
}

Map<String, dynamic> rebuildLocalComicDetail(
  Map<String, dynamic> previous, {
  required String comicId,
  required String source,
  required String title,
  required Map<String, dynamic> cover,
  required List<Map<String, dynamic>> chapters,
}) {
  final oldEpisodes = {
    if (previous['eps'] case final List episodes)
      for (final episode in episodes.whereType<Map>())
        if (episode['id'] != null) episode['id'].toString(): episode,
  };
  return {
    'preview': <String, dynamic>{},
    'recommend': <dynamic>[],
    'allowComments': false,
    'allowLike': false,
    'allowCollected': false,
    'allowDownload': false,
    ...previous,
    'comicInfo': {
      'creator': {
        'id': '',
        'name': '',
        'avatar': {'id': '', 'name': '', 'url': ''},
      },
      'description': '',
      'metadata': <dynamic>[],
      'titleMeta': <dynamic>[],
      ...?previous['comicInfo'] as Map?,
      'id': comicId,
      'title': title,
      'cover': cover,
    },
    'eps': [
      for (final chapter in chapters)
        {
          ...?oldEpisodes.remove(chapter['id']?.toString()),
          'id': chapter['id'],
          'name': chapter['name'],
          'order': chapter['order'],
          'requestId': chapter['taskChapterId'],
          'storageChapterId': chapter['storageChapterId'],
          'logicalKey': chapter['logicalKey'],
          'groupTitle': chapter['groupTitle'],
        },
      ...oldEpisodes.values,
    ],
    'extern': {
      ...?previous['extern'] as Map?,
      'version': 'v2',
      'source': source,
      'downloadChapters': chapters,
    },
  };
}
