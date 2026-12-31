import 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

export 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart'
    show PiliSmoothScrollController, kPiliWheelMotion;

/// 为 PiliPlus 创建滚动控制器。
///
/// - 默认（含 Windows）：返回普通 [ScrollController]，走 Flutter 原生滚轮。
///   自定义弹簧滚轮曾导致真实 Windows 鼠标滚轮在首页/热门/视频右栏等
///   `CommonController` 页面完全不动，因此改为 opt-in。
/// - 仅当进程环境变量 `PILIPLUS_SMOOTH_SCROLL=1|true|on|yes`（或测试显式传
///   [smoothScroll]=true）且平台为 Windows 时，返回
///   [PiliSmoothScrollController]：基于 flutter_smooth_wheel_scroll 0.1.7 核心并
///   修正反向滚动旧速度残留；仅鼠标滚轮使用 180ms 临界阻尼弹簧，Ticker 被静音时
///   自动回退原生 pointerScroll。
/// - 其他平台（含 Web）：始终返回普通 [ScrollController]。
///
/// [isWindows] 仅用于测试注入，默认取当前平台。
ScrollController newPiliScrollController({
  bool? isWindows,
  bool? smoothScroll,
}) {
  final windows =
      isWindows ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);
  if (!windows) {
    return ScrollController();
  }
  final enabled = smoothScroll ?? piliSmoothWheelEnabled();
  if (!enabled) {
    return ScrollController();
  }
  return PiliSmoothScrollController(motion: kPiliWheelMotion);
}
