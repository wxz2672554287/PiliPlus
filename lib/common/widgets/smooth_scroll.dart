import 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

export 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart'
    show PiliSmoothScrollController, kPiliWheelMotion;

/// 为 PiliPlus 创建滚动控制器。
///
/// - Windows 桌面默认返回 [PiliSmoothScrollController]：基于
///   flutter_smooth_wheel_scroll 0.1.7 核心并修正反向滚动旧速度残留；仅鼠标
///   滚轮使用 140ms 临界阻尼弹簧，单刻度连续插值而非按格瞬跳；动画使用不继承
///   TickerMode 的独立 Ticker，并保留 64ms 无 tick 的原生回退。
/// - 可用进程环境变量 `PILIPLUS_SMOOTH_SCROLL=0|false|off|no`（或测试显式传
///   [smoothScroll]=false）临时切回原生滚轮做 A/B。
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
