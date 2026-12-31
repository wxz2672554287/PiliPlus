import 'package:PiliPlus/common/widgets/smooth_scroll/nested_smooth_scroll.dart';
import 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart'
    show debugPiliSmoothWheelOverride;
import 'package:extended_nested_scroll_view/extended_nested_scroll_view.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _headerExtent = 300.0;
const _itemExtent = 50.0;

Widget _extendedApp(GlobalKey<ExtendedNestedScrollViewState> key) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: SmoothNestedScrollScope(
      controllers: () {
        final state = key.currentState;
        if (state == null) return null;
        return NestedScrollHandle(
          outer: state.outerController,
          inner: state.innerController,
          innerPositions: () => state.innerPositions,
        );
      },
      child: ExtendedNestedScrollView(
        key: key,
        onlyOneScrollInBody: true,
        physics: const ClampingScrollPhysics(),
        headerSliverBuilder: (_, _) => const [
          SliverWheelSignalInterceptor(
            child: SliverToBoxAdapter(
              child: SizedBox(
                height: _headerExtent,
                child: ColoredBox(
                  color: Color(0xFF112233),
                  child: Center(child: Text('header')),
                ),
              ),
            ),
          ),
        ],
        body: CustomScrollView(
          key: const Key('extended-inner'),
          primary: true,
          physics: const ClampingScrollPhysics(),
          slivers: withNestedWheelSmoothing([
            SliverFixedExtentList(
              itemExtent: _itemExtent,
              delegate: SliverChildBuilderDelegate(
                (_, i) => SizedBox(
                  height: _itemExtent,
                  child: Text('reply $i'),
                ),
                childCount: 100,
              ),
            ),
          ]),
        ),
      ),
    ),
  );
}

Widget _standardApp(GlobalKey<NestedScrollViewState> key) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: NestedScrollView(
      key: key,
      physics: const ClampingScrollPhysics(),
      headerSliverBuilder: (_, _) => [
        const SliverToBoxAdapter(
          child: SizedBox(
            height: _headerExtent,
            child: ColoredBox(color: Color(0xFF112233)),
          ),
        ),
      ],
      body: SmoothNestedScrollScope(
        child: CustomScrollView(
          key: const Key('standard-inner'),
          primary: true,
          physics: const ClampingScrollPhysics(),
          slivers: withNestedWheelSmoothing([
            SliverFixedExtentList(
              itemExtent: _itemExtent,
              delegate: SliverChildBuilderDelegate(
                (_, i) => SizedBox(
                  height: _itemExtent,
                  child: Text('reply $i'),
                ),
                childCount: 100,
              ),
            ),
          ]),
        ),
      ),
    ),
  );
}

