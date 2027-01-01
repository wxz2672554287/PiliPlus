import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/models/common/image_type.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/perf/ui_gpu_flags.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

class NetworkImgLayer extends StatelessWidget {
  const NetworkImgLayer({
    super.key,
    required this.src,
    required double this.width,
    required double this.height,
    this.type = .def,
    this.fadeInDuration,
    this.quality = 10,
    this.borderRadius = Style.mdRadius,
    this.placeHolder,
    this.fit = .cover,
    this.alignment = .center,
    this.isCacheWidth = true,
    this.color,
    this.colorBlendMode,
  });

  const NetworkImgLayer.adaptive({
    super.key,
    required this.src,
    this.type = .def,
    this.fadeInDuration,
    this.quality = 10,
    this.borderRadius = Style.mdRadius,
    this.placeHolder,
    this.fit = .cover,
    this.alignment = .center,
    this.isCacheWidth = true,
    this.color,
    this.colorBlendMode,
  }) : width = null,
       height = null;

  final String? src;
  final double? width;
  final double? height;
  final ImageType type;

  /// 显式指定的淡入时长；未指定时按 [type] 取默认值（头像 120ms，其它 60ms）。
  final Duration? fadeInDuration;
  final int quality;
  final BorderRadius borderRadius;
  final ValueGetter<Widget?>? placeHolder;
  final BoxFit fit;
  final Alignment alignment;
  final bool isCacheWidth;
  final Color? color;
  final BlendMode? colorBlendMode;

  static Color? reduceLuxColor = Pref.reduceLuxColor;
  static bool reduce = false;

  /// 非头像（网格封面/评论配图等）默认淡入时长：0（不淡入）。
  ///
  /// 淡入期间每张新图都会创建 opacity 合成层并驱动一帧动画；长按拖动/快速
  /// 滚动时大量新图进入视口会叠加 saveLayer 与合成开销。默认直接显示图片，
  /// 需要淡入的页面请显式传入 [fadeInDuration]。
  static const Duration defaultFadeInDuration = Duration.zero;

  /// 头像默认淡入时长：0（不淡入，理由同上）。
  static const Duration avatarFadeInDuration = Duration.zero;

  /// 实际生效的淡入时长：显式传入（含 [Duration.zero]）优先；
  /// 未显式传入时使用各类型默认值（当前为 [Duration.zero]）；
  /// [UiGpuFlags.zeroImageFade] 开启时统一为 [Duration.zero]（含显式非零值）。
  Duration get effectiveFadeInDuration => resolveFadeInDuration(
    type: type,
    configured: fadeInDuration,
  );

  /// 解析实际生效的淡入时长：显式传入值（含 [Duration.zero]）优先；
  /// 未显式传入时头像默认 120ms，其它类型默认 60ms；
  /// [disableFade]（默认读 [UiGpuFlags.zeroImageFade]）开启时统一为 0，
  /// 用于 UI 帧率 A/B 时消除图片淡入期间的 opacity 合成层。
  static Duration resolveFadeInDuration({
    required ImageType type,
    required Duration? configured,
    bool? disableFade,
  }) {
    if (disableFade ?? UiGpuFlags.zeroImageFade) {
      return Duration.zero;
    }
    return configured ??
        (type == ImageType.avatar
            ? avatarFadeInDuration
            : defaultFadeInDuration);
  }

  @override
  Widget build(BuildContext context) {
    final isEmote = type == .emote;
    final isAvatar = type == .avatar;
    if (src?.isNotEmpty == true) {
      Widget child = _buildImage(context, isEmote: isEmote, isAvatar: isAvatar);
      if (isEmote) {
        return child;
      } else if (isAvatar) {
        return ClipOval(child: child);
      } else if (borderRadius == BorderRadius.zero) {
        // 零圆角无需 ClipRRect（裁到矩形边界对图像无视觉影响），
        // 省掉每个图片一个 RenderClipRRect 与一次 clip op；
        // 需要圆角的调用方（如推荐页封面遮罩方案）可自行在父级裁剪。
        return child;
      } else {
        return ClipRRect(borderRadius: borderRadius, child: child);
      }
    } else {
      return placeHolder?.call() ??
          _placeholder(context, isEmote: isEmote, isAvatar: isAvatar);
    }
  }

  Widget _buildImage(
    BuildContext context, {
    required bool isEmote,
    required bool isAvatar,
  }) {
    return CachedNetworkImage(
      gaplessPlayback: true,
      isCacheWidth: isCacheWidth,
      imageUrl: ImageUtils.thumbnailUrl(src, quality: quality),
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      fadeInDuration: effectiveFadeInDuration,
      filterQuality: .low,
      placeholder: (_, _) => placeHolder != null
          ? placeHolder!()
          : _placeholder(context, isEmote: isEmote, isAvatar: isAvatar),
      errorBuilder: (_, _, _) =>
          _placeholder(context, isEmote: isEmote, isAvatar: isAvatar),
      colorBlendMode: colorBlendMode ?? (reduce ? .modulate : null),
      color: color ?? (reduce ? reduceLuxColor : null),
    );
  }

  Widget _placeholder(
    BuildContext context, {
    required bool isEmote,
    required bool isAvatar,
  }) {
    return Container(
      width: width,
      height: height,
      clipBehavior: isEmote ? .none : .antiAlias,
      decoration: BoxDecoration(
        shape: isAvatar ? .circle : .rectangle,
        color: ColorScheme.of(context).onInverseSurface.withValues(alpha: 0.4),
        borderRadius: isEmote || isAvatar ? null : borderRadius,
      ),
      child: Image.asset(
        gaplessPlayback: true,
        isAvatar ? Assets.avatarPlaceHolder : Assets.loading,
        width: width,
        height: height,
        cacheWidth: width?.cacheSize(context),
        colorBlendMode: reduce ? .modulate : null,
        color: reduce ? reduceLuxColor : null,
      ),
    );
  }
}
