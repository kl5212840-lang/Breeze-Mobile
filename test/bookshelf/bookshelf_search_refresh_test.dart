import 'package:auto_route/auto_route.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:worker_manager/worker_manager.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/config/router/router.gr.dart'
    show ComicInfoRoute, ComicInfoRouteArgs;
import 'package:zephyr/cubit/plugin_registry_cubit.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/page/bookshelf/bloc/folder_shelf_bloc.dart';
import 'package:zephyr/page/bookshelf/cubit/bookshelf_search_cubit.dart';
import 'package:zephyr/page/bookshelf/models/shelf_facets.dart';
import 'package:zephyr/page/bookshelf/service/comic_folder_service.dart';
import 'package:zephyr/page/bookshelf/service/comic_link_service.dart';
import 'package:zephyr/page/bookshelf/view/bookshelf_page.dart';
import 'package:zephyr/page/bookshelf/widgets/bookshelf_content_toolbar.dart';
import 'package:zephyr/page/bookshelf/widgets/folder_shelf_page.dart';
import 'package:zephyr/page/bookshelf/widgets/video_bookshelf_pane.dart';
import 'package:zephyr/page/search/widget/search_input_dialog.dart';
import 'package:zephyr/page/video/video_native_navigation.dart';
import 'package:zephyr/plugin/plugin_registry_service.dart';
import 'package:zephyr/src/rust/frb_generated.dart';
import 'package:zephyr/widgets/app_interface_style.dart';
import 'package:zephyr/widgets/comic_simplify_entry/comic_simplify_entry.dart';
import 'package:zephyr/object_box/model.dart';

import '../test_helper.dart';

Future<void> _localReads(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump();
  }
}

FolderShelfBloc _comicBloc(WidgetTester tester) => tester
    .element(find.byType(BookshelfContentToolbar).first)
    .read<FolderShelfBloc>();

Set<String> _titles(FolderShelfBloc bloc) => {
  for (final row in bloc.state.comics) row.title,
};

Finder _editor() => find.descendant(
  of: find.byType(SearchQueryField),
  matching: find.byType(TextField),
);

