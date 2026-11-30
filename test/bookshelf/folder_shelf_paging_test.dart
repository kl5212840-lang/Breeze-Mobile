import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:worker_manager/worker_manager.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/object_box/objectbox.g.dart';
import 'package:zephyr/page/bookshelf/bloc/folder_shelf_bloc.dart';
import 'package:zephyr/page/bookshelf/cubit/search_status.dart';
import 'package:zephyr/page/bookshelf/models/shelf_page_mode.dart';
import 'package:zephyr/page/search/method/keyword_search_scope.dart';
import 'package:zephyr/page/bookshelf/service/comic_folder_service.dart';
import 'package:zephyr/src/rust/frb_generated.dart';

import '../test_helper.dart';

Future<FolderShelfState> _when(
  FolderShelfBloc bloc,
  bool Function(FolderShelfState) predicate,
) {
  if (predicate(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(predicate).timeout(const Duration(seconds: 12));
}

Future<void> _reload(FolderShelfBloc bloc, FolderShelfEvent event) async {
  final ready = bloc.stream
      .skipWhile((state) => !state.isLoading)
      .firstWhere((state) => !state.isLoading)
      .timeout(const Duration(seconds: 12));
  bloc.add(event);
  expect((await ready).error, isNull);
}

List<String> _ids(FolderShelfState state) =>
    state.comics.map((comic) => comic.id).toList();

ComicLink _link(
  String storedKey, {
  ComicFolderType type = ComicFolderType.favorite,
  String? folder,
  int timestamp = 1,
}) => ComicLink(
  uniqueKey: '$storedKey|${folder ?? ''}|${type.name}',
  comicUniqueKey: storedKey,
  folderSyncId: folder,
  typeData: type.name,
  versionVectorJson: '{}',
  createdAt: timestamp,
  updatedAt: timestamp,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Cargo's host library can be outside FRB's default rust/target/release
  // directory in Flutter hook builds. The FRB environment override also
  // reaches both workers, which normalize every projected work.
  final explicitNativeLibrary =
      Platform
          .environment['FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR']
          ?.isNotEmpty ==
      true;
  const nativeLibraryRequired =
      'Set FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR to the directory '
      'containing the host Rust library to run the 10,000-record fixture.';
  var nativeInitialized = false;
  setUpAll(() async {
    if (explicitNativeLibrary) {
      // Fail in setup if the override points at a stale or wrong-arch build.
      await RustLib.init();
      nativeInitialized = true;
    }
    await TestObjectBoxHelper.setUpTestObjectBox();
    debugShelfDbRootPath = TestObjectBoxHelper.tempPath;
    await workerManager.init(isolatesCount: 2);
  });
  tearDownAll(() async {
    await workerManager.dispose();
    debugShelfDbRootPath = null;
    await TestObjectBoxHelper.tearDownTestObjectBox();
    if (nativeInitialized) RustLib.dispose();
  });
  tearDown(TestObjectBoxHelper.cleanComicFolderBoxes);

  for (final count in [300, 2000, 10000]) {
    test(
      'favorite projects one page and retains complete order for $count rows',
      () async {
        final folder = ComicFolderService.createFolder(
          '',
          'A',
          ComicFolderType.favorite,
        );
        objectbox.unifiedFavoriteBox.putMany([
          for (var i = 0; i < count; i++)
            createTestFavorite('local:$i', deleted: i == 15)
              ..comicId = '$i'
              ..source = i == count - 1 ? ' source-tail ' : 'local'
              ..title = i == count - 1
                  ? 'Unique title near the end'
                  : 'Comic $i',
          createTestFavorite('legacy:duplicate')
            ..comicId = '0'
            ..source = 'local',
        ]);
        final links = [
          _link('legacy:duplicate', timestamp: 0),
          _link('orphan', timestamp: 2),
          for (var i = 0; i < count; i++)
            _link('local:$i', timestamp: i < 120 ? 1 : 0),
          _link('local:0', folder: folder.syncId),
          _link('local:15', folder: folder.syncId),
        ];
        objectbox.comicLinkBox.putMany(links);
        final baselineQuery = objectbox.comicLinkBox
            .query(ComicLink_.folderSyncId.isNull())
            .order(ComicLink_.createdAt, flags: Order.descending)
            .build();
        final expected = <String>{};
        try {
          for (final link in baselineQuery.find()) {
            final id = link.comicUniqueKey.split(':').last;
            if (id == 'orphan' || id == '15') continue;
            final canonicalId = id == 'duplicate' ? '0' : id;
            expected.add(canonicalId);
          }
        } finally {
          baselineQuery.close();
        }
        final bloc = FolderShelfBloc(mode: ShelfPageMode.favorite);
        addTearDown(bloc.close);
        expect(await bloc.refresh(), isTrue, reason: bloc.state.error);
        expect(bloc.state.totalComics, count - 1);
        expect(bloc.state.comics.length, comicShelfPageSize);
        expect(bloc.state.comicSearchTexts.length, comicShelfPageSize);
        expect(bloc.state.folderCounts[folder.syncId], (
          works: 1,
          subfolders: 0,
        ));
        expect(_ids(bloc.state), expected.take(comicShelfPageSize));

        bloc.add(const FolderShelfSelectAll());
        await _when(
          bloc,
          (state) => state.selectedComicKeys.length == count - 1,
        );
        expect(
          bloc.state.selectedComicKeys,
          contains('source-tail:${count - 1}'),
        );
        while (bloc.state.hasMoreComics) {
          final previous = bloc.state.comics.length;
          final page = _when(bloc, (state) => state.comics.length > previous);
          for (var i = 0; i < 5; i++) {
            bloc.add(const FolderShelfNextPage());
          }
          await page;
          expect(
            bloc.state.comics.length,
            lessThanOrEqualTo(previous + comicShelfPageSize),
          );
        }
        expect(_ids(bloc.state), expected.toList());
        expect(bloc.state.selectedComicKeys.length, count - 1);

        await _reload(
          bloc,
          const FolderShelfLoadRequested(
            search: SearchStatusState(sources: ['source-tail']),
          ),
        );
        expect(_ids(bloc.state), ['${count - 1}']);
        expect(bloc.state.totalComics, 1);
        await _reload(
          bloc,
          const FolderShelfLoadRequested(
            search: SearchStatusState(keyword: 'unique title near the end'),
          ),
        );
        expect(_ids(bloc.state), ['${count - 1}']);
      },
      skip: count == 10000 && !explicitNativeLibrary
          ? nativeLibraryRequired
          : false,
    );
  }

  test(
    '10,000-record queries preserve mode, scope, and legacy identity',
    () async {
      const size = 10000;
      String metadata(int i) =>
          '[{"type":"tags","name":"Tags","value":["${i == size - 1 ? 'rare-tag' : 'common'}"]}]';
      final date = DateTime.utc(2026);
      objectbox.unifiedFavoriteBox.putMany([
        for (var i = 0; i < size; i++)
          createTestFavorite('test:$i')
            ..comicId = '$i'
            ..title = 'Favorite $i'
            ..metadata = metadata(i),
        createTestFavorite('legacy-favorite')
          ..comicId = '7'
          ..title = 'Old favorite alias'
          ..updatedAt = DateTime.utc(2000),
      ]);
      objectbox.comicLinkBox.putMany([
        for (var i = 0; i < size; i++) _link('test:$i', timestamp: i),
        _link('legacy-favorite'),
      ]);
      objectbox.unifiedHistoryBox.putMany([
        for (var i = 0; i < size; i++)
          createTestHistory(
              'test:$i',
              updatedAt: date.add(Duration(seconds: i)),
            )
            ..comicId = '$i'
            ..title = 'History $i'
            ..metadata = metadata(i),
      ]);

      for (final (mode, title) in [
        (ShelfPageMode.favorite, 'Favorite'),
        (ShelfPageMode.history, 'History'),
      ]) {
        final bloc = FolderShelfBloc(mode: mode);
        addTearDown(bloc.close);
        expect(await bloc.refresh(), isTrue, reason: bloc.state.error);
        expect(bloc.state.totalComics, size);
        for (final scope in [
          KeywordSearchScope.all,
          KeywordSearchScope.title,
        ]) {
          bloc.setKeywordScope(scope);
          final query = SearchStatusState(keyword: '$title 9999');
          final timer = Stopwatch()..start();
          await _reload(bloc, FolderShelfLoadRequested(search: query));
          debugPrint('10k $mode / $scope: ${timer.elapsedMilliseconds} ms');
          expect(_ids(bloc.state), ['9999']);
          expect(bloc.state.search, query);
          expect(
            bloc.state.comicSearchTexts.values.single,
            contains('rare-tag'),
          );
          final anchorScope = bloc.loadedViewportScope;
          expect(await bloc.refresh(), isTrue, reason: bloc.state.error);
          expect(bloc.loadedViewportScope, anchorScope);
          expect(_ids(bloc.state), ['9999']);
        }
        const tag = FolderShelfLoadRequested(
          search: SearchStatusState(keyword: 'rare-tag'),
        );
        await _reload(bloc, tag);
        expect(_ids(bloc.state), isEmpty);
        bloc.setKeywordScope(KeywordSearchScope.all);
        await _reload(bloc, tag);
        expect(_ids(bloc.state), ['9999']);
        await _reload(
          bloc,
          const FolderShelfLoadRequested(
            search: SearchStatusState(keyword: 'Old favorite alias'),
          ),
        );
        expect(_ids(bloc.state), isEmpty);
      }
    },
    skip: explicitNativeLibrary ? false : nativeLibraryRequired,
  );

  test(
    'continuation keeps directory, source, sort and storage generations separate',
    () async {
      final a = ComicFolderService.createFolder(
        '',
        'A',
        ComicFolderType.favorite,
      );
      objectbox.unifiedFavoriteBox.putMany([
        for (var i = 0; i < 160; i++)
          createTestFavorite('local:$i')
            ..comicId = '$i'
            ..source = 'local',
      ]);
      objectbox.comicLinkBox.putMany([
        for (var i = 0; i < 160; i++) _link('local:$i', timestamp: i),
        _link('local:0', folder: a.syncId),
      ]);
      final bloc = FolderShelfBloc(mode: ShelfPageMode.favorite);
      addTearDown(bloc.close);
      expect(await bloc.refresh(), isTrue, reason: bloc.state.error);
      bloc.add(const FolderShelfNextPage());
      await _when(
        bloc,
        (state) => state.comics.length == comicShelfPageSize * 2,
      );
      bloc.add(const FolderShelfNextPage());
      await _reload(bloc, const FolderShelfEnterFolder('/A'));
      expect(_ids(bloc.state), ['0']);
      expect(bloc.state.totalComics, 1);

      await _reload(bloc, const FolderShelfGoHome());
      expect(bloc.state.comics.length, comicShelfPageSize * 2);
      bloc.add(const FolderShelfNextPage());
      await _reload(
        bloc,
        const FolderShelfLoadRequested(
          search: SearchStatusState(sort: 'da', sources: ['local']),
        ),
      );
      expect(bloc.state.comics.length, comicShelfPageSize);
      expect(_ids(bloc.state).first, '0');

      final removed = objectbox.unifiedFavoriteBox.getAll().first;
      final committed = _when(bloc, (state) => state.totalComics == 159);
      bloc.add(const FolderShelfNextPage());
      objectbox.unifiedFavoriteBox.put(removed..deleted = true);
      await committed;
      expect(_ids(bloc.state).first, '1');
      expect(_ids(bloc.state), isNot(contains('0')));
      expect(bloc.state.pageFailed, isFalse);
    },
  );

  test(
    'download export includes selected items beyond the first page',
    () async {
      objectbox.unifiedDownloadBox.putMany([
        for (var i = 0; i < 90; i++)
          createTestDownload('test:$i', storageRoot: '/offline/$i')
            ..comicId = '$i',
      ]);
      objectbox.comicLinkBox.putMany([
        for (var i = 0; i < 90; i++)
          _link('test:$i', type: ComicFolderType.download, timestamp: i),
      ]);
      final bloc = FolderShelfBloc(mode: ShelfPageMode.download);
      addTearDown(bloc.close);
      expect(await bloc.refresh(), isTrue, reason: bloc.state.error);
      expect(bloc.state.comics.length, comicShelfPageSize);
      bloc.add(const FolderShelfSelectAll());
      final snapshot = await _when(
        bloc,
        (state) => state.selectedComicKeys.length == 90,
      );
      final exported = await bloc.selectedComicsForExport(snapshot);
      expect(
        exported.map((comic) => comic.id),
        List.generate(90, (i) => '${89 - i}'),
      );
      expect(bloc.state.comics.length, comicShelfPageSize);
    },
  );

  test(
    'history keeps exact source filtering and refreshes a loaded prefix',
    () async {
      final date = DateTime.utc(2026);
      objectbox.unifiedHistoryBox.putMany([
        for (var i = 0; i < 101; i++)
          createTestHistory(
              'test:$i',
              updatedAt: date.add(Duration(seconds: i)),
            )
            ..source = i == 0 ? ' sparse ' : 'test'
            ..comicId = '$i',
      ]);
      final bloc = FolderShelfBloc(mode: ShelfPageMode.history);
      addTearDown(bloc.close);
      expect(await bloc.refresh(), isTrue, reason: bloc.state.error);
      expect(bloc.state.totalComics, 101);
      expect(
        _ids(bloc.state),
        List.generate(comicShelfPageSize, (i) => '${100 - i}'),
      );
      bloc.add(const FolderShelfNextPage());
      await _when(
        bloc,
        (state) => state.comics.length == comicShelfPageSize * 2,
      );
      expect(await bloc.refresh(), isTrue, reason: bloc.state.error);
      expect(bloc.state.comics.length, comicShelfPageSize * 2);

      await _reload(
        bloc,
        const FolderShelfLoadRequested(
          search: SearchStatusState(sources: ['sparse']),
        ),
      );
      expect(_ids(bloc.state), ['0']);
      await _reload(
        bloc,
        const FolderShelfLoadRequested(
          search: SearchStatusState(sources: ['absent']),
        ),
      );
      expect(bloc.state.totalComics, 0);
      expect(bloc.hasCurrentSnapshot, isTrue);
    },
  );
}
