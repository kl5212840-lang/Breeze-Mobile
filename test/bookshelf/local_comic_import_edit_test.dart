import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:path/path.dart' as p;
import 'package:zephyr/cubit/string_select.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/page/bookshelf/service/comic_link_service.dart';
import 'package:zephyr/page/comic_edit/downloaded_comic_edit.dart';
import 'package:zephyr/page/donwload_task/service/download_chapter_reader.dart';
import 'package:zephyr/page/download/models/unified_comic_download.dart';
import 'package:zephyr/service/download/download_asset_store.dart';
import 'package:zephyr/service/download/models/download_task_json.dart';
import 'package:zephyr/src/rust/frb_generated.dart';
import 'package:zephyr/type/enum.dart';
import 'package:zephyr/util/get_path.dart';

import '../test_helper.dart';

class _PathApi extends RustLibApi {
  @override
  String crateApiSimpleEncodePath({required String path}) =>
      sha256.convert(utf8.encode(path)).toString();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jVxkAAAAASUVORK5CYII=',
);

Future<File> _page(Directory root, String name) async {
  final result = File(p.join(root.path, name));
  await result.parent.create(recursive: true);
  return result.writeAsBytes(_png);
}

Future<Directory> _book() async {
  final directory = Directory(p.join(TestObjectBoxHelper.tempPath, 'My book'));
  await _page(directory, 'Volume 1/Chapter 10/page1.png');
  await _page(directory, 'Volume 1/Chapter 2/page10.png');
  await _page(directory, 'Volume 1/Chapter 2/page2.png');
  return directory;
}

