import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:scrollview_observer/scrollview_observer.dart';
import 'package:zephyr/cubit/comic_read_preference_cubit.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/comic_read/cubit/reader_cubit.dart';
import 'package:zephyr/page/comic_read/cubit/reader_state.dart';
import 'package:zephyr/page/comic_read/widgets/layout/read_layout.dart';
import 'package:zephyr/page/source_shell/source_native_controls.dart';
import 'package:zephyr/page/video/native_video_controls.dart';
import 'package:zephyr/util/context/context_extensions.dart';
import 'package:zephyr/widgets/app_interface_style.dart';

class SliderWidget extends StatefulWidget {
  final ListObserverController observerController;
  final PageController pageController;
  final int Function()? getCurrentChapterSlotCount;
  final int Function(int globalSlot)? mapGlobalToLocalSlot;
  final int Function(int localSlot)? mapLocalToGlobalSlot;
  final bool Function(int globalSlot)? isTransitionSlot;
  final String transitionLabel;
  final double Function(BuildContext context, int globalSlot)?
  estimateColumnOffset;

  const SliderWidget({
    super.key,
    required this.observerController,
    required this.pageController,
    this.getCurrentChapterSlotCount,
    this.mapGlobalToLocalSlot,
    this.mapLocalToGlobalSlot,
    this.isTransitionSlot,
    this.transitionLabel = '',
    this.estimateColumnOffset,
  });

  @override
  State<SliderWidget> createState() => _SliderWidgetState();
}

typedef _ScrollRange = ({double start, double end});

class _SliderWidgetState extends State<SliderWidget>
    with WidgetsBindingObserver {
  ReaderCubit? _scrubbingReader;
  ScrollPosition? _scrubPosition;
  _ScrollRange? _scrubRange;
  int? _scrubFirstSlot;
  int? _scrubSlotCount;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _endScrub();
  }

  void _beginScrub(
    ReaderCubit reader,
    ScrollPosition? position,
    _ScrollRange? range,
    int firstSlot,
    int slotCount,
  ) {
    _scrubbingReader = reader;
    _scrubPosition = position;
    _scrubRange = range;
    _scrubFirstSlot = firstSlot;
    _scrubSlotCount = slotCount;
    reader.updateSliderRolling(true);
  }

  void _endScrub() {
    final reader = _scrubbingReader;
    final hadPosition = _scrubPosition != null;
    _scrubbingReader = null;
    _scrubPosition = null;
    _scrubRange = null;
    _scrubFirstSlot = null;
    _scrubSlotCount = null;
    if (reader == null || reader.isClosed || !reader.state.isSliderRolling) {
      return;
    }
    if (hadPosition) {
      reader.updateSliderChanged(reader.state.currentSlot.toDouble());
    }
    reader.updateSliderRolling(false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _endScrub();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (usesNativeSourceChrome(context)) {
      return Expanded(
        child: NativeMediaGlassSurface(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: _SliderContents(
                configuration: widget,
                owner: this,
                systemGlass: true,
              ),
            ),
          ),
        ),
      );
    }

    final system = AppInterfaceStyleScope.usesSystem(context);
    final colors = context.theme.colorScheme;
    final radius = BorderRadius.circular(24);
    final track = Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: system
            ? colors.surfaceContainerHigh.withValues(alpha: .9)
            : colors.surfaceContainerHigh,
        borderRadius: radius,
        border: system
            ? Border.all(color: colors.outlineVariant.withValues(alpha: .35))
            : MediaQuery.highContrastOf(context)
            ? Border.all(color: colors.outline)
            : null,
      ),
      child: _SliderContents(configuration: widget, owner: this),
    );
    return Expanded(
      child: system
          ? ClipRRect(
              borderRadius: radius,
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: track,
              ),
            )
          : track,
    );
  }
}

class _SliderContents extends StatelessWidget {
  const _SliderContents({
    required this.configuration,
    required this.owner,
    this.systemGlass = false,
  });

  final SliderWidget configuration;
  final _SliderWidgetState owner;
  final bool systemGlass;

