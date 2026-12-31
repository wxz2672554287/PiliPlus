import 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

export 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart'
    show PiliSmoothScrollController, kPiliWheelMotion;

/// 为 PiliPlus 创建滚动控制器。
///
/// - Windows 桌面：返回 [PiliSmoothScrollController]（基于
///   flutter_smooth_wheel_scroll 0.1.7 的核心并修正了反向滚动的旧速度残留），
///   仅鼠标滚轮（[PointerDeviceKind.mouse] 的 PointerScrollEvent）使用
///   180ms 临界阻尼弹簧动画；触控板/触摸/拖拽/键盘/程序化跳转保持原生行为。
/// - 其他平台（含 Web）：返回普通 [ScrollController]，不做任何平滑。
///
/// [isWindows] 仅用于测试注入，默认取当前平台。
ScrollController newPiliScrollController({bool? isWindows}) {
  final windows =
      isWindows ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);
  if (!windows) {
    return ScrollController();
  }
  return PiliSmoothScrollController(motion: kPiliWheelMotion);
}
