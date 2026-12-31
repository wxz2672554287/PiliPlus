import 'dart:io';

import 'package:PiliPlus/common/widgets/scroll_physics.dart' show tabBarView;
import 'package:PiliPlus/common/widgets/smooth_scroll.dart';
import 'package:PiliPlus/common/widgets/ticker_mode_tab.dart';
import 'package:PiliPlus/models/common/home_tab_type.dart';
import 'package:PiliPlus/models/common/nav_bar_config.dart';
import 'package:PiliPlus/pages/home/controller.dart';
import 'package:PiliPlus/pages/main/controller.dart';
import 'package:PiliPlus/services/account_service.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});
  final Widget child;
  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

Widget _list(PiliSmoothScrollController controller, String label) =>
    ListView.builder(
      controller: controller,
      itemCount: 100,
      itemExtent: 50,
      itemBuilder: (_, i) => Text('$label $i'),
    );

Future<void> _wheel(WidgetTester tester, double dy) async {
  tester.binding.handlePointerEvent(
    PointerScrollEvent(
      kind: PointerDeviceKind.mouse,
      position: tester.getCenter(find.byType(ListView).first),
      scrollDelta: Offset(0, dy),
    ),
  );
  await tester.pump();
}

void main() {
  late HomeController home;
  late MainController main;

  setUpAll(() async {
    final dir = Directory.systemTemp.createTempSync('pili_smooth_ticker_');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
    GStorage.localCache = await Hive.openBox('localCache');
    GStorage.userInfo = await Hive.openBox('userInfo');
    await GStorage.setting.put('mainTabBarView', true);
    Get.put(AccountService());
  });

  setUp(() {
    main = MainController()
      ..navigationBars = const [
        NavigationBarType.home,
        NavigationBarType.dynamics,
        NavigationBarType.mine,
      ]
      // 用户实际配置 defaultHomePage=1，启动在动态页。
      ..selectedIndex.value = 1;
    home = HomeController()
      ..tabs = HomeTabType.values
      ..tabController = TabController(
        length: HomeTabType.values.length,
        initialIndex: HomeTabType.values.indexOf(HomeTabType.rcmd),
        vsync: const TestVSync(),
      );
  });

  tearDown(() {
    home.tabController.dispose();
  });

  testWidgets(
    '真实 HomeController/MainController TickerMode 包裹：默认平滑滚轮从动态页切首页、切推荐/热门再切回均逐帧推进',
    (tester) async {
      final tabControllers = List.generate(
        home.tabs.length,
        (_) =>
            newPiliScrollController(isWindows: true)
                as PiliSmoothScrollController,
      );
      final rcmd = tabControllers[1];
      final hot = tabControllers[2];
      final mainTab = TabController(
        length: 3,
        initialIndex: main.selectedIndex.value,
        vsync: const TestVSync(),
      );
      addTearDown(() {
        for (final c in tabControllers) {
          c.dispose();
        }
        mainTab.dispose();
      });

      Widget homePage() => tabBarView(
        controller: home.tabController,
        children: [
          for (var i = 0; i < home.tabs.length; i++)
            ListenableTickerMode(
              listenable: home.tabController,
              enabled: () => home.tabController.index == i,
              child: _KeepAlive(child: _list(tabControllers[i], 'tab$i')),
            ),
        ],
      );

      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: TabBarView(
              controller: mainTab,
              physics: const NeverScrollableScrollPhysics(),
              scrollDirection: Axis.vertical,
              children: [
                for (var i = 0; i < 3; i++)
                  ObxTickerMode(
                    enabled: () => main.selectedIndex.value == i,
                    child: i == 0
                        ? _KeepAlive(child: homePage())
                        : const SizedBox.expand(),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      // 模拟 MainController.setIndex(0)：先更新 selectedIndex 再动画主 Tab。
      main.selectedIndex.value = 0;
      mainTab.animateTo(0);
      await tester.pumpAndSettle();

      // 1) 首页-推荐（初始 tab index 1）：首刻度必须连续插值而不是瞬跳。
      expect(find.byType(ListView), findsOneWidget);
      await _wheel(tester, 100);
      expect(rcmd.offset, 0, reason: '事件当帧不瞬跳');
      await tester.pump(const Duration(milliseconds: 16));
      final rcmdFirst = rcmd.offset;
      // ignore: avoid_print
      print('rcmd 16ms=$rcmdFirst');
      expect(rcmdFirst, greaterThan(0));
      expect(rcmdFirst, lessThan(100));
      await tester.pumpAndSettle();
      expect(rcmd.offset, 100);

      // 2) 切到首页-热门（tab index 2），同样平滑推进。
      home.tabController.animateTo(2);
      await tester.pumpAndSettle();
      expect(find.byType(ListView), findsOneWidget);
      await _wheel(tester, 100);
      expect(hot.offset, 0);
      await tester.pump(const Duration(milliseconds: 16));
      final hotFirst = hot.offset;
      // ignore: avoid_print
      print('hot 16ms=$hotFirst');
      expect(hotFirst, greaterThan(0));
      expect(hotFirst, lessThan(100));
      await tester.pumpAndSettle();
      expect(hot.offset, 100);

      // 3) 切回推荐，位置保留且第二刻度继续平滑到 200。
      home.tabController.animateTo(1);
      await tester.pumpAndSettle();
      expect(rcmd.offset, 100);
      await _wheel(tester, 100);
      await tester.pump(const Duration(milliseconds: 16));
      final rcmdSecond = rcmd.offset;
      // ignore: avoid_print
      print('rcmd again 16ms=$rcmdSecond');
      expect(rcmdSecond, greaterThan(100));
      expect(rcmdSecond, lessThan(200));
      await tester.pumpAndSettle();
      expect(rcmd.offset, 200);

      // 4) 快速来回：连续 10 组下滚/上滚（8ms 内反向），最终回到 200 无漂移。
      for (var i = 0; i < 10; i++) {
        await _wheel(tester, 100);
        await tester.pump(const Duration(milliseconds: 8));
        await _wheel(tester, -100);
        await tester.pump(const Duration(milliseconds: 8));
      }
      await tester.pumpAndSettle();
      expect(rcmd.offset, closeTo(200, 0.01));
    },
  );

  testWidgets(
    '对照：TickerMode(false) 静音 ScrollableState 的 vsync Ticker，而 PiliSmooth 独立 Ticker 仍推进',
    (
      tester,
    ) async {
      final controller = newPiliScrollController(
        isWindows: true,
      ) as PiliSmoothScrollController;
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TickerMode(
          enabled: false,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ListView.builder(
              controller: controller,
              itemExtent: 50,
              itemCount: 100,
              itemBuilder: (_, i) => Text('$i'),
            ),
          ),
        ),
      );
      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      final legacyTicker = scrollable.createTicker((_) {});
      expect(
        legacyTicker.muted,
        isTrue,
        reason: '旧实现使用 context.vsync，在 TickerMode(false) 下被静音',
      );
      legacyTicker.dispose();

      await _wheel(tester, 100);
      expect(controller.offset, 0);
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, greaterThan(0));
      expect(controller.offset, lessThan(100));
      await tester.pumpAndSettle();
      expect(controller.offset, 100);
    },
  );
}
