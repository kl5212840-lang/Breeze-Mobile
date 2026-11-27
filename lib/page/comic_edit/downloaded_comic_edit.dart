import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/network/sync/sync_service.dart'
    show runExclusiveStorageOperation;
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/object_box/objectbox.g.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/page/download/models/unified_comic_download.dart';
import 'package:zephyr/service/download/download_asset_store.dart';
import 'package:zephyr/type/enum.dart';
import 'package:zephyr/util/get_path.dart';

enum DownloadedComicEditError implements Exception {
  changed,
  transferActive,
  emptyChapter,
  emptyTitle,
}

typedef EditableComicPage = ({Map<String, dynamic> metadata, File? newFile});

class EditableComicChapter {
  EditableComicChapter(this.metadata, this.pages);
  final Map<String, dynamic> metadata;
  final List<EditableComicPage> pages;

  String get title => metadata['name']?.toString() ?? '';
  set title(String value) => metadata['name'] = value;
  String get group => metadata['groupTitle']?.toString() ?? '';
  set group(String value) => metadata['groupTitle'] = value;

  void addImages(Iterable<File> files) {
    pages.addAll([
      for (final file in files)
        (
          metadata: <String, dynamic>{'name': p.basename(file.path)},
          newFile: file,
        ),
    ]);
  }
}

class DownloadedComicEdit {
  DownloadedComicEdit(this.original)
    : title = original.title,
      chapters = [
        for (final chapter in _editableChapterMaps(original))
          EditableComicChapter(chapter, [
            for (final image
                in (chapter['images'] as List? ?? []).whereType<Map>())
              (metadata: Map<String, dynamic>.from(image), newFile: null),
          ]),
      ];

  final UnifiedComicDownload original;
  final List<EditableComicChapter> chapters;
  String title;
  File? replacementCover;

  void appendChapter(String title, Iterable<File> images) {
    final id = 'local:${const Uuid().v4()}';
    chapters.add(
      EditableComicChapter({
        'id': id,
        'name': title,
        'logicalKey': id,
        'taskChapterId': id,
        'storageChapterId': id,
        'groupTitle': '',
      }, [])..addImages(images),
    );
  }

  Future<void> save() async {
    final editedTitle = title.trim();
    if (editedTitle.isEmpty) throw DownloadedComicEditError.emptyTitle;
    if (chapters.isEmpty ||
        chapters.any(
          (chapter) => chapter.title.trim().isEmpty || chapter.pages.isEmpty,
        )) {
      throw DownloadedComicEditError.emptyChapter;
    }
    final downloadRoot = await getDownloadPath();
    final stage = await Directory(downloadRoot).createTemp('.comic-edit-');
    try {
      final cover = replacementCover == null
          ? _map(original.cover)
          : await stageLocalComicCover(
              replacementCover!,
              source: original.source,
              comicId: original.comicId,
              downloadRoot: stage.path,
            );
      final editedChapters = <Map<String, dynamic>>[];
      for (final (index, chapter) in chapters.indexed) {
        final storageChapter = _storageChapter(chapter.metadata);
        final pages = <Map<String, dynamic>>[];
        for (final page in chapter.pages) {
          final file = page.newFile;
          if (file == null) {
            pages.add(page.metadata);
            continue;
          }
          final input = await readLocalComicImage(file);
          final id = 'local-page-${const Uuid().v4()}';
          final name = '$id.${input.extension}';
          final store = DownloadAssetStore(
            from: original.source,
            path: name,
            cartoonId: original.comicId,
            chapterId: storageChapter,
            pictureType: PictureType.page,
            downloadRoot: stage.path,
          );
          final candidate = await store.canonicalDownloadCandidate();
          await store.copyFileAtomically(
            sourcePath: file.path,
            finalPath: candidate.path,
          );
          if (await readLocalComicImage(File(candidate.path)) != input) {
            throw LocalComicInputError.invalidImage;
          }
          pages.add({
            ...page.metadata,
            'id': id,
            'path': name,
            'url': '',
            'extern': {'local': true},
          });
        }
        editedChapters.add({
          ...chapter.metadata,
          'name': chapter.title.trim(),
          'order': index + 1,
          'groupTitle': chapter.group.trim(),
          'images': pages,
        });
      }
      final detail = rebuildLocalComicDetail(
        _map(original.detailJson),
        comicId: original.comicId,
        source: original.source,
        title: editedTitle,
        cover: cover,
        chapters: editedChapters,
      );
      final staged = [
        await for (final entry in stage.list(
          recursive: true,
          followLinks: false,
        ))
          if (entry is File) entry,
      ];
      await runExclusiveStorageOperation(() async {
        final destinations = <File, String>{
          for (final image in staged)
            image: p.join(
              downloadRoot,
              p.relative(image.path, from: stage.path),
            ),
        };
        for (final parent in destinations.values.map(p.dirname).toSet()) {
          await validateManagedComicPath(downloadRoot, parent);
        }
        final published = <File>[];
        try {
          objectbox.store.runInTransaction(TxMode.write, () {
            final row = findLocalComicDownload(original.uniqueKey);
            if (row == null ||
                row.deleted ||
                row.id != original.id ||
                row.title != original.title ||
                row.updatedAt != original.updatedAt ||
                row.chapters != original.chapters ||
                row.detailJson != original.detailJson ||
                row.cover != original.cover) {
              throw DownloadedComicEditError.changed;
            }
            if (_activeTransfer(row))
              throw DownloadedComicEditError.transferActive;
            for (final MapEntry(key: image, value: path)
                in destinations.entries) {
              if (FileSystemEntity.typeSync(path, followLinks: false) !=
                  FileSystemEntityType.notFound) {
                throw const FileSystemException(
                  'Managed comic asset already exists',
                );
              }
              File(path).parent.createSync(recursive: true);
              published.add(image.renameSync(path));
            }
            final now = DateTime.now().toUtc();
            row
              ..title = editedTitle
              ..cover = jsonEncode(cover)
              ..updatedAt = now
              ..chapters = jsonEncode(editedChapters)
              ..detailJson = jsonEncode(detail);
            objectbox.unifiedDownloadBox.put(row);
            if (row.source == localComicSource) {
              _updateLocalRelatedRecords(row, now);
            }
          });
        } catch (_) {
          for (final image in published.reversed) {
            try {
              image.deleteSync();
            } on FileSystemException catch (error) {
              logger.w('Could not roll back comic editor asset', error: error);
            }
          }
          rethrow;
        }
      });
    } finally {
      await removeLocalComicTemporaryDirectory(stage);
    }
  }
}

