import 'dart:async';
import 'dart:ui' as ui;
import 'package:zephyr/widgets/picture_bloc/picture_recovery_region.dart';

import 'package:auto_route/auto_route.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:loading_animation_widget/loading_animation_widget.dart';
import 'package:zephyr/util/context/context_extensions.dart';
import 'package:zephyr/widgets/picture_bloc/models/picture_info.dart';
import 'package:zephyr/widgets/shelf_cover_transition.dart';

import 'package:zephyr/config/router/router.gr.dart';
import 'package:zephyr/widgets/picture_bloc/bloc/picture_bloc.dart';
import 'package:zephyr/widgets/comic_simplify_entry/cover.dart'
    show createCoverImageProvider;

class Cover extends StatefulWidget {
  final PictureInfo pictureInfo;
  final double height;
  final double borderRadius;
  final VoidCallback? onTap;
  final ShelfCoverTransition? shelfCover;
  final ShelfCoverAnchor? onwardAnchor;

  const Cover({
    super.key,
    required this.pictureInfo,
    this.height = 180,
    this.borderRadius = 14,
    this.onTap,
    this.shelfCover,
    this.onwardAnchor,
  });

  static double widthFor(double height) => height * .75;

  static Future<ShelfCoverTransition?> captureCurrent(
    ShelfCoverAnchor anchor,
  ) async {
    final context = anchor.coverKey.currentContext;
    final state = context?.findAncestorStateOfType<_CoverState>();
    if (context == null || state == null) return null;
    final picture = context.read<PictureBloc>().state;
    final path = picture.imagePath;
    if (picture.status != PictureLoadStatus.success || path == null) {
      return null;
    }
    return state._capture(
      context,
      anchor,
      path,
      providerFor(context, path, state.widget.height),
      restoreProtection: true,
    );
  }

  static ImageProvider providerFor(
    BuildContext context,
    String path,
    double height,
  ) {
    final scale = MediaQuery.devicePixelRatioOf(context) * 1.2;
    return createCoverImageProvider(
      path,
      width: (widthFor(height) * scale).ceil(),
      height: (height * scale).ceil(),
    );
  }

  static Widget shelfPlaceholder(BuildContext context, double height) =>
      SizedBox(
        width: widthFor(height),
        height: height,
        child: DecoratedBox(
          decoration: _placeholderDecoration(context, 14),
          child: Center(
            child: Icon(
              Icons.image,
              color: context.theme.colorScheme.onSurfaceVariant,
              size: 30,
            ),
          ),
        ),
      );

  static BoxDecoration _placeholderDecoration(
    BuildContext context,
    double borderRadius,
  ) {
    final colors = context.theme.colorScheme;
    return BoxDecoration(
      borderRadius: BorderRadius.circular(borderRadius),
      color: colors.surfaceContainerHigh,
      border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
    );
  }

  @override
  State<Cover> createState() => _CoverState();
}

class _CoverState extends State<Cover> {
  final _ownAnchor = ShelfCoverAnchor();
  late final _viewerNavigation = ShelfCoverNavigation(() => mounted);

  ShelfCoverAnchor get _anchor => widget.onwardAnchor ?? _ownAnchor;

  bool _isCurrentCover(
    BuildContext context,
    ShelfCoverAnchor anchor,
    String imagePath,
  ) =>
      context.mounted &&
      identical(anchor, _anchor) &&
      context.read<PictureBloc>().state.imagePath == imagePath &&
      anchor.canCapture;

  Future<ShelfCoverTransition?> _capture(
    BuildContext context,
    ShelfCoverAnchor anchor,
    String imagePath,
    ImageProvider provider, {
    bool restoreProtection = false,
  }) async {
    if (!_isCurrentCover(context, anchor, imagePath) ||
        ModalRoute.of(context)?.animation?.isCompleted == false ||
        widget.shelfCover?.isDetailArtworkSettled == false) {
      return null;
    }
    final status = await provider.obtainCacheStatus(
      configuration: createLocalImageConfiguration(context),
    );
    if (!context.mounted) return null;
    final coverSize = anchor.coverSize;
    if (!_isCurrentCover(context, anchor, imagePath) ||
        coverSize == null ||
        coverSize.isEmpty ||
        status == null ||
        status.pending ||
        !(status.live || status.keepAlive)) {
      return null;
    }
    return ShelfCoverTransition(
      anchor: anchor,
      image: provider,
      size: coverSize,
      fit: BoxFit.cover,
      softBackground: false,
      filterQuality: FilterQuality.medium,
      shelfRadius: widget.borderRadius,
      privacyEnabled: false,
      replacementFit: BoxFit.cover,
      cachedPath: imagePath,
      restoreProtection: restoreProtection,
    );
  }

