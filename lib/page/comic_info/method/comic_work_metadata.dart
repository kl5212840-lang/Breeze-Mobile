import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/main.dart' show objectbox;
import 'package:zephyr/network/http/plugin/qjs_download_runtime.dart';
import 'package:zephyr/object_box/objectbox.g.dart';
import 'package:zephyr/page/bookshelf/method/local_comic_import.dart';
import 'package:zephyr/page/comic_info/json/normal/normal_comic_all_info.dart';
import 'package:zephyr/page/comic_info/method/get_plugin_detail.dart';
import 'package:zephyr/page/comic_info/models/comic_metric_availability.dart';
import 'package:zephyr/plugin/bridge/plugin_session_write_fence.dart';
import 'package:zephyr/plugin/plugin_registry_service.dart';
import 'package:zephyr/util/text/chinese_convert.dart';
import 'package:zephyr/widgets/comic_entry/comic_record_time.dart';
import 'package:zephyr/widgets/comic_entry/models/unified_comic_list_item.dart';
import 'package:zephyr/widgets/comic_entry/models/unified_comic_list_item_mapper.dart';
import 'package:zephyr/widgets/detailed_metadata.dart';

typedef _ReadKey = ({
  String source,
  String comicId,
  int sessionGeneration,
  (String, String, bool, String?) script,
  AppLocale locale,
  ChineseConvertMode displayMode,
  bool includeLikes,
});
final _recent =
    <_ReadKey, ({DateTime readAt, List<DetailedMetadataField> fields})>{};
final _pending = <_ReadKey, Future<List<DetailedMetadataField>>>{};

typedef ComicWorkMetadataReader = ({
  DetailedMetadataPrefill prefill,
  DetailedMetadataLoader load,
});

/// The sheet paints its snapshot first, then reads local records and the
/// tapped work's optional source details. Browsing the list only builds rows.
ComicWorkMetadataReader? comicWorkMetadataReader({
  required String source,
  required String comicId,
  required String title,
  String compactMetadata = '',
  Map<String, dynamic>? extern,
  bool includeLikes = true,
}) {
  final from = normalizePluginId(source);
  final id = comicId.trim();
  if (from.isEmpty || id.isEmpty || from == localComicSource) return null;
  List<DetailedMetadataField> prefill(List<DetailedMetadataField> existing) =>
      mergeComicWorkMetadata(
        existing,
        _storedFields(from, id, title),
        compactMetadata: compactMetadata,
      );

  Future<List<DetailedMetadataField>> load(
    List<DetailedMetadataField> existing,
  ) async {
    final runtime = PluginRegistryService.I.getByUuid(from);
    if (runtime == null ||
        runtime.isDeleted ||
        !runtime.isEnabled ||
        pluginSessionWriteFence.isChanging(from)) {
      return existing;
    }
    final generation = pluginSessionWriteFence.generation(from);
    final _ReadKey key = (
      source: from,
      comicId: id,
      sessionGeneration: generation,
      script: (
        runtime.version,
        runtime.originScript,
        runtime.debug,
        runtime.debugUrl,
      ),
      locale: LocaleSettings.currentLocale,
      displayMode: globalSetting.chineseConvertMode,
      includeLikes: includeLikes,
    );
    final cached = _recent[key];
    if (cached != null &&
        DateTime.now().difference(cached.readAt) < const Duration(minutes: 5)) {
      return mergeComicWorkMetadata(
        existing,
        cached.fields,
        compactMetadata: compactMetadata,
      );
    }
    final read = _pending.putIfAbsent(key, () async {
      final result = await getComicDetailByPlugin(
        id,
        from,
        extern: extern,
        notifyUnauthorized: false,
        canPublish: () => false,
      ).timeout(const Duration(seconds: 8));
      if (result.comicId.trim() != id || result.source.from != from) {
        throw const FormatException('Comic details belong to another work');
      }
      return comicWorkFieldsFromDetail(
        result.normalInfo,
        includeLikes: includeLikes,
      );
    });
    bool current() {
      final live = PluginRegistryService.I.getByUuid(from);
      return pluginSessionWriteFence.generation(from) == generation &&
          !pluginSessionWriteFence.isChanging(from) &&
          live != null &&
          live.isEnabled &&
          !live.isDeleted &&
          (live.version, live.originScript, live.debug, live.debugUrl) ==
              key.script &&
          LocaleSettings.currentLocale == key.locale &&
          globalSetting.chineseConvertMode == key.displayMode;
    }

    try {
      final fields = await read;
      if (!current()) return existing;
      _recent.remove(key);
      _recent[key] = (readAt: DateTime.now(), fields: fields);
      if (_recent.length > 64) _recent.remove(_recent.keys.first);
      return mergeComicWorkMetadata(
        existing,
        fields,
        compactMetadata: compactMetadata,
      );
    } catch (_) {
      if (!current()) return existing;
      rethrow;
    } finally {
      if (identical(_pending[key], read)) _pending.remove(key);
    }
  }

  return (prefill: prefill, load: load);
}

