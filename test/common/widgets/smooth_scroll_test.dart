import 'package:PiliPlus/common/widgets/smooth_scroll.dart';
import 'package:PiliPlus/common/widgets/smooth_scroll/smooth_scroll_controller.dart'
    show debugPiliWheelDisableTicker;
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_smooth_wheel_scroll/flutter_smooth_wheel_scroll.dart';
import 'package:flutter_test/flutter_test.dart';

const _itemExtent = 50.0;
const _viewport = 600.0;

Widget _list(
  ScrollController controller, {
  int itemCount = 100,
  Key? key,
  ScrollPhysics? physics,
}) {
  return Directionality(
    key: key,
    textDirection: TextDirection.ltr,
    child: Center(
      child: SizedBox(
        height: _viewport,
        width: 400,
        child: ListView.builder(
          controller: controller,
          physics: physics,
          itemExtent: _itemExtent,
          itemCount: itemCount,
          itemBuilder: (_, i) => SizedBox(
            height: _itemExtent,
            child: Text('item $i'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _wheel(
  WidgetTester tester,
  double dy, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
  Offset? at,
}) async {
  tester.binding.handlePointerEvent(
    PointerScrollEvent(
      kind: kind,
      position: at ?? tester.getCenter(find.byType(Scrollable).first),
      scrollDelta: Offset(0, dy),
    ),
  );
  await tester.pump();
}

void main() {
  group('newPiliScrollController', () {
    test('Windows 返回 140ms 无回弹弹簧的平滑控制器', () {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      expect(controller, isA<PiliSmoothScrollController>());
      final motion = (controller as PiliSmoothScrollController).motion;
      expect(motion, isA<SpringWheelMotion>());
      final spring = motion as SpringWheelMotion;
      expect(spring.duration, const Duration(milliseconds: 140));
      expect(spring.bounce, 0.0);
      expect(motion, kPiliWheelMotion);
      controller.dispose();
    });

    test('非 Windows 返回原生 ScrollController', () {
      final controller = newPiliScrollController(isWindows: false);
      expect(controller, isNot(isA<PiliSmoothScrollController>()));
      expect(controller.runtimeType, ScrollController);
      controller.dispose();
    });

    test('Windows 默认返回 PiliSmoothScrollController（不设任何环境变量）', () {
      // 测试进程未设置 PILIPLUS_SMOOTH_SCROLL，默认必须启用平滑。
      final controller = newPiliScrollController(isWindows: true);
      expect(controller, isA<PiliSmoothScrollController>());
      final spring =
          (controller as PiliSmoothScrollController).motion
              as SpringWheelMotion;
      expect(spring.duration, const Duration(milliseconds: 140));
      expect(spring.bounce, 0.0);
      controller.dispose();
    });

    test('smoothScroll=false 强制原生', () {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: false,
      );
      expect(controller, isNot(isA<PiliSmoothScrollController>()));
      controller.dispose();
    });
  });

  group('TickerMode 静音不再让平滑失效（独立 Ticker）', () {
    testWidgets('TickerMode(enabled:false) 下平滑控制器仍逐帧插值 0→100，再反向回 70', (
      tester,
    ) async {
      final controller = newPiliScrollController(isWindows: true);
      expect(controller, isA<PiliSmoothScrollController>());
      await tester.pumpWidget(
        TickerMode(enabled: false, child: _list(controller)),
      );
      expect(controller.offset, 0);
      await _wheel(tester, 100);
      expect(controller.offset, 0, reason: '事件当帧不瞬跳');
      await tester.pump(const Duration(milliseconds: 16));
      final mid = controller.offset;
      expect(mid, greaterThan(0), reason: '独立 Ticker 不被 TickerMode 静音');
      expect(mid, lessThan(100));
      await tester.pumpAndSettle();
      expect(controller.offset, 100);
      await _wheel(tester, -30);
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, lessThan(100));
      expect(controller.offset, greaterThan(70));
      await tester.pumpAndSettle();
      expect(controller.offset, 70);
    });

    testWidgets('动画中途 TickerMode 被静音，独立 Ticker 继续收敛并可续滚', (
      tester,
    ) async {
      final controller = newPiliScrollController(isWindows: true);
      await tester.pumpWidget(
        TickerMode(enabled: true, child: _list(controller)),
      );
      await _wheel(tester, 400);
      await tester.pump(const Duration(milliseconds: 16));
      final mid = controller.offset;
      expect(mid, greaterThan(0));
      expect(mid, lessThan(400));
      await tester.pumpWidget(
        TickerMode(enabled: false, child: _list(controller)),
      );
      // 旧 activity 的独立 Ticker 不受静音影响，继续推进；再追加 50。
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, greaterThan(mid));
      await _wheel(tester, 50);
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, greaterThan(mid));
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(450, 0.01));
    });

    testWidgets('64ms 无 tick 时回退原生完成滚轮 0→100', (tester) async {
      debugPiliWheelDisableTicker = true;
      addTearDown(() => debugPiliWheelDisableTicker = false);
      final controller = newPiliScrollController(isWindows: true);
      expect(controller, isA<PiliSmoothScrollController>());
      await tester.pumpWidget(_list(controller));
      await _wheel(tester, 100);
      expect(controller.offset, 0, reason: '尚未到回退时刻');
      await tester.pump(const Duration(milliseconds: 80));
      expect(controller.offset, 100, reason: '无 tick 回退原生 pointerScroll');
      await tester.pumpAndSettle();
      expect(controller.offset, 100);
    });
  });

  group('SmoothScrollController 行为', () {
    testWidgets('单格滚轮分多帧平滑位移，不是瞬时跳变', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      await _wheel(tester, 100);
      expect(controller.offset, 0, reason: '事件当帧不瞬跳');
      await tester.pump(const Duration(milliseconds: 16));
      final firstFrame = controller.offset;
      expect(firstFrame, greaterThan(0));
      expect(firstFrame, lessThan(100));
      await tester.pump(const Duration(milliseconds: 16));
      final secondFrame = controller.offset;
      expect(secondFrame, greaterThan(firstFrame));
      expect(secondFrame, lessThan(100));
      await tester.pumpAndSettle();
      expect(controller.offset, 100);
    });

    testWidgets('连续同向滚动累加到目标而不是重置', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      final offsets = <double>[];
      for (var i = 0; i < 5; i++) {
        await _wheel(tester, 60);
        await tester.pump(const Duration(milliseconds: 20));
        offsets.add(controller.offset);
      }
      for (var i = 1; i < offsets.length; i++) {
        expect(offsets[i], greaterThanOrEqualTo(offsets[i - 1]));
      }
      await tester.pumpAndSettle();
      expect(controller.offset, 300);
    });

    testWidgets('反向立即抵消目标并收敛回原位', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      await _wheel(tester, 100);
      await tester.pump(const Duration(milliseconds: 48));
      final beforeReverse = controller.offset;
      expect(beforeReverse, greaterThan(0));

      await _wheel(tester, -100);
      await tester.pump(const Duration(milliseconds: 16));
      final afterReverse = controller.offset;
      // 反向后的下一帧不应再朝旧方向前进超过极小惯性
      expect(afterReverse, lessThanOrEqualTo(beforeReverse + 1.0));
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(controller.position.pixels, 0);
    });

    testWidgets('下滚5格立即上滚5格反复20次：无漂移、无越界、最终收敛', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      double maxSeen = 0;
      for (var cycle = 0; cycle < 20; cycle++) {
        for (var i = 0; i < 5; i++) {
          await _wheel(tester, 30);
          await tester.pump(const Duration(milliseconds: 8));
          expect(controller.offset, greaterThanOrEqualTo(0));
          expect(controller.offset, lessThanOrEqualTo(150 + 1));
          if (controller.offset > maxSeen) maxSeen = controller.offset;
        }
        for (var i = 0; i < 5; i++) {
          await _wheel(tester, -30);
          await tester.pump(const Duration(milliseconds: 8));
          expect(controller.offset, greaterThanOrEqualTo(0));
          if (controller.offset > maxSeen) maxSeen = controller.offset;
        }
        // 每轮目标归零，位置必须保持在单轮范围内，不能逐轮漂移
        expect(controller.offset, lessThanOrEqualTo(150 + 1));
      }
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      // 收敛后静置无抖动、无残留调度
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.offset, 0);
    });

    testWidgets('动画中反向再反向不排队旧目标', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      await _wheel(tester, 200);
      await tester.pump(const Duration(milliseconds: 32));
      await _wheel(tester, -150);
      await tester.pump(const Duration(milliseconds: 16));
      await _wheel(tester, 100);
      // 目标: 200 - 150 + 100 = 150
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(150, 0.5));
    });

    testWidgets('边界处反向立即响应', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller, itemCount: 14));
      final max = controller.position.maxScrollExtent;
      expect(max, 100);

      for (var i = 0; i < 5; i++) {
        await _wheel(tester, 100);
      }
      await tester.pumpAndSettle();
      expect(controller.offset, max);

      // 继续向边界外滚：不越界、无残留动画
      for (var i = 0; i < 3; i++) {
        await _wheel(tester, 100);
      }
      expect(controller.offset, max);

      // 边界反向：下一帧立即离开边界
      await _wheel(tester, -60);
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, lessThan(max));
      await tester.pumpAndSettle();
      expect(controller.offset, max - 60);

      // 回到底部边界反向同理
      for (var i = 0; i < 30; i++) {
        await _wheel(tester, -100);
      }
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      await _wheel(tester, 60);
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, greaterThan(0));
      await tester.pumpAndSettle();
      expect(controller.offset, 60);
    });

    testWidgets('动画中 jumpTo 立即中断旧动画', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      await _wheel(tester, 500);
      await tester.pump(const Duration(milliseconds: 32));
      expect(controller.offset, greaterThan(0));
      controller.jumpTo(123);
      await tester.pumpAndSettle();
      expect(controller.offset, 123);
    });

    testWidgets('动画中拖拽中断旧动画，不回到旧目标', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      await _wheel(tester, 500);
      await tester.pump(const Duration(milliseconds: 32));
      final ran = controller.offset;
      expect(ran, greaterThan(0));

      await tester.drag(find.byType(ListView), const Offset(0, -120));
      await tester.pump();
      final afterDrag = controller.offset;
      expect(afterDrag, greaterThan(ran));
      await tester.pumpAndSettle();
      expect(controller.offset, afterDrag);
      expect(controller.offset, lessThan(500));
    });

    testWidgets('触控板滚动直通瞬跳，不排队动画', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      await _wheel(tester, 80, kind: PointerDeviceKind.trackpad);
      expect(controller.offset, 80);

      // 平滑动画中触控板输入：停止动画并从当前位置直跳
      await _wheel(tester, 100);
      await tester.pump(const Duration(milliseconds: 24));
      final mid = controller.offset;
      await _wheel(tester, 40, kind: PointerDeviceKind.trackpad);
      expect(controller.offset, closeTo(mid + 40, 0.01));
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(mid + 40, 0.01));
    });

    testWidgets('触摸滚动直通瞬跳', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));

      await _wheel(tester, 80, kind: PointerDeviceKind.touch);
      expect(controller.offset, 80);
    });

    testWidgets('非 Windows 控制器保持原生瞬跳', (tester) async {
      final controller = newPiliScrollController(isWindows: false);
      await tester.pumpWidget(_list(controller));
      await _wheel(tester, 100);
      expect(controller.offset, 100);
    });

    testWidgets('动画中滚动范围收缩：平滑收敛到新边界且不越界', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller, itemCount: 30));

      await _wheel(tester, 600);
      final offsets = <double>[];
      const end = 22 * _itemExtent - _viewport;
      for (var i = 0; i < 40; i++) {
        await tester.pumpWidget(
          _list(controller, itemCount: i >= 3 ? 22 : 30),
          duration: const Duration(milliseconds: 10),
        );
        offsets.add(controller.offset);
        expect(controller.offset, lessThanOrEqualTo(end + 0.001));
      }
      await tester.pumpAndSettle();
      expect(controller.offset, end);
      expect(offsets.any((e) => e > 0), isTrue);
    });

    testWidgets('PrimaryScrollController 下同样生效', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(
        PrimaryScrollController(
          controller: controller,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ListView.builder(
              primary: true,
              itemExtent: _itemExtent,
              itemCount: 50,
              itemBuilder: (_, i) => Text('item $i'),
            ),
          ),
        ),
      );
      await _wheel(tester, 100);
      expect(controller.offset, 0);
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, greaterThan(0));
      expect(controller.offset, lessThan(100));
      await tester.pumpAndSettle();
      expect(controller.offset, 100);
    });

    testWidgets('dispose 时动画中安全释放', (tester) async {
      final controller = newPiliScrollController(
        isWindows: true,
        smoothScroll: true,
      );
      await tester.pumpWidget(_list(controller));
      await _wheel(tester, 500);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
    });
  });
}
