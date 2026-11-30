import 'dart:convert';
import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:photo_view/photo_view.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:zephyr/config/router/router.gr.dart';
import 'package:zephyr/page/comic_info/widgets/cover.dart';
import 'package:zephyr/service/download/download_asset_store.dart';
import 'package:zephyr/src/rust/frb_generated.dart';
import 'package:zephyr/type/enum.dart';
import 'package:zephyr/widgets/full_screen_image_view.dart';
import 'package:zephyr/widgets/picture_bloc/models/picture_info.dart';

import '../test_helper.dart';

class _CoverAssetApi extends RustLibApi {
  @override
  String crateApiSimpleEncodePath({required String path}) =>
      'asset-${base64Url.encode(utf8.encode(path))}';

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected native call ${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(TestObjectBoxHelper.setUpTestObjectBox);
  tearDownAll(TestObjectBoxHelper.tearDownTestObjectBox);
  setUp(() => RustLib.initMock(api: _CoverAssetApi()));
  tearDown(RustLib.dispose);

  testWidgets('detail cover lands on the contained photo and flies back', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final visibility = VisibilityDetectorController.instance;
    final interval = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    addTearDown(() => visibility.updateInterval = interval);
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in const [
      MethodChannel('dev.fluttercommunity.plus/connectivity'),
      MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => ['wifi']);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    const picture = PictureInfo(
      from: 'fullscreen-fixture',
      path: 'fixture-cover.png',
      cartoonId: 'fixture',
      pictureType: PictureType.cover,
    );
    await tester.runAsync(() async {
      final asset = DownloadAssetStore(
        from: picture.from,
        path: picture.path,
        cartoonId: picture.cartoonId,
        chapterId: '',
        pictureType: picture.pictureType,
      );
      final path = await asset.canonicalDownloadPath();
      await File(path).create(recursive: true);
      final artwork = img.Image(width: 30, height: 60);
      img.fill(artwork, color: img.ColorRgb8(2, 120, 200));
      await File(path).writeAsBytes(img.encodePng(artwork));
    });
    final router = RootStackRouter.build(
      routes: [
        NamedRouteDef(
          name: 'DetailCover',
          path: '/',
          builder: (context, _) => const Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Cover(pictureInfo: picture),
            ),
          ),
        ),
        AutoRoute(page: FullRouteImageRoute.page),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router.config()));
    final cover = find.byType(Cover);
    final artwork = find.descendant(of: cover, matching: find.byType(Image));
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 30 && artwork.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
      await precacheImage(
        tester.widget<Image>(artwork).image,
        tester.element(artwork),
      );
    });
    final sourceRect = tester.getRect(cover);
    Future<void> openViewer() async {
      await tester.runAsync(() async {
        await tester.tap(artwork);
        for (
          var attempt = 0;
          attempt < 30 && router.stack.length == 1;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    await openViewer();
    final flight = find.byKey(const ValueKey('shelf-cover.flight'));
    expect(flight, findsOneWidget);
    await tester.pumpAndSettle();

    final viewer = find.byType(FullScreenImagePage);
    final endpoint = find.descendant(of: viewer, matching: find.byType(Hero));
    final viewport = tester.getRect(viewer);
    expect(tester.getRect(endpoint).center, viewport.center);
    expect(tester.getSize(endpoint).aspectRatio, .5);
    expect(tester.getSize(find.byType(PhotoView)), viewport.size);
    expect(find.byIcon(Icons.download), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(flight, findsOneWidget);
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);
    expect(tester.getRect(cover), sourceRect);

    await openViewer();
    await tester.pumpAndSettle();
    final photo = find.byType(PhotoView);
    final photoWidget = tester.widget<PhotoView>(photo);
    final gestureSurface = find.descendant(
      of: photo,
      matching: find.byType(RawGestureDetector),
    );
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 30 && gestureSurface.evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(gestureSurface, findsOneWidget);
    final photoController = photoWidget.controller!;
    final containedScale = tester.getSize(endpoint).width / 30;
    await tester.tap(photo);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(photo);
    await tester.pumpAndSettle();
    expect(photoController.scale, greaterThan(containedScale));

    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(flight, findsNothing);
    await tester.pumpAndSettle();
    expect(tester.getRect(cover), sourceRect);
    expect(tester.takeException(), isNull);
  });
}