  @override
  Widget build(BuildContext context) {
    final reader = context.read<ReaderCubit>();
    final state = context.select(
      (ReaderCubit cubit) => (
        currentSlot: cubit.state.currentSlot,
        totalSlots: cubit.state.totalSlots,
        sliderValue: cubit.state.sliderValue,
        isSliderRolling: cubit.state.isSliderRolling,
      ),
    );
    final settings = context.watchEffectiveReadSetting();
    final column = isColumnReadMode(settings.readMode);
    final pageController = configuration.pageController;
    final controller = column
        ? configuration.observerController.controller
        : pageController;
    final scrubbing = state.isSliderRolling && owner._scrubbingReader == reader;
    final firstSlot =
        (scrubbing ? owner._scrubFirstSlot : null) ??
        configuration.mapLocalToGlobalSlot?.call(0) ??
        0;
    final slotCount =
        (scrubbing ? owner._scrubSlotCount : null) ??
        configuration.getCurrentChapterSlotCount?.call() ??
        state.totalSlots;
    final lastLocalSlot = (slotCount - 1).clamp(0, state.totalSlots);
    final lastSlot = firstSlot + lastLocalSlot;
    final estimateOffset = configuration.estimateColumnOffset;
    // Measure chapter boundaries only when the reader layout or slot changes.
    // Pixel-by-pixel updates below read the active scroll position directly.
    final startOffset = column && firstSlot > 0
        ? estimateOffset?.call(context, firstSlot)
        : null;
    final lastOffset = column && lastSlot + 1 < state.totalSlots
        ? estimateOffset?.call(context, lastSlot)
        : null;
    final nextOffset = lastOffset != null
        ? estimateOffset?.call(context, lastSlot + 1)
        : null;
    final localSlot =
        configuration.mapGlobalToLocalSlot?.call(state.currentSlot) ??
        state.currentSlot;
    final transition =
        configuration.isTransitionSlot?.call(state.currentSlot) ?? false;
    final label = transition
        ? configuration.transitionLabel.isEmpty
              ? t.reader.chapterTransition
              : configuration.transitionLabel
        : getDisplayPageNumber(
            slotIndex: localSlot,
            enableDoublePage: settings.doublePageMode,
            insertLeadingBlank:
                settings.doublePageMode && settings.doublePageLeadingBlank,
          ).toString();

    final colors = context.theme.colorScheme;
    final ink = colors.primary;
    final theme = SliderTheme.of(context).copyWith(
      trackHeight: systemGlass ? 4 : 6,
      trackShape: systemGlass
          ? _GlassReaderTrackShape(border: colors.surface)
          : null,
      thumbShape: RoundSliderThumbShape(
        enabledThumbRadius: systemGlass ? 7 : 8,
        elevation: systemGlass ? 0 : 1,
        pressedElevation: systemGlass ? 0 : 6,
      ),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      activeTrackColor: ink,
      inactiveTrackColor: ink.withValues(alpha: systemGlass ? .28 : .22),
      activeTickMarkColor: systemGlass ? Colors.transparent : null,
      inactiveTickMarkColor: systemGlass ? ink.withValues(alpha: .50) : null,
      thumbColor: ink,
      overlayColor: ink.withValues(alpha: .16),
      showValueIndicator: ShowValueIndicator.onDrag,
    );

    return BlocListener<ReaderCubit, ReaderState>(
      listenWhen: (previous, next) =>
          next.isSliderRolling && previous.currentSlot != next.currentSlot,
      listener: (_, _) => HapticFeedback.selectionClick(),
      child: ListenableBuilder(
        listenable: controller ?? pageController,
        builder: (context, _) {
          final attached = controller?.positions.singleOrNull;
          final position = attached?.hasContentDimensions == true
              ? attached
              : null;
          _ScrollRange? range;
          if (column && position != null && state.totalSlots > 0) {
            final min = position.minScrollExtent;
            final max = position.maxScrollExtent;
            final start = (startOffset ?? min).clamp(min, max);
            var end = lastOffset ?? max;
            if (nextOffset != null &&
                nextOffset - position.viewportDimension > end) {
              end = nextOffset - position.viewportDimension;
            }
            range =
                (scrubbing ? owner._scrubRange : null) ??
                (start: start, end: end.clamp(start, max));
          }
          final activeRange = range;
          final scrollDistance = activeRange == null
              ? null
              : activeRange.end - activeRange.start;
          var maximum = lastLocalSlot.toDouble();
          var progress = state.sliderValue - firstSlot;
          if (activeRange != null) {
            maximum = 0;
            if (scrollDistance! > 0) {
              maximum = lastLocalSlot.clamp(1, double.maxFinite).toDouble();
              progress =
                  (position!.pixels - activeRange.start) /
                  scrollDistance *
                  maximum;
            }
          } else if (!column && position != null && !scrubbing) {
            progress = (pageController.page ?? state.sliderValue) - firstSlot;
          }
          final slider = Slider(
            value: progress.clamp(0.0, maximum),
            max: maximum,
            label: label,
            onChangeStart: (_) => owner._beginScrub(
              reader,
              position,
              activeRange,
              firstSlot,
              slotCount,
            ),
            onChanged: maximum <= 0
                ? null
                : (value) {
                    if (!reader.state.isSliderRolling ||
                        owner._scrubbingReader != reader) {
                      return;
                    }
                    if (owner._scrubPosition != null &&
                        owner._scrubPosition != position) {
                      owner._endScrub();
                      return;
                    }
                    if (activeRange != null && position != null) {
                      final offset =
                          activeRange.start + scrollDistance! * value / maximum;
                      final target = offset.clamp(
                        position.minScrollExtent,
                        position.maxScrollExtent,
                      );
                      if ((position.pixels - target).abs() > .1) {
                        position.jumpTo(target);
                      }
                      return;
                    }

                    final target =
                        ((owner._scrubFirstSlot ?? firstSlot) + value).clamp(
                          0.0,
                          (state.totalSlots - 1)
                              .clamp(0, state.totalSlots)
                              .toDouble(),
                        );
                    reader.updateSliderChanged(target);
                    if (!column &&
                        position != null &&
                        pageController.page?.round() != target.round()) {
                      pageController.jumpToPage(target.round());
                    }
                  },
            onChangeEnd: (_) => owner._endScrub(),
          );

          return SliderTheme(
            data: theme,
            child: Listener(
              onPointerCancel: (_) => owner._endScrub(),
              child: isReverseRowReadMode(settings.readMode)
                  ? Directionality(
                      textDirection: TextDirection.rtl,
                      child: slider,
                    )
                  : slider,
            ),
          );
        },
      ),
    );
  }
}

class _GlassReaderTrackShape extends RoundedRectSliderTrackShape {
  const _GlassReaderTrackShape({required this.border});

  final Color border;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    ).inflate(1);
    final thumbRadius =
        sliderTheme.thumbShape!
            .getPreferredSize(isEnabled, isDiscrete)
            .shortestSide /
        2;
    final paint = Paint()
      ..color = isEnabled ? border : border.withValues(alpha: .45);
    context.canvas
      ..drawRRect(
        RRect.fromRectAndRadius(track, Radius.circular(track.height / 2)),
        paint,
      )
      ..drawCircle(thumbCenter, thumbRadius + 1, paint);
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: 0,
    );
  }
}
