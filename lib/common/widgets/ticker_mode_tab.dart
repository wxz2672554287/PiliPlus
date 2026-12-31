import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

/// 用 [Listenable]（TabController / ValueNotifier 等）驱动 TickerMode：
/// 仅当 [enabled] 返回 true 时当前页的动画 Ticker 才运行。
/// 用于保活页面的后台静音；仅负责动画 Ticker，阻塞滚轮的 [TickerMode] 误伤
/// 应由平滑滚轮的独立 Ticker 规避。
class ListenableTickerMode extends StatelessWidget {
  const ListenableTickerMode({
    super.key,
    required this.listenable,
    required this.enabled,
    required this.child,
  });

  final Listenable listenable;
  final bool Function() enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, child) => TickerMode(
        enabled: enabled(),
        child: child!,
      ),
      child: child,
    );
  }
}

/// 用 GetX 可观察量驱动 TickerMode（[enabled] 内读取 Rx.value）。
class ObxTickerMode extends StatelessWidget {
  const ObxTickerMode({
    super.key,
    required this.enabled,
    required this.child,
  });

  final bool Function() enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => TickerMode(
        enabled: enabled(),
        child: child,
      ),
    );
  }
}
