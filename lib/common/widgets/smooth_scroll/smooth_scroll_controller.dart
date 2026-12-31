// 基于 flutter_smooth_wheel_scroll 0.1.7 的 smooth_scroll_controller.dart
// （MIT License，Copyright (c) 2026 Ki Hyun Park，许可全文见同目录 LICENSE）。
//
// 本地修正（PiliPlus）：
// 1. 反向滚动时清零旧方向速度：原包 retarget 保留速度，快速下滚后立刻上滚会
//    沿旧方向继续滑行一段（快速滚动时可达数十像素），体感“粘滞、反向不生效”。
//    现在新事件方向与当前速度相反时以 v=0 从当前位置重新起步，立即反向。
// 2. PointerScrollRecord 只在同一事件对象仍为最新时清空，避免连续事件下误清。
// 3. 其余行为（目标累加、边界钳制、范围变化收敛、仅鼠标 PointerScrollEvent
//    平滑、触控板/触摸直通、拖拽/jumpTo/animateTo 中断）与原包一致。

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_smooth_wheel_scroll/flutter_smooth_wheel_scroll.dart'
    show CurveWheelMotion, LerpWheelMotion, SpringWheelMotion, WheelMotion;

import 'package:PiliPlus/utils/perf/runtime_env.dart';

/// 平滑滚轮默认开启（Windows）。仅进程环境变量
/// `PILIPLUS_SMOOTH_SCROLL=0|false|off|no` 可关闭，便于 A/B 对照原生滚轮；
/// 未设置或设为 `1|true|on|yes` 时均启用。
const String kPiliSmoothScrollEnv = 'PILIPLUS_SMOOTH_SCROLL';

/// 测试注入用：非 null 时覆盖环境变量判断（默认 null，生产恒读环境变量）。
/// 使用后必须在测试 tearDown 恢复 null。
bool? debugPiliSmoothWheelOverride;

/// 测试注入用：为 true 时不启动动画 Ticker，用于验证 64ms 无 tick 的原生回退。
bool debugPiliWheelDisableTicker = false;

/// 可选真机埋点：`PILIPLUS_SMOOTH_DIAG=1` 时前 8 次滚轮输入打印
/// vsync.muted / TickerMode / framesEnabled / delta，默认关闭、不影响生产。
final bool _smoothDiagEnabled = () {
  final v = readRuntimeEnv('PILIPLUS_SMOOTH_DIAG');
  return v != null && (v.trim() == '1' || v.trim().toLowerCase() == 'true');
}();
int _smoothDiagCount = 0;

bool piliSmoothWheelEnabled() {
  final override = debugPiliSmoothWheelOverride;
  if (override != null) return override;
  final value = readRuntimeEnv(kPiliSmoothScrollEnv);
  if (value == null) return true;
  return switch (value.trim().toLowerCase()) {
    '0' || 'false' || 'off' || 'no' => false,
    _ => true,
  };
}

/// 应用统一的鼠标滚轮弹簧参数：140ms、临界阻尼（bounce=0）。
/// 180Hz 下 42ms 到 55%、87ms 到 90%、约 120ms 到 97%，比旧 180ms
/// 明显更跟手，同时仍覆盖约 25 帧，避免瞬跳跳变。
const Duration kPiliWheelDuration = Duration(milliseconds: 140);
const double kPiliWheelBounce = 0.0;

/// 应用统一的鼠标滚轮弹簧：180ms、临界阻尼（bounce=0）。
const WheelMotion kPiliWheelMotion = WheelMotion.spring(
  duration: kPiliWheelDuration,
  bounce: kPiliWheelBounce,
);

/// 记录最近一次经由 [GestureBinding] 路由的 PointerScrollEvent，
/// 用于判断滚动输入是否来自鼠标滚轮。与包内实现一致，仅清空逻辑更严格。
abstract final class _PointerScrollRecord {
  static int _positions = 0;
  static PointerScrollEvent? event;

  static void attach() {
    if (_positions++ == 0) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_record);
    }
  }

  static void detach() {
    if (--_positions == 0) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_record);
      event = null;
    }
  }

  static void _record(PointerEvent routed) {
    if (routed is! PointerScrollEvent) return;
    event = routed;
    scheduleMicrotask(() {
      if (identical(event, routed)) event = null;
    });
  }
}

