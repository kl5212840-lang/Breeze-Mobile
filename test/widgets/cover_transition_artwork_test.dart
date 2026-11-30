import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zephyr/widgets/shelf_cover_transition.dart';

const _sourceColor = Color(0xff142cda);
const _detailColor = Color(0xff32cf39);
const _frame = ValueKey('cover-frame');
const _open = ValueKey('open-cover');
const _landing = ValueKey('cover-landing');
const _flight = ValueKey('shelf-cover.flight');
const _routePaint = ValueKey('shelf-cover.route-paint');
const _duration = Duration(milliseconds: 320);

class _Poster extends ImageProvider<_Poster> {
  final frame = Completer<ImageInfo>();

  @override
  Future<_Poster> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Poster key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(frame.future);

  void decode(Color color, {bool wide = false}) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final width = wide ? 120 : 45;
    canvas.drawColor(color, BlendMode.src);
    if (wide) {
      // These edges are outside the centered .75 crop, even for the shuttle.
      final paint = Paint()..color = Colors.red;
      canvas.drawRect(const Rect.fromLTWH(0, 0, 30, 60), paint);
      canvas.drawRect(const Rect.fromLTWH(90, 0, 30, 60), paint);
    }
    final picture = recorder.endRecording();
    frame.complete(ImageInfo(image: picture.toImageSync(width, 60)));
    picture.dispose();
  }
}

Future<Color> _pixel(WidgetTester tester, Offset point) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  final offset = boundary.globalToLocal(point);
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final index = (offset.dy.floor() * image.width + offset.dx.floor()) * 4;
    image.dispose();
    return Color.fromARGB(
      data!.getUint8(index + 3),
      data.getUint8(index),
      data.getUint8(index + 1),
      data.getUint8(index + 2),
    );
  }))!;
}

ShelfCoverTransition _transition(
  ShelfCoverAnchor anchor,
  ImageProvider image,
) => ShelfCoverTransition(
  anchor: anchor,
  image: image,
  size: const Size(90, 120),
  fit: BoxFit.cover,
  softBackground: false,
  filterQuality: FilterQuality.low,
  shelfRadius: 0,
  privacyEnabled: false,
  replacementFit: BoxFit.cover,
);

PageRoute<void> _route(WidgetBuilder builder) => PageRouteBuilder<void>(
  pageBuilder: (context, _, _) => builder(context),
  transitionDuration: _duration,
  reverseTransitionDuration: _duration,
);