List<Map<String, dynamic>> _editableChapterMaps(UnifiedComicDownload original) {
  try {
    final chapters = (jsonDecode(original.chapters) as List)
        .whereType<Map>()
        .map((map) => Map<String, dynamic>.from(map))
        .toList();
    if (chapters.any(
      (map) => map['images'] is List && (map['images'] as List).isNotEmpty,
    )) {
      return chapters;
    }
  } on FormatException {
    // Older downloads can have only the copy in their detail snapshot.
  } on TypeError {
    // A malformed primary index does not hide the valid detail copy.
  }
  return resolveStoredDownloadChapters(
    original,
  ).map((chapter) => chapter.toMap()).toList();
}

String _storageChapter(Map<String, dynamic> chapter) {
  for (final field in ['storageChapterId', 'taskChapterId', 'id']) {
    final value = chapter[field]?.toString().trim() ?? '';
    if (value.isNotEmpty) return value;
  }
  return '';
}

Map<String, dynamic> _map(String json) {
  try {
    final object = jsonDecode(json);
    if (object is Map) return Map<String, dynamic>.from(object);
  } on FormatException {
    // Legacy rows which predate detail snapshots can be edited as well.
  }
  return {};
}

bool _activeTransfer(UnifiedComicDownload row) {
  final query = objectbox.downloadTaskBox
      .query(DownloadTask_.comicId.equals(row.comicId))
      .build();
  try {
    return query.find().any((task) {
      final payload = task.taskInfo;
      if (payload?.from != row.source || task.isCompleted) return false;
      return !const {
        'completed',
        'failed',
        'cancelled',
      }.contains(payload?.stateCode);
    });
  } finally {
    query.close();
  }
}

void _updateLocalRelatedRecords(UnifiedComicDownload row, DateTime now) {
  final favorite = objectbox.unifiedFavoriteBox
      .query(UnifiedComicFavorite_.uniqueKey.equals(row.uniqueKey))
      .build();
  final history = objectbox.unifiedHistoryBox
      .query(UnifiedComicHistory_.uniqueKey.equals(row.uniqueKey))
      .build();
  try {
    if (favorite.findFirst() case final favoriteRow?
        when !favoriteRow.deleted) {
      favoriteRow
        ..title = row.title
        ..cover = row.cover
        ..updatedAt = now;
      objectbox.unifiedFavoriteBox.put(favoriteRow);
    }
    if (history.findFirst() case final historyRow? when !historyRow.deleted) {
      historyRow
        ..title = row.title
        ..cover = row.cover;
      objectbox.unifiedHistoryBox.put(historyRow);
    }
  } finally {
    favorite.close();
    history.close();
  }
}
