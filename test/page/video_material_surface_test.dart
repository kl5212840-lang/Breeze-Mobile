import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/config/global/navigation_appearance.dart';
import 'package:zephyr/page/video/native_video_controls.dart';
import 'package:zephyr/page/video/video_interaction.dart';
import 'package:zephyr/page/video/video_selection_panel.dart';
import 'package:zephyr/widgets/android_glass_plate.dart';
import 'package:zephyr/widgets/app_interface_style.dart';
import 'package:zephyr/widgets/native_material_surface.dart';

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform_views,
          (_) async => null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, null);
  });

  testWidgets('system surface never constructs UIKit on Android', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: NativeMaterialSurface(child: SizedBox(width: 200, height: 120)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(UiKitView), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'Android system style covers shared panels with one opt-in backdrop',
    (tester) async {
      final style = ValueNotifier('system');
      addTearDown(style.dispose);
      Widget view({required bool highContrast}) => MaterialApp(
        home: AppInterfaceStyleScope(
          style: style,
          child: MediaQuery(
            data: MediaQueryData(highContrast: highContrast),
            child: const Scaffold(
              body: Column(
                children: [
                  NativeMaterialSurface(
                    androidBackdrop: true,
                    child: SizedBox(width: 200, height: 120),
                  ),
                  NativeMaterialSurface(
                    child: SizedBox(width: 200, height: 120),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(view(highContrast: false));
      expect(find.byType(AndroidGlassPlate), findsNWidgets(2));
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.byType(UiKitView), findsNothing);
      style.value = 'breeze';
      await tester.pump();
      expect(find.byType(AndroidGlassPlate), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
      style.value = 'system';
      await tester.pumpWidget(view(highContrast: true));
      expect(find.byType(AndroidGlassPlate), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test('Android glass tint keeps clear and tinted endpoints readable', () {
    double opacity(int transparency, Brightness brightness) =>
        AndroidGlassPlate.tintOpacity(
          AndroidGlassRole.navigation,
          transparency,
          brightness: brightness,
        );
    expect(opacity(-1, Brightness.light), closeTo(.76, .001));
    expect(opacity(30, Brightness.light), inExclusiveRange(.22, .76));
    expect(opacity(99, Brightness.light), closeTo(.22, .001));
    expect(opacity(-1, Brightness.dark), closeTo(.80, .001));
    expect(opacity(30, Brightness.dark), inExclusiveRange(.34, .80));
    expect(opacity(99, Brightness.dark), closeTo(.34, .001));
    for (final role in AndroidGlassRole.values) {
      for (final brightness in Brightness.values) {
        final clear = AndroidGlassPlate.tintOpacity(
          role,
          50,
          brightness: brightness,
        );
        final tinted = AndroidGlassPlate.tintOpacity(
          role,
          2,
          brightness: brightness,
        );
        expect(tinted, greaterThan(clear), reason: '$role / $brightness');
      }
    }
  });

  testWidgets(
    'Android navigation glass softens its frost toward the clear endpoint',
    (tester) async {
      Future<double> frostOpacity(
        Brightness brightness,
        int transparency,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: SizedBox(
                width: 200,
                height: 58,
                child: AndroidGlassPlate(
                  role: AndroidGlassRole.navigation,
                  corners: BorderRadius.circular(29),
                  transparency: transparency,
                ),
              ),
            ),
          ),
        );
        return tester
            .widget<glass.AdaptiveGlass>(find.byType(glass.AdaptiveGlass))
            .settings
            .frostOpacity;
      }

      for (final brightness in Brightness.values) {
        final clear = await frostOpacity(brightness, maxNavigationTransparency);
        final middle = await frostOpacity(brightness, 26);
        final tinted = await frostOpacity(
          brightness,
          minNavigationTransparency,
        );
        expect(clear, lessThan(.4));
        expect(middle, inExclusiveRange(clear, tinted));
        expect(tinted, closeTo(.56, .001));
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test('refraction increases with the slider and stays inside the bevel', () {
    for (final navigation in [true, false]) {
      double reach(int value) {
        final optics = AndroidGlassPlate.refractionFor(
          value,
          navigation: navigation,
        );
        return (optics.refractiveIndex - 1) * optics.thickness * 8 / 3;
      }

      expect(reach(0), 0);
      expect(reach(100), closeTo(navigation ? 28 : 19, .001));
      for (var value = 1; value <= 100; value++) {
        expect(reach(value), greaterThan(reach(value - 1)));
      }
    }
    final opticalDefault = AndroidGlassPlate.refractionFor(
      defaultGlassRefractionStrength,
      navigation: true,
    );
    expect(opticalDefault.thickness, 34);
    expect(opticalDefault.refractiveIndex, closeTo(1.281, .001));
  });

  testWidgets(
    'Android navigation applies transparency without a backdrop filter',
    (tester) async {
      Future<void> showNavigation({bool highContrast = false}) =>
          tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(highContrast: highContrast),
                child: Scaffold(
                  body: NativeMaterialSurface(
                    systemStyle: true,
                    androidRole: AndroidGlassRole.navigation,
                    child: const SizedBox(width: 200, height: 64),
                  ),
                ),
              ),
            ),
          );
      await showNavigation();
      final plate = tester.widget<AndroidGlassPlate>(
        find.byType(AndroidGlassPlate),
      );
      expect(plate.role, AndroidGlassRole.navigation);
      expect(plate.transparency, isNull);
      glass.LiquidGlassSettings material() => tester
          .widget<glass.AdaptiveGlass>(find.byType(glass.AdaptiveGlass))
          .settings;
      expect(material().bodyMode, glass.GlassBodyMode.clear);
      expect(material().glassColor.a, closeTo(.22, .001));
      expect(material().rimShade, 0);
      expect(material().blur, greaterThan(0));
      expect(find.byType(BackdropFilter), findsNothing);
      await showNavigation(highContrast: true);
      expect(find.byType(AndroidGlassPlate), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final style in ['system', 'breeze']) {
    testWidgets(
      'unspecified surface follows ambient $style without a player override',
      (tester) async {
        final appearance = ValueNotifier(style);
        addTearDown(appearance.dispose);
        await tester.pumpWidget(
          AppInterfaceStyleScope(
            style: appearance,
            child: const MaterialApp(
              home: Scaffold(
                body: NativeMaterialSurface(
                  child: SizedBox(width: 200, height: 120),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<NativeMaterialSurface>(find.byType(NativeMaterialSurface))
              .systemStyle,
          isNull,
        );
        expect(
          find.byType(UiKitView),
          style == 'system' ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final style in ['system', 'breeze']) {
    for (final playerSystem in [true, false]) {
      for (final sheet in [true, false]) {
        testWidgets('video material $style player=$playerSystem task=$sheet', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final appearance = ValueNotifier(style);
          addTearDown(appearance.dispose);
          var underlyingTaps = 0;
          for (final size in [const Size(320, 700), const Size(844, 390)]) {
            for (final scale in [1.0, 1.4, 2.0]) {
              tester.view.physicalSize = size;
              await tester.pumpWidget(
                AppInterfaceStyleScope(
                  style: appearance,
                  child: MaterialApp(
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        padding: const EdgeInsets.only(top: 24, bottom: 20),
                        textScaler: TextScaler.linear(scale),
                      ),
                      child: child!,
                    ),
                    home: VideoControlAppearance(
                      systemControls: playerSystem,
                      child: Scaffold(
                        body: Builder(
                          builder: (context) => GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => underlyingTaps++,
                            child: Center(
                              child: TextButton(
                                child: const Text('Open selection'),
                                onPressed: () {
                                  Widget content(
                                    BuildContext context,
                                  ) => ListView.builder(
                                    shrinkWrap: true,
                                    itemCount: 30,
                                    itemBuilder: (_, index) => ListTile(
                                      title: Text(
                                        'Line $index with a full descriptive label',
                                      ),
                                      selected: index == 0,
                                      trailing: index == 0
                                          ? const Icon(Icons.check)
                                          : null,
                                      onTap: () => Navigator.pop(context),
                                    ),
                                  );
                                  if (sheet) {
                                    showVideoTaskSheet<void>(
                                      context: context,
                                      builder: content,
                                    );
                                  } else {
                                    showVideoSelectionPanel<void>(
                                      context: context,
                                      title: 'Select a playback line',
                                      builder: content,
                                    );
                                  }
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              await tester.tap(find.text('Open selection'));
              await tester.pumpAndSettle();
              final surface = find.byType(NativeMaterialSurface);
              final portrait = size.width <= size.height;
              final radius = portrait ? (sheet ? 24.0 : 20.0) : 14.0;
              final material = tester.widget<NativeMaterialSurface>(surface);
              expect(material.radius, radius);
              expect(material.topOnly, portrait);
              final native = find.descendant(
                of: surface,
                matching: find.byType(UiKitView),
              );
              expect(native, playerSystem ? findsOneWidget : findsNothing);
              if (native.evaluate().isNotEmpty) {
                final view = tester.widget<UiKitView>(native);
                expect((view.creationParams as Map)['panelRadius'], radius);
                expect((view.creationParams as Map)['topOnly'], portrait);
                RenderObject? ancestor = tester.renderObject(native).parent;
                while (ancestor != null) {
                  if (ancestor is RenderClipRRect)
                    expect(ancestor.clipBehavior, Clip.none);
                  if (ancestor is RenderPhysicalShape)
                    expect(ancestor.clipBehavior, Clip.none);
                  ancestor = ancestor.parent;
                }
              }
              final first = find.widgetWithText(
                ListTile,
                'Line 0 with a full descriptive label',
              );
              expect(tester.getSize(first).height, greaterThanOrEqualTo(44));
              expect(tester.widget<ListTile>(first).selected, isTrue);
              await tester.scrollUntilVisible(
                find.text('Line 29 with a full descriptive label'),
                160,
                maxScrolls: 100,
                scrollable: find.byType(Scrollable).last,
              );
              // A newly built, multiline last tile updates lazy scroll metrics
              // in layout; settle that frame before asking for full visibility.
              await tester.pumpAndSettle();
              await tester.ensureVisible(
                find.widgetWithText(
                  ListTile,
                  'Line 29 with a full descriptive label',
                ),
              );
              await tester.pumpAndSettle();
              expect(
                find
                    .text('Line 29 with a full descriptive label')
                    .hitTestable(),
                findsOneWidget,
              );
              expect(tester.takeException(), isNull, reason: '$size / $scale');
              final before = underlyingTaps;
              await tester.tapAt(const Offset(4, 4));
              await tester.pump(const Duration(milliseconds: 20));
              await tester.tapAt(const Offset(4, 4));
              expect(
                underlyingTaps,
                before,
                reason: 'closing touches stay in the modal barrier',
              );
              await tester.pumpAndSettle();
              expect(find.byType(NativeMaterialSurface), findsNothing);
            }
          }
        }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
      }
    }
  }
}