List<DetailedMetadataField> _storedFields(
  String source,
  String id,
  String title,
) {
  T? read<T>(QueryBuilder<T> builder) {
    final query = builder.build();
    try {
      return query.findFirst();
    } finally {
      query.close();
    }
  }

  try {
    final key = '$source:$id';
    final favorite = read(
      objectbox.unifiedFavoriteBox.query(
        UnifiedComicFavorite_.uniqueKey
            .equals(key, caseSensitive: true)
            .and(UnifiedComicFavorite_.deleted.equals(false)),
      ),
    );
    final history = read(
      objectbox.unifiedHistoryBox.query(
        UnifiedComicHistory_.uniqueKey
            .equals(key, caseSensitive: true)
            .and(UnifiedComicHistory_.deleted.equals(false)),
      ),
    );
    final download = read(
      objectbox.unifiedDownloadBox.query(
        UnifiedComicDownload_.uniqueKey
            .equals(key, caseSensitive: true)
            .and(UnifiedComicDownload_.deleted.equals(false)),
      ),
    );
    final stored = <UnifiedComicListItem>[
      if (favorite != null) unifiedComicFromUnifiedFavorite(favorite),
      if (history != null) unifiedComicFromUnifiedHistory(history),
      if (download != null) unifiedComicFromUnifiedDownload(download),
    ];
    return [
      for (final record in stored)
        if (record.source == source && record.id == id) ...[
          for (final group in record.publicDetailMetadata(localRecord: true))
            _field(group.label, group.values.join(' · ')),
          for (final (label, value) in record.publicStoredTitleFacts)
            _titleFact(_titleFactLabel(label), value),
          if (record.raw['description'] case final String description)
            if (_isSynopsis(description, title))
              _field(t.comicInfo.description, description),
        ],
    ];
  } on Exception {
    return const [];
  }
}

List<DetailedMetadataField> comicWorkFieldsFromDetail(
  NormalComicAllInfo detail, {
  required bool includeLikes,
}) {
  final comic = detail.comicInfo;
  final fields = <DetailedMetadataField>[
    for (final group in comic.metadata)
      _field(
        group.name.isEmpty ? group.type : group.name,
        group.value
            .map((item) => item.name.trim())
            .where((value) => value.isNotEmpty)
            .toSet()
            .join(' · '),
      ),
  ];
  for (final fact in comic.titleMeta) {
    final split = fact.name.indexOf(RegExp('[:：]'));
    if (split < 0) continue;
    final label = _titleFactLabel(fact.name.substring(0, split).trim());
    final name = fact.name.substring(0, split).trim();
    if (label.isNotEmpty ||
        const {
          'status',
          'latest',
          'category',
          'region',
          'popularity',
        }.contains(comicWorkFieldKey(name))) {
      fields.add(
        _titleFact(
          label.isEmpty ? name : label,
          fact.name.substring(split + 1),
        ),
      );
    }
  }
  return [
    ...fields,
    if (_isSynopsis(comic.description, comic.title))
      _field(t.comicInfo.description, comic.description),
    if (comicMetricIsKnown(detail.extern, 'totalViews', detail.totalViews))
      _field('', t.comicInfo.views(count: detail.totalViews)),
    if (includeLikes &&
        comicMetricIsKnown(detail.extern, 'totalLikes', detail.totalLikes))
      _field('', t.comicInfo.likes(count: detail.totalLikes)),
    if (comicMetricIsKnown(
      detail.extern,
      'totalComments',
      detail.totalComments,
    ))
      _field('', t.comicInfo.comments(count: detail.totalComments)),
  ];
}

