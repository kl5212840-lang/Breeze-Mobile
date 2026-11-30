import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:auto_route/auto_route.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/config/router/router.gr.dart';
import 'package:zephyr/cubit/comic_read_preference_cubit.dart';
import 'package:zephyr/cubit/string_select.dart';
import 'package:zephyr/main.dart';
import 'package:zephyr/page/comic_read/cubit/image_size_cubit.dart';
import 'package:zephyr/page/comic_read/cubit/reader_cubit.dart';
import 'package:zephyr/page/comic_read/method/image_header_size.dart';
import 'package:zephyr/page/comic_read/method/image_size_cache_store.dart';
import 'package:zephyr/page/comic_read/view/comic_read.dart';
import 'package:zephyr/page/comic_read/widgets/image/image_display.dart';
import 'package:zephyr/page/comic_read/widgets/modes/column_mode.dart';
import 'package:zephyr/page/donwload_task/service/download_chapter_reader.dart';
import 'package:zephyr/service/download/download_asset_store.dart';
import 'package:zephyr/service/image_recovery.dart';
import 'package:zephyr/type/enum.dart';

import '../download_fixture.dart';
import '../service/reader_history_session_test.dart' as fixture;
import '../test_helper.dart';

void main() {
  setUpAll(TestObjectBoxHelper.setUpTestObjectBox);
  tearDownAll(TestObjectBoxHelper.tearDownTestObjectBox);

  testWidgets('a downloaded page paints while online image requests are busy', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const source = 'offline-first-frame';
    const comicId = 'first-frame';
    const chapterId = 'chapter';
    const fileName = 'first.png';
    const originalWidth = 1200;
    const originalHeight = 1800;
    final saved = createTestDownload('$source:$comicId')
      ..source = source
      ..comicId = comicId
      ..detailJson = jsonEncode({
        'comicInfo': fixture.info.toJson(),
        'eps': [],
        'recommend': [],
      })
      ..chapters = jsonEncode([
        {
          'id': chapterId,
          'name': 'First chapter',
          'order': 1,
          'images': [
            {'path': fileName, 'url': 'https://unused.invalid/page.png'},
            for (var page = 2; page <= 5; page++)
              {
                'path': 'page-$page.png',
                'url': 'https://unused.invalid/page-$page.png',
              },
          ],
        },
      ]);
    objectbox.unifiedDownloadBox.put(saved);
    final savedPath = (await tester.runAsync(() async {
      await useIsolatedDownloadFixture();
      final path = await DownloadAssetStore(
        from: source,
        cartoonId: comicId,
        chapterId: chapterId,
        path: fileName,
        pictureType: PictureType.page,
      ).canonicalDownloadPath();
      final file = File(path);
      await file.parent.create(recursive: true);
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xff44aacc), BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(originalWidth, originalHeight);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = bytes!.buffer.asUint8List();
      await file.writeAsBytes(png);
      for (var page = 2; page <= 5; page++) {
        final pagePath = await DownloadAssetStore(
          from: source,
          cartoonId: comicId,
          chapterId: chapterId,
          path: 'page-$page.png',
          pictureType: PictureType.page,
        ).canonicalDownloadPath();
        await File(pagePath).writeAsBytes(png);
      }
      image.dispose();
      picture.dispose();
      return path;
    }))!;

    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in const [
      MethodChannel('window_manager'),
      MethodChannel('system_ui_control'),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => false);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final connectivity = DownloadConnectivityFixture();
    addTearDown(connectivity.close);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final global = GlobalSettingCubit();
    final preference = ComicReadPreferenceCubit();
    final selection = StringSelectCubit();
    addTearDown(global.close);
    addTearDown(preference.close);
    addTearDown(selection.close);
    final router = RootStackRouter.build(
      routes: [
        NamedRouteDef(
          name: 'DownloadFirstFrameHost',
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Downloads')),
        ),
        NamedRouteDef(
          name: ComicReadRoute.name,
          path: '/read',
          builder: (_, data) {
            final args = data.argsAs<ComicReadRouteArgs>();
            return ComicReadPage(
              comicId: args.comicId,
              order: args.order,
              chapterId: args.chapterId,
              requestId: args.requestId,
              storageChapterId: args.storageChapterId,
              logicalKey: args.logicalKey,
              chapterExtern: args.chapterExtern,
              epsNumber: args.epsNumber,
              from: args.from,
              stringSelectCubit: args.stringSelectCubit,
              type: args.type,
              comicInfo: args.comicInfo,
            );
          },
        ),
      ],
    );
    addTearDown(router.dispose);

    final onlineRequests = ImageRecoveryHub.requests;
    final release = Completer<void>();
    final pending = Future.wait([
      for (var i = 0; i < onlineRequests.concurrency; i++)
        onlineRequests.run<void>(
          'blocking-online-image-$i',
          () => release.future,
        ),
    ]);

    try {
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: global),
            BlocProvider.value(value: preference),
          ],
          child: MaterialApp.router(routerConfig: router.config()),
        ),
      );
      await tester.pumpAndSettle();
      final route = DownloadChapterReader.findRoute(
        source: source,
        comicId: comicId,
        chapterKey: chapterId,
        stringSelectCubit: selection,
      )!;
      await router.pushAll([route]);

      final image = find.byWidgetPredicate(
        (widget) => widget is ImageDisplay && widget.imagePath == savedPath,
      );
      final decoded = find.descendant(
        of: image,
        matching: find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image != null,
        ),
      );
      Future<ui.Image> waitForFrame({int? width}) async {
        ui.Image? frame;
        final deadline = DateTime.now().add(const Duration(seconds: 8));
        do {
          await tester.pump(const Duration(milliseconds: 16));
          frame = (decoded.evaluate().firstOrNull?.widget as RawImage?)?.image;
          if (frame != null && (width == null || frame.width == width)) {
            return frame;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        } while (DateTime.now().isBefore(deadline));
        fail(
          'Expected a decoded frame (${width ?? "any"}px), got ${frame?.width}px',
        );
      }

      final firstFrame = await waitForFrame();
      expect(firstFrame.width, 390);
      expect(firstFrame.width * firstFrame.height, 390 * 585);
      expect(decoded.hitTestable(), findsOneWidget);
      final originalCache = await FileImage(
        File(savedPath),
      ).obtainCacheStatus(configuration: ImageConfiguration.empty);
      expect(originalCache?.untracked, isTrue);

      final column = find.byType(ColumnModeWidget);
      final scroll = tester.widget<ColumnModeWidget>(column).scrollController;
      final columnReader = tester.element(column).read<ReaderCubit>();
      await tester.pump(const Duration(milliseconds: 300));
      columnReader.updateMenuVisible(visible: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 360));
      final rail = find.byType(Slider);
      final beforeScroll = tester.widget<Slider>(rail).value;
      final oldOffset = scroll.offset;
      final body = await tester.startGesture(const Offset(195, 480));
      await body.moveBy(const Offset(0, -24));
      await tester.pump(const Duration(milliseconds: 16));
      await body.moveBy(const Offset(0, -72));
      await tester.pump(const Duration(milliseconds: 32));
      expect(scroll.offset, greaterThan(oldOffset));
      expect(columnReader.state.isMenuVisible, isTrue);
      expect(tester.widget<Slider>(rail).value, greaterThan(beforeScroll));
      await body.up();
      await tester.pumpAndSettle();

      final beforeScrub = scroll.offset;
      final sliderBounds = tester.getRect(rail);
      final scrub = await tester.startGesture(sliderBounds.center);
      await scrub.moveBy(const Offset(70, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(scroll.offset, greaterThan(beforeScrub));
      expect(columnReader.state.isMenuVisible, isTrue);
      expect(columnReader.state.isSliderRolling, isTrue);
      final draggedForward = scroll.offset;
      await scrub.moveBy(const Offset(-40, -20));
      await tester.pump(const Duration(milliseconds: 16));
      expect(scroll.offset, lessThan(draggedForward));
      await scrub.cancel();
      await tester.pump();
      expect(columnReader.state.isSliderRolling, isFalse);
      final afterCancel = scroll.offset;
      await tester.pump(const Duration(milliseconds: 725));
      expect(scroll.offset, closeTo(afterCancel, 1));
      expect(columnReader.state.isMenuVisible, isTrue);

      await tester.tapAt(
        sliderBounds.centerLeft + Offset(sliderBounds.width * .33, 0),
      );
      await tester.pump();
      expect(columnReader.state.isSliderRolling, isFalse);
      final handoffOffset = scroll.offset;
      final handoff = await tester.startGesture(const Offset(195, 485));
      await handoff.moveBy(const Offset(0, -28));
      await tester.pump(const Duration(milliseconds: 16));
      await handoff.moveBy(const Offset(0, -50));
      await tester.pump(const Duration(milliseconds: 16));
      expect(scroll.offset, greaterThan(handoffOffset));
      expect(columnReader.state.isMenuVisible, isTrue);
      await handoff.cancel();
      await tester.pumpAndSettle();

      final interrupted = await tester.startGesture(sliderBounds.center);
      await interrupted.moveBy(const Offset(58, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(columnReader.state.isSliderRolling, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(columnReader.state.isSliderRolling, isFalse);
      await interrupted.cancel();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();

      for (final dpr in [2, 3]) {
        tester.view.devicePixelRatio = dpr.toDouble();
        tester.view.physicalSize = Size(390.0 * dpr, 844.0 * dpr);
        await waitForFrame(width: 390 * dpr);
      }

      final viewer = tester.widget<InteractiveViewer>(
        find.ancestor(of: image, matching: find.byType(InteractiveViewer)),
      );
      viewer.transformationController!.value = Matrix4.diagonal3Values(
        2.5,
        2.5,
        1,
      );
      await waitForFrame(width: originalWidth);
      viewer.transformationController!.value = Matrix4.identity();
      await waitForFrame(width: 1170);

      tester.view.physicalSize = const Size(844 * 3, 390 * 3);
      await waitForFrame(width: originalWidth); // Wider than the source at 3×.

      // Exercise an actual RTL reader with a leading blank. The last physical
      // page is the second member of its landscape spread.
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      global.updateReadSetting(
        (setting) => setting.copyWith(
          readMode: 2,
          doublePageLeadingBlank: true,
          autoDoublePageInLandscape: true,
        ),
      );
      await tester.pump();
      final pagerFinder = find.byType(PageView);
      final pager = tester.widget<PageView>(pagerFinder).controller!;
      final reader = tester.element(pagerFinder).read<ReaderCubit>();
      expect(tester.widget<PageView>(pagerFinder).reverse, isTrue);
      expect(reader.state.totalSlots, 5);
      pager.jumpToPage(4);
      await tester.pump(const Duration(milliseconds: 100));
      expect(reader.state.currentSlot, 4);

      Future<void> rotate(Size size) async {
        tester.view.physicalSize = size;
        for (var frame = 0; frame < 6; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
      }

      await rotate(const Size(844 * 3, 390 * 3));
      expect(reader.state.totalSlots, 3);
      expect(pager.page, 2);
      expect(global.state.readSetting.doublePageMode, isFalse);

      await rotate(const Size(390 * 3, 844 * 3));
      expect(reader.state.totalSlots, 5);
      expect(pager.page, 4);

      // A per-comic override stays authoritative across orientation changes.
      await preference.updateField(
        global.state.readSetting,
        (setting) => setting.copyWith(doublePageMode: true),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(reader.state.totalSlots, 3);
      await rotate(const Size(844 * 3, 390 * 3));
      expect(reader.state.totalSlots, 3);
      expect(pager.page, 2);
      // A single-page override must be storable even when false already
      // equals the underlying global manual value.
      await preference.clearOverride();
      await tester.pump(const Duration(milliseconds: 100));
      await preference.updateField(
        global.state.readSetting,
        (setting) => setting.copyWith(doublePageMode: false),
        includeKeys: const {'doublePageMode'},
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(reader.state.totalSlots, 5);
      expect(preference.state.override?.keys, contains('doublePageMode'));
      expect(global.state.readSetting.doublePageMode, isFalse);
      expect(release.isCompleted, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      release.complete();
      await pending;
      await tester.pump(const Duration(milliseconds: 300));
    }
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('header fallback, bad image recovery and an ultra-wide scan', (
    tester,
  ) async {
    final paths = (await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('reader_decode');
      addTearDown(() => folder.delete(recursive: true));
      final jpeg = img.encodeJpg(img.Image(width: 120, height: 200));
      final fallback = File('${folder.path}/fallback.jpg');
      // Valid JPEG with its SOF beyond the header probe's 256 KiB limit.
      await fallback.writeAsBytes([
        ...jpeg.take(2),
        for (var i = 0; i < 5; i++) ...[
          0xff, 0xef, 0xea, 0x62, // APP15, 60,000 payload bytes.
          ...List<int>.filled(60000, 0),
        ],
        ...jpeg.skip(2),
      ]);
      expect(await readImageHeaderSize(fallback.path), isNull);

      final bad = File('${folder.path}/bad.png');
      final png = img.encodePng(img.Image(width: 120, height: 180));
      await bad.writeAsBytes(png.take(24).toList());
      expect(await readImageHeaderSize(bad.path), const Size(120, 180));

      final scan = File('${folder.path}/wide.png');
      await scan.writeAsBytes(img.encodePng(img.Image(width: 1200, height: 2)));
      return (fallback: fallback.path, bad: bad.path, scan: scan.path);
    }))!;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    final reader = ReaderCubit();
    final settings = GlobalSettingCubit();
    final preference = ComicReadPreferenceCubit();
    final sizes = ImageSizeCubit.create(
      defaultWidth: 40,
      count: 1,
      sourceTag: 'image-decode-test',
      pageKeys: [],
      chapterOrder: 0,
      persistedCache: {},
      cacheStore: _NoDiskSizeCacheStore(),
    );
    addTearDown(reader.close);
    addTearDown(settings.close);
    addTearDown(preference.close);
    addTearDown(sizes.close);
    final errors = <Object>[];
    var frames = 0;

    Future<void> show(String path) async {
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: reader),
            BlocProvider.value(value: settings),
            BlocProvider.value(value: preference),
            BlocProvider.value(value: sizes),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 40,
                  height: 60,
                  child: ImageDisplay(
                    imagePath: path,
                    isColumn: true,
                    pageSlotIndex: 0,
                    sizeCacheIndex: 0,
                    onDecodeError: errors.add,
                    onFirstFrame: () => frames++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Future<void> waitUntil(bool Function() done) async {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (!done() && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(done(), isTrue);
    }

    await show(paths.bad);
    await waitUntil(() => errors.isNotEmpty);
    expect(errors, hasLength(1));
    expect(frames, 0);

    await show(paths.fallback);
    await waitUntil(() => frames > 0);
    final raster = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(raster.width, 120);
    expect(raster.height, 200);
    expect(sizes.getSize(0).isCached, isTrue);
    expect(sizes.getSize(0).size.width, 40);
    expect(sizes.getSize(0).size.height, closeTo(200 / 3, 0.01));
    expect(errors, hasLength(1));

    await show(paths.scan);
    await waitUntil(() => frames == 2);
    final scan = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(scan.width, 40);
    expect(scan.height, 1);
    expect(errors, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  });
}

class _NoDiskSizeCacheStore extends ImageSizeCacheStore {
  _NoDiskSizeCacheStore() : super(sourceTag: 'image-decode-test', pageKeys: []);

  @override
  Future<void> write({
    required List<String> pageKeys,
    required Map<int, Size> sizeCache,
    required Set<int> resolvedIndices,
    required int count,
  }) async {}
}
