import 'dart:io' show Directory;

import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/common/widgets/video_card/video_cover.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/perf/ui_gpu_flags.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

const _topRadius = BorderRadius.vertical(top: Radius.circular(12));

Future<void> _pump(
  WidgetTester tester,
  Widget cover, {
  ThemeData? theme,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 200, height: 125, child: cover),
        ),
      ),
    ),
  );
}

/// 扁平纯色卡片主题（与 ThemeUtils 默认扁平卡片路径一致：elevation=0 +
/// 不透明 cardTheme.color + 无 surfaceTint）。
ThemeData _solidCardTheme([Color color = Colors.black]) =>
    ThemeData(cardTheme: CardThemeData(color: color, elevation: 0));

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-cover-test-');
    Hive.init(tempDir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
    GStorage.localCache = await Hive.openBox('localCache');
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  testWidgets('默认参数（显式关闭）：adaptive 布局、不缩放、不遮罩、无额外边界', (
    tester,
  ) async {
    await _pump(
      tester,
      const VideoCover(
        src: null,
        decodeScale: 1,
        cornerMask: false,
        coverBoundary: false,
      ),
    );

    final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
    expect(net.width, isNull);
    expect(net.height, isNull);
    expect(net.borderRadius, _topRadius);
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(FittedBox),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(RepaintBoundary),
      ),
      findsNothing,
    );
    expect(tester.getSize(find.byType(VideoCover)), const Size(200, 125));
  });

  testWidgets('decodeScale=0.75：按 150×93.75 解码并放大回 200×125 布局', (
    tester,
  ) async {
    await _pump(
      tester,
      const VideoCover(
        src: null,
        decodeScale: 0.75,
        cornerMask: false,
        coverBoundary: false,
      ),
    );

    final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
    expect(net.width, 150);
    expect(net.height, 93.75);
    expect(net.borderRadius, _topRadius);
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(FittedBox),
      ),
      findsOneWidget,
    );
    // 解码层按缩放后的尺寸布局，外层仍占满原布局尺寸。
    expect(
      tester.getSize(find.byType(NetworkImgLayer)),
      const Size(150, 93.75),
    );
    expect(tester.getSize(find.byType(VideoCover)), const Size(200, 125));
  });

  testWidgets('decodeScale 非法值（1/0/超范围）回退为不缩放', (tester) async {
    for (final scale in [0.0, 1.0, 1.5, -1.0]) {
      await _pump(tester, VideoCover(src: null, decodeScale: scale));
      final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
      expect(net.width, isNull, reason: 'scale=$scale');
      expect(
        find.descendant(
          of: find.byType(VideoCover),
          matching: find.byType(FittedBox),
        ),
        findsNothing,
        reason: 'scale=$scale',
      );
    }
  });

  testWidgets('cornerMask + 纯色卡片主题：去掉封面 ClipRRect，绘制两个角遮罩', (
    tester,
  ) async {
    await _pump(
      tester,
      const VideoCover(
        src: null,
        decodeScale: 1,
        cornerMask: true,
        coverBoundary: false,
      ),
      theme: _solidCardTheme(),
    );

    final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
    expect(net.borderRadius, BorderRadius.zero);
    final masks = find.descendant(
      of: find.byType(VideoCover),
      matching: find.byType(CustomPaint),
    );
    expect(masks, findsNWidgets(2));
    expect(tester.getSize(find.byType(VideoCover)), const Size(200, 125));
    // 两个角遮罩都位于封面顶部（12×12）。
    for (final element in masks.evaluate()) {
      final box = element.renderObject! as RenderBox;
      expect(box.size, const Size(12, 12));
    }
  });

  testWidgets('cornerMask 需要扁平卡片纯色底：cardTheme.color 为空/半透明时回退', (
    tester,
  ) async {
    for (final theme in [
      ThemeData(),
      _solidCardTheme(Colors.black54),
    ]) {
      await _pump(
        tester,
        const VideoCover(
          src: null,
          decodeScale: 1,
          cornerMask: true,
          coverBoundary: false,
        ),
        theme: theme,
      );
      final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
      expect(net.borderRadius, _topRadius);
      expect(
        find.descendant(
          of: find.byType(VideoCover),
          matching: find.byType(CustomPaint),
        ),
        findsNothing,
      );
    }
  });

  testWidgets('cornerMask 未传入时默认跟随 UiGpuFlags.rcmdCoverMask（默认开启）', (
    tester,
  ) async {
    await _pump(tester, const VideoCover(src: null), theme: _solidCardTheme());
    final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
    final masks = find.descendant(
      of: find.byType(VideoCover),
      matching: find.byType(CustomPaint),
    );
    if (UiGpuFlags.rcmdCoverMask) {
      expect(net.borderRadius, BorderRadius.zero);
      expect(masks, findsNWidgets(2));
    } else {
      // 显式 PILIPLUS_UI_RCMD_COVER_MASK=0/false/off/no 的环境下回退裁剪。
      expect(net.borderRadius, _topRadius);
      expect(masks, findsNothing);
    }
  });

  testWidgets('默认开启时主题不满足（无色/半透明/会叠 surfaceTint）自动回退 ClipRRect', (
    tester,
  ) async {
    final themes = <ThemeData>[
      ThemeData(), // cardTheme.color 为空
      _solidCardTheme(Colors.black54), // 半透明
      // 模拟「深色纯黑主题 + PILIPLUS_UI_FLAT_CARDS=0」：darkenTheme 写入不透明
      // cardTheme.color，但 elevation=1 + 非透明 surfaceTint 使 Card 实际填色 =
      // applySurfaceTint(color, tint, 1) ≠ cardTheme.color。
      ThemeData(
        cardTheme: const CardThemeData(
          color: Colors.black,
          elevation: 1,
          surfaceTintColor: Colors.white,
        ),
      ),
    ];
    for (final theme in themes) {
      await _pump(tester, const VideoCover(src: null), theme: theme);
      final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
      expect(net.borderRadius, _topRadius);
      expect(
        find.descendant(
          of: find.byType(VideoCover),
          matching: find.byType(CustomPaint),
        ),
        findsNothing,
      );
    }
  });

  testWidgets('elevation>0 但 M3 tint 透明（不会叠色）仍可用角遮罩', (tester) async {
    await _pump(
      tester,
      const VideoCover(src: null),
      theme: ThemeData(
        cardTheme: const CardThemeData(
          color: Colors.black,
          elevation: 1,
          surfaceTintColor: Colors.transparent,
        ),
      ),
    );
    final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
    final masks = find.descendant(
      of: find.byType(VideoCover),
      matching: find.byType(CustomPaint),
    );
    if (UiGpuFlags.rcmdCoverMask) {
      expect(net.borderRadius, BorderRadius.zero);
      expect(masks, findsNWidgets(2));
    } else {
      expect(net.borderRadius, _topRadius);
      expect(masks, findsNothing);
    }
  });

  testWidgets('coverBoundary=true：封面外层包一个 RepaintBoundary', (tester) async {
    await _pump(
      tester,
      const VideoCover(
        src: null,
        decodeScale: 1,
        cornerMask: false,
        coverBoundary: true,
      ),
    );
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(VideoCover)), const Size(200, 125));
  });

  testWidgets('三个开关可叠加：缩放 + 角遮罩 + 边界', (tester) async {
    await _pump(
      tester,
      const VideoCover(
        src: null,
        decodeScale: 0.5,
        cornerMask: true,
        coverBoundary: true,
      ),
      theme: _solidCardTheme(),
    );
    final net = tester.widget<NetworkImgLayer>(find.byType(NetworkImgLayer));
    expect(net.width, 100);
    expect(net.height, 62.5);
    expect(net.borderRadius, BorderRadius.zero);
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(FittedBox),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(CustomPaint),
      ),
      findsNWidgets(2),
    );
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(VideoCover)), const Size(200, 125));
  });

  testWidgets('NetworkImgLayer：零圆角不再包 ClipRRect，有圆角仍保留', (
    tester,
  ) async {
    Future<void> pumpLayer(BorderRadius radius) => tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 40,
            height: 40,
            child: NetworkImgLayer(
              src: 'https://example.invalid/cover.png',
              width: 40,
              height: 40,
              borderRadius: radius,
            ),
          ),
        ),
      ),
    );

    await pumpLayer(BorderRadius.zero);
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(NetworkImgLayer),
        matching: find.byType(ClipRRect),
      ),
      findsNothing,
    );

    await pumpLayer(_topRadius);
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(NetworkImgLayer),
        matching: find.byType(ClipRRect),
      ),
      findsOneWidget,
    );
  });
}
