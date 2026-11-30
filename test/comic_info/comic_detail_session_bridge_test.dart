import 'dart:async';
import 'dart:convert';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:zephyr/config/router/router.gr.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/main.dart' show eventBus, objectbox;
import 'package:zephyr/network/http/plugin/unauthorized_payload.dart';
import 'package:zephyr/page/comic_follow/cubit/comic_follow_cubit.dart';
import 'package:zephyr/page/comic_info/bloc/get_comic_info_bloc.dart';
import 'package:zephyr/page/comic_info/method/get_plugin_detail.dart';
import 'package:zephyr/page/comic_info/view/comic_info.dart';
import 'package:zephyr/page/comic_info/widgets/all_chip.dart';
import 'package:zephyr/page/comic_info/widgets/eps.dart';
import 'package:zephyr/page/comic_info/widgets/particulars.dart';
import 'package:zephyr/page/comic_read/method/get_plugin_read_snapshot.dart';
import 'package:zephyr/page/source_shell/source_back_button.dart';
import 'package:zephyr/page/video/video_native_navigation.dart'
    show NativeNavigationInset;
import 'package:zephyr/plugin/bridge/plugin_session_write_fence.dart';
import 'package:zephyr/service/reader/comic_chapter_reading_progress.dart';
import 'package:zephyr/src/rust/qjs.dart';
import 'package:zephyr/src/rust/frb_generated.dart';
import 'package:zephyr/type/enum.dart';
import 'package:zephyr/util/event/event.dart';
import 'package:zephyr/widgets/collection_cover_privacy.dart';
import 'package:zephyr/widgets/comic_simplify_entry/comic_simplify_entry_info.dart';
import 'package:zephyr/widgets/shelf_cover_transition.dart';

import '../test_helper.dart';

const _source = '78617c71-313f-42fe-9317-460d691890b2';
const _comic = 'detail-session-fixture';

class _DetailApi extends RustLibApi {
  late Completer<String> entered;
  late Completer<Map<String, dynamic>> response;
  final cancelledGroups = <String>[];
  final readerRequests = <Map<String, dynamic>>[];

  void prepare() {
    entered = Completer<String>();
    response = Completer<Map<String, dynamic>>();
  }

  @override
  Future<bool> crateApiQjsIsQjsRuntimeInitialized({
    required String name,
  }) async => true;

  @override
  Future<String> crateApiQjsQjsCurrentBundle({
    required String runtimeName,
  }) async => jsonEncode('detail-session-fixture');