String _titleFactLabel(String label) => switch (_labelKey(label)) {
  'updated' => t.comicWorkMetadata.updated,
  'published' => t.comicWorkMetadata.published,
  'pages' => t.comicWorkMetadata.pages,
  'chapters' => t.comicInfo.chapters,
  _ => '',
};

DetailedMetadataField _titleFact(String label, String value) =>
    _field(label, _formatFact(_labelKey(label), value));

DetailedMetadataField _field(String label, String value) =>
    (label: label.trim(), value: convertChineseForDisplay(value.trim()));

final _spacing = RegExp(r'[\s:：]');
final _trailingCount = RegExp(r'[0-9]+$');
String _match(String value) => value.replaceAll(_spacing, '').toLowerCase();
bool _isSynopsis(String value, String title) =>
    value.trim().isNotEmpty && _match(value) != _match(title);

String _labelKey(String label) => comicWorkFieldKey(label);

String comicWorkFieldKey(String label) => switch (_match(label)) {
  '作者' || 'author' || 'artist' => 'author',
  '状态' || '狀態' || 'status' => 'status',
  '最新' || '最新章节' || '最新章節' || 'latest' || 'latestchapter' => 'latest',
  '分区' || '分區' || '地区' || '地區' || 'region' => 'region',
  '热度' || '熱度' || 'popularity' => 'popularity',
  '作品' || '原作' || 'works' || 'work' => 'works',
  '角色' || 'characters' || 'actors' => 'characters',
  '分类' ||
  '分類' ||
  '类型' ||
  '類型' ||
  'category' ||
  'categories' ||
  'genres' => 'category',
  '标签' || '標籤' || 'tag' || 'tags' => 'tags',
  '更新' || '更新时间' || '更新時間' || 'updated' || 'lastupdated' => 'updated',
  '发布' ||
  '发布时间' ||
  '發佈' ||
  '發佈時間' ||
  '發布時間' ||
  'published' ||
  'releasedate' => 'published',
  '章节' || '章節' || '章节数' || '章節數' || 'chapters' => 'chapters',
  '页数' || '頁數' || 'pages' => 'pages',
  '简介' || '簡介' || 'description' || 'synopsis' => 'synopsis',
  final key => key,
};

String _formatFact(String key, String value) => switch (key) {
  'updated' || 'published' => formatComicRecordTimestamp(value),
  _ => value,
};

String? _metricKey(String text) {
  final value = _match(text);
  final count = _trailingCount.firstMatch(value);
  if (count == null) return null;
  return switch (value.substring(0, count.start)) {
    '浏览' || '瀏覽' || 'views' => 'views',
    '喜欢' || '喜歡' || '点赞' || '點讚' || 'likes' => 'likes',
    '评论' || '評論' || 'comments' => 'comments',
    _ => null,
  };
}

// The shelf summary writes these groups without prefixes. Its other values
// carry the source's field name, e.g. "作品 甲 / 乙" or "更新 2026-10-15".
const _unlabeledSummaryGroups = {'author', 'category', 'tags'};
const _summaryFacts = {'updated', 'published', 'chapters', 'pages'};

