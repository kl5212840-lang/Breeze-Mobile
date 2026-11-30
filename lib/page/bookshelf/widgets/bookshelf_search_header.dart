import 'package:material_ui/material_ui.dart';
import 'package:zephyr/page/search/widget/search_field_surface.dart';
import 'package:zephyr/page/search/widget/search_toolbar_scope.dart';
import 'package:zephyr/widgets/breeze_control_motion.dart';
import 'package:zephyr/widgets/collection_toolbar_metrics.dart';

/// Keeps the collection chrome and its search editor in one toolbar slot.
class BookshelfSearchHeader extends StatefulWidget {
  const BookshelfSearchHeader({
    super.key,
    required this.expanded,
    required this.height,
    required this.heading,
    required this.trigger,
    required this.onReopen,
    required this.trailingActions,
    required this.editor,
    this.leadingAction,
    this.actionGap = CollectionToolbarMetrics.searchControlGap,
    this.onOpened,
  });

  final bool expanded;
  final double height;
  final Widget heading, trigger;
  final Widget? leadingAction;
  final double actionGap;
  final VoidCallback onReopen;
  final VoidCallback? onOpened;
  final List<Widget> trailingActions;
  final Widget Function(
    Animation<double> contentOpacity,
    SearchFieldReveal? reveal,
  )
  editor;

  @override
  State<BookshelfSearchHeader> createState() => _BookshelfSearchHeaderState();
}

class _BookshelfSearchHeaderState extends State<BookshelfSearchHeader>
    with SingleTickerProviderStateMixin {
  // Hand the original plate to the capsule before it moves across adjacent
  // controls. The editor contents only appear once the chrome has faded.
  static const _handoff = .22;
  static const _reveal = Interval(
    _handoff,
    1,
    curve: BreezeControlMotion.curve,
  );
  late final _progress = AnimationController(
    vsync: this,
    value: widget.expanded ? 1 : 0,
  )..addStatusListener(_motionStatusChanged);
  late final _contentOpacity = _progress.drive(
    CurveTween(curve: const Interval(_handoff, .6)),
  );
  late final _revealProgress = _progress.drive(CurveTween(curve: _reveal));
  int _motionRevision = 0;

  void _motionStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed && widget.expanded) {
      widget.onOpened?.call();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _progress.duration = MediaQuery.highContrastOf(context)
        ? Duration.zero
        : BreezeControlMotion.press(context, pressed: false);
    if (_progress.duration == Duration.zero) {
      _progress.value = widget.expanded ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(covariant BookshelfSearchHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    final revision = ++_motionRevision;
    if (widget.onOpened == null || _progress.duration == Duration.zero) {
      _moveToTarget();
      return;
    }
    // Give UIKit a frame to commit the material and keyboard changes before
    // starting the clock. A slow first composition cannot consume the reveal.
    _progress.stop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && revision == _motionRevision) _moveToTarget();
    });
  }

  void _moveToTarget() {
    if (widget.expanded && _progress.isCompleted) {
      widget.onOpened?.call();
    } else if (_progress.duration == Duration.zero) {
      _progress.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _progress.forward();
    } else {
      _progress.reverse();
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  Widget _available(bool available, Widget child) => ExcludeFocus(
    excluding: !available,
    child: ExcludeSemantics(
      excluding: !available,
      child: IgnorePointer(ignoring: !available, child: child),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final actionExtent = CollectionToolbarMetrics.actionExtentOf(context);
    final gap = widget.actionGap;
    final fieldExtent = SearchToolbarScope.of(context);
    final usesUIKit = usesSystemSearchSurface(context);
    final clipper = _CapsuleClip(
      progress: _revealProgress,
      endInset: widget.trailingActions.length * (actionExtent + gap),
      actionExtent: actionExtent,
      rtl: Directionality.of(context) == TextDirection.rtl,
    );

    return SizedBox(
      height: widget.height,
      child: AnimatedBuilder(
        animation: _progress,
        child: widget.editor(_contentOpacity, usesUIKit ? clipper : null),
        builder: (context, editor) {
          final progress = _progress.value;
          final chromeOpacity = 1 - (progress / _handoff).clamp(0.0, 1.0);
          final chromeAvailable = !widget.expanded && _progress.isDismissed;
          final reopening = usesUIKit && !widget.expanded && progress > 0;
          Widget chrome(bool available, Widget child) => _available(
            available,
            Opacity(opacity: chromeOpacity, child: child),
          );

          return Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              Row(
                spacing: gap,
                children: [
                  if (widget.leadingAction case final leading?)
                    chrome(chromeAvailable, leading),
                  Expanded(child: chrome(chromeAvailable, widget.heading)),
                  Stack(
                    children: [
                      chrome(!widget.expanded && !reopening, widget.trigger),
                      // UIKit cannot take taps when its view is out of paint.
                      // Keep the closing anchor tappable in the same slot.
                      if (reopening)
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            excludeFromSemantics: true,
                            onTap: widget.onReopen,
                          ),
                        ),
                    ],
                  ),
                  for (final action in widget.trailingActions)
                    chrome(chromeAvailable, action),
                ],
              ),
              if (usesUIKit || widget.expanded || progress > 0)
                Positioned.fill(
                  child: Center(
                    child: SizedBox(
                      width: double.infinity,
                      height: fieldExtent,
                      // Create the UIKit material and scope control before
                      // the first gesture so their setup cannot eat its frames.
                      child: Offstage(
                        offstage: !widget.expanded && progress == 0,
                        child: ExcludeFocus(
                          excluding: !widget.expanded,
                          child: ExcludeSemantics(
                            excluding:
                                !widget.expanded || !_progress.isCompleted,
                            child: IgnorePointer(
                              ignoring:
                                  !widget.expanded ||
                                  _contentOpacity.value == 0,
                              child: usesUIKit
                                  ? editor
                                  : Opacity(
                                      opacity: 1 - chromeOpacity,
                                      child: ClipRRect(
                                        clipBehavior: _progress.isCompleted
                                            ? Clip.none
                                            : Clip.antiAlias,
                                        clipper: _progress.isCompleted
                                            ? null
                                            : clipper,
                                        child: editor,
                                      ),
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _CapsuleClip extends SearchFieldReveal {
  _CapsuleClip({
    required Animation<double> progress,
    required this.endInset,
    required this.actionExtent,
    required this.rtl,
  }) : super(progress);

  final double endInset, actionExtent;
  final bool rtl;

  @override
  RRect getClip(Size size) {
    const inset = CollectionToolbarMetrics.actionPlateInset;
    final plate = actionExtent - 2 * inset;
    final centerX = endInset + actionExtent / 2;
    final anchor = Rect.fromCenter(
      center: Offset(rtl ? centerX : size.width - centerX, size.height / 2),
      width: plate,
      height: plate,
    );
    final bounds = Rect.lerp(anchor, Offset.zero & size, progress.value)!;
    return RRect.fromRectAndRadius(bounds, Radius.circular(bounds.height / 2));
  }

  @override
  bool shouldReclip(_CapsuleClip oldClipper) =>
      progress != oldClipper.progress ||
      endInset != oldClipper.endInset ||
      actionExtent != oldClipper.actionExtent ||
      rtl != oldClipper.rtl;
}
