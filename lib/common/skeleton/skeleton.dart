import 'package:material_ui/material_ui.dart';

/// 骨架屏占位容器：默认静态占位。
///
/// 旧实现对每个 [Skeleton] 创建独立 AnimationController.repeat，每帧
/// setState 重建并通过 ShaderMask 做扫光；首页网格（10 个）与评论骨架
/// （VideoReplySkeleton 多条）同时存在时，每帧都有 n 次重建与 n 次着色器
/// 重绘，保活页在后台也持续消耗。
///
/// 现在不创建 Ticker、不逐帧 setState、不使用 ShaderMask；各骨架组件自身
/// 绘制的骨架块颜色、尺寸和布局与旧版完全一致，不会产生布局跳动。
class Skeleton extends StatelessWidget {
  const Skeleton({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