  @override
  Future<Uint8List> crateApiQjsQjsTaskCall({
    required String runtimeName,
    required String taskGroupKey,
    required bool isOnce,
    String? bundleJs,
    String? bundleUrl,
    required String fnPath,
    required String argsJson,
  }) async {
    if (fnPath == 'init') {
      return Uint8List.fromList(utf8.encode('{"data":{"ok":true}}'));
    }
    if (fnPath == 'getReadSnapshot') {
      final request = jsonDecode(argsJson) as Map<String, dynamic>;
      readerRequests.add(request);
      final second = request['chapterId'] == 'episode-request-2';
      return Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'chapter': {
              'id': second ? 'episode-request-2' : 'episode-1',
              'order': 1,
              'pages': [
                {'path': second ? 'second-page.jpg' : 'first-page.jpg'},
              ],
            },
          }),
        ),
      );
    }
    expect(fnPath, 'getComicDetail');
    entered.complete(taskGroupKey);
    return Uint8List.fromList(utf8.encode(jsonEncode(await response.future)));
  }

  @override
  Future<QjsCancelTasksByGroupResult> crateApiQjsQjsCancelTasksByGroup({
    required String runtimeName,
    required String taskGroupKey,
  }) async {
    cancelledGroups.add(taskGroupKey);
    return const QjsCancelTasksByGroupResult(
      cancelled: 1,
      notFound: 0,
      failedRuntimeGroups: [],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected fixture API ${invocation.memberName}');
}

Map<String, dynamic> _detail(String tag) => {
  'normal': {
    'comicInfo': {
      'id': _comic,
      'title': 'Fixture detail',
      'titleMeta': [],
      'description': '',
      'cover': {'id': '', 'url': '', 'name': ''},
      'metadata': [
        {
          'type': 'tags',
          'name': 'Tags',
          'value': [
            {'name': tag},
          ],
        },
      ],
    },
    'eps': [],
    'recommend': [],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _DetailApi();
  setUpAll(() async {
    await TestObjectBoxHelper.setUpTestObjectBox();
    RustLib.initMock(api: api);
  });
  tearDownAll(TestObjectBoxHelper.tearDownTestObjectBox);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'shelf ignores overlapping opens and accepts the next card after pop',
    () async {
      final navigation = ShelfCoverNavigation(() => true);
      final returned = Completer<void>();
      var pushes = 0;
      final first = navigation.open(() {
        pushes++;
        return returned.future;
      });
      await navigation.open(() async {
        pushes++;
      });
      expect(pushes, 1);
      returned.complete();
      await first;
      await navigation.open(() async {
        pushes++;
      });
      expect(pushes, 2);
    },
  );

  testWidgets(
    'shelf cover keeps its landing slot through detail load and returns only to a visible card',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      for (final channel in const [
        MethodChannel('dev.fluttercommunity.plus/connectivity'),
        MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => ['wifi']);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final privacy = CollectionCoverPrivacyController.instance.state;
      final initialPrivacy = privacy.value;
      privacy.value = const CollectionCoverPrivacySettings(
        enabled: true,
        ready: true,
      );
      addTearDown(() => privacy.value = initialPrivacy);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final reduceMotion = ValueNotifier(false);
      addTearDown(reduceMotion.dispose);
      final anchor = ShelfCoverAnchor();
      final fixture = img.Image(width: 24, height: 32);
      img.fill(fixture, color: img.ColorRgb8(40, 90, 180));
      final borrowed = ShelfCoverTransition(
        anchor: anchor,
        image: MemoryImage(Uint8List.fromList(img.encodePng(fixture))),
        size: const Size(90, 135),
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
        softBackground: false,
        shelfRadius: 5,
        privacyEnabled: true,
        replacementFit: BoxFit.cover,
      );
      const tapKey = ValueKey('fixture.shelf-card');

      final router = RootStackRouter.build(
        routes: [
          NamedRouteDef(
            name: 'Shelf',
            path: '/',
            builder: (context, _) => CoverTransitionSourceHost(
              child: HeroControllerScope.none(
                child: Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (context) => Scaffold(
                      body: NativeNavigationInset(
                        bottom: 50,
                        child: ListView.builder(
                          controller: scroll,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(
                            1000,
                          ),
                          itemExtent: 160,
                          itemCount: 20,
                          itemBuilder: (context, index) {
                            if (index != 5) return const SizedBox.shrink();
                            return Align(
                              alignment: Alignment.topRight,
                              child: GestureDetector(
                                key: tapKey,
                                onTap: () => context.pushRoute(
                                  ComicInfoRoute(
                                    comicId: _comic,
                                    type: ComicEntryType.favorite,
                                    from: 'detail-fixture',
                                    shelfPreview: ShelfComicPreview(
                                      info: const ComicSimplifyEntryInfo(
                                        id: _comic,
                                        from: 'detail-fixture',
                                        title: 'Cached shelf title',
                                        detailMetadata: 'Cached author',
                                        description: 'Cached description',
                                        fileServer: '',
                                        path: '',
                                        pictureType: PictureType.cover,
                                      ),
                                      cover: borrowed,
                                    ),
                                  ),
                                ),
                                child: SizedBox(
                                  key: anchor.coverKey,
                                  width: 90,
                                  height: 135,
                                  child: anchor.buildHero(
                                    enabled: true,
                                    child: const ColoredBox(color: Colors.blue),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          AutoRoute(page: ComicInfoRoute.page),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider(
              create: (_) => GlobalSettingCubit()
                ..updateState(
                  (state) => state.copyWith(cloudFavoritePreferred: true),
                ),
            ),
            BlocProvider(create: (_) => ComicFollowCubit()),
          ],
          child: MaterialApp.router(
            theme: ThemeData(platform: TargetPlatform.iOS),
            routerConfig: router.config(),
            builder: (context, child) => ValueListenableBuilder<bool>(
              valueListenable: reduceMotion,
              builder: (context, reduced, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: reduced),
                child: child!,
              ),
              child: child,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final detail = find.byType(ComicInfoPage);
      final detailCover = find.descendant(
        of: detail,
        matching: find.byWidgetPredicate(
          (widget) => widget is Hero && identical(widget.tag, anchor),
        ),
      );
      final shuttle = find.byKey(const ValueKey('shelf-cover.flight'));
      final routePaint = find.byKey(const ValueKey('shelf-cover.route-paint'));
      final sourcePaint = find.byKey(
        const ValueKey('shelf-cover.source-paint'),
      );
      Rect landingSlot() =>
          tester.getRect(detailCover).shift(-tester.getTopLeft(detail));
      void expectSameSlot(Rect first) {
        final current = landingSlot();
        expect(current.left, closeTo(first.left, .01));
        expect(current.top, closeTo(first.top, .01));
        expect(current.width, closeTo(first.width, .01));
        expect(current.height, closeTo(first.height, .01));
      }

      Future<void> openDetail() async {
        api.prepare();
        await tester.tap(find.byKey(tapKey));
        await tester.pump();
        for (var i = 0; i < 60 && !api.entered.isCompleted; i++) {
          await tester.pump();
        }
        expect(api.entered.isCompleted, isTrue);
      }

      expect(anchor.isVisible, isTrue);
      final sourceRect = tester.getRect(find.byKey(anchor.coverKey));
      expect(sourceRect.top, lessThan(882));
      expect(sourceRect.bottom, greaterThan(882));
      await openDetail();
      await tester.pump(const Duration(milliseconds: 76));
      await tester.pump();
      final earlyPosition = tester.getCenter(shuttle);
      await tester.pump(const Duration(milliseconds: 44));
      final laterPosition = tester.getCenter(shuttle);
      final hero = tester.state(detailCover);
      final initialSlot = landingSlot();
      expect(tester.getSize(detailCover), const Size(132, 176));
      final path = initialSlot.center - sourceRect.center;
      for (final position in [earlyPosition, laterPosition]) {
        final displacement = position - sourceRect.center;
        final deviation =
            (displacement.dx * path.dy - displacement.dy * path.dx).abs() /
            path.distance;
        expect(deviation, lessThan(.5));
      }
      expect(shuttle, findsOneWidget);
      expect(routePaint, findsOneWidget);
      expect(
        find.descendant(
          of: shuttle,
          matching: find.byWidgetPredicate(
            (widget) => widget is ImageFiltered && widget.enabled,
          ),
        ),
        findsOneWidget,
      );
      final header = find.byType(ComicParticularsWidget);
      final pendingHeader = tester.element(header);
      expect(find.text('Cached shelf title'), findsOneWidget);
      expect(find.text('Cached author'), findsOneWidget);
      expect(find.text('Cached description'), findsOneWidget);
      expect(find.text(t.common.loading), findsOneWidget);
      final sideActions = [
        for (final label in ['追更', '本地收藏', t.videoCommunity.siteFavorite])
          find.widgetWithText(OutlinedButton, label),
      ];
      final pendingPositions = [
        for (final action in sideActions) tester.getTopLeft(action).dy,
      ];
      expect(pendingPositions, orderedEquals([...pendingPositions]..sort()));
      final readAction = find.widgetWithText(
        FilledButton,
        t.comicInfo.startRead,
      );
      expect(tester.widget<FilledButton>(readAction).onPressed, isNull);
      for (final action in sideActions) {
        expect(tester.widget<OutlinedButton>(action).onPressed, isNull);
      }

      api.response.complete(_detail('late details'));
      for (
        var i = 0;
        i < 30 && find.text('Fixture detail').evaluate().isEmpty;
        i++
      ) {
        await tester.pump();
      }
      expect(tester.element(header), same(pendingHeader));
      expect(find.text('Fixture detail'), findsOneWidget);
      expect(find.text('Cached description'), findsNothing);
      expect([
        for (final action in sideActions) tester.getTopLeft(action).dy,
      ], pendingPositions);
      expect(tester.widget<FilledButton>(readAction).onPressed, isNotNull);
      expect(tester.state(detailCover), same(hero));
      expectSameSlot(initialSlot);
      expect(shuttle, findsOneWidget);

      await tester.pumpAndSettle();
      expectSameSlot(initialSlot);
      expect(shuttle, findsNothing);
      expect(routePaint, findsNothing);

      final backGesture = await tester.startGesture(const Offset(5, 470));
      await backGesture.moveBy(const Offset(30, 0));
      await tester.pump();
      await backGesture.moveBy(const Offset(65, 0));
      await tester.pump(const Duration(milliseconds: 40));
      expect(shuttle, findsOneWidget);
      await backGesture.cancel();
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      expectSameSlot(initialSlot);
      expect(shuttle, findsNothing);

      expect(await router.maybePop(), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(shuttle, findsOneWidget);
      expect(sourcePaint, findsOneWidget);
      expect(tester.getRect(sourcePaint).bottom, closeTo(882, .01));
      await tester.pumpAndSettle();
      expect(sourcePaint, findsNothing);
      expect(find.byKey(tapKey).hitTestable(), findsOneWidget);
      expect(scroll.offset, 0);

      privacy.value = privacy.value.copyWith(enabled: false);
      await openDetail();
      await tester.pump(const Duration(milliseconds: 100));
      expect(shuttle, findsOneWidget);
      expect(
        find.descendant(
          of: shuttle,
          matching: find.byWidgetPredicate(
            (widget) => widget is ImageFiltered && widget.enabled,
          ),
        ),
        findsNothing,
      );
      api.response.complete(_detail('second entry'));
      await tester.pumpAndSettle();
      scroll.jumpTo(980);
      await tester.pump();
      expect(anchor.coverKey.currentContext, isNotNull);
      expect(anchor.isVisible, isFalse);
      expect(await router.maybePop(), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(shuttle, findsNothing);
      expect(routePaint, findsNothing);
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(scroll.offset, 980);

      scroll.jumpTo(0);
      reduceMotion.value = true;
      await tester.pumpAndSettle();
      expect(anchor.isVisible, isTrue);
      await openDetail();
      await tester.pump(const Duration(milliseconds: 100));
      expect(shuttle, findsNothing);
      api.response.completeError(const FormatException('Unreadable detail'));
      await tester.pumpAndSettle();
      expect(find.text('Cached shelf title'), findsOneWidget);
      expect(find.text('Cached description'), findsOneWidget);
      expect(tester.widget<FilledButton>(readAction).onPressed, isNull);
      final retry = find.widgetWithText(ElevatedButton, t.common.reload);
      expect(retry, findsOneWidget);
      await tester.ensureVisible(retry);
      api.prepare();
      await tester.tap(retry);
      await tester.pump();
      for (var i = 0; i < 60 && !api.entered.isCompleted; i++) {
        await tester.pump();
      }
      expect(api.entered.isCompleted, isTrue);
      api.response.complete(_detail('reduced motion'));
      await tester.pumpAndSettle();
      expect(find.text('Fixture detail'), findsOneWidget);
      expect(await router.maybePop(), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(shuttle, findsNothing);
      await tester.pumpAndSettle();
      expect(find.byKey(tapKey).hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets('short detail facts and synopsis leave room for the tags', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in const [
      MethodChannel('dev.fluttercommunity.plus/connectivity'),
      MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => ['wifi']);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    tester.view.physicalSize = const Size(440, 956);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scale = ValueNotifier(1.0);
    addTearDown(scale.dispose);

    api.prepare();
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => GlobalSettingCubit()),
          BlocProvider(create: (_) => ComicFollowCubit()),
        ],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          builder: (context, child) => ValueListenableBuilder<double>(
            valueListenable: scale,
            builder: (context, value, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(value)),
              child: child!,
            ),
            child: child,
          ),
          home: const ComicInfoPage(
            comicId: _comic,
            from: 'detail-fixture',
            type: ComicEntryType.normal,
          ),
        ),
      ),
    );
    for (var i = 0; i < 60 && !api.entered.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(api.entered.isCompleted, isTrue);
    const timestamp = '2024-06-10T01:49:34.512Z';
    final detail = _detail('Fixture tag');
    final normal = detail['normal'] as Map<String, dynamic>;
    normal['totalViews'] = 28355;
    final comic = normal['comicInfo'] as Map<String, dynamic>;
    comic['description'] = 'wow';
    comic['titleMeta'] = [
      {'name': '更新时间：$timestamp', 'onLongPress': timestamp},
      {'name': '章节数：1'},
      {'name': '页数：200'},
      {'name': '浏览：28355'},
    ];
    api.response.complete(detail);
    await tester.pumpAndSettle();

    final facts = find.byType(ComicMetadataCopyPill);
    expect(facts, findsNWidgets(4));
    expect(
      tester.getBottomLeft(facts.last).dy - tester.getTopLeft(facts.first).dy,
      lessThanOrEqualTo(90),
      reason: 'Short title facts share the available width.',
    );
    final synopsis = find.text('wow');
    final tags = find.byType(AllChipWidget);
    expect(
      tester.getTopLeft(tags).dy - tester.getBottomLeft(synopsis).dy,
      inInclusiveRange(0, 24),
    );

    final displayedDate = find.text(t.comicEntry.updatedAt(time: '2024-06-10'));
    expect(displayedDate, findsOneWidget);
    expect(find.text(t.comicInfo.episodeCount(count: 1)), findsOneWidget);
    expect(find.textContaining(timestamp), findsNothing);
    expect(tester.getSize(facts.first).height, greaterThanOrEqualTo(44));
    await tester.longPress(displayedDate);
    await tester.pumpAndSettle();
    expect(copied, timestamp);

    tester.view.physicalSize = const Size(320, 800);
    scale.value = 2;
    await tester.pumpAndSettle();
    expect(facts, findsNWidgets(4));
    expect(
      tester.getBottomLeft(facts.last).dy,
      greaterThan(tester.getBottomLeft(facts.first).dy),
    );
    for (final fact in facts.evaluate()) {
      expect(
        tester.getRect(find.byElementPredicate((e) => e == fact)).right,
        lessThanOrEqualTo(320),
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'known resume action survives delayed detail and returns to the last chapter group',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      for (final channel in const [
        MethodChannel('dev.fluttercommunity.plus/connectivity'),
        MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => ['wifi']);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const source = 'reader-return-fixture';
      const key = '$source:$_comic';
      final history = createTestHistory(key)
        ..source = source
        ..comicId = _comic
        ..chapterId = 'chapter-2'
        ..chapterOrder = 2
        ..pageIndex = 4;
      final historyId = objectbox.unifiedHistoryBox.put(history);
      addTearDown(() => objectbox.unifiedHistoryBox.remove(historyId));

      ComicReadRouteArgs? launch;
      var lastChapter = 2;
      final router = RootStackRouter.build(
        routes: [
          NamedRouteDef(
            name: 'ChapterDetails',
            path: '/',
            builder: (_, _) => const ComicInfoPage(
              comicId: _comic,
              from: source,
              type: ComicEntryType.normal,
            ),
          ),
          NamedRouteDef(
            name: ComicReadRoute.name,
            path: '/read',
            builder: (_, data) {
              launch = data.argsAs<ComicReadRouteArgs>();
              return _ReaderDisposalFixture(
                onDispose: () {
                  objectbox.unifiedHistoryBox.put(
                    history
                      ..chapterId = 'chapter-$lastChapter'
                      ..chapterOrder = lastChapter
                      ..lastReadAt = DateTime.now(),
                  );
                },
              );
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      api.prepare();
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider(create: (_) => GlobalSettingCubit()),
            BlocProvider(create: (_) => ComicFollowCubit()),
          ],
          child: MaterialApp.router(routerConfig: router.config()),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('comic-detail.read-footer')),
        findsOneWidget,
      );
      final resume = find.ancestor(
        of: find.text(t.comicInfo.continueRead),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      );
      final button = tester.element(resume);
      final pending = tester.getRect(resume);
      expect(tester.widget<FilledButton>(resume).onPressed, isNull);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.widget<FilledButton>(resume).onPressed, isNull);
      expect(tester.getRect(resume), pending);

      expect(api.entered.isCompleted, isTrue);
      api.response.completeError(const FormatException('Unreadable detail'));
      await tester.pump();
      expect(tester.element(resume), same(button));
      expect(tester.widget<FilledButton>(resume).onPressed, isNull);
      expect(tester.getRect(resume), pending);

      api.prepare();
      final reload = find.text(t.common.reload);
      expect(reload, findsOneWidget);
      await tester.tap(reload);
      for (var i = 0; i < 60 && !api.entered.isCompleted; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(api.entered.isCompleted, isTrue);
      final detail = _detail('chapter group fixture');
      (detail['normal'] as Map)['eps'] = [
        for (var chapter = 1; chapter <= 26; chapter++)
          {
            'id': 'chapter-$chapter',
            'name': 'Fixture chapter $chapter',
            'order': chapter,
            'groupTitle': chapter < 6 ? 'Volume One' : 'Volume Two',
          },
      ];
      api.response.complete(detail);
      await tester.pumpAndSettle();
      expect(tester.element(resume), same(button));
      expect(tester.widget<FilledButton>(resume).onPressed, isNotNull);
      expect(tester.getRect(resume), pending);

      await tester.tap(resume);
      await tester.pumpAndSettle();
      expect(launch?.chapterId, 'chapter-2');
      expect(launch?.type, ComicEntryType.history);
      lastChapter = 23;
      await router.maybePop();
      await tester.pumpAndSettle();

      final returned = find.text('Fixture chapter 23');
      expect(returned.hitTestable(), findsOneWidget);
      expect(find.text('Fixture chapter 22').hitTestable(), findsOneWidget);
      final previousLocation = tester.getRect(returned);
      await tester.tap(returned);
      await tester.pumpAndSettle();
      expect(launch?.chapterId, 'chapter-23');
      expect(launch?.type, ComicEntryType.normal);
      await router.maybePop();
      await tester.pumpAndSettle();
      expect(tester.getRect(returned), previousLocation);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets('detail keeps one catalog and opens this comic’s download page', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const channels = [
      MethodChannel('dev.fluttercommunity.plus/connectivity'),
      MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    ];
    for (final channel in channels) {
      messenger.setMockMethodCallHandler(channel, (_) async => ['wifi']);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const source = 'detail-fixture';
    const key = '$source:$_comic';
    final savedId = objectbox.unifiedDownloadBox.put(
      createTestDownload(key)
        ..source = source
        ..comicId = _comic
        ..chapters = jsonEncode([
          {
            'id': 'episode-1',
            'order': 1,
            'name': 'Saved episode',
            'images': [
              {'path': '1.jpg'},
              {'path': '2.jpg'},
              {'path': '3.jpg'},
            ],
          },
          {
            'id': 'episode-2',
            'order': 2,
            'name': 'Unread saved episode',
            'images': [
              {'path': 'unread.jpg'},
            ],
          },
        ]),
    );
    final historyId = objectbox.unifiedHistoryBox.put(
      createTestHistory(key)
        ..source = source
        ..comicId = _comic
        ..chapterId = 'episode-1'
        ..pageIndex = 3,
    );
    addTearDown(() {
      objectbox.unifiedDownloadBox.remove(savedId);
      objectbox.unifiedHistoryBox.remove(historyId);
    });
    final launches = <ComicReadRouteArgs>[];
    final router = RootStackRouter.build(
      routes: [
        NamedRouteDef(
          name: 'ChapterDetails',
          path: '/',
          builder: (_, _) => const ComicInfoPage(
            comicId: _comic,
            from: source,
            type: ComicEntryType.normal,
          ),
        ),
        NamedRouteDef(
          name: ComicReadRoute.name,
          path: '/read',
          builder: (_, data) {
            launches.add(data.argsAs<ComicReadRouteArgs>());
            return const Scaffold(body: Text('Reader route'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    api.prepare();
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => GlobalSettingCubit()),
          BlocProvider(create: (_) => ComicFollowCubit()),
        ],
        child: MaterialApp.router(routerConfig: router.config()),
      ),
    );
    for (var i = 0; i < 60 && !api.entered.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(api.entered.isCompleted, isTrue);
    final detail = _detail('Fixture tag');
    (detail['normal'] as Map)['eps'] = [
      {'id': 'episode-1', 'name': 'Online episode', 'order': 1},
      {
        'id': 'episode-request-2',
        'logicalKey': 'episode-2',
        'storageChapterId': 'shared-volume',
        'name': 'Unread online episode',
        'order': 1,
        'extern': {'slice': 2},
      },
    ];
    api.response.complete(detail);
    await tester.pumpAndSettle();
    expect(find.text(t.comicInfo.chapterList), findsOneWidget);
    final online = find.text('Online episode');
    final shortcut = find.text(t.comicInfo.openDownloads);
    expect(shortcut, findsOneWidget);
    expect(find.text('Saved episode'), findsNothing);
    await tester.ensureVisible(online);
    final detailRow = find.widgetWithText(EpButtonWidget, 'Online episode');
    final rowStatus = find.descendant(
      of: detailRow,
      matching: find.text(t.comicInfo.readProgressPage(page: 2)),
    );
    final download = find.byKey(
      const ValueKey('chapter-download-action:episode-1'),
    );
    expect(rowStatus, findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(EpButtonWidget, 'Unread online episode'),
        matching: find.text(t.comicInfo.readProgressPage(page: 2)),
      ),
      findsNothing,
    );
    expect(
      tester.getTopLeft(rowStatus).dx,
      greaterThan(tester.getTopRight(online).dx),
    );
    expect(
      tester.getTopLeft(download).dx - tester.getTopRight(rowStatus).dx,
      greaterThanOrEqualTo(12),
    );
    Rect actionWithinChapter() =>
        tester.getRect(download).shift(-tester.getTopLeft(detailRow));
    final actionRect = actionWithinChapter();
    final chapterHeight = tester.getSize(detailRow).height;
    await tester.runAsync(
      () => ComicChapterReadingProgress.instance.record(
        source: source,
        comicId: _comic,
        chapterId: 'episode-1',
        pageIndex: 2,
        lastVisiblePage: 3,
        pageCount: 3,
      ),
    );
    await tester.pump();
    expect(find.text(t.comicInfo.chapterReadComplete), findsOneWidget);
    expect(actionWithinChapter(), actionRect);
    expect(tester.getSize(detailRow).height, chapterHeight);
    await tester.tap(online);
    await tester.pumpAndSettle();
    expect(launches.last.type, ComicEntryType.normal);
    expect(launches.last.chapterId, 'episode-1');
    await router.maybePop();
    await tester.pumpAndSettle();
    final second = find.text('Unread online episode');
    await tester.ensureVisible(second);
    await tester.pumpAndSettle();
    expect(second.hitTestable(), findsOneWidget);
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(launches.last.type, ComicEntryType.normal);
    expect(launches.last.order, 1);
    expect(launches.last.chapterId, 'episode-2');
    expect(launches.last.logicalKey, 'episode-2');
    expect(launches.last.requestId, 'episode-request-2');
    expect(launches.last.storageChapterId, 'shared-volume');
    expect(launches.last.chapterExtern['slice'], 2);
    final route = launches.last;
    final body = await tester.runAsync(
      () => getPluginReadSnapshot(
        route.comicId,
        route.order,
        route.from,
        route.comicInfo,
        route.chapterId,
        route.requestId,
        route.logicalKey,
        route.storageChapterId,
        route.chapterExtern,
      ),
    );
    expect(api.readerRequests.single['chapterId'], 'episode-request-2');
    expect(body?.epId, 'episode-2');
    expect(body?.docs.single.path, 'second-page.jpg');
    await router.maybePop();
    await tester.pumpAndSettle();
    await tester.ensureVisible(shortcut);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    final resume = find.byKey(const ValueKey('download-resume-entry'));
    expect(resume, findsOneWidget);
    final existingChapter = find.byKey(
      const ValueKey('download-chapter-open.episode-1'),
    );
    final offlineStatus = find.descendant(
      of: existingChapter,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Text && (widget.data == 'Read' || widget.data == '已读完'),
      ),
    );
    expect(offlineStatus, findsOneWidget);
    final unreadChapter = find.byKey(
      const ValueKey('download-chapter-open.episode-2'),
    );
    expect(
      find.descendant(
        of: unreadChapter,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              (widget.data == '1 pages' || widget.data == '1 页'),
        ),
      ),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(offlineStatus).dy,
      greaterThan(tester.getTopLeft(find.text('Saved episode').last).dy),
    );
    expect(
      find.descendant(
        of: resume,
        matching: find.textContaining(t.comicInfo.readProgressPage(page: 2)),
      ),
      findsOneWidget,
    );
    Future<void> waitForDownloadLaunch(int count) async {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (launches.length < count && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(launches, hasLength(count));
      await tester.pumpAndSettle();
    }

    await tester.tap(resume);
    await waitForDownloadLaunch(3);
    expect(launches.last.type, ComicEntryType.download);
    expect(launches.last.chapterId, 'episode-1');
    await router.maybePop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved episode').last);
    await waitForDownloadLaunch(4);
    expect(launches.map((args) => args.type), [
      ComicEntryType.normal,
      ComicEntryType.normal,
      ComicEntryType.download,
      ComicEntryType.download,
    ]);
    await router.maybePop();
    await tester.pumpAndSettle();
    final back = find.byType(SourceBackButton).hitTestable();
    expect(back, findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(shortcut, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the detail route localizes malformed responses and retries both states',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const connectivity = MethodChannel(
        'dev.fluttercommunity.plus/connectivity',
      );
      const changes = MethodChannel(
        'dev.fluttercommunity.plus/connectivity_status',
      );
      messenger.setMockMethodCallHandler(connectivity, (_) async => ['wifi']);
      messenger.setMockMethodCallHandler(changes, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(connectivity, null);
        messenger.setMockMethodCallHandler(changes, null);
      });
      Future<void> reachRequest() async {
        for (var i = 0; i < 60 && !api.entered.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(api.entered.isCompleted, isTrue);
      }

      api.prepare();
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider(create: (_) => GlobalSettingCubit()),
            BlocProvider(create: (_) => ComicFollowCubit()),
          ],
          child: const MaterialApp(
            home: ComicInfoPage(
              comicId: _comic,
              from: 'detail-fixture',
              type: ComicEntryType.normal,
            ),
          ),
        ),
      );
      try {
        await reachRequest();
        api.response.completeError(
          AnyhowException("unexpected token: 'error'"),
        );
        await tester.pump();
        final invalid = find.text(t.comicFollow.checkInvalidResponse);
        expect(invalid, findsOneWidget);
        expect(find.textContaining('unexpected token'), findsNothing);
        final reload = find.text(t.common.reload);
        expect(reload, findsOneWidget);

        api.prepare();
        await tester.tap(reload);
        await reachRequest();
        api.response.complete(_detail('retry-metadata'));
        await tester.pumpAndSettle();
        final title = find.text('Fixture detail');
        expect(title, findsOneWidget);
        expect(invalid, findsNothing);

        api.prepare();
        final indicator = tester.state<RefreshIndicatorState>(
          find.byType(RefreshIndicator),
        );
        unawaited(indicator.show());
        await reachRequest();
        api.response.completeError(
          AnyhowException("unexpected token: 'error'"),
        );
        await tester.pumpAndSettle();
        expect(title, findsOneWidget);
        expect(invalid, findsOneWidget);
        expect(find.textContaining('unexpected token'), findsNothing);

        api.prepare();
        await tester.tap(find.text(t.common.retry));
        await reachRequest();
        api.response.complete(_detail('refresh-retry'));
        await tester.pumpAndSettle();
        expect(title, findsOneWidget);
        expect(invalid, findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  test(
    'an error envelope cannot replace a working detail with its payload',
    () async {
      const event = GetComicInfoEvent(
        comicId: _comic,
        from: _source,
        type: ComicEntryType.normal,
      );
      final bloc = GetComicInfoBloc();
      addTearDown(bloc.close);
      api.prepare();
      final initial = bloc.refresh(event);
      await api.entered.future.timeout(const Duration(seconds: 3));
      api.response.complete(_detail('old'));
      expect(await initial, isTrue);
      final previous = bloc.state.allInfo;

      api.prepare();
      final refresh = bloc.refresh(event.copyWith());
      await api.entered.future.timeout(const Duration(seconds: 3));
      api.response.complete({
        'data': {
          'type': 'comic_detail_error',
          'reason': 'sourceUnavailable',
          ..._detail('unconfirmed'),
        },
      });
      expect(await refresh, isFalse);
      expect(bloc.state.allInfo, same(previous));
      expect(bloc.refreshError, t.comicFollow.checkSourceUnavailable);
    },
  );

  test('closing a detail cancels only its own native read', () async {
    const event = GetComicInfoEvent(
      comicId: _comic,
      from: _source,
      type: ComicEntryType.normal,
    );
    api.cancelledGroups.clear();
    api.prepare();
    final first = GetComicInfoBloc();
    final firstLoad = first.refresh(event);
    final firstGroup = await api.entered.future.timeout(
      const Duration(seconds: 3),
    );
    final firstResponse = api.response;
    api.prepare();
    final second = GetComicInfoBloc();
    final secondLoad = second.refresh(event);
    final secondGroup = await api.entered.future.timeout(
      const Duration(seconds: 3),
    );

    try {
      await first.close();
      expect(await firstLoad, isFalse);
      expect(firstGroup, isNotEmpty);
      expect(secondGroup, isNot(firstGroup));
      expect(api.cancelledGroups, [firstGroup]);
      api.response.complete(_detail('open-detail'));
      expect(await secondLoad, isTrue);
    } finally {
      firstResponse.complete(_detail('closed-detail'));
      if (!api.response.isCompleted) api.response.complete(_detail('cleanup'));
      await second.close();
    }
  });

  test('late old-account detail cannot publish public metadata', () async {
    final saved = createTestFavorite('$_source:$_comic')
      ..source = _source
      ..comicId = _comic
      ..metadata = '[]';
    objectbox.unifiedFavoriteBox.put(saved);
    addTearDown(() => objectbox.unifiedFavoriteBox.remove(saved.id));

    api.prepare();
    final old = getComicDetailByPlugin(_comic, _source);
    await api.entered.future.timeout(const Duration(seconds: 3));
    pluginSessionWriteFence.advance(_source);
    api.response.complete(_detail('old-tag'));
    await old;
    expect(objectbox.unifiedFavoriteBox.get(saved.id)!.metadata, '[]');

    api.prepare();
    final current = getComicDetailByPlugin(_comic, _source);
    await api.entered.future.timeout(const Duration(seconds: 3));
    api.response.complete(_detail('current-tag'));
    await current;
    expect(
      objectbox.unifiedFavoriteBox.get(saved.id)!.metadata,
      contains('current-tag'),
    );
  });

  test(
    'only the current detail account may dispatch its login request',
    () async {
      final events = <NeedLogin>[];
      final listener = eventBus.on<NeedLogin>().listen(events.add);
      addTearDown(listener.cancel);
      AnyhowException unauthorized(String message) => AnyhowException(
        jsonEncode({
          'type': 'unauthorized',
          'source': _source,
          'message': message,
        }),
      );

      api.prepare();
      final old = expectLater(
        getComicDetailByPlugin(_comic, _source),
        throwsA(isA<PluginLoginRequiredException>()),
      );
      await api.entered.future.timeout(const Duration(seconds: 3));
      pluginSessionWriteFence.advance(_source);
      api.response.completeError(unauthorized('Previous account'));
      await old;
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);

      api.prepare();
      final current = expectLater(
        getComicDetailByPlugin(_comic, _source),
        throwsA(isA<PluginLoginRequiredException>()),
      );
      await api.entered.future.timeout(const Duration(seconds: 3));
      api.response.completeError(unauthorized('Current account'));
      await current;
      await Future<void>.delayed(Duration.zero);
      expect(events.single.message, 'Current account');
    },
  );
}

class _ReaderDisposalFixture extends StatefulWidget {
  const _ReaderDisposalFixture({required this.onDispose});

  final VoidCallback onDispose;

  @override
  State<_ReaderDisposalFixture> createState() => _ReaderDisposalFixtureState();
}

class _ReaderDisposalFixtureState extends State<_ReaderDisposalFixture> {
  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('Reader'));

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }
}
