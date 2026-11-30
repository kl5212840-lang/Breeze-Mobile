import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/network/sync/sync_operation_queue.dart';
import 'package:zephyr/page/setting/global/full_cloud_replace_page.dart';
import 'package:zephyr/widgets/app_interface_style.dart';

import '../test_helper.dart';
import '../network/sync/full_cloud_replace_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(TestObjectBoxHelper.setUpTestObjectBox);
  tearDownAll(TestObjectBoxHelper.tearDownTestObjectBox);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> reveal(WidgetTester tester, String key) async {
    await tester.scrollUntilVisible(find.byKey(ValueKey(key)), 180,
      scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
  }

  Future<void> settleCloudOperation(WidgetTester tester) async {
    // Comic archive validation runs in a real isolate. Let it finish while
    // pumping the progress indicator in the widget test's fake clock.
    await tester.pump();
    final progress = find.byType(CircularProgressIndicator);
    final elapsed = Stopwatch()..start();
    while (progress.evaluate().isNotEmpty &&
        elapsed.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(progress, findsNothing);
    await tester.pumpAndSettle();
  }

  for (final style in ['system', 'breeze']) {
    for (final brightness in Brightness.values) {
      testWidgets('readonly preview, separate cancel and real confirmation on narrow large-text host $style $brightness', (tester) async {
        tester.view.physicalSize = const Size(320, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final preference = ValueNotifier(style);
        addTearDown(preference.dispose);
        final cloud = FullReplaceMemoryServer()
          ..comic({'version': 'v1', 'favorites': []}, legacy: true);
        final service = cloud.service(emptyFullReplaceSnapshot);
        await tester.pumpWidget(AppInterfaceStyleScope(style: preference,
          child: MaterialApp(theme: ThemeData(brightness: brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.8)), child: child!),
            home: FullCloudReplacePage(createService: () => service))));
        await tester.pumpAndSettle();
        expect(cloud.writes, isEmpty);
        expect(syncStorageOperations.automaticSyncPaused, isFalse);
        expect(find.text(t.settings.cloudReplaceTitle), findsOneWidget);
        await reveal(tester, 'cloud-replace.preview');
        expect(find.text(t.settings.cloudReplacePreview), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('cloud-replace.preview')));
        await settleCloudOperation(tester);
        expect(cloud.writes, isEmpty);
        expect(syncStorageOperations.automaticSyncPaused, isTrue);
        expect(cloud.ensureCalls, 0);
        await reveal(tester, 'cloud-replace.confirm');
        expect(find.text(t.settings.cloudReplaceReview), findsOneWidget);
        expect(tester.getSize(find.byKey(const ValueKey('cloud-replace.confirm'))).height, greaterThanOrEqualTo(44));
        await tester.tap(find.byKey(const ValueKey('cloud-replace.confirm')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(t.settings.cloudReplaceConfirmTitle), findsOneWidget);
        expect(find.text(t.settings.cloudReplaceConfirm), findsOneWidget);
        expect(cloud.writes, isEmpty);
        await tester.tap(find.text(t.common.cancel));
        await tester.pumpAndSettle();
        expect(cloud.writes, isEmpty);
        expect(syncStorageOperations.automaticSyncPaused, isTrue);
        expect(find.byKey(const ValueKey('cloud-replace.confirm')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('cloud-replace.confirm')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('cloud-replace.final-confirm')));
        await settleCloudOperation(tester);
        expect(find.byKey(const ValueKey('cloud-replace.success')), findsOneWidget);
        expect(cloud.writes, isNotEmpty);
        expect(syncStorageOperations.automaticSyncPaused, isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a cloud change explains why no file was replaced and releases automatic sync', (tester) async {
    final cloud = FullReplaceMemoryServer()
      ..comic({'version': 'v1', 'favorites': []});
    await tester.pumpWidget(MaterialApp(home: FullCloudReplacePage(
      createService: () => cloud.service(emptyFullReplaceSnapshot))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-replace.preview')));
    await settleCloudOperation(tester);
    expect(syncStorageOperations.automaticSyncPaused, isTrue);
    cloud.comic({'version': 'v1', 'favorites': []}, stamp: 2);
    await reveal(tester, 'cloud-replace.confirm');
    await tester.tap(find.byKey(const ValueKey('cloud-replace.confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-replace.final-confirm')));
    await settleCloudOperation(tester);
    expect(find.text(t.settings.cloudReplaceRemoteChanged), findsOneWidget);
    expect(cloud.writes, isEmpty);
    expect(syncStorageOperations.automaticSyncPaused, isFalse);

    await tester.tap(find.byKey(const ValueKey('cloud-replace.preview')));
    await settleCloudOperation(tester);
    expect(syncStorageOperations.automaticSyncPaused, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(syncStorageOperations.automaticSyncPaused, isFalse);
  });

  testWidgets('partial failure remains visible, never reports success, and retry rereads actual remote', (tester) async {
    final cloud = FullReplaceMemoryServer()..truncateFailedPut = true;
    cloud.failPut = (p) => p.contains('/comic_');
    await tester.pumpWidget(MaterialApp(home: FullCloudReplacePage(
      createService: () => cloud.service(emptyFullReplaceSnapshot))));
    await tester.pumpAndSettle();
    await reveal(tester, 'cloud-replace.preview');
    await tester.tap(find.byKey(const ValueKey('cloud-replace.preview')));
    await settleCloudOperation(tester);
    await reveal(tester, 'cloud-replace.confirm');
    await tester.tap(find.byKey(const ValueKey('cloud-replace.confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-replace.final-confirm')));
    await settleCloudOperation(tester);
    expect(find.text(t.settings.cloudReplacePartial), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-replace.success')), findsNothing);
    expect(syncStorageOperations.automaticSyncPaused, isFalse);
    cloud.failPut = null;
    await reveal(tester, 'cloud-replace.preview');
    await tester.tap(find.byKey(const ValueKey('cloud-replace.preview')));
    await settleCloudOperation(tester);
    await reveal(tester, 'cloud-replace.confirm');
    await tester.tap(find.byKey(const ValueKey('cloud-replace.confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-replace.final-confirm')));
    await settleCloudOperation(tester);
    expect(find.byKey(const ValueKey('cloud-replace.success')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
