import 'dart:async';
import 'dart:math' as math;

import 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart'
    show kPiliWheelBounce, kPiliWheelDuration, piliSmoothWheelEnabled;
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 嵌套滚动（NestedScrollView / ExtendedNestedScrollView）的两个控制器。
///
/// [innerPositions] 用于在 ExtendedNestedScrollView(onlyOneScrollInBody: true)
/// 下只取当前可见的内层位置；不传时使用 [inner] 的全部位置。
class NestedScrollHandle {
  const NestedScrollHandle({
    required this.outer,
    required this.inner,
    this.innerPositions,
  });

  final ScrollController outer;
  final ScrollController inner;
  final Iterable<ScrollPosition> Function()? innerPositions;

  Iterable<ScrollPosition> get activeInnerPositions =>
      (innerPositions?.call() ?? inner.positions)
          .where((p) => p.hasPixels && p.hasContentDimensions)
          .toList(growable: false);
}

/// 为嵌套滚动视图提供可取消、可反向的鼠标滚轮弹簧驱动。
///
/// 普通 ScrollController 的平滑只接管普通 Scrollable；NestedScrollView 的滚轮
/// 由 coordinator 处理（直接瞬跳）。这里在 sliver 命中测试路径中抢先注册
/// [PointerSignalResolver]（早于 Scrollable 的 Listener），用弹簧驱动外层
/// （头部展开/收起）与当前内层（评论区）的组合偏移，并直接写入嵌套位置：
///
/// - 新滚轮 delta 累加到当前动画目标；反向立即清零旧方向速度（不粘滞）。
/// - 拖拽 / jumpTo / refresh / 程序化滚动改变位置时，下一帧检测到偏差即
///   放弃旧动画，不覆盖用户操作。
/// - 滚动范围变化（刷新、收起、内容增减）时目标自动收敛到新边界。
/// - 只处理鼠标（[PointerDeviceKind.mouse]）的竖直 PointerScrollEvent；
///   触控板 / 触摸直通原生嵌套逻辑。
class NestedSmoothWheelDriver {
  NestedSmoothWheelDriver({required this.resolve}) {
    // 与 PiliSmoothScrollController 一样使用独立 Ticker：不继承祖先
    // TickerMode，避免视频/动态详情被路由叠层或保活页静音后嵌套滚轮被
    // 消费却不动。动画生命周期由本 driver 的 _finish/dispose 管理。
    _ticker = Ticker(_tick, debugLabel: 'PiliNestedSmoothWheel');
  }

  /// 每次滚轮事件 / tick 时解析当前嵌套控制器；页面销毁或未挂载时返回 null。
  final NestedScrollHandle? Function() resolve;

  late final Ticker _ticker;
  Timer? _watchdog;
  int _tickCount = 0;

  static final SpringDescription _spring =
      SpringDescription.withDurationAndBounce(
        duration: kPiliWheelDuration,
        bounce: kPiliWheelBounce,
      );

  static const Tolerance _tolerance = Tolerance(
    distance: 0.5,
    velocity: 10.0,
  );

  bool _active = false;
  double _x = 0.0;
  double _v = 0.0;
  double _target = 0.0;
  double _t = 0.0;
  double? _lastApplied;
  SpringSimulation? _simulation;
  Duration _lastTickElapsed = Duration.zero;
  ScrollDirection _userScrollDirection = ScrollDirection.idle;
  final Set<ScrollPosition> _scrollNotifiedPositions = <ScrollPosition>{};
  bool _scrollStateSyncScheduled = false;

  bool get isAnimating => _active;

  /// 当前动画目标（组合偏移）。仅供测试观察。
  double get target => _target;

