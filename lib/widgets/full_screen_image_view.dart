import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view.dart';
import 'package:zephyr/config/global/global.dart';
import 'package:zephyr/i18n/strings.g.dart';
import 'package:zephyr/page/comic_info/method/export_comic.dart';
import 'package:zephyr/util/error_filter.dart';
import 'package:zephyr/widgets/shelf_cover_transition.dart';
import 'package:zephyr/widgets/toast.dart';

import 'package:zephyr/main.dart';

@RoutePage()
class FullScreenImagePage extends StatelessWidget {
  final String imagePath;
  final ShelfCoverTransition? coverTransition;
  final Size? coverImageSize;

  const FullScreenImagePage({
    super.key,
    required this.imagePath,
    this.coverTransition,
    this.coverImageSize,
  });

  @override
  Widget build(BuildContext context) {
    final image = FileImage(File(imagePath));
    final transition = coverTransition;
    final imageSize = coverImageSize;
    final body = Stack(
      children: [
        // 图片部分
        if (transition != null && imageSize != null)
          _CoverPhotoView(
            image: image,
            imageSize: imageSize,
            transition: transition,
          )
        else
          _photoView(image),

        // 关闭按钮
        Positioned(
          top: 40,
          left: 20,
          child: IconButton(
            icon: const Icon(Icons.close, color: Colors.white),
            onPressed: () => context.pop(),
          ),
        ),

        // 下载按钮
        Positioned(
          bottom: 20,
          right: 20,
          child: IconButton(
            icon: const Icon(Icons.download, color: Colors.white),
            onPressed: () async {
              logger.d("download image");

              if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
                // 桌面端使用文件选择器
                try {
                  var result = await _saveImageWithSelector(imagePath);
                  if (result.isNotEmpty) {
                    showSuccessToast(t.reader.imageSavedTo(path: result));
                  }
                } catch (e, s) {
                  logger.e("桌面端保存图片失败", error: e, stackTrace: s);
                  showErrorToast(
                    t.reader.imageSaveFailedWithError(
                      error: normalizeSearchErrorMessage(e),
                    ),
                  );
                }
              } else if (Platform.isAndroid || Platform.isIOS) {
                // 移动端 (iOS & Android) 使用 gal 插件保存到相册
                await _saveImageMobile(imagePath);
              }
            },
          ),
        ),
      ],
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: transition == null
          ? body
          : CoverTransitionHost(transition: transition, child: body),
    );
  }

  // 桌面端保存逻辑：弹出目录选择器
  Future<String> _saveImageWithSelector(String inputImagePath) async {
    final inputFile = File(inputImagePath);
    final ext = await detectImageExtension(inputFile);

    final rawName = inputFile.uri.pathSegments.last;
    final suggestedName = p.extension(rawName).isEmpty
        ? '$rawName$ext'
        : rawName;

    final typeGroup = XTypeGroup(
      label: 'images',
      extensions: [ext.substring(1)],
    );

    final result = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: [typeGroup],
    );

    if (result == null) {
      return ''; // 用户取消了选择
    }

    await inputFile.copy(result.path);
    return result.path;
  }

  // 移动端保存逻辑：利用 gal 写入系统相册
  Future<void> _saveImageMobile(String inputImagePath) async {
    try {
      // 检查是否已有相册写入权限，如果没有则申请
      if (!await Gal.hasAccess()) {
        await Gal.requestAccess();
      }

      final inputFile = File(inputImagePath);
      final ext = await detectImageExtension(inputFile);

      // gal 对无后缀文件会报 NOT_SUPPORTED_FORMAT，
      // 先根据真实文件头生成带后缀的临时文件再保存
      final tempDir = Directory.systemTemp;
      final fileName = '${DateTime.now().millisecondsSinceEpoch}$ext';
      final tempPath = p.join(tempDir.path, fileName);
      final tempFile = await inputFile.copy(tempPath);

      try {
        // 将图片放入相册
        await Gal.putImage(
          tempFile.path,
          album: Platform.isIOS ? null : appName,
        );
        showSuccessToast(t.reader.imageSavedToAlbum);
      } finally {
        // 清理临时文件，忽略删除失败
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    } on GalException catch (e) {
      logger.e("Gal 保存异常", error: e);
      // 根据 GalException 的类型给出更精确的提示
      if (e.type == GalExceptionType.accessDenied) {
        showErrorToast(t.reader.saveImagePermissionDenied);
      } else {
        showErrorToast(
          t.reader.imageSaveFailedWithError(error: e.type.message),
        );
      }
    } catch (e, s) {
      logger.e("移动端保存图片发生未知异常", error: e, stackTrace: s);
      showErrorToast(t.reader.imageSaveFailed);
    }
  }
}

PhotoView _photoView(
  ImageProvider image, {
  PhotoViewController? controller,
  Widget Function(BuildContext, ImageChunkEvent?)? loadingBuilder,
}) => PhotoView(
  imageProvider: image,
  controller: controller,
  loadingBuilder: loadingBuilder,
  minScale: PhotoViewComputedScale.contained,
  maxScale: PhotoViewComputedScale.covered * 2,
  initialScale: PhotoViewComputedScale.contained,
);

class _CoverPhotoView extends StatefulWidget {
  const _CoverPhotoView({
    required this.image,
    required this.imageSize,
    required this.transition,
  });

  final ImageProvider image;
  final Size imageSize;
  final ShelfCoverTransition transition;

  @override
  State<_CoverPhotoView> createState() => _CoverPhotoViewState();
}

class _CoverPhotoViewState extends State<_CoverPhotoView> {
  final _controller = PhotoViewController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final transition = widget.transition;
    final route = ModalRoute.of(context)?.animation;
    final enabled = ShelfCoverAnchor.isEnabledOf(context);
    transition.decodeCached(
      widget.image,
      createLocalImageConfiguration(context),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        final fitted = applyBoxFit(BoxFit.contain, widget.imageSize, viewport);
        final contained = fitted.destination;
        return Stack(
          fit: StackFit.expand,
          children: [
            AnimatedBuilder(
              animation: Listenable.merge([route, transition.flightChanges]),
              child: _photoView(
                widget.image,
                controller: _controller,
                loadingBuilder: (context, _) => Center(
                  child: SizedBox.fromSize(
                    size: contained,
                    child: transition.preview(context, 0),
                  ),
                ),
              ),
              builder: (context, child) {
                final entering =
                    route?.status == AnimationStatus.forward &&
                    transition.anchor.canCapture;
                final showPhoto =
                    !enabled || !(transition.isFlying || entering);
                return Visibility(
                  visible: showPhoto,
                  maintainState: true,
                  child: child!,
                );
              },
            ),
            Center(
              child: _ContainedCoverHeroMode(
                controller: _controller,
                containedScale: contained.width / widget.imageSize.width,
                child: transition.destination(
                  context,
                  0,
                  child: SizedBox.fromSize(size: contained),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// The endpoint matches the fitted image. A zoomed or panned image leaves
// through the ordinary route transition from its actual viewing position.
class _ContainedCoverHeroMode extends HeroMode {
  const _ContainedCoverHeroMode({
    required this.controller,
    required this.containedScale,
    required super.child,
  });

  final PhotoViewController controller;
  final double containedScale;

  @override
  bool get enabled {
    final value = controller.value;
    final scale = value.scale ?? containedScale;
    return value.position.distanceSquared < .25 &&
        (scale - containedScale).abs() < .001;
  }
}
