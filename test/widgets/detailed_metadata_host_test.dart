import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:persistent_bottom_nav_bar/persistent_bottom_nav_bar.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/navigation_bar.dart' show MainNativeTabHost;
import 'package:zephyr/page/video/video_native_navigation.dart';
import 'package:zephyr/widgets/app_interface_style.dart';
import 'package:zephyr/widgets/detailed_metadata.dart';

void main() {
  testWidgets('metadata keeps existing fields visible while loading lazily', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final response = Completer<List<DetailedMetadataField>>();
    const existing = [(label: 'Source', value: 'Original source')];
    final requests = <List<DetailedMetadataField>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailedMetadata(
            title: 'Panel title',
            fields: existing,
            child: const Text('List title'),
            loadDetails: (fields) {
              requests.add(fields);
              return response.future;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    await tester.tap(find.byTooltip(t.download.workDetails));
    await tester.pumpAndSettle();
    expect(requests, [existing]);
    expect(find.text('Panel title'), findsOneWidget);
    expect(find.text('Original source'), findsOneWidget);
    expect(find.text(t.common.loading), findsOneWidget);
    final surface = find.byKey(const ValueKey('video-task.surface'));
    final before = tester.getRect(surface);
    expect(before.height, lessThan(300));
    response.complete([
      ...existing,
      (label: 'Category', value: 'New category'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text(t.common.loading), findsNothing);
    expect(find.text('Original source'), findsOneWidget);
    expect(find.text('New category'), findsOneWidget);
    expect(requests, hasLength(1));
    final after = tester.getRect(surface);
    expect(after.height, lessThan(300));
    expect(after.bottom, before.bottom);
    expect(
      tester.getTopLeft(find.text('Original source')).dy,
      lessThan(tester.getTopLeft(find.text('New category')).dy),
    );
  });

  testWidgets('local and remote additions stay below known content', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 1100);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const known = (label: 'Source', value: 'Known source');
    const cached = (label: 'Category', value: 'Cached category');
    const localOnly = (label: 'Year', value: 'Cached year');
    const remote = (label: 'Rating', value: 'Remote rating');
    final response = Completer<List<DetailedMetadataField>>();
    final calls = <String>[];
    SchedulerPhase? prefillPhase;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailedMetadata(
            title: 'Known title',
            fields: const [known],
            child: const Text('List title'),
            additional: (_) => const Text('Known statistics'),
            prefillDetails: (existing) {
              calls.add('local');
              prefillPhase = SchedulerBinding.instance.schedulerPhase;
              expect(existing, [known]);
              return [...existing, cached, localOnly, cached];
            },
            loadDetails: (existing) {
              calls.add('remote');
              expect(existing, [known, cached, localOnly]);
              return response.future;
            },
          ),
        ),
      ),
    );
    expect(calls, isEmpty);
    await tester.tap(find.byTooltip(t.download.workDetails));
    await tester.pumpAndSettle();
    expect(calls, ['local', 'remote']);
    expect(prefillPhase, SchedulerPhase.postFrameCallbacks);
    expect(response.isCompleted, isFalse);
    final statistics = find.text('Known statistics');
    final baseValue = find.text(known.value);
    final title = find.text('Known title');
    final cachedValue = find.text(cached.value);
    final section = find.text(t.comicWorkMetadata.supplementary);
    expect(cachedValue, findsOneWidget);
    final surface = find.byKey(const ValueKey('video-task.surface'));
    Rect inSheet(Finder field) =>
        tester.getRect(field).shift(-tester.getTopLeft(surface));
    final before = tester.getRect(surface);
    final titleRect = inSheet(title);
    final baseValueRect = inSheet(baseValue);
    final fixedStatistics = inSheet(statistics);
    final statisticsRect = tester.getRect(statistics);
    expect(tester.getTopLeft(section).dy, greaterThan(statisticsRect.bottom));
    expect(
      tester.getTopLeft(cachedValue).dy,
      greaterThan(statisticsRect.bottom),
    );

    response.complete([
      remote,
      cached,
      remote,
      (label: known.label, value: ' ${known.value} '),
    ]);
    await tester.pumpAndSettle();
    expect(tester.getRect(surface).height, greaterThan(before.height));
    expect(tester.getRect(surface).bottom, before.bottom);
    expect(inSheet(title), titleRect);
    expect(inSheet(baseValue), baseValueRect);
    expect(inSheet(statistics), fixedStatistics);
    expect(section, findsOneWidget);
    expect(cachedValue, findsOneWidget);
    expect(find.text(remote.value), findsOneWidget);
    expect(find.text(localOnly.value), findsOneWidget);
    expect(find.text(' ${known.value} '), findsNothing);
    expect(
      tester.getBottomLeft(find.text(remote.value)).dy,
      lessThan(tester.getTopLeft(cachedValue).dy),
    );
    expect(
      tester.getBottomLeft(cachedValue).dy,
      lessThan(tester.getTopLeft(find.text(localOnly.value)).dy),
    );
  });

  testWidgets('metadata retries failures and discards a closing result', (
    tester,
  ) async {
    final requests = <Completer<List<DetailedMetadataField>>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailedMetadata(
            title: 'Panel title',
            fields: const [],
            child: const Text('List title'),
            prefillDetails: (_) => const [(label: 'Category', value: 'Local')],
            loadDetails: (_) {
              final response = Completer<List<DetailedMetadataField>>();
              requests.add(response);
              return response.future;
            },
          ),
        ),
      ),
    );
    final info = find.byTooltip(t.download.workDetails);
    expect(requests, isEmpty);
    await tester.tap(info);
    await tester.pumpAndSettle();
    requests.single.completeError(StateError('Fixture failure'));
    await tester.pumpAndSettle();
    expect(find.text('Panel title'), findsOneWidget);
    expect(find.text(t.common.loadingFailed), findsOneWidget);
    expect(find.text('Local'), findsOneWidget);
    await tester.tap(find.text(t.common.retry));
    await tester.pumpAndSettle();
    expect(requests, hasLength(2));
    expect(find.text(t.common.loading), findsOneWidget);
    requests.last.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text(t.common.retry), findsNothing);
    expect(find.text('Panel title'), findsOneWidget);
    expect(find.text('Local'), findsOneWidget);

    await tester.tap(find.byTooltip(t.common.close));
    await tester.pumpAndSettle();
    await tester.tap(info);
    await tester.pumpAndSettle();
    expect(requests, hasLength(3));
    await tester.tap(find.byTooltip(t.common.close));
    await tester.pump();
    requests[2].complete([(label: '', value: 'Closed result')]);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('Closed result'), findsNothing);
    await tester.pumpAndSettle();
    expect(info.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long synopsis expands within the safe capped scroll area', (
    tester,
  ) async {
    const view = Size(320, 600);
    const padding = FakeViewPadding(top: 32, bottom: 34);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = view;
    tester.view.padding = padding;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    final long = List.filled(40, 'A long line of synopsis text.').join('\n');
    const short = 'Short synopsis';
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.7)),
          child: child!,
        ),
        home: Scaffold(
          body: DetailedMetadata(
            title: 'Panel title',
            fields: [
              (label: t.comicInfo.description, value: short),
              (label: t.comicInfo.description, value: long),
              (
                label: 'Details',
                value: List.filled(30, 'Field data').join(' '),
              ),
            ],
            child: const Text('List title'),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip(t.download.workDetails));
    await tester.pumpAndSettle();
    final open = find.text(t.videoPlayback.expandDescription);
    final close = find.byTooltip(t.common.close);
    final surface = find.byKey(const ValueKey('video-task.surface'));
    final maxHeight = (view.height - padding.top - padding.bottom) * .42;
    final scrollable = find.descendant(
      of: surface,
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text(short),
      40,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(scrollable).overlaps(tester.getRect(find.text(short))),
      isTrue,
    );
    await tester.scrollUntilVisible(open, 48, scrollable: scrollable);
    expect(open, findsOneWidget);
    expect(tester.widget<Text>(find.text(long)).maxLines, 3);
    final header = tester.getRect(close);
    expect(header.size.height, greaterThanOrEqualTo(44));
    expect(tester.getSize(surface).height, closeTo(maxHeight, 1));
    await tester.ensureVisible(open);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(long)).maxLines, isNull);
    expect(tester.getRect(close), header);
    expect(tester.getSize(surface).height, lessThanOrEqualTo(maxHeight + 1));
    final collapse = find.text(t.videoPlayback.collapseDescription);
    expect(collapse.hitTestable(), findsOneWidget);
    expect(tester.getRect(close), header);
    await tester.tap(collapse);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(long)).maxLines, 3);
    expect(tester.takeException(), isNull);
  });

  for (final system in [true, false]) {
    testWidgets('metadata sheet covers sibling navigation (system=$system)', (
      tester,
    ) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = system
          ? const Size(390, 740)
          : const Size(740, 390);
      tester.view.padding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      final root = GlobalKey<NavigatorState>();
      final tabs = PersistentTabController();
      final style = ValueNotifier(system ? 'system' : 'breeze');
      addTearDown(tabs.dispose);
      addTearDown(style.dispose);
      late NavigatorState inner;
      final source = Builder(
        builder: (context) {
          inner = Navigator.of(context);
          return Scaffold(
            body: Center(
              child: DetailedMetadata(
                title: 'Work title',
                fields: [
                  for (var index = 0; index < 30; index++)
                    (label: 'Field $index', value: 'Value $index'),
                ],
                child: const Text('Work summary'),
              ),
            ),
          );
        },
      );
      const barKey = ValueKey('sibling-tab-bar');
      final navigation = Listener(
        key: barKey,
        behavior: HitTestBehavior.opaque,
        child: VideoNativeNavigation(
          items: const [
            BottomNavigationBarItem(icon: Icon(Icons.book), label: 'Library'),
            BottomNavigationBarItem(icon: Icon(Icons.search), label: 'Search'),
          ],
          symbols: const ['book', 'magnifyingglass'],
          currentIndex: 0,
          onTap: tabs.jumpToTab,
        ),
      );
      await tester.pumpWidget(
        AppInterfaceStyleScope(
          style: style,
          child: MaterialApp(
            navigatorKey: root,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.7)),
              child: child!,
            ),
            home: system
                ? MainNativeTabHost(
                    controller: tabs,
                    navBarHeight: 84,
                    screens: [source, const SizedBox.shrink()],
                    navigation: navigation,
                  )
                : Scaffold(
                    body: Navigator(
                      onGenerateRoute: (_) =>
                          MaterialPageRoute<void>(builder: (_) => source),
                    ),
                    bottomNavigationBar: navigation,
                  ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final workDetails = find.byTooltip(t.download.workDetails);
      final bar = find.byKey(barKey);
      final originalBar = tester.element(bar);
      expect(bar.hitTestable(), findsOneWidget);
      await tester.tap(workDetails);
      await tester.pumpAndSettle();
      expect(root.currentState!.canPop(), isTrue);
      expect(inner.canPop(), isFalse);
      expect(bar.hitTestable(), findsNothing);
      final content = find.byKey(const ValueKey('video-task.content'));
      final list = find.descendant(
        of: content,
        matching: find.byType(Scrollable),
      );
      final end = find.text('Value 29');
      await tester.scrollUntilVisible(end, 275, scrollable: list);
      await tester.pumpAndSettle();
      expect(end.hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(end).dy,
        lessThan(tester.view.physicalSize.height - 34),
      );
      await tester.tap(find.byTooltip(t.common.close));
      await tester.pump();
      expect(bar.hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(root.currentState!.canPop(), isFalse);
      expect(content, findsNothing);
      expect(bar.hitTestable(), findsOneWidget);
      expect(tester.element(bar), same(originalBar));
      expect(workDetails.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
}