void main() {
  for (final decodeBeforeLanding in [true, false]) {
    testWidgets(
      decodeBeforeLanding
          ? 'decoded original fades in during travel and lands with the same crop'
          : 'late original fades in inside the stationary landing frame',
      (tester) async {
        final anchor = ShelfCoverAnchor();
        final source = _Poster()..decode(_sourceColor);
        final detail = _Poster();
        final transition = _transition(anchor, source);
        await tester.pumpWidget(
          RepaintBoundary(
            key: _frame,
            child: MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomRight,
                  child: Builder(
                    builder: (context) => GestureDetector(
                      key: _open,
                      onTap: () => Navigator.of(context).push(
                        _route(
                          (_) => Scaffold(
                            body: CoverTransitionHost(
                              transition: transition,
                              child: Builder(
                                builder: (context) {
                                  transition.decodeDetail(
                                    detail,
                                    ImageConfiguration.empty,
                                    onError: (error) => fail('$error'),
                                  );
                                  return Align(
                                    alignment: Alignment.topLeft,
                                    child: SizedBox(
                                      key: _landing,
                                      width: 132,
                                      height: 176,
                                      child: transition.destination(context, 0),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                      child: SizedBox(
                        key: anchor.coverKey,
                        width: 90,
                        height: 120,
                        child: anchor.buildHero(
                          enabled: true,
                          child: Image(image: source, fit: BoxFit.cover),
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

        final sourceSlot = tester.getRect(find.byKey(anchor.coverKey));
        await tester.tap(find.byKey(_open));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 75));
        final flight = find.byKey(_flight);
        final landing = find.byKey(_landing);
        expect(flight, findsOneWidget);
        expect(await _pixel(tester, tester.getCenter(flight)), _sourceColor);
        final slot = tester.getRect(landing);
        double progress(Rect rect) =>
            (rect.center.dx - sourceSlot.center.dx) /
            (slot.center.dx - sourceSlot.center.dx);

        if (!decodeBeforeLanding) {
          await tester.pumpAndSettle();
          expect(flight, findsNothing);
          expect(await _pixel(tester, slot.center), _sourceColor);
        }
        detail.decode(_detailColor, wide: true);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 75));
        final mixed = await _pixel(
          tester,
          decodeBeforeLanding ? tester.getCenter(flight) : slot.center,
        );
        expect(mixed, isNot(_sourceColor));
        expect(mixed, isNot(_detailColor));
        expect(mixed.g, greaterThan(_sourceColor.g));
        expect(mixed.g, lessThan(_detailColor.g));

        if (decodeBeforeLanding) {
          final midflight = tester.getRect(flight);
          expect(progress(midflight), inExclusiveRange(.44, .67));
          expect(
            midflight.center.dy,
            closeTo(
              Offset.lerp(
                sourceSlot.center,
                slot.center,
                progress(midflight),
              )!.dy,
              .5,
            ),
          );
          await tester.pump(const Duration(milliseconds: 149));
          expect(flight, findsOneWidget);
          final moving = tester.getRect(flight);
          expect(progress(moving), greaterThan(.97));
          expect(
            await _pixel(
              tester,
              moving.centerLeft + Offset(moving.width / 4, 0),
            ),
            _detailColor,
          );
        }
        await tester.pumpAndSettle();
        expect(flight, findsNothing);
        expect(tester.getRect(landing), slot);
        expect(await _pixel(tester, slot.center), _detailColor);
        expect(
          await _pixel(tester, slot.centerLeft + Offset(slot.width / 4, 0)),
          _detailColor,
        );
        expect(transition.isDetailArtworkSettled, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a second destination owns both directions of its cover flight', (
    tester,
  ) async {
    final source = _Poster()..decode(_sourceColor);
    final anchor = ShelfCoverAnchor();
    final first = _transition(anchor, source);
    final onward = ShelfCoverAnchor(previous: anchor);
    final second = _transition(onward, source);
    const firstBody = ValueKey('first-destination');
    const secondBody = ValueKey('second-destination');
    const onwardTap = ValueKey('onward');
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: Scaffold(
          body: Builder(
            builder: (context) => GestureDetector(
              key: _open,
              onTap: () => Navigator.of(context).push(
                _route(
                  (_) => Scaffold(
                    body: CoverTransitionHost(
                      key: firstBody,
                      transition: first,
                      child: Builder(
                        builder: (context) => Align(
                          alignment: Alignment.center,
                          child: SizedBox(
                            width: 90,
                            height: 120,
                            child: first.destination(
                              context,
                              0,
                              onwardAnchor: onward,
                              child: onward.buildHero(
                                enabled: true,
                                buildHero: false,
                                child: GestureDetector(
                                  key: onwardTap,
                                  onTap: () => Navigator.of(context).push(
                                    _route(
                                      (_) => Scaffold(
                                        body: CoverTransitionHost(
                                          key: secondBody,
                                          transition: second,
                                          child: Builder(
                                            builder: (context) => Align(
                                              alignment: Alignment.bottomRight,
                                              child: SizedBox(
                                                width: 132,
                                                height: 176,
                                                child: second.destination(
                                                  context,
                                                  0,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  child: SizedBox.expand(
                                    key: onward.coverKey,
                                    child: Image(
                                      image: source,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              child: SizedBox(
                key: anchor.coverKey,
                width: 90,
                height: 120,
                child: anchor.buildHero(
                  enabled: true,
                  child: Image(image: source, fit: BoxFit.cover),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> duringFlight(Key owner) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.byKey(_flight), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(owner),
          matching: find.byKey(_routePaint),
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byKey(_open));
    await duringFlight(firstBody);
    await tester.tap(find.byKey(onwardTap));
    await duringFlight(secondBody);
    Navigator.of(tester.element(find.byKey(secondBody))).pop();
    await duringFlight(secondBody);
    expect(find.byKey(onwardTap).hitTestable(), findsOneWidget);
    Navigator.of(tester.element(find.byKey(firstBody))).pop();
    await duringFlight(firstBody);
    expect(find.byKey(_open).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
