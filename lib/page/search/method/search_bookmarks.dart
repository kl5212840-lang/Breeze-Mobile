import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:zephyr/page/search/cubit/search_cubit.dart';

class ComicSearchBookmark {
  const ComicSearchBookmark({
    required this.query,
    required this.source,
    required this.comicId,
    required this.title,
    required this.page,
  });

  final SearchStates query;
  final String source;
  final String comicId;
  final String title;
  final int page;

  String get key => jsonEncode([query.toJson(), source, comicId]);

  bool matches(String source, String comicId) =>
      this.comicId == comicId && this.source == source;

  Map<String, dynamic> toJson() => {
    'query': query.toJson(),
    'source': source,
    'comicId': comicId,
    'title': title,
    'page': page,
  };

  static ComicSearchBookmark? fromRecord(String record) {
    try {
      final map = jsonDecode(record) as Map<String, dynamic>;
      final query = SearchStates.fromJson(map['query'] as Map<String, dynamic>);
      final source = map['source'] as String;
      final comicId = map['comicId'] as String;
      final page = map['page'] as int;
      if (query.from.isEmpty || source.isEmpty || comicId.isEmpty || page < 1) {
        return null;
      }
      return ComicSearchBookmark(
        query: query,
        source: source,
        comicId: comicId,
        title: map['title'] as String,
        page: page,
      );
    } catch (_) {
      return null;
    }
  }

  List<int> nearbyPages(int limit, {int? lastPage}) {
    final count = limit.clamp(0, 10);
    final pages = <int>[];
    for (var distance = 1; distance <= count; distance++) {
      for (final candidate in [page + distance, page - distance]) {
        if (pages.length == count) return pages;
        if (candidate > 0 && (lastPage == null || candidate <= lastPage)) {
          pages.add(candidate);
        }
      }
    }
    return pages;
  }
}

abstract final class ComicSearchBookmarks {
  static const _key = 'breeze.comicSearchBookmarks.v1';

  static List<ComicSearchBookmark> _read(SharedPreferences preferences) =>
      (preferences.getStringList(_key) ?? const [])
          .map(ComicSearchBookmark.fromRecord)
          .nonNulls
          .toList();

  static Future<List<ComicSearchBookmark>> load() async =>
      _read(await SharedPreferences.getInstance());

  static Future<bool> save(ComicSearchBookmark bookmark) async {
    final preferences = await SharedPreferences.getInstance();
    return _write(preferences, [
      bookmark,
      ..._read(preferences).where((item) => item.key != bookmark.key),
    ]);
  }

  static Future<bool> remove(String key) async {
    final preferences = await SharedPreferences.getInstance();
    return _write(
      preferences,
      _read(preferences).where((item) => item.key != key),
    );
  }

  static Future<bool> _write(
    SharedPreferences preferences,
    Iterable<ComicSearchBookmark> bookmarks,
  ) => preferences.setStringList(_key, [
    for (final bookmark in bookmarks) jsonEncode(bookmark.toJson()),
  ]);
}
