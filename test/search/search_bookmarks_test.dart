import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zephyr/page/search/cubit/search_cubit.dart';
import 'package:zephyr/page/search/method/search_bookmarks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const query = SearchStates(
    from: 'fixture-source',
    searchKeyword: '已保存的查询',
    sortBy: 2,
    pluginExtern: {'keywordScope': 'title', 'sortBy': 2},
  );

  ComicSearchBookmark bookmark(int page, {String source = 'fixture-source'}) =>
      ComicSearchBookmark(
        query: query,
        source: source,
        comicId: 'comic-12',
        title: '漫画十二',
        page: page,
      );

  test(
    'saved result retains the original query, identity and last page',
    () async {
      SharedPreferences.setMockInitialValues({});
      expect(await ComicSearchBookmarks.save(bookmark(6)), isTrue);
      expect(await ComicSearchBookmarks.save(bookmark(8)), isTrue);
      expect(
        await ComicSearchBookmarks.save(bookmark(4, source: 'other')),
        isTrue,
      );

      final restored = await ComicSearchBookmarks.load();
      expect(restored, hasLength(2));
      expect(restored.last.query, query);
      expect(restored.last.page, 8);
      expect(restored.last.matches('fixture-source', 'comic-12'), isTrue);
      expect(restored.last.matches('other', 'comic-12'), isFalse);

      expect(await ComicSearchBookmarks.remove(restored.first.key), isTrue);
      expect((await ComicSearchBookmarks.load()).single.page, 8);
    },
  );

  test('nearby pages have a bounded search that does not go out of range', () {
    expect(bookmark(5).nearbyPages(3), [6, 4, 7]);
    expect(bookmark(1).nearbyPages(0), isEmpty);
    expect(bookmark(1).nearbyPages(3), [2, 3, 4]);
    expect(bookmark(5).nearbyPages(3, lastPage: 5), [4, 3, 2]);
  });
}
