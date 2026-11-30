import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:zephyr/config/global/global_setting.dart';
import 'package:zephyr/cubit/comic_read_preference_cubit.dart';
import 'package:zephyr/page/comic_read/cubit/image_size_cubit.dart';
import 'package:zephyr/page/comic_read/cubit/reader_cubit.dart';
import 'package:zephyr/page/comic_read/method/image_header_size.dart';

/// Supplies the viewer's zoom state without rebuilding pages on every pan.
class ReaderImageZoomScope extends InheritedNotifier<ValueNotifier<bool>> {
  const ReaderImageZoomScope({
    super.key,
    required ValueNotifier<bool> zoomed,
    required super.child,
  }) : super(notifier: zoomed);

  static bool isZoomed(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ReaderImageZoomScope>()
          ?.notifier
          ?.value ??
      false;
}

class ImageDisplay extends StatefulWidget {
  final String imagePath;
  final bool isColumn;
  final int pageSlotIndex;
  final int sizeCacheIndex;
  final Alignment imageAlignment;
  final FilterQuality filterQuality;
  final void Function(Object error)? onDecodeError;
  final VoidCallback? onFirstFrame;

  const ImageDisplay({
    super.key,
    required this.imagePath,
    required this.isColumn,
    required this.pageSlotIndex,
    required this.sizeCacheIndex,
    this.imageAlignment = Alignment.center,
    this.filterQuality = FilterQuality.medium,
    this.onDecodeError,
    this.onFirstFrame,
  });

  @override
  State<ImageDisplay> createState() => _ImageDisplayState();
}

class _ImageDisplayState extends State<ImageDisplay> {
  ImageStream? _imageStream;
  ImageStreamListener? _imageListener;
  Timer? _einkDelayTimer;

  Size? _sourceSize;
  bool _probing = true;
  bool _useOriginal = false;
  int _imageGeneration = 0;
  bool _einkDelayFinished = true;
  bool _wasRowActive = false;
  bool _reportedDecodeError = false;
  bool _reportedFirstFrame = false;
  bool _hasShownFrame = false;

  bool get isColumn => widget.isColumn;

  @override
  void initState() {
    super.initState();
    unawaited(_resolveImageMeta());
    _startEinkDelayIfNeeded(context.readEffectiveReadSetting());
  }

  @override
  void didUpdateWidget(covariant ImageDisplay oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.imagePath != oldWidget.imagePath) {
      _stopListening();
      _reportedDecodeError = false;
      _reportedFirstFrame = false;
      _hasShownFrame = false;
      _sourceSize = null;
      _probing = true;
      _useOriginal = false;
      unawaited(_resolveImageMeta());
    }

    if (widget.isColumn) {
      _einkDelayTimer?.cancel();
      _einkDelayFinished = true;
      _wasRowActive = false;
      return;
    }

    _startEinkDelayIfNeeded(context.readEffectiveReadSetting());
  }