  /// 在命中的 sliver（先于 Scrollable 的 Listener）调用。
  void handlePointerSignal(PointerScrollEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    if (event.scrollDelta.dy == 0.0) return;
    // 应用后台等调度器不产帧时不注册 resolver，让事件走原生嵌套路径。
    if (!SchedulerBinding.instance.framesEnabled) return;
    final handle = resolve();
    if (handle == null) return;
    if (handle.outer.positions.isEmpty ||
        handle.inner.positions.isEmpty ||
        handle.activeInnerPositions.isEmpty) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, _onScroll);
  }

  void _onScroll(PointerSignalEvent event) {
    final scroll = event as PointerScrollEvent;
    final delta = scroll.scrollDelta.dy;
    final handle = resolve();
    if (handle == null) return;
    final metrics = _readMetrics(handle);
    if (metrics == null) return;

    final outer = metrics.outer;
    final inner = metrics.inner;
    final total = metrics.total;
    final actual = _combinedOffset(outer, inner);

    // 外部滚动（拖拽 / 跳转 / 刷新）改变了位置：放弃旧动画，从实际位置起步。
    if (_active) {
      final expected = _lastApplied;
      if (expected == null || (actual - expected).abs() > 1.0) {
        _cancel();
      }
    }
    if (!_active) {
      _x = actual.clamp(0.0, total);
      _target = _x;
      _v = 0.0;
    }

    final previousTarget = _target.clamp(0.0, total);
    final newTarget = (previousTarget + delta).clamp(0.0, total);
    if (newTarget == previousTarget) {
      // 已经在边界：消费事件，避免内层位置瞬跳或传给平台。
      scroll.respond(allowPlatformDefault: false);
      return;
    }
    if (newTarget == actual && !_active) {
      scroll.respond(allowPlatformDefault: false);
      return;
    }

    // 反向：清零旧方向速度，立即朝新目标（不留旧方向惯性）。
    if (_active && _v != 0.0 && delta.sign != _v.sign) {
      _v = 0.0;
    }
    _target = newTarget;
    _t = 0.0;
    _simulation = SpringSimulation(
      _spring,
      _x,
      _target,
      _v,
      tolerance: _tolerance,
    );
    _notifyUserScroll(
      handle,
      delta < 0 ? ScrollDirection.forward : ScrollDirection.reverse,
    );
    if (!_active) {
      _active = true;
      _lastApplied = actual;
      _lastTickElapsed = Duration.zero;
      _tickCount = 0;
      _ticker.start();
      // 64ms 内无 tick 时把当前目标直接落到嵌套位置，保证滚轮不失效。
      _watchdog?.cancel();
      _watchdog = Timer(const Duration(milliseconds: 64), _checkStalled);
    }
    scroll.respond(allowPlatformDefault: false);
  }

  void _checkStalled() {
    if (!_active || _tickCount > 0) return;
    final handle = resolve();
    final metrics = handle == null ? null : _readMetrics(handle);
    if (handle != null && metrics != null) {
      final next = _target.clamp(0.0, metrics.total);
      _apply(handle, metrics.outer, metrics.outerMax, next);
      _lastApplied = next;
    }
    _finish();
  }

  void _tick(Duration elapsed) {
    if (!_active) {
      _ticker.stop();
      return;
    }
    _tickCount++;
    if (_tickCount == 1) {
      _watchdog?.cancel();
      _watchdog = null;
    }
    final dt =
        (elapsed - _lastTickElapsed).inMicroseconds /
        Duration.microsecondsPerSecond;
    _lastTickElapsed = elapsed;

    final handle = resolve();
    if (handle == null) {
      _cancel();
      return;
    }
    final metrics = _readMetrics(handle);
    if (metrics == null) {
      _cancel();
      return;
    }
    final outer = metrics.outer;
    final total = metrics.total;

    final actual = _combinedOffset(outer, metrics.inner);
    final expected = _lastApplied;
    if (expected != null && (actual - expected).abs() > 1.0) {
      // 拖拽 / jumpTo / 刷新等外部滚动接管：停止，不覆盖。
      _cancel();
      return;
    }

    // 滚动范围变化：目标与位置收敛到新边界。
    final clampedTarget = _target.clamp(0.0, total);
    if (clampedTarget != _target) {
      _target = clampedTarget;
      _t = 0.0;
      _simulation = SpringSimulation(
        _spring,
        _x,
        _target,
        _v,
        tolerance: _tolerance,
      );
    }

    _t += dt < 0 ? 0 : dt;
    final simulation = _simulation!;
    _x = simulation.x(_t);
    _v = simulation.dx(_t);
    final done = simulation.isDone(_t);
    if (done) {
      _x = _target;
      _v = 0.0;
    }

    final next = _x.clamp(0.0, total);
    _apply(handle, outer, metrics.outerMax, next);
    _lastApplied = next;

    if (done) {
      _finish();
    }
  }

  void _apply(
    NestedScrollHandle handle,
    ScrollPosition outer,
    double outerMax,
    double x,
  ) {
    if (_userScrollDirection != ScrollDirection.idle) {
      // 同步中途新进入 active 的内层 position（只发新 position，不重复发方向）。
      _notifyUserScroll(handle, _userScrollDirection);
    }
    final outerTarget = math.min(x, outerMax);
    final innerTarget = math.max(0.0, x - outerMax);
    _localJumpTo(outer, outer.minScrollExtent + outerTarget);
    for (final position in handle.activeInnerPositions) {
      _localJumpTo(position, position.minScrollExtent + innerTarget);
    }
    _scheduleScrollStateSync(handle);
  }

  void _finish() {
    _active = false;
    _v = 0.0;
    _simulation = null;
    _lastApplied = null;
    _watchdog?.cancel();
    _watchdog = null;
    if (_ticker.isActive) _ticker.stop();
    _endUserScroll();
  }

  void _cancel() => _finish();

  void dispose() {
    _finish();
    _ticker.dispose();
  }

  static void _localJumpTo(ScrollPosition position, double value) {
    if (position.pixels == value) return;
    // NestedScrollPosition（Flutter 内置与 extended_nested_scroll_view 各自
    // 的私有实现）都公开了 localJumpTo；这里避免依赖其私有类型。
    final dynamic target = position;
    target.localJumpTo(value);
  }

  static Iterable<ScrollPosition> _positionsOf(
    NestedScrollHandle handle,
  ) sync* {
    yield* handle.outer.positions;
    yield* handle.activeInnerPositions;
  }

  /// 同步用户滚动方向与 isScrollingNotifier，语义对齐原生
  /// `_NestedScrollCoordinator.pointerScroll`：方向变化时对 outer 与
  /// activeInnerPositions 补发 didUpdateScrollDirection（UserScrollNotification），
  /// 动画期间通知器保持 true；同方向不重复发通知，避免每帧噪声。
  void _notifyUserScroll(NestedScrollHandle handle, ScrollDirection direction) {
    if (direction == ScrollDirection.idle) return;
    final directionChanged = _userScrollDirection != direction;
    _userScrollDirection = direction;
    for (final position in _positionsOf(handle)) {
      final isNewPosition = _scrollNotifiedPositions.add(position);
      if (directionChanged || isNewPosition) {
        position.didUpdateScrollDirection(direction);
      }
      if (!position.isScrollingNotifier.value) {
        position.isScrollingNotifier.value = true;
      }
    }
  }

  /// extended_nested_scroll_view 的内层 position 在布局阶段
  /// （IdleScrollActivity.applyNewDimensions -> goBallistic）会用 Idle 活动
  /// 重置 isScrollingNotifier；在帧末确认一次滚动状态，保证动画期间保持 true。
  /// 方向未变化时只补通知器，不重复发 UserScrollNotification。
  void _scheduleScrollStateSync(NestedScrollHandle handle) {
    if (_scrollStateSyncScheduled) return;
    _scrollStateSyncScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scrollStateSyncScheduled = false;
      if (!_active) return;
      final direction = _userScrollDirection;
      if (direction == ScrollDirection.idle) return;
      try {
        _notifyUserScroll(handle, direction);
      } catch (_) {
        // position 在帧回调前被销毁时忽略。
      }
    });
  }

  void _endUserScroll() {
    final positions = _scrollNotifiedPositions.toList(growable: false);
    _scrollNotifiedPositions.clear();
    final hadDirection = _userScrollDirection != ScrollDirection.idle;
    _userScrollDirection = ScrollDirection.idle;
    if (positions.isEmpty) return;
    for (final position in positions) {
      try {
        // 外部拖拽接管时 position 的用户方向已非 idle，不能把它的状态改回 idle。
        // 用公开的 userScrollDirection，避免访问 protected 的 activity。
        if (position.userScrollDirection != ScrollDirection.idle) continue;
        if (position.isScrollingNotifier.value) {
          position.isScrollingNotifier.value = false;
        }
        if (hadDirection) {
          position.didUpdateScrollDirection(ScrollDirection.idle);
        }
      } catch (_) {
        // position 可能随页面销毁已 dispose，忽略。
      }
    }
  }

  static _NestedMetrics? _readMetrics(NestedScrollHandle handle) {
    if (!handle.outer.hasClients || !handle.inner.hasClients) return null;
    final outer = handle.outer.positions.first;
    final inners = handle.activeInnerPositions;
    if (inners.isEmpty) return null;
    final inner = inners.first;
    if (!outer.hasPixels ||
        !outer.hasContentDimensions ||
        !inner.hasPixels ||
        !inner.hasContentDimensions) {
      return null;
    }
    final outerMax = math.max(
      0.0,
      outer.maxScrollExtent - outer.minScrollExtent,
    );
    final innerMax = math.max(
      0.0,
      inner.maxScrollExtent - inner.minScrollExtent,
    );
    return (
      outer: outer,
      inner: inner,
      outerMax: outerMax,
      innerMax: innerMax,
      total: outerMax + innerMax,
    );
  }

  static double _combinedOffset(
    ScrollPosition outer,
    ScrollPosition inner,
  ) {
    final outerOffset = outer.pixels - outer.minScrollExtent;
    final innerOffset = inner.pixels - inner.minScrollExtent;
    return math.max(0.0, outerOffset) + math.max(0.0, innerOffset);
  }
}

