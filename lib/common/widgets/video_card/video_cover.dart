import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/utils/perf/ui_gpu_flags.dart';
import 'package:material_ui/material_ui.dart';

/// 推荐页竖向卡片（VideoCardV）的封面。
///
/// 三个可选优化的默认值都从 [UiGpuFlags] 读取：
///
/// - [cornerMask]：**默认开启**（可用 `PILIPLUS_UI_RCMD_COVER_MASK=0` 或
///   `false/off/no` 关闭）。用卡片纯色底的两个小角遮罩替代整张封面的
///   ClipRRect 圆角裁剪（只处理顶部两个圆角）。r2b A/B 实测稳态 raster p50
///   2.80–2.91ms → 1.94–2.09ms（约 -32%）。要求上层 Card 最终填色等于
///   `cardTheme.color`（不透明、且不叠加 surfaceTint）；否则自动回退
///   ClipRRect。当前 Rcmd 卡片为 `Card(child:...)`，不传颜色/阴影/裁剪，
///   因此与主题 `cardTheme` 一致。
/// - [decodeScale]：按 布局尺寸×DPR×scale 解码封面（仅 0<scale<1 生效），
///   再用 FittedBox 放大回原布局尺寸。降低纹理上传字节数/显存与采样带宽，
///   视觉上封面会略微变软。默认关（r2b 稳态无收益）。
/// - [coverBoundary]：给封面单独包一层 RepaintBoundary，便于光栅缓存把
///   封面图片层独立出来复用；不改变视觉效果。默认关（r2b 稳态偏负）。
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

  /// 是否使用角遮罩；null 时读取 [UiGpuFlags.rcmdCoverMask]（默认开启，
  /// 可用 `PILIPLUS_UI_RCMD_COVER_MASK=0/false/off/no` 关闭）。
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

  /// 仅当 Card 的最终填色确定等于 `cardTheme.color` 时启用角遮罩。
  ///
  /// Card 的填色是 `ElevationOverlay.applySurfaceTint(color, surfaceTintColor,
  /// elevation)`（见 Flutter material/card.dart 与 material.dart）。下列情况
  /// 直接用 `cardTheme.color` 画遮罩会与卡片底色不一致，回退 ClipRRect：
  /// - `cardTheme.color` 为空或半透明（默认 Material 3 主题、非扁平卡片路径）；
  /// - 会叠加 surfaceTint：elevation > 0 且 tint 非空/非透明（例如深色纯黑
  ///   主题 + `PILIPLUS_UI_FLAT_CARDS=0`：`darkenTheme` 写入了不透明
  ///   `cardTheme.color`，但 elevation=1 且 `surfaceTintColor=onSurfaceVariant`，
  ///   Card 实际填色是混入 5% tint 后的颜色）；
  /// - Material 2（非 useMaterial3）：elevation > 0 时 overlay 规则不同，保守回退。
  ///
  /// 扁平卡片默认主题（elevation=0 + 不透明预混色 + tint 为空）始终满足。
  static Color? _cardColorOf(BuildContext context) {
    final theme = Theme.of(context);
    final cardTheme = theme.cardTheme;
    final color = cardTheme.color;
    if (color == null || color.a < 1.0) return null;
    final elevation = cardTheme.elevation ?? 1.0;
    if (elevation > 0) {
      if (!theme.useMaterial3) return null;
      final tint = cardTheme.surfaceTintColor ?? Colors.transparent;
      if (tint != Colors.transparent) return null;
    }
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
