import 'package:auto_route/auto_route.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:zephyr/cubit/string_select.dart';
import 'package:zephyr/page/download/adapters/download_chapter_adapter.dart';
import 'package:zephyr/page/download/adapters/download_chapter_matcher.dart';
import 'package:zephyr/page/download/models/download_chapter.dart';
import 'package:zephyr/page/comic_read/method/get_local_info.dart';
import 'package:zephyr/service/reader/reader_history_service.dart';
import 'package:zephyr/page/comic_read/type/chapter_extern.dart';
import 'package:zephyr/type/enum.dart';
import 'package:zephyr/config/router/router.gr.dart' show ComicReadRoute;

import 'package:zephyr/page/comic_info/models/read_launch_adapter.dart';

Future<void> goToComicRead(
  BuildContext context,
  String comicId,
  ComicEntryType type,
  dynamic allInfo,
  String from, {
  ReaderHistoryService? historyService,
}) {
  final history = (historyService ?? ReaderHistoryService.instance)
      .currentResumePosition(source: from, comicId: comicId);
  return context.pushRoute<void>(
    comicReadRoute(context, comicId, type, allInfo, from, history: history),
  );
}

ComicReadRoute comicReadRoute(
  BuildContext context,
  String comicId,
  ComicEntryType type,
  dynamic allInfo,
  String from, {
  ReaderResumePosition? history,
  DownloadChapter? chapter,
  int? chapterCount,
}) {
  final offline =
      type == ComicEntryType.download ||
      type == ComicEntryType.historyAndDownload;
  final explicitChapter = chapter != null;
  if (!explicitChapter) {
    final chapters = resolveReaderChapters(
      allInfo,
      from,
      offline: offline,
    ).map(const DownloadChapterAdapter().fromChapterRef).toList();
    chapter =
        matchComicReadingChapter(chapters, history) ?? chapters.firstOrNull;
    chapterCount = chapters.length;
  }
  final routeType = explicitChapter
      ? type
      : switch ((offline, history != null)) {
          (true, true) => ComicEntryType.historyAndDownload,
          (true, false) => ComicEntryType.download,
          (false, true) => ComicEntryType.history,
          (false, false) => ComicEntryType.normal,
        };

  return ComicReadRoute(
    comicId: explicitChapter
        ? comicId
        : resolveReadComicId(allInfo, from, isDownload: offline),
    order: chapter?.order ?? 1,
    chapterId: chapter?.id ?? '',
    requestId: chapter?.effectiveRequestId ?? '',
    storageChapterId: chapter?.storageId ?? '',
    logicalKey: chapter?.id ?? '',
    chapterExtern: ChapterExtern.from(
      chapter?.extern ?? const <String, dynamic>{},
    ),
    epsNumber: chapterCount ?? 0,
    from: from,
    type: routeType,
    comicInfo: allInfo,
    stringSelectCubit: context.read<StringSelectCubit>(),
  );
}

DownloadChapter? matchComicReadingChapter(
  List<DownloadChapter> chapters,
  ReaderResumePosition? history,
) {
  if (history == null) return null;
  const matcher = DownloadChapterMatcher();
  final exact = matcher.findByIdentity(chapters, history.chapterId);
  if (exact != null) return exact;
  // Older records used an order in the chapter ID field.
  final legacyOrder = int.tryParse(history.chapterId.trim()) ?? 0;
  if (legacyOrder > 0) {
    final legacy = matcher.findByOrder(chapters, legacyOrder);
    if (legacy != null) return legacy;
  }
  if (history.chapterOrder <= 0) return null;
  return matcher.findByOrder(chapters, history.chapterOrder) ??
      matcher.findByIdentity(chapters, history.chapterOrder.toString());
}
