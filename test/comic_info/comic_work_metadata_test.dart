import 'package:flutter_test/flutter_test.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/main.dart' show objectbox;
import 'package:zephyr/object_box/model.dart';
import 'package:zephyr/page/comic_info/json/normal/normal_comic_all_info.dart';
import 'package:zephyr/page/comic_info/method/comic_work_metadata.dart';

import '../test_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(TestObjectBoxHelper.setUpTestObjectBox);
  tearDownAll(TestObjectBoxHelper.tearDownTestObjectBox);

  test(
    'source facts are deduplicated and ordered without displaying unknown counts',
    () {
      final detail = NormalComicAllInfo(
        comicInfo: ComicInfo(
          id: '71',
          title: 'Work',
          description: 'The actual synopsis',
          titleMeta: [
            const ComicInfoActionItem(name: '浏览：500'),
            const ComicInfoActionItem(name: '页数：33'),
            const ComicInfoActionItem(name: '更新：2026-10-15'),
            const ComicInfoActionItem(name: '类型：漫画 Manga'),
            const ComicInfoActionItem(name: '状态：连载中'),
            const ComicInfoActionItem(name: '最新：第10话'),
            const ComicInfoActionItem(name: '分区：日本'),
            const ComicInfoActionItem(name: '热度：200'),
          ],
          cover: const ComicImage(id: '', url: '', name: ''),
          metadata: [
            ComicInfoMetadata(
              type: 'tags',
              name: t.comicInfo.tags,
              value: const [ComicInfoActionItem(name: 'Fantasy')],
            ),
            ComicInfoMetadata(
              type: 'author',
              name: t.comicInfo.author,
              value: const [ComicInfoActionItem(name: 'Author')],
            ),
          ],
        ),
        eps: const [],
        recommend: const [],
        totalViews: 500,
        extern: const {
          'metricAvailability': {
            'totalViews': true,
            'totalLikes': false,
            'totalComments': false,
          },
        },
      );
      final result = mergeComicWorkMetadata(
        const [(label: '', value: 'Fantasy')],
        comicWorkFieldsFromDetail(detail, includeLikes: true),
        compactMetadata: 'Fantasy',
      );
      expect(result, [
        (label: t.comicInfo.author, value: 'Author'),
        (label: '状态', value: '连载中'),
        (label: '最新', value: '第10话'),
        (label: t.comicWorkMetadata.updated, value: '2026-10-15'),
        (label: t.comicWorkMetadata.pages, value: '33'),
        (label: '类型', value: '漫画 Manga'),
        (label: '分区', value: '日本'),
        (label: '热度', value: '200'),
        (label: t.comicInfo.description, value: 'The actual synopsis'),
        (label: '', value: 'Fantasy'),
        (label: '', value: t.comicInfo.views(count: 500)),
      ]);
    },
  );

  test('shelf summary does not repeat authors, works, tags or view counts', () {
    final result = mergeComicWorkMetadata(
      const [
        (label: '', value: '八尋ぽち · 中文 / 連載 · 作品 作品甲 / 作品乙 · 更新 2026-10-15'),
        (label: '', value: '浏览 125'),
      ],
      [
        (label: t.comicInfo.author, value: '八尋ぽち'),
        (label: t.comicInfo.works, value: '作品甲 · 作品乙'),
        (label: t.comicInfo.tags, value: '中文 · 連載 · 奇幻'),
        (label: t.comicWorkMetadata.updated, value: '2026-10-15'),
        (label: t.comicWorkMetadata.pages, value: '24'),
        (label: '', value: t.comicInfo.views(count: 130)),
        (label: '', value: t.comicInfo.comments(count: 3)),
      ],
      compactMetadata: '八尋ぽち · 中文 / 連載 · 作品 作品甲 / 作品乙 · 更新 2026-10-15',
    );
    expect(result.where((field) => field.label.isNotEmpty), [
      (label: t.comicWorkMetadata.pages, value: '24'),
      (label: t.comicInfo.tags, value: '奇幻'),
    ]);
    expect(
      result.map((field) => field.value),
      isNot(contains(t.comicInfo.views(count: 130))),
    );
    expect(result.last.value, t.comicInfo.comments(count: 3));
  });

  test(
    'local prefill reads the exact source and comic id without an active plugin',
    () async {
      final now = DateTime.now();
      for (final source in ['fixture-a', 'fixture-b']) {
        objectbox.unifiedFavoriteBox.put(
          UnifiedComicFavorite(
            uniqueKey: '$source:19',
            source: source,
            comicId: '19',
            title: 'Work',
            description: 'Synopsis from $source',
            cover: '{}',
            creator: '{}',
            titleMeta: '[]',
            metadata: '[]',
            createdAt: now,
            updatedAt: now,
            deleted: false,
            schemaVersion: 2,
          ),
        );
      }
      final reader = comicWorkMetadataReader(
        source: 'fixture-b',
        comicId: '19',
        title: 'Work',
      )!;
      final stored = reader.prefill(const []);
      expect(stored, [
        (label: t.comicInfo.description, value: 'Synopsis from fixture-b'),
      ]);
      expect(await reader.load(stored), stored);
    },
  );
}