Future<void> _mount(
  WidgetTester tester, {
  double navInset = 0,
  String interfaceStyle = 'breeze',
  bool disableAnimations = true,
  RootStackRouter? router,
}) async {
  tester.view.physicalSize = const Size(430, 932);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final style = ValueNotifier(interfaceStyle);
  addTearDown(style.dispose);
  Widget applyMediaQuery(BuildContext context, Widget? child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
    child: child!,
  );
  await tester.pumpWidget(
    MultiBlocProvider(
      providers: [
        BlocProvider(create: (_) => GlobalSettingCubit()),
        BlocProvider(create: (_) => PluginRegistryCubit()),
      ],
      child: AppInterfaceStyleScope(
        style: style,
        child: router == null
            ? MaterialApp(
                builder: applyMediaQuery,
                home: NativeNavigationInset(
                  bottom: navInset,
                  child: const BookshelfPage(),
                ),
              )
            : MaterialApp.router(
                builder: applyMediaQuery,
                routerConfig: router.config(),
              ),
      ),
    ),
  );
  await _localReads(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const connectivity = MethodChannel('dev.fluttercommunity.plus/connectivity');
  const changes = MethodChannel(
    'dev.fluttercommunity.plus/connectivity_status',
  );
  final explicitNativeLibrary =
      Platform
          .environment['FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR']
          ?.isNotEmpty ==
      true;
  var nativeInitialized = false;
  setUpAll(() async {
    if (explicitNativeLibrary) {
      await RustLib.init();
      nativeInitialized = true;
    }
    messenger.setMockMethodCallHandler(connectivity, (_) async => ['wifi']);
    messenger.setMockMethodCallHandler(changes, (_) async => null);
    await TestObjectBoxHelper.setUpTestObjectBox();
    debugShelfDbRootPath = TestObjectBoxHelper.tempPath;
    await workerManager.init(isolatesCount: 1);
  });
  tearDownAll(() async {
    await workerManager.dispose();
    debugShelfDbRootPath = null;
    await TestObjectBoxHelper.tearDownTestObjectBox();
    if (nativeInitialized) RustLib.dispose();
    messenger.setMockMethodCallHandler(connectivity, null);
    messenger.setMockMethodCallHandler(changes, null);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    for (final entry in {
      'needle': ('Needle Alpha', 'red'),
      'beta': ('Beta', 'red'),
      'gamma': ('Gamma', 'blue'),
    }.entries) {
      final row = createTestFavorite('unregistered-source:${entry.key}')
        ..source = 'unregistered-source'
        ..comicId = entry.key
        ..title = entry.value.$1
        ..metadata = jsonEncode([
          {
            'type': 'tags',
            'value': [entry.value.$2],
          },
        ]);
      objectbox.unifiedFavoriteBox.put(row);
      ComicLinkService.addComic(row.uniqueKey, null, ComicFolderType.favorite);
    }
  });
  tearDown(TestObjectBoxHelper.cleanComicFolderBoxes);

  testWidgets('iOS shelf keeps one UIKit material while the editor reverses', (
    tester,
  ) async {
    final channels = <MethodChannel>[];
    MethodChannel? searchButton;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final args = call.arguments as Map;
        final channel = MethodChannel('${args['viewType']}.${args['id']}');
        channels.add(channel);
        messenger.setMockMethodCallHandler(channel, (update) async {
          if (update.method == 'update' &&
              (update.arguments as Map)['tooltip'] == t.bookshelf.searchList) {
            searchButton = channel;
          }
          return null;
        });
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    await _mount(tester, interfaceStyle: 'system', disableAnimations: false);

    final trigger = find.byKey(const ValueKey('bookshelf.search'));
    final anchor = tester.getRect(trigger);
    final material = find.byWidgetPredicate(
      (widget) =>
          widget is UiKitView && widget.viewType == 'breeze.search.surface',
    );
    final retainedMaterial = find.byWidgetPredicate(
      (widget) =>
          widget is UiKitView && widget.viewType == 'breeze.search.surface',
      skipOffstage: false,
    );
    expect(material, findsNothing);
    final nativeState = tester.state(retainedMaterial);
    final viewport = find.byType(GridView).hitTestable();
    final viewportStart = tester.getTopLeft(viewport);
    final editor = find.byType(EditableText);
    final close = find.byTooltip(t.common.close);

    await messenger.handlePlatformMessage(
      searchButton!.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('press')),
      (_) {},
    );
    await tester.pump();
    expect(tester.getRect(material).center, anchor.center);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(
      find.ancestor(of: material, matching: find.byType(ClipRRect)),
      findsNothing,
    );
    final editorState = tester.state<EditableTextState>(editor);
    final editorBounds = tester.getRect(editor);
    await tester.pumpAndSettle();
    final expanded = tester.getRect(material);
    expect(expanded.width, greaterThan(anchor.width));
    expect(tester.state(material), same(nativeState));
    expect(tester.getRect(editor), editorBounds);

    await tester.tap(close);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final closing = tester.getRect(material);
    expect(closing.width, lessThan(expanded.width));
    expect(closing.width, greaterThan(anchor.width));
    expect(tester.testTextInput.isVisible, isFalse);
    expect(close.hitTestable(), findsNothing);
    await tester.tapAt(anchor.center);
    await tester.pump();
    expect(tester.getRect(material), closing);
    await tester.pumpAndSettle();
    expect(tester.getRect(material), expanded);
    expect(tester.state(material), same(nativeState));
    expect(tester.state(editor), same(editorState));
    expect(tester.getRect(editor), editorBounds);
    expect(tester.getTopLeft(viewport), viewportStart);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(material, findsNothing);
    expect(tester.state(retainedMaterial), same(nativeState));
    expect(tester.getRect(trigger), anchor);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await _localReads(tester);
    await tester.pump(const Duration(milliseconds: 100));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'Android system shelf reverses from the visible frame with one editor',
    (tester) async {
      await _mount(tester, interfaceStyle: 'system', disableAnimations: false);
      final trigger = find.byTooltip(t.bookshelf.searchList);
      final close = find.byTooltip(t.common.close);
      final header = find.byKey(const ValueKey('bookshelf.main-header'));
      final capsule = find.descendant(
        of: header,
        matching: find.byWidgetPredicate(
          (widget) => widget is ClipRRect && widget.clipper != null,
        ),
      );
      RRect paintedCapsule() => tester
          .widget<ClipRRect>(capsule)
          .clipper!
          .getClip(tester.getSize(capsule))
          .shift(tester.getTopLeft(capsule));

      final anchor = tester.getRect(trigger);
      final heading = find.text(t.bookshelf.title);
      final titlePosition = tester.getTopLeft(heading);
      final grid = find.byType(GridView).hitTestable();
      final listStart = tester.getTopLeft(grid);
      await tester.tap(trigger);
      await tester.pump();
      expect(paintedCapsule().center, anchor.center);
      await tester.pumpAndSettle();
      final field = tester.widget<SearchQueryField>(
        find.byType(SearchQueryField),
      );
      final editor = tester.state<EditableTextState>(find.byType(EditableText));
      final fieldBounds = tester.getRect(_editor());
      expect(field.focusNode!.hasFocus, isTrue);
      expect(tester.getTopLeft(grid), listStart);
      await tester.enterText(_editor(), 'Pending');

      await tester.tap(close);
      await tester.pump();
      expect(
        _editor(),
        findsOneWidget,
        reason: 'closing still paints the editor',
      );
      expect(close.hitTestable(), findsNothing);
      expect(trigger.hitTestable(), findsOneWidget);
      expect(field.focusNode!.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.pump(const Duration(milliseconds: 70));
      final closingCapsule = paintedCapsule();
      expect(closingCapsule.width, greaterThan(anchor.width));
      expect(closingCapsule.width, lessThan(fieldBounds.width));
      expect(tester.getRect(_editor()), fieldBounds);
      expect(tester.getTopLeft(heading), titlePosition);
      expect(tester.getTopLeft(grid), listStart);

      await tester.tapAt(anchor.center);
      await tester.pump();
      expect(paintedCapsule(), closingCapsule);
      expect(tester.state(find.byType(EditableText)), same(editor));
      expect(tester.widget<TextField>(_editor()).controller!.text, isEmpty);
      await tester.pump(const Duration(milliseconds: 30));
      expect(paintedCapsule().width, greaterThan(closingCapsule.width));
      await tester.pumpAndSettle();
      // Callbacks handed out by the old editor can outlive that open session.
      field.onClose!();
      field.onChanged!('Stale');
      field.onSubmitted!('Stale');
      await tester.pump(const Duration(milliseconds: 550));
      expect(_editor(), findsOneWidget);
      expect(field.focusNode!.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(_comicBloc(tester).state.search?.keyword ?? '', isEmpty);

      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(_editor(), findsNothing);
      expect(tester.getRect(trigger), anchor);
      expect(tester.getTopLeft(heading), titlePosition);
      expect(tester.getTopLeft(grid), listStart);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _localReads(tester);
      await tester.pump(const Duration(milliseconds: 100));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Android system video shelf keeps search actions with motion disabled',
    (tester) async {
      await _mount(tester, interfaceStyle: 'system');
      await tester.tap(find.text(t.bookshelf.mediaVideos));
      await _localReads(tester);
      final pane = find.byKey(const ValueKey('video-shelf.favorite'));
      final cubit = tester.element(pane).read<BookshelfSearchCubit>();
      final paneStart = tester.getTopLeft(pane);
      final trigger = find.byTooltip(t.bookshelf.searchList);
      final anchor = tester.getRect(trigger);
      final capsuleClip = find.byWidgetPredicate(
        (widget) => widget is ClipRRect && widget.clipper != null,
      );

      await tester.tap(trigger);
      await tester.pump();
      expect(_editor(), findsOneWidget);
      expect(capsuleClip, findsNothing);
      expect(tester.getTopLeft(pane), paneStart);
      await tester.enterText(_editor(), 'Needle');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(cubit.state.favorite.keyword, 'Needle');
      expect(_editor(), findsOneWidget);
      await tester.tap(_editor());
      await tester.pump();
      await tester.tap(find.byTooltip(t.common.clear));
      await tester.pump();
      expect(cubit.state.favorite.keyword, isEmpty);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(_editor(), findsNothing);
      expect(capsuleClip, findsNothing);
      expect(tester.getRect(trigger), anchor);
      expect(tester.getTopLeft(pane), paneStart);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _localReads(tester);
      await tester.pump(const Duration(milliseconds: 100));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('comic viewport loads the next page without resetting scroll', (
    tester,
  ) async {
    for (var i = 0; i < 105; i++) {
      final row = createTestFavorite('unregistered-source:page-$i')
        ..source = 'unregistered-source'
        ..comicId = 'page-$i';
      objectbox.unifiedFavoriteBox.put(row);
      ComicLinkService.addComic(row.uniqueKey, null, ComicFolderType.favorite);
    }
    await _mount(tester);
    final bloc = _comicBloc(tester);
    expect(bloc.state.totalComics, 108);
    expect(bloc.state.comics.length, comicShelfPageSize);
    expect(find.text(t.videoLibrary.results(count: 108)), findsOneWidget);

    final grid = find.byType(GridView).hitTestable();
    final controller = tester.widget<GridView>(grid).controller!;
    final firstExtent = controller.position.maxScrollExtent;
    controller.jumpTo(firstExtent);
    await _localReads(tester);

    expect(bloc.state.comics.length, comicShelfPageSize * 2);
    expect(controller.position.pixels, closeTo(firstExtent, 1));
    expect(controller.position.maxScrollExtent, greaterThan(firstExtent));
  });

  testWidgets(
    'comic debounce filters the real host without submitting and clear retains facets',
    (tester) async {
      await _mount(tester);
      final bloc = _comicBloc(tester);
      expect(_titles(bloc), {'Needle Alpha', 'Beta', 'Gamma'});
      bloc.add(
        const FolderShelfSetFacets(
          ShelfFacetSelection(
            values: {
              'tags': {'red'},
            },
          ),
        ),
      );
      await _localReads(tester);
      expect(_titles(bloc), {'Needle Alpha', 'Beta'});
      await tester.tap(find.byTooltip(t.bookshelf.searchList));
      await tester.pump();
      await tester.enterText(_editor(), 'Needle');
      await tester.pump(const Duration(milliseconds: 499));
      expect(_titles(bloc), {'Needle Alpha', 'Beta'});
      await tester.pump(const Duration(milliseconds: 1));
      await _localReads(tester);
      expect(bloc.state.search?.keyword, 'Needle');
      expect(_titles(bloc), {'Needle Alpha'});
      expect(find.text('Needle Alpha'), findsOneWidget);
      expect(find.text('Beta'), findsNothing);
      await tester.enterText(_editor(), '');
      await _localReads(tester);
      expect(bloc.state.search?.keyword, '');
      expect(bloc.state.facets.values['tags'], {'red'});
      expect(_titles(bloc), {'Needle Alpha', 'Beta'});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _localReads(tester);
      // PictureBloc's stream throttle owns a 100ms trailing timer. Its close
      // future can finish only after fake time advances; runAsync above drains
      // worker IO, but deliberately does not advance the debounce test clock.
      await tester.pump(const Duration(milliseconds: 100));
    },
  );

  testWidgets(
    'comic positions survive media, record, source and filter changes',
    (tester) async {
      for (var id = 0; id < 72; id++) {
        final row = createTestFavorite('unregistered-source:long$id')
          ..source = 'unregistered-source'
          ..comicId = 'long$id';
        objectbox.unifiedFavoriteBox.put(row);
        ComicLinkService.addComic(
          row.uniqueKey,
          null,
          ComicFolderType.favorite,
        );
      }
      final short = createTestFavorite('short-source:only')
        ..source = 'short-source'
        ..comicId = 'only';
      objectbox.unifiedFavoriteBox.put(short);
      ComicLinkService.addComic(
        short.uniqueKey,
        null,
        ComicFolderType.favorite,
      );

      await _mount(tester, navInset: 72);
      final favorite = find.byKey(const ValueKey('comic-shelf.favorite'));
      final grid = find.descendant(
        of: favorite,
        matching: find.byType(GridView),
      );
      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(of: grid, matching: find.byType(Scrollable)),
          )
          .position;
      final top = find.byKey(const ValueKey('bookshelf.return-to-top'));
      expect(top, findsNothing);
      position().jumpTo(position().viewportDimension * 2.5);
      await tester.pumpAndSettle();
      final offset = position().pixels;
      expect(top, findsOneWidget);
      expect(
        tester.getRect(top).bottom,
        lessThan(tester.getRect(grid).bottom - 72),
      );

      await tester.tap(find.byTooltip(t.bookshelf.searchList));
      await tester.pumpAndSettle();
      expect(top, findsNothing);
      await tester.tap(find.byTooltip(t.common.close));
      await tester.pumpAndSettle();
      expect(top, findsOneWidget);

      await tester.tap(find.text(t.bookshelf.mediaVideos));
      await _localReads(tester);
      expect(top, findsNothing);
      await tester.tap(find.text(t.bookshelf.mediaComics));
      await _localReads(tester);
      expect(position().pixels, closeTo(offset, 1));

      final tabs = find.byKey(const ValueKey('bookshelf.records'));
      await tester.tap(
        find.descendant(of: tabs, matching: find.text(t.bookshelf.history)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _localReads(tester);
      expect(top, findsNothing);
      await tester.tap(
        find.descendant(of: tabs, matching: find.text(t.bookshelf.favorite)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _localReads(tester);
      expect(position().pixels, closeTo(offset, 1));

      await tester.tap(
        find.byKey(const ValueKey('bookshelf.source.short-source')),
      );
      await _localReads(tester);
      expect(position().pixels, 0);
      expect(top, findsNothing);
      await tester.tap(find.byKey(const ValueKey('bookshelf.source.')));
      await _localReads(tester);
      expect(position().pixels, closeTo(offset, 1));

      final bloc = _comicBloc(tester);
      bloc.add(
        const FolderShelfSetFacets(
          ShelfFacetSelection(
            values: {
              'tags': {'red'},
            },
          ),
        ),
      );
      await _localReads(tester);
      expect(position().pixels, 0);
      expect(top, findsNothing);
      bloc.add(const FolderShelfSetFacets(ShelfFacetSelection()));
      await _localReads(tester);
      expect(position().pixels, closeTo(offset, 1));
      final refresh = bloc.refresh();
      await _localReads(tester);
      expect(await refresh, isTrue);
      expect(position().pixels, closeTo(offset, 1));
      await tester.tap(top);
      await tester.pumpAndSettle();
      expect(position().pixels, 0);
      expect(top, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _localReads(tester);
      await tester.pump(const Duration(milliseconds: 100));
    },
  );

  // Set FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR to the directory
  // containing the host Rust library to run this 10,000-record fixture.
  testWidgets(
    '10,000 favorites keep the filtered anchor after opening a work',
    (tester) async {
      const source = 'large-shelf-source';
      const size = 10000;
      final date = DateTime.utc(2026);
      final pluginId = objectbox.pluginInfoBox.put(
        PluginInfo(
          uuid: source,
          version: '1.0.0',
          originScript: '',
          insertedAt: date,
          updatedAt: date,
          isEnabled: true,
          isDeleted: false,
          lastLoadSuccess: true,
          debug: false,
        ),
      );
      addTearDown(() async {
        objectbox.pluginInfoBox.remove(pluginId);
        await PluginRegistryService.I.refreshFromDb();
      });
      await tester.runAsync(PluginRegistryService.I.init);
      objectbox.unifiedFavoriteBox.putMany([
        for (var i = 0; i < size; i++)
          createTestFavorite('$source:$i', updatedAt: date)
            ..source = source
            ..comicId = '$i'
            ..title = i < 300 ? 'Archive $i' : 'Other $i'
            ..metadata = i < 300 ? '[{"type":"tags","value":["red"]}]' : '',
      ]);
      objectbox.comicLinkBox.putMany([
        for (var i = 0; i < size; i++)
          ComicLink(
            uniqueKey: 'large:$i',
            comicUniqueKey: '$source:$i',
            typeData: ComicFolderType.favorite.name,
            versionVectorJson: '{}',
            createdAt: i,
            updatedAt: i,
          ),
      ]);
      objectbox.unifiedHistoryBox.put(
        createTestHistory('$source:last-read')
          ..source = source
          ..comicId = 'last-read'
          ..title = 'Recent work',
      );
      ComicInfoRouteArgs? opened;
      final router = RootStackRouter.build(
        routes: [
          NamedRouteDef(
            name: 'TestBookshelf',
            path: '/',
            builder: (_, _) => const BookshelfPage(),
          ),
          NamedRouteDef(
            name: ComicInfoRoute.name,
            path: '/comic',
            builder: (_, data) {
              opened = data.argsAs<ComicInfoRouteArgs>();
              return const Scaffold(body: Text('Opened shelf work'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await _mount(tester, router: router);

      Future<void> waitFor(String state, bool Function() ready) async {
        final timeout = Stopwatch()..start();
        while (!ready()) {
          if (timeout.elapsed >= const Duration(seconds: 8)) {
            fail('Large bookshelf did not reach $state');
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
      }

      final bloc = _comicBloc(tester);
      await waitFor(
        'initial favorites',
        () => bloc.state.totalComics == size + 3,
      );
      const red = ShelfFacetSelection(
        values: {
          'tags': {'red'},
        },
      );
      bloc.add(const FolderShelfSetFacets(red));
      await waitFor('tag results', () => bloc.state.totalComics == 302);
      await tester.tap(find.byTooltip(t.bookshelf.searchList));
      await tester.pump();
      await tester.enterText(_editor(), 'Archive');
      await tester.pump(const Duration(milliseconds: 500));
      await waitFor(
        'keyword results',
        () => bloc.state.search?.keyword == 'Archive',
      );
      expect(bloc.state.search?.keyword, 'Archive');
      expect(bloc.state.facets, red);
      expect(bloc.state.totalComics, 300);
      tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode
          .unfocus();
      await tester.pumpAndSettle();

      final grid = find.byType(GridView).hitTestable();
      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(of: grid, matching: find.byType(Scrollable)),
          )
          .position;
      position().jumpTo(2400);
      await tester.pumpAndSettle();
      final tile = find.byType(ComicSimplifyEntry).hitTestable().first;
      final id = tester.widget<ComicSimplifyEntry>(tile).info.id;
      final top = tester.getTopLeft(tile);
      await tester.tap(tile);
      final detail = find.text('Opened shelf work');
      await waitFor('comic details', () => detail.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      expect(opened?.comicId, id);
      expect(opened?.from, source);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(bloc.state.search?.keyword, 'Archive');
      expect(bloc.state.facets, red);
      expect(position().pixels, closeTo(2400, 1));
      expect(tester.widget<ComicSimplifyEntry>(tile).info.id, id);
      expect(tester.getTopLeft(tile), top);

      await tester.tap(find.byTooltip(t.common.close));
      await waitFor('cleared keyword', () => bloc.state.search?.keyword == '');
      position().jumpTo(1600);
      await tester.pumpAndSettle();
      final tabs = find.byKey(const ValueKey('bookshelf.records'));
      await tester.tap(
        find.descendant(of: tabs, matching: find.text(t.bookshelf.history)),
      );
      await tester.pump(const Duration(milliseconds: 350));
      final recent = find.text('Recent work');
      await waitFor('history', () => recent.evaluate().isNotEmpty);
      expect(recent, findsOneWidget);
      await tester.tap(
        find.descendant(of: tabs, matching: find.text(t.bookshelf.favorite)),
      );
      await tester.pump(const Duration(milliseconds: 350));
      await waitFor(
        'restored favorites',
        () => grid.evaluate().isNotEmpty && position().pixels >= 1599,
      );
      expect(bloc.state.facets, red);
      expect(position().pixels, closeTo(1600, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _localReads(tester);
      await tester.pump(const Duration(milliseconds: 100));
    },
    skip: !explicitNativeLibrary,
  );

  testWidgets('switching comic layout keeps a visible work in the viewport', (
    tester,
  ) async {
    for (var index = 0; index < 95; index++) {
      final row = createTestFavorite('unregistered-source:anchor-$index')
        ..source = 'unregistered-source'
        ..comicId = 'anchor-$index';
      objectbox.unifiedFavoriteBox.put(row);
      ComicLinkService.addComic(row.uniqueKey, null, ComicFolderType.favorite);
    }

    await _mount(tester, navInset: 72);
    final grid = find.byType(GridView).hitTestable();
    final list = find.byType(ListView).hitTestable();
    final view = find.byKey(const ValueKey('comic-shelf.view')).hitTestable();
    final position = tester.widget<GridView>(grid).controller!.position;
    position.jumpTo(position.viewportDimension * 3.5);
    await tester.pumpAndSettle();

    Finder firstVisibleComic(Finder viewport) {
      final rect = tester.getRect(viewport);
      final row = find
          .descendant(of: viewport, matching: find.byType(ComicSimplifyEntry))
          .evaluate()
          .firstWhere((row) {
            final rowRect = tester.getRect(
              find.byElementPredicate((element) => identical(row, element)),
            );
            return rowRect.bottom > rect.top && rowRect.top < rect.bottom - 72;
          });
      final key = row.widget.key;
      return find.byWidgetPredicate(
        (widget) => widget is ComicSimplifyEntry && widget.key == key,
      );
    }

    void expectVisible(Finder viewport, Finder row) {
      expect(row, findsOneWidget);
      final rect = tester.getRect(viewport);
      final rowRect = tester.getRect(row);
      expect(rowRect.bottom, greaterThan(rect.top));
      expect(rowRect.top, lessThan(rect.bottom - 72));
    }

    final gridAnchor = firstVisibleComic(grid);
    await tester.tap(view);
    await tester.pumpAndSettle();
    expectVisible(list, gridAnchor);

    final listController = tester.widget<ListView>(list).controller!;
    final oldOffset = listController.offset;
    listController.jumpTo(oldOffset + 610);
    await tester.pumpAndSettle();
    final listAnchor = firstVisibleComic(list);
    await tester.tap(view);
    await tester.pumpAndSettle();
    expectVisible(grid, listAnchor);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching comic layouts at the top keeps both leading folders', (
    tester,
  ) async {
    for (final name in ['Folder Alpha', 'Folder Beta']) {
      ComicFolderService.createFolder('', name, ComicFolderType.favorite);
    }
    for (var index = 0; index < 48; index++) {
      final row = createTestFavorite('unregistered-source:top-$index')
        ..source = 'unregistered-source'
        ..comicId = 'top-$index';
      objectbox.unifiedFavoriteBox.put(row);
      ComicLinkService.addComic(row.uniqueKey, null, ComicFolderType.favorite);
    }

    await _mount(tester, navInset: 72);
    final grid = find.byType(GridView).hitTestable();
    final list = find.byType(ListView).hitTestable();
    final view = find.byKey(const ValueKey('comic-shelf.view')).hitTestable();
    final scroll = tester.widget<GridView>(grid).controller!;
    expect(_comicBloc(tester).state.folders, hasLength(2));
    expect(_comicBloc(tester).state.comics, isNotEmpty);

    // Populate the destination layout with a saved offset below the folders.
    scroll.jumpTo(scroll.position.viewportDimension * 2);
    await tester.pumpAndSettle();
    await tester.tap(view);
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    expect(scroll.offset, greaterThan(0));
    scroll.jumpTo(0);
    await tester.pumpAndSettle();

    void expectFoldersAtTop() {
      expect(scroll.offset, 0);
      expect(find.text('Folder Alpha').hitTestable(), findsOneWidget);
      expect(find.text('Folder Beta').hitTestable(), findsOneWidget);
    }

    expectFoldersAtTop();
    await tester.tap(view);
    await tester.pumpAndSettle();
    expect(grid, findsOneWidget);
    expectFoldersAtTop();
    await tester.tap(view);
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    expectFoldersAtTop();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'folder label moves to the nested heading and returns to the same row',
    (tester) async {
      for (var index = 0; index < 28; index++) {
        ComicFolderService.createFolder(
          '',
          'Folder ${index.toString().padLeft(2, '0')}',
          ComicFolderType.favorite,
        );
      }
      ComicFolderService.createFolder(
        '/Folder 17',
        'Nested folder',
        ComicFolderType.favorite,
      );
      await _mount(tester, navInset: 72, disableAnimations: false);
      final bloc = _comicBloc(tester);
      final grid = find.byType(GridView).hitTestable();
      final scroll = tester.widget<GridView>(grid).controller!;
      final rootLabel = find.byKey(
        const ValueKey((path: '/Folder 17', heading: false)),
      );
      await tester.scrollUntilVisible(
        rootLabel,
        440,
        scrollable: find.descendant(
          of: grid,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      scroll.jumpTo(scroll.offset - 120);
      await tester.pumpAndSettle();
      final offset = scroll.offset;
      expect(offset, greaterThan(0));

      final firstHeading = find.byKey(
        const ValueKey((path: '/Folder 17', heading: true)),
      );
      final childHeading = find.byKey(
        const ValueKey((path: '/Folder 17/Nested folder', heading: true)),
      );
      final back = find.byKey(const ValueKey('comic-shelf.back'));
      final flight = find.byKey(
        const ValueKey('comic-shelf.folder-title-flight'),
      );
      final origin = tester.getCenter(rootLabel);
      await tester.tap(rootLabel);
      await tester.pump();
      // The flight starts after the heading's first layout.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(bloc.state.currentPath, '/Folder 17');
      expect(flight, findsOneWidget);
      final flyingCenter = tester.getCenter(flight);
      final headingCenter = tester.getCenter(firstHeading);
      expect((flyingCenter - origin).distance, greaterThan(1));
      expect((flyingCenter - headingCenter).distance, greaterThan(1));
      expect(
        tester
            .widget<Opacity>(
              find.descendant(of: firstHeading, matching: find.byType(Opacity)),
            )
            .opacity,
        0,
      );
      await _localReads(tester);
      await tester.pumpAndSettle();
      expect(flight, findsNothing);

      await tester.tap(find.text('Nested folder').hitTestable());
      await _localReads(tester);
      await tester.pumpAndSettle();
      expect(bloc.state.currentPath, '/Folder 17/Nested folder');
      expect(childHeading, findsOneWidget);
      await tester.tap(back);
      await _localReads(tester);
      await tester.pumpAndSettle();
      expect(bloc.state.currentPath, '/Folder 17');
      expect(firstHeading, findsOneWidget);

      await tester.tap(back);
      await _localReads(tester);
      await tester.pumpAndSettle();
      expect(bloc.state.isRoot, isTrue);
      expect(scroll.offset, closeTo(offset, 1));
      expect(rootLabel.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'closing a pending comic editor discards the query across media changes',
    (tester) async {
      await _mount(tester);
      final bloc = _comicBloc(tester);
      final comicSearch = tester
          .element(find.byType(FolderShelfPage).first)
          .read<BookshelfSearchCubit>();
      final videoSearch = tester
          .element(find.byType(VideoBookshelfPane, skipOffstage: false).first)
          .read<BookshelfSearchCubit>();
      await tester.tap(find.byTooltip(t.bookshelf.searchList));
      await tester.pump();
      await tester.enterText(_editor(), 'Needle');
      // Close before the debounce expires, then visit videos before returning
      // to comics. Neither medium should inherit the pending text.
      await tester.tap(find.byTooltip(t.common.close));
      await tester.pump();
      expect(_editor(), findsNothing);
      await tester.tap(find.text(t.bookshelf.mediaVideos));
      await _localReads(tester);
      expect(comicSearch.state.favorite.keyword, isEmpty);
      expect(videoSearch.state.favorite.keyword, '');
      expect(bloc.state.search?.keyword ?? '', isEmpty);
      expect(_titles(bloc), {'Needle Alpha', 'Beta', 'Gamma'});
      await tester.pump(const Duration(milliseconds: 600));
      expect(videoSearch.state.favorite.keyword, '');
      await tester.tap(find.text(t.bookshelf.mediaComics));
      await _localReads(tester);
      expect(_titles(bloc), {'Needle Alpha', 'Beta', 'Gamma'});
      expect(find.text('Needle Alpha'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('bookshelf.search')));
      await tester.pump();
      expect(tester.widget<TextField>(_editor()).controller!.text, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _localReads(tester);
      // PictureBloc's stream throttle owns a 100ms trailing timer. Its close
      // future can finish only after fake time advances; runAsync above drains
      // worker IO, but deliberately does not advance the debounce test clock.
      await tester.pump(const Duration(milliseconds: 100));
    },
  );
}
