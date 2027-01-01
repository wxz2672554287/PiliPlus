import 'package:PiliPlus/common/widgets/video_card/video_card_v.dart';
import 'package:PiliPlus/common/widgets/video_card/video_cover.dart';
import 'package:PiliPlus/models/model_rec_video_item.dart';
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

Future<void> _pumpCard(WidgetTester tester, VideoCardV card) {
  return tester.pumpWidget(
    MaterialApp(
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
}
