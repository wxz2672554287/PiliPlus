import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/common/widgets/video_card/video_card_v.dart';
import 'package:PiliPlus/common/widgets/video_card/video_cover.dart';
import 'package:PiliPlus/models/model_rec_video_item.dart';
import 'package:PiliPlus/utils/perf/ui_gpu_flags.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

RcmdVideoItemModel _item({String goto = 'picture'}) =>
    RcmdVideoItemModel.fromJson({
      'id': 1,
      'bvid': 'BV1test',
      'cid': 1,
      'goto': goto,
      'uri': 'https://www.bilibili.com/video/BV1test',
      'pic': null, // 走占位图，不联网
      'title': '测试视频标题',
      'duration': 60,
      'pubdate': 1700000000,
      'owner': {'mid': 1, 'name': 'UP主'},
      'stat': {'view': 1000, 'likes': 0, 'danmaku': 10},
      'is_followed': 0,
    });

Future<void> _pumpCard(
  WidgetTester tester,
  VideoCardV card, {
  ThemeData? theme,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 240, height: 234, child: card),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('enableInk=true：卡片内容用 InkWell 包裹（hover/ripple 保留）', (
    tester,
  ) async {
    await _pumpCard(tester, VideoCardV(videoItem: _item(), enableInk: true));
    final inkWells = find.descendant(
      of: find.byType(VideoCardV),
      matching: find.byType(InkWell),
    );
    expect(inkWells, findsOneWidget);
    // InkWell 内部自带 GestureDetector，此处只校验 InkWell 确实挂载。
    expect(
      find.descendant(
        of: find.byType(VideoCardV),
        matching: find.byType(VideoCover),
      ),
      findsOneWidget,
    );
  });

  testWidgets('enableInk=false：改用 GestureDetector，不再构建 InkWell', (
    tester,
  ) async {
    await _pumpCard(tester, VideoCardV(videoItem: _item(), enableInk: false));
    expect(
      find.descendant(
        of: find.byType(VideoCardV),
        matching: find.byType(InkWell),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(VideoCardV),
        matching: find.byType(GestureDetector),
      ),
      findsOneWidget,
    );
  });

  testWidgets('点击/长按回调仍然挂载在卡片上（无 InkWell 路径）', (tester) async {
    await _pumpCard(tester, VideoCardV(videoItem: _item(), enableInk: false));
    final gesture = tester.widget<GestureDetector>(
      find.descendant(
        of: find.byType(VideoCardV),
        matching: find.byType(GestureDetector),
      ),
    );
    expect(gesture.onTap, isNotNull);
    expect(gesture.onLongPress, isNotNull);
    expect(gesture.onSecondaryTap, isNotNull);
  });

  testWidgets('默认扁平纯色卡片主题：封面默认走角遮罩（需开关默认开启）', (
    tester,
  ) async {
    final theme = ThemeData(
      cardTheme: const CardThemeData(color: Colors.black, elevation: 0),
    );
    await _pumpCard(
      tester,
      VideoCardV(videoItem: _item(), enableInk: true),
      theme: theme,
    );
    final net = tester.widget<NetworkImgLayer>(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(NetworkImgLayer),
      ),
    );
    final masks = find.descendant(
      of: find.byType(VideoCover),
      matching: find.byType(CustomPaint),
    );
    final card = tester.widget<Card>(find.byType(Card));
    // VideoCardV 不覆盖 Card 的颜色/阴影/elevation/surfaceTint，直接继承
    // cardTheme 的不透明纯色底——这是角遮罩颜色与卡片底色一致的前提。
    expect(card.color, isNull);
    expect(card.elevation, isNull);
    expect(card.shadowColor, isNull);
    expect(card.surfaceTintColor, isNull);
    if (UiGpuFlags.rcmdCoverMask) {
      expect(net.borderRadius, BorderRadius.zero);
      expect(masks, findsNWidgets(2));
    } else {
      // 显式 PILIPLUS_UI_RCMD_COVER_MASK=0/false/off/no 时回退整图圆角裁剪。
      expect(
        net.borderRadius,
        const BorderRadius.vertical(top: Radius.circular(12)),
      );
      expect(masks, findsNothing);
    }
  });

  testWidgets('非扁平/叠 tint 卡片主题：默认角遮罩自动回退 ClipRRect 圆角裁剪', (
    tester,
  ) async {
    final theme = ThemeData(
      cardTheme: const CardThemeData(
        color: Colors.black,
        elevation: 1,
        surfaceTintColor: Colors.white,
      ),
    );
    await _pumpCard(
      tester,
      VideoCardV(videoItem: _item(), enableInk: true),
      theme: theme,
    );
    final net = tester.widget<NetworkImgLayer>(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(NetworkImgLayer),
      ),
    );
    // Card 实际填色 = applySurfaceTint(black, white, 1) ≠ cardTheme.color，
    // 遮罩色会不一致，因此即使 PILIPLUS_UI_RCMD_COVER_MASK 默认开启也必须回退。
    expect(
      net.borderRadius,
      const BorderRadius.vertical(top: Radius.circular(12)),
    );
    expect(
      find.descendant(
        of: find.byType(VideoCover),
        matching: find.byType(CustomPaint),
      ),
      findsNothing,
    );
  });
}
