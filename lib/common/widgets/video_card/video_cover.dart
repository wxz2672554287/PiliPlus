import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/utils/perf/ui_gpu_flags.dart';
import 'package:material_ui/material_ui.dart';

/// 推荐页竖向卡片（VideoCardV）的封面。
///
/// 三个可选实验优化默认都从 [UiGpuFlags] 读取（未设环境变量时全部关闭，
/// 子树与原 `NetworkImgLayer.adaptive` 实现一致）：
///
/// - [decodeScale]：按 布局尺寸×DPR×scale 解码封面（仅 0<scale<1 生效），
///   再用 FittedBox 放大回原布局尺寸。降低纹理上传字节数/显存与采样带宽，
///   视觉上封面会略微变软。
/// - [cornerMask]：用卡片纯色底的两个小角遮罩替代整张封面的 ClipRRect
///   圆角裁剪（只处理顶部两个圆角）。要求上层 Card 为不透明纯色（默认
///   扁平卡片主题满足）；否则自动回退到 ClipRRect。
/// - [coverBoundary]：给封面单独包一层 RepaintBoundary，便于光栅缓存把
///   封面图片层独立出来复用；不改变视觉效果。
class VideoCover extends StatelessWidget {
  const VideoCover({
    super.key,
    required this.src,
    this.topRadius = 12,
    this.borderRadius,
    this.decodeScale,
    this.cornerMask,
    this.coverBoundary,
  });

  final String? src;

  /// 顶部两个圆角的半径（底部为直角，与卡片设计一致）。
  final double topRadius;

  /// 显式指定完整圆角；为 null 时使用 `vertical(top: topRadius)`。
  final BorderRadius? borderRadius;

  /// 解码缩放系数；null 时读取 [UiGpuFlags.rcmdCoverScale]。
  final double? decodeScale;

  /// 是否使用角遮罩；null 时读取 [UiGpuFlags.rcmdCoverMask]。
  final bool? cornerMask;

  /// 是否给封面单独 RepaintBoundary；null 时读取
  /// [UiGpuFlags.rcmdCoverBoundary]。
  final bool? coverBoundary;

  @override
  Widget build(BuildContext context) {
    final scale = decodeScale ?? UiGpuFlags.rcmdCoverScale;
    final effectiveScale =
        scale != null && scale.isFinite && scale > 0 && scale < 1
        ? scale
        : null;
    final useMask = cornerMask ?? UiGpuFlags.rcmdCoverMask;
    final useBoundary = coverBoundary ?? UiGpuFlags.rcmdCoverBoundary;
    final radius = borderRadius ?? .vertical(top: .circular(topRadius));
    final cardColor = useMask && topRadius > 0 && borderRadius == null
        ? _cardColorOf(context)
        : null;
    final masked = cardColor != null;

    final childRadius = masked ? BorderRadius.zero : radius;
    Widget adaptiveImage() => NetworkImgLayer.adaptive(
      src: src,
      borderRadius: childRadius,
    );
    Widget sizedImage(double w, double h) => NetworkImgLayer(
      src: src,
      width: w,
      height: h,
      borderRadius: childRadius,
    );

    Widget cover;
    if (effectiveScale != null) {
      cover = LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          if (!w.isFinite || !h.isFinite || w <= 0 || h <= 0) {
            return adaptiveImage();
          }
          final sw = w * effectiveScale;
          final sh = h * effectiveScale;
          return SizedBox(
            width: w,
            height: h,
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: sw,
                height: sh,
                child: sizedImage(sw, sh),
              ),
            ),
          );
        },
      );
    } else {
      cover = adaptiveImage();
    }

    if (masked) {
      cover = Stack(
        fit: StackFit.expand,
        children: [
          cover,
          Positioned(
            left: 0,
            top: 0,
            width: topRadius,
            height: topRadius,
            child: CustomPaint(
              painter: _CornerMaskPainter(cardColor, isLeft: true),
            ),
          ),
          Positioned(
            right: 0,
            top: 0,
            width: topRadius,
            height: topRadius,
            child: CustomPaint(
              painter: _CornerMaskPainter(cardColor, isLeft: false),
            ),
          ),
        ],
      );
    }

    if (useBoundary) {
      cover = RepaintBoundary(child: cover);
    }
    return cover;
  }

  /// 仅当主题给 Card 指定了不透明纯色（扁平卡片默认主题满足）时启用角遮罩。
  /// 未指定颜色时 Material 会在绘制阶段做 surfaceTint 混合，直接用纯色遮罩
  /// 会与卡片底色不一致，因此回退 ClipRRect。
  static Color? _cardColorOf(BuildContext context) {
    final color = Theme.of(context).cardTheme.color;
    if (color == null || color.a < 1.0) return null;
    return color;
  }
}

/// 画一个「正方形减去四分之一圆」的角遮罩，颜色取卡片底色，用来把未裁剪的
/// 封面直角盖成与卡片一致的圆角。
class _CornerMaskPainter extends CustomPainter {
  const _CornerMaskPainter(this.color, {required this.isLeft});

  final Color color;
  final bool isLeft;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(r, 0)
      ..arcToPoint(
        Offset(0, r),
        radius: Radius.circular(r),
        clockwise: false,
      )
      ..close();
    final paint = Paint()
      ..color = color
      ..isAntiAlias = true;
    if (isLeft) {
      canvas.drawPath(path, paint);
    } else {
      canvas
        ..save()
        ..translate(r, 0)
        ..scale(-1, 1)
        ..drawPath(path, paint)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_CornerMaskPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.isLeft != isLeft;
}
