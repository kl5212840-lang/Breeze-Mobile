import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zephyr/page/comic_read/widgets/chrome/reader_tool_glyph.dart';
import 'package:zephyr/widgets/app_interface_style.dart';

void main() {
  for (final style in ['system', 'breeze']) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'chapter glyph has readable strokes in $style / ${brightness.name}',
        (tester) async {
          final interface = ValueNotifier(style);
          addTearDown(interface.dispose);
          const chapter = ValueKey('chapter-glyph');
          const settings = ValueKey('settings-glyph');
          await tester.pumpWidget(
            AppInterfaceStyleScope(
              style: interface,
              child: MaterialApp(
                theme: ThemeData(brightness: brightness),
                home: const Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RepaintBoundary(
                        key: chapter,
                        child: ReaderToolGlyph(Icons.view_list_outlined),
                      ),
                      RepaintBoundary(
                        key: settings,
                        child: ReaderToolGlyph(Icons.tune_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          final coverage = await tester.runAsync(
            () async => (
              await _coverage(tester, chapter),
              await _coverage(tester, settings),
            ),
          );
          expect(coverage, isNotNull);
          expect(coverage!.$1, greaterThanOrEqualTo(coverage.$2 * 0.8));
        },
        variant: const TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
        }),
      );
    }
  }
}

Future<double> _coverage(WidgetTester tester, Key key) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  final picture = await boundary.toImage(pixelRatio: 2);
  try {
    final pixels = (await picture.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    var alpha = 0;
    for (var offset = 3; offset < pixels.lengthInBytes; offset += 4) {
      alpha += pixels.getUint8(offset);
    }
    return alpha / 255;
  } finally {
    picture.dispose();
  }
}
