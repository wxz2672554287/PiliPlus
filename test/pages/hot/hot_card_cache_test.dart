import 'dart:io' show Directory;

import 'package:PiliPlus/common/widgets/video_card/video_card_h.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/models/model_hot_video_item.dart';
import 'package:PiliPlus/pages/hot/controller.dart';
import 'package:PiliPlus/pages/hot/view.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

HotVideoItemModel _item(int i) => HotVideoItemModel.fromJson({
  'aid': i,
  'bvid': 'BV1test$i',
  'cid': i,
  'pic': null, // 不走网络图片，避免测试环境网络/缓存依赖
  'title': '视频 $i',
  'pubdate': 1700000000 + i,
  'duration': 60,
  'owner': {'mid': 100 + i, 'name': 'UP$i'},
  'stat': {'view': 1000 + i, 'danmaku': 10},
});

/// 首屏数据走与线上相同的 queryData 路径，但不联网、不请求下一页。
class _TestHotController extends HotController {
  _TestHotController(this.items);

  final List<HotVideoItemModel> items;

  @override
  Future<LoadingState<List<HotVideoItemModel>>> customGetData() async =>
      Success(items);

  @override
  Future<void> onLoadMore() async {}
}

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-hot-cache-test-');
    Hive.init(tempDir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
    GStorage.localCache = await Hive.openBox('localCache');
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  testWidgets('HotPage 分页追加只 refresh 时已有卡片复用同一 Widget 实例', (tester) async {
    final items = <HotVideoItemModel>[_item(1), _item(2), _item(3)];
    final controller = _TestHotController(items);
    Get.put<HotController>(controller);

    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const GetMaterialApp(
        home: Scaffold(body: HotPage()),
      ),
    );
    // 首屏 queryData 的 Future 在 microtask 完成，再 pump 一帧渲染卡片。
    await tester.pump();
    await tester.pump();

    final before = tester
        .widgetList<VideoCardH>(find.byType(VideoCardH))
        .toList();
    expect(before.length, greaterThanOrEqualTo(1));
    expect(identical(before.first.videoItem, items.first), isTrue);

    // 模拟 CommonListController 分页追加：addAll + loadingState.refresh()，
    // 不替换已有数据对象。
    controller.loadingState.value.data!.add(_item(4));
    controller.loadingState.refresh();
    await tester.pump();

    final afterFirstAppend = tester
        .widgetList<VideoCardH>(find.byType(VideoCardH))
        .toList();
    // 新条目确实进入视口（证明 Obx 已重建网格），同时旧卡片实例保持不变。
    expect(afterFirstAppend.length, before.length + 1);
    expect(
      afterFirstAppend.any(
        (w) => identical(w.videoItem, controller.loadingState.value.data![3]),
      ),
      isTrue,
    );
    for (var i = 0; i < before.length; i++) {
      expect(
        identical(before[i], afterFirstAppend[i]),
        isTrue,
        reason: '第一次追加后 index $i 应命中缓存返回同一实例',
      );
    }

    controller.loadingState.value.data!.add(_item(5));
    controller.loadingState.refresh();
    await tester.pump();

    final afterSecondAppend = tester
        .widgetList<VideoCardH>(find.byType(VideoCardH))
        .toList();
    expect(afterSecondAppend.length, before.length + 2);
    for (var i = 0; i < before.length; i++) {
      expect(
        identical(before[i], afterSecondAppend[i]),
        isTrue,
        reason: '第二次追加后 index $i 应继续复用同一实例',
      );
    }
  });
}