  void _startEinkDelayIfNeeded(ReadSettingState readSetting) {
    if (isColumn) {
      _einkDelayTimer?.cancel();
      _einkDelayFinished = true;
      return;
    }

    if (!readSetting.einkOptimization) {
      _einkDelayTimer?.cancel();
      _einkDelayFinished = true;
      return;
    }

    _einkDelayTimer?.cancel();
    _einkDelayFinished = false;
    final delayMs = readSetting.einkDelayMs.clamp(50, 500);
    _einkDelayTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      setState(() {
        _einkDelayFinished = true;
      });
    });
  }

  Future<void> _resolveImageMeta() async {
    final generation = ++_imageGeneration;
    final size = await readImageHeaderSize(widget.imagePath);
    if (!mounted || generation != _imageGeneration) return;

    setState(() {
      _sourceSize = size;
      _probing = false;
      _useOriginal = size == null;
    });

    if (size == null) {
      // The visible image uses the same FileImage key, so this fallback
      // measures the original frame already being loaded for display.
      final stream = FileImage(
        File(widget.imagePath),
      ).resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener((info, _) {
        final size = Size(
          info.image.width.toDouble(),
          info.image.height.toDouble(),
        );
        info.dispose();
        _stopListening();
        if (!mounted || generation != _imageGeneration) return;
        setState(() => _sourceSize = size);
      }, onError: (_, _) => _stopListening());
      _imageStream = stream;
      _imageListener = listener;
      stream.addListener(listener);
    }
  }

  void _reportDecodeError(Object error) {
    if (!mounted || _reportedDecodeError) return;
    _reportedDecodeError = true;
    final generation = _imageGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _imageGeneration) {
        widget.onDecodeError?.call(error);
      }
    });
  }

  void _updateCubitSize(double actualWidth) {
    final sourceSize = _sourceSize;
    if (sourceSize == null || !actualWidth.isFinite || actualWidth <= 0) {
      return;
    }

    final index = widget.sizeCacheIndex;
    final cubit = context.read<ImageSizeCubit>();

    final finalHeight = (sourceSize.height / sourceSize.width) * actualWidth;

    final currentCachedSize = cubit.getSize(index);

    if (!currentCachedSize.isCached ||
        (currentCachedSize.size.height - finalHeight).abs() > 0.5 ||
        (currentCachedSize.size.width - actualWidth).abs() > 0.5) {
      cubit.updateSize(index, Size(actualWidth, finalHeight));
    }
  }

  void _stopListening() {
    if (_imageStream != null && _imageListener != null) {
      _imageStream!.removeListener(_imageListener!);
    }
    _imageStream = null;
    _imageListener = null;
  }

  @override
  void dispose() {
    _stopListening();
    _einkDelayTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isZoomed = ReaderImageZoomScope.isZoomed(context);
    final readSetting = context.watchEffectiveReadSetting();
    final showStaticPlaceholder = context.select(
      (GlobalSettingCubit c) => c.state.eInkSetting.shouldRemoveLoadingSpinner,
    );
    final brightness = Theme.of(context).brightness;
    final backgroundColor = readSetting.resolveReaderBackgroundColor(
      brightness,
    );
    final foregroundColor = readSetting.resolveReaderForegroundColor(
      brightness,
    );
    final progressColor = foregroundColor.withValues(alpha: 0.3);
    final readMode = context.watchEffectiveReadMode();
    final currentPageIndex = context.select(
      (ReaderCubit c) => c.state.currentSlot,
    );
    final canUseEinkMask =
        !isColumn && readMode != 0 && readSetting.einkOptimization;
    final isActiveRowImage =
        !isColumn && currentPageIndex == widget.pageSlotIndex;

    if (canUseEinkMask && isActiveRowImage && !_wasRowActive) {
      _wasRowActive = true;
      _startEinkDelayIfNeeded(readSetting);
    } else if (!isActiveRowImage && _wasRowActive) {
      _wasRowActive = false;
    }

    if (!canUseEinkMask && !_einkDelayFinished) {
      _einkDelayTimer?.cancel();
      _einkDelayFinished = true;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;

        final generation = _imageGeneration;
        final sourceSize = _sourceSize;
        if (sourceSize != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && generation == _imageGeneration) {
              _updateCubitSize(width);
            }
          });
        }

        Widget loadingPlaceholder() {
          if (showStaticPlaceholder) {
            return Container(width: width, color: backgroundColor);
          }
          return Container(
            width: width,
            color: backgroundColor,
            alignment: Alignment.center,
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: progressColor,
              ),
            ),
          );
        }

        final maskImage =
            canUseEinkMask && isActiveRowImage && !_einkDelayFinished;
        Widget waitingPlaceholder() => maskImage
            ? Container(width: width, color: Colors.white)
            : loadingPlaceholder();

        if (_probing) return waitingPlaceholder();

        final targetWidth = width * MediaQuery.devicePixelRatioOf(context);
        final resize =
            !isZoomed &&
            !_useOriginal &&
            sourceSize != null &&
            targetWidth.isFinite &&
            targetWidth > 0 &&
            targetWidth.ceil() < sourceSize.width;
        final cacheWidth = resize ? targetWidth.ceil() : null;
        // A one-axis codec target can round an extremely wide scan down to
        // zero pixels high.
        final cacheHeight =
            cacheWidth != null &&
                sourceSize != null &&
                sourceSize.height / sourceSize.width * cacheWidth < 1
            ? 1
            : null;

        return Align(
          alignment: widget.imageAlignment,
          child: Image.file(
            File(widget.imagePath),
            key: ValueKey((generation, _useOriginal)),
            cacheWidth: cacheWidth,
            cacheHeight: cacheHeight,
            filterQuality: widget.filterQuality,
            width: width,
            fit: isColumn ? BoxFit.fill : BoxFit.contain,
            alignment: widget.imageAlignment,
            gaplessPlayback: true,
            errorBuilder: (_, error, _) {
              if (resize) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted &&
                      generation == _imageGeneration &&
                      !_useOriginal) {
                    setState(() => _useOriginal = true);
                  }
                });
              } else {
                _reportDecodeError(error);
              }
              return loadingPlaceholder();
            },
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (maskImage) return waitingPlaceholder();
              if (wasSynchronouslyLoaded || frame != null) {
                _hasShownFrame = true;
                if (!_reportedFirstFrame && widget.onFirstFrame != null) {
                  _reportedFirstFrame = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && generation == _imageGeneration) {
                      widget.onFirstFrame?.call();
                    }
                  });
                }
                return child;
              }

              // gaplessPlayback retains the previous raster while a new
              // layout or zoom raster is decoded.
              return _hasShownFrame ? child : loadingPlaceholder();
            },
          ),
        );
      },
    );
  }
}