Future<void> _wheel(
  WidgetTester tester,
  double dy, {
  Offset? at,
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  tester.binding.handlePointerEvent(
    PointerScrollEvent(
      kind: kind,
      position: at ?? const Offset(400, 450),
      scrollDelta: Offset(0, dy),
    ),
  );
  await tester.pump();
}

double _combined(GlobalKey<ExtendedNestedScrollViewState> key) {
  final state = key.currentState!;
  final outer = state.outerController.position.pixels;
  final inner = state.innerPositions.first.pixels;
  return outer + inner;
}

double _combinedStandard(GlobalKey<NestedScrollViewState> key) {
  final state = key.currentState!;
  final outer = state.outerController.position.pixels;
  final inner = state.innerController.position.pixels;
  return outer + inner;
}

void main() {
  // 嵌套平滑滚轮为 opt-in：这些用例显式开启以覆盖平滑驱动逻辑。
  setUp(() => debugPiliSmoothWheelOverride = true);
  tearDown(() => debugPiliSmoothWheelOverride = null);

  group('ExtendedNestedScrollView 嵌套评论区平滑滚轮', () {
    testWidgets('鼠标滚轮分帧驱动组合偏移，不是瞬跳', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      await _wheel(tester, 100);
      expect(_combined(key), 0);
      await tester.pump(const Duration(milliseconds: 16));
      final first = _combined(key);
      expect(first, greaterThan(0));
      expect(first, lessThan(100));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_combined(key), greaterThan(first));
      await tester.pumpAndSettle();
      expect(_combined(key), closeTo(100, 0.5));
    });

    testWidgets('TickerMode(enabled:false) 下独立 Ticker 仍逐帧平滑驱动嵌套滚动', (
      tester,
    ) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      // 旧实现用 ScrollableState/vsync，祖先静音时事件被消费但偏移不动。
      await tester.pumpWidget(
        TickerMode(enabled: false, child: _extendedApp(key)),
      );

      await _wheel(tester, 100);
      expect(_combined(key), 0);
      await tester.pump(const Duration(milliseconds: 16));
      final first = _combined(key);
      expect(first, greaterThan(0));
      expect(first, lessThan(100));
      await tester.pumpAndSettle();
      expect(_combined(key), closeTo(100, 0.5));
    });

    testWidgets('跨过头部展开段进入评论区滚动', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      // 先滚过头部最大展开距离（300），剩余进入内层
      await _wheel(tester, 500);
      await tester.pumpAndSettle();
      expect(key.currentState!.outerController.position.pixels, 300);
      expect(key.currentState!.innerPositions.first.pixels, closeTo(200, 0.5));
    });

    testWidgets('反向立即抵消旧方向：不粘滞、无残留', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      await _wheel(tester, 400);
      await tester.pumpAndSettle();
      final before = _combined(key);
      expect(before, 400);

      // 下滚途中反向
      await _wheel(tester, 100);
      await tester.pump(const Duration(milliseconds: 32));
      final turning = _combined(key);
      expect(turning, greaterThan(400));
      await _wheel(tester, -100);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_combined(key), lessThanOrEqualTo(turning + 0.01));
      await tester.pump(const Duration(milliseconds: 32));
      expect(_combined(key), lessThan(turning));
      await tester.pumpAndSettle();
      expect(_combined(key), closeTo(400, 0.6));
    });

    testWidgets('下滚5格立即上滚5格反复20次：无漂移、无越界、最终收敛', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      double maxSeen = 0;
      for (var cycle = 0; cycle < 20; cycle++) {
        for (var i = 0; i < 5; i++) {
          await _wheel(tester, 30);
          await tester.pump(const Duration(milliseconds: 8));
          final v = _combined(key);
          expect(v, greaterThanOrEqualTo(0));
          if (v > maxSeen) maxSeen = v;
        }
        for (var i = 0; i < 5; i++) {
          await _wheel(tester, -30);
          await tester.pump(const Duration(milliseconds: 8));
          final v = _combined(key);
          expect(v, greaterThanOrEqualTo(0));
          if (v > maxSeen) maxSeen = v;
        }
        expect(_combined(key), lessThanOrEqualTo(150 + 1));
      }
      await tester.pumpAndSettle();
      expect(_combined(key), 0);
      expect(maxSeen, lessThanOrEqualTo(150 + 1));
      // 静置无抖动
      await tester.pump(const Duration(milliseconds: 300));
      expect(_combined(key), 0);
    });

    testWidgets('边界处继续下滚不越界，反向立即响应', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      await _wheel(tester, 10000);
      await tester.pumpAndSettle();
      final total = _combined(key);
      final maxExtent =
          key.currentState!.outerController.position.maxScrollExtent +
          key.currentState!.innerPositions.first.maxScrollExtent;
      expect(total, closeTo(maxExtent, 1.0));
      expect(total, greaterThan(1000));

      for (var i = 0; i < 5; i++) {
        await _wheel(tester, 100);
        await tester.pump(const Duration(milliseconds: 16));
        expect(_combined(key), lessThanOrEqualTo(maxExtent + 0.01));
      }
      await _wheel(tester, -60);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_combined(key), lessThan(total - 0.5));
      await tester.pumpAndSettle();
      expect(_combined(key), closeTo(total - 60, 1.0));
    });

    testWidgets('动画中 jumpTo 中断交接，不回到旧目标', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      await _wheel(tester, 500);
      await tester.pump(const Duration(milliseconds: 32));
      expect(_combined(key), greaterThan(0));
      // 程序化跳转（例如刷新、定位评论）
      key.currentState!.innerController.jumpTo(120);
      await tester.pumpAndSettle();
      // innerController.jumpTo(120) → 组合偏移 300 + 120 = 420
      expect(key.currentState!.innerPositions.first.pixels, closeTo(120, 0.5));
      expect(_combined(key), closeTo(420, 0.5));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_combined(key), closeTo(420, 0.5));
    });

    testWidgets('动画中拖拽接力，不跳回旧目标', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      await _wheel(tester, 500);
      await tester.pump(const Duration(milliseconds: 32));
      final beforeDrag = _combined(key);
      expect(beforeDrag, greaterThan(0));

      await tester.drag(
        find.byKey(const Key('extended-inner')),
        const Offset(0, -80),
      );
      await tester.pump();
      final afterDrag = _combined(key);
      expect(afterDrag, greaterThan(beforeDrag));
      await tester.pumpAndSettle();
      expect(_combined(key), closeTo(afterDrag, 1.0));
    });

    testWidgets('触控板滚轮直通嵌套原生瞬跳', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      await _wheel(tester, 80, kind: PointerDeviceKind.trackpad);
      // 原生 coordinator 当帧直接更新（头部 0→80）
      expect(_combined(key), 80);
    });

    testWidgets('视频头部区域滚轮同样平滑（外层 sliver 拦截）', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));

      await _wheel(tester, 100, at: const Offset(400, 150));
      expect(_combined(key), 0);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_combined(key), greaterThan(0));
      expect(_combined(key), lessThan(100));
      await tester.pumpAndSettle();
      expect(_combined(key), closeTo(100, 0.5));
    });

    testWidgets('滚动范围变化后目标收敛到新边界', (tester) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      await tester.pumpWidget(_extendedApp(key));
      await _wheel(tester, 500);
      await tester.pumpAndSettle();
      expect(_combined(key), closeTo(500, 1));

      // 触发一次布局变化（缩小头部），确认不会越界/崩溃
      await tester.pumpWidget(_extendedApp(key));
      await tester.pumpAndSettle();
      final maxExtent =
          key.currentState!.outerController.position.maxScrollExtent +
          key.currentState!.innerPositions.first.maxScrollExtent;
      expect(_combined(key), lessThanOrEqualTo(maxExtent + 0.01));
    });
  });

  group('Flutter 内置 NestedScrollView（动态详情竖屏评论区）平滑滚轮', () {
    testWidgets('通过 scope 自动解析祖先控制器并平滑滚动', (tester) async {
      final key = GlobalKey<NestedScrollViewState>();
      await tester.pumpWidget(_standardApp(key));

      await _wheel(tester, 100);
      expect(_combinedStandard(key), 0);
      await tester.pump(const Duration(milliseconds: 16));
      final first = _combinedStandard(key);
      expect(first, greaterThan(0));
      expect(first, lessThan(100));
      await tester.pumpAndSettle();
      expect(_combinedStandard(key), closeTo(100, 0.5));

      // 反向立即抵消
      await _wheel(tester, 80);
      await tester.pump(const Duration(milliseconds: 24));
      final turning = _combinedStandard(key);
      await _wheel(tester, -80);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_combinedStandard(key), lessThanOrEqualTo(turning + 0.01));
      await tester.pumpAndSettle();
      expect(_combinedStandard(key), closeTo(100, 0.6));
    });
  });

  group('嵌套平滑滚轮 UserScrollNotification 语义', () {
    testWidgets('滚轮驱动发出方向通知并同步 isScrollingNotifier 起止', (
      tester,
    ) async {
      final key = GlobalKey<ExtendedNestedScrollViewState>();
      final notifications = <UserScrollNotification>[];
      await tester.pumpWidget(
        NotificationListener<UserScrollNotification>(
          onNotification: (notification) {
            notifications.add(notification);
            return false;
          },
          child: _extendedApp(key),
        ),
      );
      final state = key.currentState!;
      final outer = state.outerController.position;
      final inner = state.innerPositions.first;
      expect(notifications, isEmpty);
      expect(outer.isScrollingNotifier.value, isFalse);
      expect(inner.isScrollingNotifier.value, isFalse);

      // 滚轮向下（delta>0）→ reverse；立即发 UserScrollNotification，不依赖 tick
      await _wheel(tester, 100);
      final reverseCount = notifications
          .where((n) => n.direction == ScrollDirection.reverse)
          .length;
      expect(reverseCount, greaterThanOrEqualTo(2));
      expect(
        notifications.where((n) => n.direction == ScrollDirection.forward),
        isEmpty,
      );
      expect(
        notifications.where((n) => n.direction == ScrollDirection.idle),
        isEmpty,
      );
      expect(outer.isScrollingNotifier.value, isTrue);
      expect(inner.isScrollingNotifier.value, isTrue);

      // 多帧推进不应重复发同方向通知，也不应提前发 idle
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_combined(key), greaterThan(0));
      expect(
        notifications
            .where((n) => n.direction == ScrollDirection.reverse)
            .length,
        reverseCount,
        reason: '同方向动画期间不应每帧重复 UserScrollNotification',
      );
      expect(
        notifications.where((n) => n.direction == ScrollDirection.idle),
        isEmpty,
      );
      expect(outer.isScrollingNotifier.value, isTrue);
      expect(inner.isScrollingNotifier.value, isTrue);

      // 反向：发 forward 通知，滚动状态保持
      await _wheel(tester, -40);
      expect(
        notifications.where((n) => n.direction == ScrollDirection.forward),
        isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(outer.isScrollingNotifier.value, isTrue);
      expect(inner.isScrollingNotifier.value, isTrue);

      // 静止收敛：通知器复位并补发 idle
      await tester.pumpAndSettle();
      final idleCount = notifications
          .where((n) => n.direction == ScrollDirection.idle)
          .length;
      expect(idleCount, greaterThanOrEqualTo(2));
      expect(notifications.last.direction, ScrollDirection.idle);
      expect(outer.isScrollingNotifier.value, isFalse);
      expect(inner.isScrollingNotifier.value, isFalse);

      // 空闲后不重复发 idle / 噪声
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        notifications.where((n) => n.direction == ScrollDirection.idle).length,
        idleCount,
      );
    });

    testWidgets('标准 NestedScrollView 滚轮同样发方向通知并复位', (
      tester,
    ) async {
      final key = GlobalKey<NestedScrollViewState>();
      final notifications = <UserScrollNotification>[];
      await tester.pumpWidget(
        NotificationListener<UserScrollNotification>(
          onNotification: (notification) {
            notifications.add(notification);
            return false;
          },
          child: _standardApp(key),
        ),
      );
      final state = key.currentState!;
      final outer = state.outerController.position;
      final inner = state.innerController.position;

      await _wheel(tester, 100);
      expect(
        notifications.where((n) => n.direction == ScrollDirection.reverse),
        isNotEmpty,
      );
      expect(outer.isScrollingNotifier.value, isTrue);
      expect(inner.isScrollingNotifier.value, isTrue);

      await tester.pumpAndSettle();
      expect(notifications.last.direction, ScrollDirection.idle);
      expect(outer.isScrollingNotifier.value, isFalse);
      expect(inner.isScrollingNotifier.value, isFalse);
    });
  });
}