typedef _NestedMetrics = ({
  ScrollPosition outer,
  ScrollPosition inner,
  double outerMax,
  double innerMax,
  double total,
});

/// 为嵌套滚动子树提供 [NestedSmoothWheelDriver]。
///
/// 两种用法：
/// 1. 包裹 ExtendedNestedScrollView 或自定义 NestedScrollView，传
///    [controllers] 从 GlobalKey 解析 outer/inner 控制器；
/// 2. 作为 Flutter 内置 NestedScrollView.body 的直接子节点且不传
///    [controllers]，自动从祖先 [NestedScrollViewState] 解析。
class SmoothNestedScrollScope extends StatefulWidget {
  const SmoothNestedScrollScope({
    super.key,
    this.controllers,
    required this.child,
  });

  final NestedScrollHandle? Function()? controllers;
  final Widget child;

  static NestedSmoothWheelDriver? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_SmoothNestedScrollInherited>()
        ?.driver;
  }

  @override
  State<SmoothNestedScrollScope> createState() =>
      _SmoothNestedScrollScopeState();
}

class _SmoothNestedScrollScopeState extends State<SmoothNestedScrollScope> {
  NestedScrollViewState? _standardState;
  late final NestedSmoothWheelDriver _driver;

  @override
  void initState() {
    super.initState();
    _driver = NestedSmoothWheelDriver(resolve: _resolve);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.controllers == null) {
      _standardState = context.findAncestorStateOfType<NestedScrollViewState>();
    }
  }

  @override
  void didUpdateWidget(SmoothNestedScrollScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controllers == null && _standardState == null) {
      _standardState = context.findAncestorStateOfType<NestedScrollViewState>();
    }
  }

  NestedScrollHandle? _resolve() {
    if (widget.controllers != null) return widget.controllers!();
    final state = _standardState;
    if (state == null) return null;
    return NestedScrollHandle(
      outer: state.outerController,
      inner: state.innerController,
    );
  }

  @override
  void dispose() {
    _driver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _SmoothNestedScrollInherited(
      driver: _driver,
      child: widget.child,
    );
  }
}

