import 'package:zephyr/page/comic_info/method/get_plugin_detail.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/object_box/objectbox.g.dart';
import 'package:zephyr/page/comic_read/json/common_ep_info_json/common_ep_info_json.dart'
    show Doc;
import 'package:zephyr/page/comic_read/model/normal_comic_ep_info.dart';
import 'package:zephyr/page/download/adapters/download_chapter_matcher.dart';
import 'package:zephyr/page/download/models/download_chapter.dart';
import 'package:zephyr/page/download/models/unified_comic_download.dart';

List<UnifiedComicChapterRef> resolveReaderChapters(
  dynamic comicInfo,
  String source, {
  required bool offline,
}) {
  if (!offline || comicInfo is! UnifiedComicDownload) {
    return resolveUnifiedComicChapters(comicInfo, source);
  }
  return [
    for (final chapter in resolveDownloadChapters(comicInfo))
      if (chapter.images.isNotEmpty)
        UnifiedComicChapterRef(
          id: chapter.id,
          name: chapter.displayName,
          order: chapter.order,
          requestId: chapter.effectiveRequestId,
          storageChapterId: chapter.effectiveStorageId,
          logicalKey: chapter.id,
          groupTitle: chapter.groupTitle,
          extern: chapter.extern,
        ),
  ];
}

/// Exact stored identities only. Numeric chapter orders and shared storage
/// directories cannot silently select another chapter after a stale click.
DownloadChapter? findLocalDownloadChapterByKey(
  UnifiedComicDownload download,
  String chapterKey,
) {
  final key = chapterKey.trim();
  if (key.isEmpty || download.deleted) return null;
  return _matchLocalDownloadChapter(
    download,
    resolveDownloadChapters(download),
    key,
  );
}

DownloadChapter? _matchLocalDownloadChapter(
  UnifiedComicDownload download,
  List<DownloadChapter> chapters,
  String key,
) {
  DownloadChapter? unique(Iterable<DownloadChapter> values) {
    final matches = values.toList();
    return matches.length == 1 ? matches.single : null;
  }

  final ids = chapters.where((chapter) => chapter.id.trim() == key).toList();
  if (ids.isNotEmpty) return unique(ids);
  final requests = chapters
      .where((chapter) => chapter.effectiveRequestId.trim() == key)
      .toList();
  if (requests.isNotEmpty) return unique(requests);
  final stored = resolveStoredDownloadChapters(download);
  if (stored.length != chapters.length) return null;
  return unique([
    for (var i = 0; i < stored.length; i++)
      if (stored[i].id.trim() == key || stored[i].taskChapterId.trim() == key)
        chapters[i],
  ]);
}

/// Historical identities for one exact local chapter. Ignore aliases that
/// identify several rows or collide with another chapter's canonical ID.
Iterable<String> localDownloadChapterHistoryKeys(
  UnifiedComicDownload download,
  String chapterId,
) sync* {
  yield chapterId;
  final chapters = resolveDownloadChapters(download);
  final stored = resolveStoredDownloadChapters(download);
  if (chapters.length != stored.length) return;
  final index = chapters.indexWhere((chapter) => chapter.id == chapterId);
  if (index < 0) return;
  Set<String> keys(int i) => {
    chapters[i].id.trim(),
    stored[i].logicalKey.trim(),
    stored[i].taskChapterId.trim(),
    stored[i].id.trim(),
  }..remove('');
  final aliases = keys(index)..remove(chapterId);
  for (var i = 0; i < chapters.length; i++) {
    if (i != index) aliases.removeAll(keys(i));
  }
  yield* aliases;
}

typedef _LocalChapterRequest = ({String key, int order, String chapterKey});
typedef _LocalChapterResult = ({NormalComicEpInfo? chapter, String? error});

Future<NormalComicEpInfo> getPluginInfoFromLocal(
  String pluginId,
  String comicId,
  int epsId, {
  String? chapterKey,
}) async {
  final source = pluginId.trim();
  if (source.isEmpty) throw StateError('pluginId 不能为空');

  final result = await objectbox.store.runAsync(_readLocalChapter, (
    key: '$source:$comicId',
    order: epsId,
    chapterKey: chapterKey?.trim() ?? '',
  ));
  if (result.chapter == null) throw StateError(result.error!);
  return result.chapter!;
}

_LocalChapterResult _readLocalChapter(
  Store store,
  _LocalChapterRequest request,
) {
  final download = _readDownload(store, request.key);
  if (download == null) {
    return (chapter: null, error: '本地下载信息不存在: ${request.key}');
  }

  final chapters = resolveDownloadChapters(download);
  if (chapters.isEmpty) {
    return (chapter: null, error: '本地下载没有章节数据: ${request.key}');
  }

  const matcher = DownloadChapterMatcher();
  final chapter = request.chapterKey.isEmpty
      ? matcher.findByOrder(chapters, request.order) ??
            matcher.find(chapters, request.order.toString()) ??
            chapters.first
      : _matchLocalDownloadChapter(download, chapters, request.chapterKey);
  if (chapter == null || chapter.images.isEmpty) {
    return (chapter: null, error: '本地下载章节不存在');
  }
  return (chapter: _localReaderChapter(chapter), error: null);
}

UnifiedComicDownload? _readDownload(Store store, String key) {
  final query = store
      .box<UnifiedComicDownload>()
      .query(UnifiedComicDownload_.uniqueKey.equals(key))
      .build();
  final UnifiedComicDownload? download;
  try {
    download = query.findFirst();
  } finally {
    query.close();
  }
  return download == null || download.deleted ? null : download;
}

typedef DownloadedChapterLaunch = ({
  UnifiedComicDownload record,
  DownloadChapter chapter,
  int chapterCount,
});

Future<DownloadedChapterLaunch?> readDownloadedChapterLaunch(
  String downloadKey,
  String chapterKey,
) => objectbox.store.runAsync(_readDownloadedChapterLaunch, (
  downloadKey,
  chapterKey.trim(),
));

DownloadedChapterLaunch? _readDownloadedChapterLaunch(
  Store store,
  (String, String) request,
) {
  final (downloadKey, chapterKey) = request;
  if (chapterKey.isEmpty) return null;
  final record = _readDownload(store, downloadKey);
  if (record == null) return null;
  final chapters = resolveDownloadChapters(record);
  final chapter = _matchLocalDownloadChapter(record, chapters, chapterKey);
  if (chapter == null || chapter.images.isEmpty) return null;
  return (
    record: record,
    chapter: chapter,
    chapterCount: chapters.where((chapter) => chapter.images.isNotEmpty).length,
  );
}

NormalComicEpInfo _localReaderChapter(DownloadChapter chapter) {
  final orderedDocs = chapter.images
      .map(
        (image) => Doc(
          originalName: image.name,
          path: image.path,
          // The offline reader and its prefetcher share these docs. An empty
          // URL makes missing local files fail without a network fallback.
          fileServer: '',
          id: image.id.isNotEmpty ? image.id : chapter.id,
          storageChapterId: chapter.effectiveStorageId,
          extern: Map<String, dynamic>.from(image.extern),
        ),
      )
      .toList();

  return NormalComicEpInfo(
    length: orderedDocs.length,
    epPages: orderedDocs.length.toString(),
    docs: orderedDocs,
    epId: chapter.id,
    epName: chapter.displayName,
  );
}