  Future<void> _openViewer(
    BuildContext context,
    String imagePath,
    ImageProvider provider,
  ) => _viewerNavigation.open(() async {
    final sourceRoute = ModalRoute.of(context);
    final anchor = _anchor;
    final transition = await _capture(context, anchor, imagePath, provider);
    final imageSize = transition == null
        ? null
        : await _readImageSize(imagePath);
    if (!context.mounted || sourceRoute?.isCurrent == false) return;
    await context.pushRoute(
      FullRouteImageRoute(
        imagePath: imagePath,
        coverTransition:
            imageSize != null && _isCurrentCover(context, anchor, imagePath)
            ? transition
            : null,
        coverImageSize: imageSize,
      ),
    );
  });

  Future<Size?> _readImageSize(String path) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          return Size(
            descriptor.width.toDouble(),
            descriptor.height.toDouble(),
          );
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
    } on Exception {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final Cover(:pictureInfo, :height, :borderRadius, :onTap, :shelfCover) =
        widget;
    final width = Cover.widthFor(height);
    final radius = BorderRadius.circular(borderRadius);
    final preview = shelfCover?.preview(context, borderRadius);

    return SizedBox(
      height: height,
      width: width,
      child: BlocProvider(
        key: ValueKey(pictureInfo),
        create: (context) =>
            PictureBloc(initiallyActive: false)..add(GetPicture(pictureInfo)),
        child: BlocBuilder<PictureBloc, PictureLoadState>(
          builder: (context, state) {
            return PictureRecoveryRegion(
              bloc: context.read<PictureBloc>(),
              child: Builder(
                builder: (context) {
                  final colors = context.theme.colorScheme;
                  final placeholderDecoration = Cover._placeholderDecoration(
                    context,
                    borderRadius,
                  );
                  switch (state.status) {
                    case PictureLoadStatus.initial:
                      shelfCover?.allowDetailRetry();
                      return preview ??
                          DecoratedBox(
                            decoration: placeholderDecoration,
                            child: Center(
                              child: LoadingAnimationWidget.waveDots(
                                color: colors.primary,
                                size: 40,
                              ),
                            ),
                          );
                    case PictureLoadStatus.success:
                      final imagePath = state.imagePath!;
                      final provider = Cover.providerFor(
                        context,
                        imagePath,
                        height,
                      );
                      final bloc = context.read<PictureBloc>();
                      void reportDecodeFailure(Object error) {
                        unawaited(
                          bloc.reportDecodeFailure(error, imagePath: imagePath),
                        );
                      }

                      shelfCover?.decodeDetail(
                        provider,
                        createLocalImageConfiguration(context),
                        onError: reportDecodeFailure,
                      );
                      final artwork = InkWell(
                        onTap:
                            onTap ??
                            () => _openViewer(context, imagePath, provider),
                        child:
                            (preview == null
                                ? null
                                : Semantics(image: true, child: preview)) ??
                            ClipRRect(
                              borderRadius: radius,
                              child: Image(
                                image: provider,
                                fit: BoxFit.cover,
                                width: width,
                                height: height,
                                errorBuilder: (_, error, _) {
                                  reportDecodeFailure(error);
                                  return const SizedBox.shrink();
                                },
                              ),
                            ),
                      );
                      final anchor = _anchor;
                      return anchor.buildHero(
                        enabled: true,
                        buildHero: shelfCover == null,
                        child: KeyedSubtree(
                          key: anchor.coverKey,
                          child: artwork,
                        ),
                      );
                    case PictureLoadStatus.failure:
                      shelfCover?.allowDetailRetry();
                      return preview ??
                          DecoratedBox(
                            decoration: placeholderDecoration,
                            child: Center(
                              child: Icon(
                                Icons.image,
                                color: colors.onSurfaceVariant,
                                size: 30,
                              ),
                            ),
                          );
                  }
                },
              ),
            );
          },
        ),
      ),
    );
  }
}