Future<String> _asset(
  UnifiedComicDownload row,
  UnifiedComicDownloadStoredChapter chapter,
  UnifiedComicDownloadImage image,
) async {
  final candidate = await DownloadAssetStore(
    from: row.source,
    path: image.path,
    cartoonId: row.comicId,
    chapterId: chapter.storageChapterId,
    pictureType: PictureType.page,
  ).findExistingDownload();
  expect(candidate, isNotNull);
  return candidate!.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    await TestObjectBoxHelper.setUpTestObjectBox();
    RustLib.initMock(api: _PathApi());
  });
  tearDown(() async {
    RustLib.dispose();
    await TestObjectBoxHelper.tearDownTestObjectBox();
  });

  final nativeComicLibrary =
      Platform.environment['BREEZE_LOCAL_COMIC_NATIVE_LIBRARY'];
  test(
    'real CBZ publishes pages readable through the managed download path',
    () async {
      RustLib.dispose();
      await RustLib.init(
        externalLibrary: ExternalLibrary.open(nativeComicLibrary!),
      );
      final archive = File(p.join(TestObjectBoxHelper.tempPath, 'Test.cbz'));
      await archive.writeAsBytes(
        base64Decode(
          'UEsDBBQAAAAAANAIfF2iwmCFRAAAAEQAAAATAAAAQ2hhcHRlciA3L3BhZ2UyLnBuZ4lQTkcNChoKAAAADUlIRFIAAAABAAAAAQgEAAAAtRwMAgAAAAtJREFUeNpj/P8fAAMDAgDvo1cZAAAAAElFTkSuQmCCUEsBAhQDFAAAAAAA0Ah8XaLCYIVEAAAARAAAABMAAAAAAAAAAAAAAIABAAAAAENoYXB0ZXIgNy9wYWdlMi5wbmdQSwUGAAAAAAEAAQBBAAAAdQAAAAAA',
        ),
      );
      final result = await importLocalComic(archive.path, directory: false);
      final row = findLocalComicDownload('${result.source}:${result.comicId}')!;
      final chapter = resolveStoredDownloadChapters(row).single;
      expect(chapter.name, 'Chapter 7');
      expect(
        await File(
          await _asset(row, chapter, chapter.images.single),
        ).readAsBytes(),
        _png,
      );
    },
    skip: nativeComicLibrary == null,
  );

  test(
    'folder import commits an offline comic, checks a duplicate and leaves external files intact',
    () async {
      final book = await _book();
      final result = await importLocalComic(book.path, directory: true);
      expect(result.source, localComicSource);
      final key = '${result.source}:${result.comicId}';
      final row = findLocalComicDownload(key)!;
      expect(row.title, 'My book');
      expect(
        ComicLinkService.linksOfComic(key, ComicFolderType.download).length,
        1,
      );
      final chapters = resolveStoredDownloadChapters(row);
      expect(chapters.map((chapter) => chapter.name), [
        'Chapter 2',
        'Chapter 10',
      ]);
      expect(chapters.first.groupTitle, 'Volume 1');
      expect(chapters.first.images.map((image) => image.name), [
        'page2.png',
        'page10.png',
      ]);
      expect(
        await File(
          await _asset(row, chapters.first, chapters.first.images.first),
        ).readAsBytes(),
        _png,
      );
      final selection = StringSelectCubit();
      addTearDown(selection.close);
      expect(
        DownloadChapterReader.route(
          record: row,
          chapterKey: chapters.first.id,
          stringSelectCubit: selection,
        ),
        isNotNull,
      );

      await expectLater(
        importLocalComic(book.path, directory: true),
        throwsA(isA<LocalComicDuplicate>()),
      );
      expect(objectbox.unifiedDownloadBox.count(), 1);
      expect(
        await File(p.join(book.path, 'Volume 1/Chapter 2/page2.png')).exists(),
        isTrue,
      );
    },
  );

  test(
    'editor only applies on save and preserves working assets and chapter identity',
    () async {
      final book = await _book();
      final result = await importLocalComic(book.path, directory: true);
      final key = '${result.source}:${result.comicId}';
      final row = findLocalComicDownload(key)!;
      final original = resolveStoredDownloadChapters(row);
      final selection = DownloadedComicEdit(row)..title = 'Updated';
      final first = selection.chapters.first;
      first
        ..title = 'Renamed chapter'
        ..group = 'Volume 2';
      first.pages.insert(0, first.pages.removeLast());
      final newPage = await _page(book, 'outside.png');
      first.addImages([newPage]);
      selection.chapters.add(selection.chapters.removeAt(0));
      selection.appendChapter('Bonus', [newPage]);
      selection.replacementCover = newPage;

      expect(findLocalComicDownload(key)!.title, 'My book');
      await selection.save();
      final updated = findLocalComicDownload(key)!;
      expect(updated.title, 'Updated');
      final chapters = resolveStoredDownloadChapters(updated);
      expect(chapters.map((chapter) => chapter.name), [
        'Chapter 10',
        'Renamed chapter',
        'Bonus',
      ]);
      expect(chapters.map((chapter) => chapter.order), [1, 2, 3]);
      expect(chapters[1].id, original.first.id);
      expect(chapters[1].storageChapterId, original.first.storageChapterId);
      expect(chapters[1].groupTitle, 'Volume 2');
      expect(chapters[1].images.map((image) => image.name), [
        'page10.png',
        'page2.png',
        'outside.png',
      ]);
      expect(
        await File(
          await _asset(updated, chapters[1], chapters[1].images.last),
        ).readAsBytes(),
        _png,
      );
      expect(
        await File(
          await _asset(updated, chapters.last, chapters.last.images.single),
        ).readAsBytes(),
        _png,
      );
      final cover = jsonDecode(updated.cover) as Map;
      expect(
        await DownloadAssetStore(
          from: updated.source,
          path: cover['path'] as String,
          cartoonId: updated.comicId,
          chapterId: '',
          pictureType: PictureType.cover,
        ).findExistingDownload(),
        isNotNull,
      );
      expect(jsonDecode(updated.detailJson)['comicInfo']['title'], 'Updated');
      await expectLater(
        selection.save(),
        throwsA(DownloadedComicEditError.changed),
      );
    },
  );

  test(
    'damaged images and active transfers do not publish partial edits',
    () async {
      final book = await _book();
      final result = await importLocalComic(book.path, directory: true);
      final key = '${result.source}:${result.comicId}';
      final original = findLocalComicDownload(key)!;
      final bad = await File(
        p.join(book.path, 'bad.png'),
      ).writeAsString('not an image');
      final edit = DownloadedComicEdit(original)..title = 'Do not publish';
      edit.chapters.first.addImages([bad]);
      await expectLater(
        edit.save(),
        throwsA(LocalComicInputError.invalidImage),
      );
      expect(findLocalComicDownload(key)!.title, 'My book');
      objectbox.downloadTaskBox.put(
        DownloadTask()
          ..comicId = original.comicId
          ..taskInfo = DownloadTaskJson(
            from: original.source,
            comicId: original.comicId,
            comicName: original.title,
            chapterRef: const DownloadChapterTaskRef(chapterId: 'queued'),
          ),
      );
      final active = DownloadedComicEdit(original)..title = 'Still blocked';
      await expectLater(
        active.save(),
        throwsA(DownloadedComicEditError.transferActive),
      );
      expect(findLocalComicDownload(key)!.chapters, original.chapters);
      final downloadRoot = Directory(await getDownloadPath());
      expect(
        await downloadRoot
            .list()
            .where((file) => p.basename(file.path).startsWith('.comic-'))
            .toList(),
        isEmpty,
      );
    },
  );
}
