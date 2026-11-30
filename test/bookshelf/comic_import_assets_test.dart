import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zephyr/main.dart';
import 'package:zephyr/page/bookshelf/method/comic_archive_existing_download.dart';
import 'package:zephyr/page/bookshelf/method/import_comic.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/service/download/download_asset_store.dart';
import 'package:zephyr/src/rust/api/simple.dart';
import 'package:zephyr/src/rust/compressed/compressed.dart';
import 'package:zephyr/src/rust/frb_generated.dart';
import 'package:zephyr/type/enum.dart';

import '../test_helper.dart';

const _source = 'import-fixture';
const _comicId = 'volume-1';
const _chapterId = 'chapter-1';
const _coverPath = 'art/cover.png';
const _pagePath = 'art/001.png';

class _PathApi extends RustLibApi {
  @override
  String crateApiSimpleEncodePath({required String path}) =>
      sha256.convert(utf8.encode(path)).toString();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected native call: ${invocation.memberName}',
  );
}

Future<Directory> _writeExport({
  required List<int> pageBytes,
  List<int>? coverBytes,
}) async {
  final folder = await Directory(
    TestObjectBoxHelper.tempPath,
  ).createTemp('comic_export_');
  final chapter = {'id': _chapterId, 'name': '第一章', 'order': 1};
  final detail = {
    'comicInfo': {
      'id': _comicId,
      'title': '导入测试',
      'cover': {'path': _coverPath},
    },
    'eps': [chapter],
  };
  final extern = {'version': 'v2', 'source': _source};
  final original = {
    ...detail,
    'extern': {
      ...extern,
      'downloadChapters': [
        {
          ...chapter,
          'images': [
            {'path': _pagePath},
          ],
        },
      ],
    },
  };
  final processed = {
    ...detail,
    'extern': {
      ...extern,
      'downloadChapters': [
        {
          ...chapter,
          'images': [
            {'name': '001.png'},
          ],
        },
      ],
    },
  };
  await File(
    p.join(folder.path, 'original_comic_info.json'),
  ).writeAsString(jsonEncode(original));
  await File(
    p.join(folder.path, 'processed_comic_info.json'),
  ).writeAsString(jsonEncode(processed));
  final page = File(p.join(folder.path, '第一章', '001.png'));
  await page.parent.create();
  await page.writeAsBytes(pageBytes);
  if (coverBytes != null) {
    await File(p.join(folder.path, 'cover.png')).writeAsBytes(coverBytes);
  }
  return folder;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cover = DownloadAssetStore(
    from: _source,
    path: _coverPath,
    cartoonId: _comicId,
    chapterId: '',
    pictureType: PictureType.cover,
  );
  final page = DownloadAssetStore(
    from: _source,
    path: _pagePath,
    cartoonId: _comicId,
    chapterId: _chapterId,
    pictureType: PictureType.page,
  );
  setUp(() async {
    await TestObjectBoxHelper.setUpTestObjectBox();
    RustLib.initMock(api: _PathApi());
  });
  tearDown(() async {
    RustLib.dispose();
    await TestObjectBoxHelper.tearDownTestObjectBox();
  });

  final nativeLibrary =
      Platform.environment['BREEZE_LOCAL_COMIC_NATIVE_LIBRARY'];
  test(
    'download copy ZIP opens only an exact readable match and can also stay local',
    () async {
      RustLib.dispose();
      await RustLib.init(externalLibrary: ExternalLibrary.open(nativeLibrary!));
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jVxkAAAAASUVORK5CYII=',
      );
      final sourceFolder = await _writeExport(pageBytes: png);
      final original = await importComicFromDirectory(sourceFolder.path);
      final publishedFile = File((await page.findExistingDownload())!.path);
      Future<String> makeZip(String name, {String? source}) async {
        final target = p.join(sourceFolder.path, '$name.cbz');
        final manifest = jsonEncode({
          if (source != null) ...{
            'scope': 'downloaded-files-only',
            'source': source,
            'comicId': original.comicId,
            'chapters': [
              {
                'name': '第一章',
                'files': 1,
              },
            ],
          },
        });
        await packFolderZip(
          destPath: target,
          packInfo: PackInfo(
            comicInfoString: manifest,
            processedComicInfoString: manifest,
            originalImagePaths: [publishedFile.path],
            packImagePaths: ['第一章/001.png'],
          ),
        );
        return target;
      }

      expect(
        await findExistingComicForArchive(await makeZip('ordinary')),
        isNull,
      );
      expect(
        await findExistingComicForArchive(
          await makeZip('other-site', source: 'another-source'),
        ),
        isNull,
      );
      final archive = await makeZip('renamed-export', source: original.source);
      expect(
        (await findExistingComicForArchive(archive))?.uniqueKey,
        '$_source:$_comicId',
      );
      expect(objectbox.unifiedDownloadBox.count(), 1);

      final copy = await importLocalComic(archive, directory: false);
      expect(copy.source, localComicSource);
      expect(objectbox.unifiedDownloadBox.count(), 2);
      await expectLater(
        importLocalComic(archive, directory: false),
        throwsA(isA<LocalComicDuplicate>()),
      );
      expect(await publishedFile.readAsBytes(), png);

      await publishedFile.delete();
      expect(await findExistingComicForArchive(archive), isNull);
    },
    skip: nativeLibrary == null,
  );

  test(
    'first import stores cover and page in their readable locations',
    () async {
      final exported = await _writeExport(pageBytes: [1], coverBytes: [2]);
      final coverFile = File((await cover.canonicalDownloadCandidate()).path);
      expect(await coverFile.parent.exists(), isFalse);

      final result = await importComicFromDirectory(exported.path);

      expect(result.comicId, _comicId);
      expect(
        objectbox.unifiedDownloadBox.getAll().single.uniqueKey,
        '$_source:$_comicId',
      );
      expect(await coverFile.readAsBytes(), [2]);
      final savedPage = await page.findExistingDownload();
      expect(savedPage, isNotNull);
      expect(await File(savedPage!.path).readAsBytes(), [1]);
    },
  );

  test('declined replacement preserves existing cover and page', () async {
    final original = await _writeExport(pageBytes: [1], coverBytes: [2]);
    final replacement = await _writeExport(pageBytes: [3], coverBytes: [4]);
    await importComicFromDirectory(original.path);

    await expectLater(
      importComicFromDirectory(
        replacement.path,
        onConfirmOverwrite: (_) async => false,
      ),
      throwsA(isA<ComicImportCancelledException>()),
    );

    expect(objectbox.unifiedDownloadBox.count(), 1);
    expect(
      await File((await cover.findExistingDownload())!.path).readAsBytes(),
      [2],
    );
    expect(
      await File((await page.findExistingDownload())!.path).readAsBytes(),
      [1],
    );
  });

  test(
    'an approved replacement publishes a fresh cover cache identity',
    () async {
      final original = await _writeExport(pageBytes: [1], coverBytes: [2]);
      final replacement = await _writeExport(pageBytes: [3], coverBytes: [4]);
      await importComicFromDirectory(original.path);
      final previous = (await cover.findExistingDownload())!.path;

      await importComicFromDirectory(
        replacement.path,
        onConfirmOverwrite: (_) async => true,
      );

      final record = objectbox.unifiedDownloadBox.getAll().single;
      final activePath = (jsonDecode(record.cover) as Map)['path'] as String;
      expect(activePath, isNot(_coverPath));
      final savedDetail =
          (jsonDecode(record.detailJson) as Map)['comicInfo'] as Map;
      expect((savedDetail['cover'] as Map)['path'], activePath);
      final current = await DownloadAssetStore(
        from: _source,
        path: activePath,
        cartoonId: _comicId,
        chapterId: '',
        pictureType: PictureType.cover,
      ).findExistingDownload();
      expect(current, isNotNull);
      expect(current!.path, isNot(previous));
      expect(await File(current.path).readAsBytes(), [4]);
      expect(await File(previous).readAsBytes(), [2]);
    },
  );

  test(
    'optional cover can be absent while the chapter remains readable',
    () async {
      final exported = await _writeExport(pageBytes: [1]);

      await importComicFromDirectory(exported.path);

      expect(await cover.findExistingDownload(), isNull);
      expect(
        await File((await page.findExistingDownload())!.path).readAsBytes(),
        [1],
      );
    },
  );
}
