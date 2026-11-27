import 'package:zephyr/main.dart' show objectbox;
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/object_box/objectbox.g.dart';
import 'package:zephyr/page/comic_list/cubit/jm_collection_metadata.dart';
import 'package:zephyr/page/comic_list/cubit/jm_collection_snapshots.dart';

/// Restore already acquired public fields only. Opening a local shelf/download
/// never starts a source request or revives a deleted record.
Future<void> restoreKnownComicMetadata({String? kind}) async {
  try {
    final idsBySource = <String, Set<String>>{};
    void collect<T>(
      Box<T> box,
      Condition<T> live,
      QueryStringProperty<T> sourceField,
      QueryStringProperty<T> idField,
    ) {
      final query = box.query(live).build();
      final List<String> sources;
      final values = query.property(sourceField);
      try {
        sources =
            (values
                  ..caseSensitive = true
                  ..distinct = true)
                .find();
      } finally {
        values.close();
        query.close();
      }
      for (final source in sources) {
        if (JmCollectionSnapshots.instance.accountScope(source) == null) {
          continue;
        }
        final sourceQuery = box
            .query(live.and(sourceField.equals(source, caseSensitive: true)))
            .build();
        final comicIds = sourceQuery.property(idField);
        try {
          idsBySource.putIfAbsent(source, () => {}).addAll(comicIds.find());
        } finally {
          comicIds.close();
          sourceQuery.close();
        }
      }
    }

    if (kind == null || kind == 'favorite') {
      collect<UnifiedComicFavorite>(
        objectbox.unifiedFavoriteBox,
        UnifiedComicFavorite_.deleted.equals(false),
        UnifiedComicFavorite_.source,
        UnifiedComicFavorite_.comicId,
      );
    }
    if (kind == null || kind == 'history') {
      collect<UnifiedComicHistory>(
        objectbox.unifiedHistoryBox,
        UnifiedComicHistory_.deleted.equals(false),
        UnifiedComicHistory_.source,
        UnifiedComicHistory_.comicId,
      );
    }
    if (kind == null || kind == 'download') {
      collect<UnifiedComicDownload>(
        objectbox.unifiedDownloadBox,
        UnifiedComicDownload_.deleted.equals(false),
        UnifiedComicDownload_.source,
        UnifiedComicDownload_.comicId,
      );
    }
    for (final MapEntry(key: source, value: ids) in idsBySource.entries) {
      final account = JmCollectionSnapshots.instance.accountScope(source);
      if (account == null) continue;
      await JmCollectionMetadata.instance.restoreStored(
        account,
        source,
        ids,
        canApply: () =>
            JmCollectionSnapshots.instance.accountScope(source) == account,
      );
    }
  } catch (_) {
    /* Optional cached fields never hide the original local records. */
  }
}
