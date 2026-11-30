import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/page/bookshelf/widgets/bookshelf_floating_selection_actions.dart';
import 'package:zephyr/page/bookshelf/widgets/bookshelf_selection_toolbar.dart';
import 'package:zephyr/page/video/video_native_navigation.dart';
import 'package:zephyr/widgets/app_interface_style.dart';
import 'package:zephyr/widgets/native_material_surface.dart';

void main() {
  Future<void> mount(
    WidgetTester tester, {
    required ScrollController controller,
    required ValueNotifier<int> count,
    bool accessible = false,
    bool reduceMotion = false,
    bool busy = false,
    double scale = 1,
    double navigationInset = 0,
    ValueNotifier<String>? style,
    VoidCallback? action,
    VoidCallback? rowTap,
  }) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    final app = NativeNavigationInset(
      bottom: navigationInset,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            accessibleNavigation: accessible,
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: count,
            builder: (context, selectedCount, _) => Column(
              children: [
                BookshelfSelectionToolbar(
                  selectedCount: selectedCount,
                  allSelected: false,
                  onCancel: () {},
                  onToggleAll: () {},
                ),
                Expanded(
                  child: BookshelfFloatingSelectionActions(
                    selecting: true,
                    selectedCount: selectedCount,
                    busy: busy,
                    actions: [
                      BookshelfBatchAction(
                        id: 'move',
                        label: '移动',
                        icon: Icons.folder,
                        symbol: 'folder',
                        onPressed: action ?? () {},
                      ),
                      BookshelfBatchAction(
                        id: 'remove',
                        label: '删除',
                        icon: Icons.delete,
                        symbol: 'trash',
                        onPressed: action ?? () {},
                      ),
                    ],
                    child: ListView.builder(
                      controller: controller,
                      padding: EdgeInsets.only(
                        bottom:
                            navigationInset +
                            BookshelfFloatingSelectionActions
                                .contentBottomPadding,
                      ),
                      itemExtent: 60,
                      itemCount: 40,
                      itemBuilder: (_, index) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: rowTap,
                        child: Text('作品 $index'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      style == null ? app : AppInterfaceStyleScope(style: style, child: app),
    );
    await tester.pumpAndSettle();
  }

  tearDown(() {
    final view =
        TestWidgetsFlutterBinding.instance.platformDispatcher.views.single;
    view.resetPhysicalSize();
    view.resetDevicePixelRatio();
  });

  Finder button(String id) => find.byKey(ValueKey('shelf-selection.$id'));
  bool hidden(WidgetTester tester) => tester
      .widget<IgnorePointer>(
        find
            .ancestor(
              of: button('remove'),
              matching: find.byType(IgnorePointer),
            )
            .first,
      )
      .ignoring;

  testWidgets(
    '320pt large text keeps context and floating targets separate and above viewport bottom',
    (tester) async {
      final controller = ScrollController(), count = ValueNotifier(1);
      addTearDown(controller.dispose);
      addTearDown(count.dispose);
      await mount(tester, controller: controller, count: count, scale: 2);
      for (final id in ['cancel', 'select-all', 'move', 'remove']) {
        expect(tester.getSize(button(id)).height, greaterThanOrEqualTo(44));
        expect(button(id).hitTestable(), findsOneWidget);
      }
      expect(
        find.descendant(
          of: find.byType(BookshelfSelectionToolbar),
          matching: button('remove'),
        ),
        findsNothing,
      );
      expect(
        tester.getBottomRight(button('remove')).dy,
        lessThanOrEqualTo(628),
      );
      expect(
        tester.getTopLeft(button('remove')).dy,
        greaterThan(tester.getBottomLeft(button('cancel')).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('batch actions share one surface and retain separate targets', (
    tester,
  ) async {
    final controller = ScrollController(), count = ValueNotifier(1);
    addTearDown(controller.dispose);
    addTearDown(count.dispose);
    await mount(tester, controller: controller, count: count);
    final surface = find.descendant(
      of: find.byKey(const ValueKey('shelf-selection.floating-actions')),
      matching: find.byWidgetPredicate(
        (widget) => widget is NativeMaterialSurface && widget.floating,
      ),
    );
    expect(surface, findsOneWidget);
    for (final id in ['move', 'remove']) {
      expect(
        find.descendant(of: surface, matching: button(id)),
        findsOneWidget,
      );
      expect(button(id).hitTestable(), findsOneWidget);
    }
    expect(
      tester.getTopLeft(button('remove')).dx,
      closeTo(tester.getTopRight(button('move')).dx, .01),
    );
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'iOS System has one native glass plate above navigation and leaves the last row reachable',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final channels = <MethodChannel>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final args = call.arguments as Map;
          final channel = MethodChannel('${args['viewType']}.${args['id']}');
          channels.add(channel);
          messenger.setMockMethodCallHandler(channel, (_) async => null);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
        for (final channel in channels) {
          messenger.setMockMethodCallHandler(channel, null);
        }
      });
      final controller = ScrollController(), count = ValueNotifier(1);
      final style = ValueNotifier('system');
      addTearDown(controller.dispose);
      addTearDown(count.dispose);
      addTearDown(style.dispose);
      const navigation = 76.0;
      await mount(
        tester,
        controller: controller,
        count: count,
        navigationInset: navigation,
        style: style,
      );
      final host = find.byKey(
        const ValueKey('shelf-selection.floating-actions'),
      );
      final plate = find.descendant(
        of: host,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is UiKitView && widget.viewType == 'breeze.search.surface',
        ),
      );
      expect(plate, findsOneWidget);
      final params = tester.widget<UiKitView>(plate).creationParams as Map;
      expect(params['panelRadius'], 26);
      expect(params['readableContent'], isFalse);
      expect(tester.getRect(plate), tester.getRect(host));
      expect(tester.getBottomLeft(plate).dy, 640 - navigation - 12);
      for (final id in ['move', 'remove']) {
        final native = find.descendant(
          of: button(id),
          matching: find.byType(UiKitView),
        );
        final config = tester.widget<UiKitView>(native).creationParams as Map;
        expect(config['bare'], isTrue);
        expect(tester.getSize(native).shortestSide, greaterThanOrEqualTo(44));
        expect(native.hitTestable(), findsOneWidget);
      }
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.text('作品 39')).dy,
        lessThan(tester.getTopLeft(plate).dy),
      );
      style.value = 'breeze';
      await tester.pumpAndSettle();
      expect(plate, findsNothing);
      expect(tester.getBottomLeft(host).dy, 640 - navigation - 12);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'only user downward drag hides; upward drag reveals and cancel stays available',
    (tester) async {
      final controller = ScrollController(), count = ValueNotifier(1);
      addTearDown(controller.dispose);
      addTearDown(count.dispose);
      await mount(tester, controller: controller, count: count);
      controller.jumpTo(120);
      await tester.pumpAndSettle();
      expect(hidden(tester), isFalse);
      await tester.drag(find.byType(ListView), const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(hidden(tester), isTrue);
      expect(button('cancel').hitTestable(), findsOneWidget);
      expect(button('remove').hitTestable(), findsNothing);
      final exclusion = tester.widget<ExcludeSemantics>(
        find
            .ancestor(
              of: button('remove'),
              matching: find.byType(ExcludeSemantics),
            )
            .first,
      );
      expect(exclusion.excluding, isTrue);
      await tester.drag(find.byType(ListView), const Offset(0, 100));
      await tester.pumpAndSettle();
      expect(hidden(tester), isFalse);
    },
  );

  testWidgets(
    'selection count changes reveal without automatic scrolling hiding again',
    (tester) async {
      final controller = ScrollController(), count = ValueNotifier(1);
      addTearDown(controller.dispose);
      addTearDown(count.dispose);
      await mount(tester, controller: controller, count: count);
      await tester.drag(find.byType(ListView), const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(hidden(tester), isTrue);
      count.value = 2;
      await tester.pumpAndSettle();
      expect(hidden(tester), isFalse);
      final scrolling = controller.animateTo(
        600,
        duration: const Duration(milliseconds: 160),
        curve: Curves.linear,
      );
      await tester.pumpAndSettle();
      await scrolling;
      expect(hidden(tester), isFalse);
    },
  );

  testWidgets(
    'screen reader keeps actions visible and reduced motion has no transition duration',
    (tester) async {
      final controller = ScrollController(), count = ValueNotifier(1);
      addTearDown(controller.dispose);
      addTearDown(count.dispose);
      await mount(
        tester,
        controller: controller,
        count: count,
        accessible: true,
        reduceMotion: true,
      );
      await tester.drag(find.byType(ListView), const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(hidden(tester), isFalse);
      final opacity = tester.widget<AnimatedOpacity>(
        find
            .ancestor(
              of: button('remove'),
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      );
      final slide = tester.widget<AnimatedSlide>(
        find
            .ancestor(
              of: button('remove'),
              matching: find.byType(AnimatedSlide),
            )
            .first,
      );
      expect(opacity.duration, Duration.zero);
      expect(slide.duration, Duration.zero);
    },
  );

  testWidgets('busy actions and list taps cannot mutate or click through', (
    tester,
  ) async {
    final controller = ScrollController(), count = ValueNotifier(1);
    addTearDown(controller.dispose);
    addTearDown(count.dispose);
    var writes = 0, rowTaps = 0;
    await mount(
      tester,
      controller: controller,
      count: count,
      busy: true,
      action: () => writes++,
      rowTap: () => rowTaps++,
    );
    await tester.tap(button('remove'));
    await tester.tapAt(
      tester.getTopLeft(find.byType(ListView)) + const Offset(20, 20),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(writes, 0);
    expect(rowTaps, 0);
    expect(hidden(tester), isFalse);
  });
}