Map<String, Set<String>> _visibleSummaryValues(
  String compactMetadata,
  List<DetailedMetadataField> existing,
  Set<String> suppliedLabels,
) {
  final values = <String, Set<String>>{};
  void add(String summary, {bool isCompact = false}) {
    final space = _spacing.firstMatch(summary);
    final prefix = space == null
        ? ''
        : _labelKey(summary.substring(0, space.start));
    final hasLabel =
        space != null &&
        (_summaryFacts.contains(prefix) ||
            isCompact &&
                suppliedLabels.contains(prefix) &&
                !_unlabeledSummaryGroups.contains(prefix));
    if (!isCompact && !hasLabel) return;
    final key = hasLabel ? prefix : '';
    final text = hasLabel ? summary.substring(space.end).trim() : summary;
    values
        .putIfAbsent(key, () => {})
        .addAll(
          text.split(' / ').map((value) => _match(_formatFact(key, value))),
        );
  }

  for (final part in convertChineseForDisplay(compactMetadata).split(' · ')) {
    add(part, isCompact: true);
  }
  for (final field in existing) {
    if (field.label.isEmpty) add(field.value);
  }
  return values;
}

List<DetailedMetadataField> mergeComicWorkMetadata(
  List<DetailedMetadataField> existing,
  List<DetailedMetadataField> supplied, {
  String compactMetadata = '',
}) {
  final present = <(String, String)>{
    for (final field in existing) (_labelKey(field.label), _match(field.value)),
  };
  final labels = {
    for (final field in existing)
      if (field.label.isNotEmpty && field.value.trim().isNotEmpty)
        _labelKey(field.label),
  };
  final metrics = {
    for (final field in existing)
      if (field.label.isEmpty) ?_metricKey(field.value),
  };
  final compact = _visibleSummaryValues(
    compactMetadata,
    existing,
    supplied.map((field) => _labelKey(field.label)).toSet(),
  );
  final additions = <DetailedMetadataField>[];
  for (final field in supplied) {
    final label = _labelKey(field.label);
    if (labels.contains(label) || field.value.trim().isEmpty) continue;
    final known = compact[_unlabeledSummaryGroups.contains(label) ? '' : label];
    final value = known == null || label.isEmpty
        ? field.value
        : field.value
              .split(' · ')
              .where(
                (part) => !known.contains(_match(_formatFact(label, part))),
              )
              .join(' · ');
    if (value.isEmpty || !present.add((label, _match(value)))) continue;
    final metric = label.isEmpty ? _metricKey(value) : null;
    if (metric != null && !metrics.add(metric)) continue;
    additions.add((label: field.label, value: value));
    if (label.isNotEmpty) labels.add(label);
  }
  return orderComicWorkFields([...existing, ...additions]);
}

List<DetailedMetadataField> orderComicWorkFields(
  List<DetailedMetadataField> fields, {
  bool keepSourceFirst = false,
  String compactMetadata = '',
}) {
  int order((int, DetailedMetadataField) entry) {
    if (keepSourceFirst && entry.$1 == 0) return -1;
    final field = entry.$2;
    if (field.label.isEmpty &&
        compactMetadata.isNotEmpty &&
        field.value == compactMetadata) {
      return 7;
    }
    return comicWorkFieldOrder(field.label);
  }

  final ordered = fields.indexed.toList()
    ..sort((first, second) {
      final comparison = order(first).compareTo(order(second));
      return comparison != 0 ? comparison : first.$1.compareTo(second.$1);
    });
  return [for (final (_, field) in ordered) field];
}

int comicWorkFieldOrder(String label) => switch (comicWorkFieldKey(label)) {
  'author' => 0,
  'status' => 1,
  'latest' => 2,
  'updated' => 3,
  'published' => 4,
  'chapters' => 5,
  'pages' => 6,
  'category' => 8,
  'region' => 9,
  'popularity' => 10,
  'synopsis' => 11,
  'tags' => 12,
  'works' || 'characters' => 13,
  '' => 15,
  _ => 14,
};