class _SmoothNestedScrollInherited extends InheritedWidget {
  const _SmoothNestedScrollInherited({
    required this.driver,
    required super.child,
  });

  final NestedSmoothWheelDriver driver;

  @override
  bool updateShouldNotify(_SmoothNestedScrollInherited oldWidget) =>
      oldWidget.driver != driver;
}

/// 包裹任意 sliver：在命中测试路径中先于 Scrollable 捕获鼠标滚轮，
/// 交给所在 [SmoothNestedScrollScope] 的 [NestedSmoothWheelDriver]。
/// 找不到 driver 时原样返回（不拦截）。
class SliverWheelSignalInterceptor extends StatelessWidget {
  const SliverWheelSignalInterceptor({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 与 PiliSmoothScrollController 一致：Windows 默认启用；只有显式
    // PILIPLUS_SMOOTH_SCROLL=0/false/off/no 时才不注册拦截器，交还原生。
    if (!piliSmoothWheelEnabled()) return child;
    final driver = SmoothNestedScrollScope.maybeOf(context);
    if (driver == null) return child;
    return _SliverWheelSignalRenderWidget(
      onPointerSignal: driver.handlePointerSignal,
      child: child,
    );
  }
}

/// 给一组 sliver 全部包上 [SliverWheelSignalInterceptor]。
/// 不在 [SmoothNestedScrollScope] 内时各拦截器自动直通，不产生副作用。
List<Widget> withNestedWheelSmoothing(List<Widget> slivers) => [
  for (final sliver in slivers) SliverWheelSignalInterceptor(child: sliver),
];

class _SliverWheelSignalRenderWidget extends SingleChildRenderObjectWidget {
  const _SliverWheelSignalRenderWidget({
    required this.onPointerSignal,
    required super.child,
  });

  final void Function(PointerScrollEvent event) onPointerSignal;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderSliverWheelSignalInterceptor(onPointerSignal);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSliverWheelSignalInterceptor renderObject,
  ) {
    renderObject.onPointerSignal = onPointerSignal;
  }
}

class _RenderSliverWheelSignalInterceptor extends RenderProxySliver {
  _RenderSliverWheelSignalInterceptor(this.onPointerSignal);

  void Function(PointerScrollEvent event) onPointerSignal;

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    if (event is PointerScrollEvent) {
      onPointerSignal(event);
    }
  }
}