/// 平滑鼠标滚轮的 [ScrollController]（PiliPlus 修正版）。
///
/// 只有来自 [PointerDeviceKind.mouse] 的 PointerScrollEvent 才走弹簧动画；
/// 其他输入（触控板、触摸、拖拽、键盘、jumpTo/animateTo、滚动条）保持
/// Flutter 原生行为。
class PiliSmoothScrollController extends ScrollController {
  PiliSmoothScrollController({
    super.initialScrollOffset,
    super.keepScrollOffset,
    super.debugLabel,
    super.onAttach,
    super.onDetach,
    this.motion = kPiliWheelMotion,
  });

  /// 滚轮动画曲线；支持运行时替换（下一次滚轮输入生效）。
  WheelMotion motion;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _PiliSmoothScrollPosition(
      controller: this,
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

class _PiliSmoothScrollPosition extends ScrollPositionWithSingleContext {
  _PiliSmoothScrollPosition({
    required this.controller,
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  }) {
    _PointerScrollRecord.attach();
  }

  final PiliSmoothScrollController controller;

  @override
  void pointerScroll(double delta) {
    final motion = controller.motion;
    final kind = _PointerScrollRecord.event?.kind;
    if (delta == 0.0 ||
        _isInstant(motion) ||
        (kind != null && kind != PointerDeviceKind.mouse)) {
      super.pointerScroll(delta);
      return;
    }
    if (_smoothDiagEnabled && _smoothDiagCount < 8) {
      _smoothDiagCount++;
      try {
        final probe = context.vsync.createTicker(_noopTick);
        final vsyncMuted = probe.muted;
        probe.dispose();
        final ctx = context.notificationContext;
        final tickerMode = ctx == null
            ? null
            : TickerMode.valuesOf(ctx).enabled;
        debugPrint(
          '[SMOOTH_DIAG] delta=$delta pixels=$pixels vsyncMuted=$vsyncMuted '
          'tickerMode=$tickerMode framesEnabled=${SchedulerBinding.instance.framesEnabled}',
        );
      } catch (_) {}
    }
    // 仅当调度器当前不产生帧（应用后台暂停等）时才直接原生跳转；
    // 页面级 TickerMode 静音不再阻止平滑动画：activity 用独立 Ticker，
    // 不继承 Scrollable 的 TickerMode，见 PiliWheelMotionActivity。
    if (!SchedulerBinding.instance.framesEnabled) {
      if (activity is _PiliWheelMotionActivity) {
        goIdle();
      }
      super.pointerScroll(delta);
      return;
    }

    final current = activity;
    final animating = current is _PiliWheelMotionActivity;
    final base = animating ? current.target : pixels;
    final target = (base + delta).clamp(minScrollExtent, maxScrollExtent);
    if (animating ? target == current.target : target == pixels) {
      if (animating) _passToAncestor(delta);
      return;
    }

    if (animating) {
      // 反向：新事件方向与当前速度相反时丢弃旧方向动量，立即朝新目标。
      final reverse =
          current.velocity != 0.0 && delta.sign != current.velocity.sign;
      current.retarget(target, motion, resetVelocity: reverse);
    } else {
      beginActivity(
        _PiliWheelMotionActivity(
          this,
          motion: motion,
          target: target,
          onStalled: _onWheelStalled,
        ),
      );
    }
    updateUserScrollDirection(
      delta > 0.0 ? ScrollDirection.reverse : ScrollDirection.forward,
    );
  }

  @override
  void correctBy(double correction) {
    super.correctBy(correction);
    final current = activity;
    if (current is _PiliWheelMotionActivity) current.shift(correction);
  }

  static void _noopTick(Duration _) {}

  /// 无动画帧到达时的原生回退：按剩余目标位移直接 pointerScroll。
  void _onWheelStalled(double remaining) {
    if (remaining == 0.0) return;
    super.pointerScroll(remaining);
  }

  /// 把滚轮 delta 交给最近的外层滚动视图（与 [Scrollable] 一致）。
  void _passToAncestor(double delta) {
    final origin = context.notificationContext;
    final originBox = origin?.findRenderObject();
    if (origin == null || originBox == null) return;
    final raw = axisDirectionIsReversed(axisDirection) ? -delta : delta;

    for (
      var scrollable = origin.findAncestorStateOfType<ScrollableState>();
      scrollable != null;
      scrollable = scrollable.context.findAncestorStateOfType<ScrollableState>()
    ) {
      final position = scrollable.position;
      if (position == this ||
          position.axis != axis ||
          !_isRenderAncestor(
            scrollable.context.findRenderObject(),
            originBox,
          ) ||
          !position.physics.shouldAcceptUserOffset(position)) {
        continue;
      }
      final ancestorDelta = axisDirectionIsReversed(position.axisDirection)
          ? -raw
          : raw;
      final ancestorTarget = (position.pixels + ancestorDelta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (ancestorTarget != position.pixels) {
        position.pointerScroll(ancestorDelta);
        return;
      }
    }
  }

  static bool _isRenderAncestor(RenderObject? ancestor, RenderObject node) {
    for (RenderObject? n = node; n != null; n = n.parent) {
      if (n == ancestor) return true;
    }
    return false;
  }

  static bool _isInstant(WheelMotion motion) => switch (motion) {
    SpringWheelMotion(:final duration) => duration == Duration.zero,
    CurveWheelMotion(:final duration) => duration == Duration.zero,
    LerpWheelMotion(:final timeConstant) => timeConstant == Duration.zero,
  };

  @override
  void dispose() {
    _PointerScrollRecord.detach();
    super.dispose();
  }
}

class _PiliWheelMotionActivity extends ScrollActivity {
  _PiliWheelMotionActivity(
    ScrollPositionWithSingleContext super.delegate, {
    required WheelMotion motion,
    required double target,
    required this.onStalled,
  }) : _motion = motion,
       _follower = _PiliFollower.of(
         motion,
         x: delegate.pixels,
         v: 0.0,
         target: target,
       ) {
    // 关键：使用独立 Ticker，而不是 context.vsync（ScrollableState）。
    // ScrollableState 的 Ticker 受祖先 TickerMode 控制；一旦页面被某个
    // TickerMode(enabled:false) 包裹（保活页、路由叠层、TabBarView 切换残留等），
    // 在该 Ticker 上启动的弹簧将永远收不到 tick，滚轮事件被消费但像素不动。
    // 独立 Ticker 只依赖 SchedulerBinding 的帧调度，不受 TickerMode 影响；
    // 生命周期由本 activity 的 dispose 管理（路由销毁/位置释放时同步 dispose）。
    _ticker = Ticker(_tick, debugLabel: 'PiliSmoothWheel');
    if (!debugPiliWheelDisableTicker) {
      _ticker.start();
    }
    // 兜底：若 64ms 内一次 tick 都没发生（帧被禁用/调度异常），回退原生跳转，
    // 保证真实滚轮至少不会“完全不动”。正常 140ms 弹簧在 4 帧内已有 tick。
    _watchdog = Timer(const Duration(milliseconds: 64), _checkStalled);
  }

  ScrollMetrics get metrics => delegate as ScrollMetrics;

  late final Ticker _ticker;
  Timer? _watchdog;
  final void Function(double remaining) onStalled;
  int _tickCount = 0;
  bool _disposed = false;
  WheelMotion _motion;
  _PiliFollower _follower;
  Duration _last = Duration.zero;

  double get target => _follower.target;

  /// 移向 [target]；[resetVelocity] 为真时丢弃旧方向速度（反向立即生效）。
  void retarget(
    double target,
    WheelMotion motion, {
    bool resetVelocity = false,
  }) {
    _motion = motion;
    _follower = _PiliFollower.of(
      motion,
      x: _follower.x,
      v: resetVelocity ? 0.0 : _follower.v,
      target: target,
    );
  }

  void shift(double delta) => _follower.shift(delta);

  @override
  void applyNewDimensions() {
    final target = this.target.clamp(
      metrics.minScrollExtent,
      metrics.maxScrollExtent,
    );
    if (target != this.target) retarget(target, _motion);
  }

  void _checkStalled() {
    if (_disposed || _tickCount > 0) return;
    if (delegate is ScrollPosition && !(delegate as ScrollPosition).hasPixels) {
      delegate.goIdle();
      return;
    }
    final remaining = target - metrics.pixels;
    delegate.goIdle();
    onStalled(remaining);
  }

  void _tick(Duration elapsed) {
    _tickCount++;
    if (_tickCount == 1) {
      _watchdog?.cancel();
      _watchdog = null;
    }
    final dt =
        (elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;

    final done = _follower.advance(dt);
    final x = _follower.x;
    final clamped = x.clamp(metrics.minScrollExtent, metrics.maxScrollExtent);
    final overscroll = delegate.setPixels(clamped);

    if (clamped != x || overscroll != 0.0) {
      delegate.goIdle();
    } else if (done) {
      delegate.goBallistic(0.0);
    }
  }

  @override
  bool get shouldIgnorePointer => false;

  @override
  bool get isScrolling => true;

  @override
  double get velocity => _follower.v;

  @override
  void dispose() {
    _disposed = true;
    _watchdog?.cancel();
    _watchdog = null;
    _ticker.dispose();
    super.dispose();
  }
}

sealed class _PiliFollower {
  _PiliFollower({required this.x, required this.v, required this.target});

  factory _PiliFollower.of(
    WheelMotion motion, {
    required double x,
    required double v,
    required double target,
  }) => switch (motion) {
    SpringWheelMotion() => _PiliSpringFollower(
      motion,
      x: x,
      v: v,
      target: target,
    ),
    CurveWheelMotion() => _PiliCurveFollower(
      motion,
      x: x,
      v: v,
      target: target,
    ),
    LerpWheelMotion() => _PiliLerpFollower(motion, x: x, v: v, target: target),
  };

  static const tolerance = Tolerance(distance: 0.5, velocity: 10.0);

  double x;
  double v;
  double target;

  @mustCallSuper
  void shift(double delta) {
    x += delta;
    target += delta;
  }

  bool advance(double dt) {
    final done = step(dt);
    if (done) {
      x = target;
      v = 0.0;
    }
    return done;
  }

  bool step(double dt);
}

class _PiliSpringFollower extends _PiliFollower {
  _PiliSpringFollower(
    SpringWheelMotion motion, {
    required super.x,
    required super.v,
    required super.target,
  }) : _simulation = SpringSimulation(
         SpringDescription.withDurationAndBounce(
           duration: motion.duration,
           bounce: motion.bounce,
         ),
         x,
         target,
         v,
         tolerance: _PiliFollower.tolerance,
       );

  final SpringSimulation _simulation;
  double _t = 0.0;
  double _offset = 0.0;

  @override
  void shift(double delta) {
    super.shift(delta);
    _offset += delta;
  }

  @override
  bool step(double dt) {
    _t += dt;
    x = _offset + _simulation.x(_t);
    v = _simulation.dx(_t);
    return _simulation.isDone(_t);
  }
}

class _PiliCurveFollower extends _PiliFollower {
  _PiliCurveFollower(
    this.motion, {
    required super.x,
    required super.v,
    required super.target,
  }) : _from = x;

  final CurveWheelMotion motion;
  double _from;
  double _t = 0.0;

  @override
  void shift(double delta) {
    super.shift(delta);
    _from += delta;
  }

  @override
  bool step(double dt) {
    _t += dt;
    final seconds =
        motion.duration.inMicroseconds / Duration.microsecondsPerSecond;
    final progress = (_t / seconds).clamp(0.0, 1.0);
    final next = _from + (target - _from) * motion.curve.transform(progress);
    v = dt > 0.0 ? (next - x) / dt : v;
    x = next;
    return progress == 1.0;
  }
}

class _PiliLerpFollower extends _PiliFollower {
  _PiliLerpFollower(
    this.motion, {
    required super.x,
    required super.v,
    required super.target,
  });

  final LerpWheelMotion motion;

  @override
  bool step(double dt) {
    final tau =
        motion.timeConstant.inMicroseconds / Duration.microsecondsPerSecond;
    final next = x + (target - x) * (1 - math.exp(-dt / tau));
    v = dt > 0.0 ? (next - x) / dt : v;
    x = next;
    return (target - x).abs() < _PiliFollower.tolerance.distance;
  }
}
