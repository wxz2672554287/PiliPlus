import 'package:PiliPlus/common/widgets/indexed_widget_cache.dart';
import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart'
    show ReplyInfo, ReplyControl, MainListReply;
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/pages/common/reply/reply_card_cache.dart';
import 'package:PiliPlus/pages/common/reply/reply_controller.dart';
import 'package:fixnum/fixnum.dart' show Int64;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

ReplyInfo _root(
  int id, {
  bool isUpTop = false,
  List<ReplyInfo>? replies,
  int? count,
}) => ReplyInfo(
  id: Int64(id),
  replyControl: ReplyControl(isUpTop: isUpTop),
  replies: replies ?? const <ReplyInfo>[],
  count: Int64(count ?? replies?.length ?? 0),
);

ReplyInfo _sub(int id) => ReplyInfo(id: Int64(id));

class _TestReplyController extends ReplyController<MainListReply> {
  _TestReplyController(
    List<ReplyInfo> items, {
    int? totalCount,
    Int64? upMid,
  }) : super(count: totalCount ?? items.length) {
    loadingState.value = Success<List<ReplyInfo>?>(items);
    this.upMid = upMid ?? Int64(100);
  }

  @override
  int get oid => 1;

  @override
  int get replyType => 1;

  @override
  int get sourceId => 1;

  @override
  Future<LoadingState<MainListReply>> customGetData() async =>
      const Error('not used in test');
}

typedef _DeleteCallback = void Function(
  int rootIndex,
  ReplyInfo item,
  int? subIndex,
);
typedef _ToggleTopCallback = void Function(ReplyInfo item, int rootIndex);

/// 用与生产页面相同的 buildCachedReplyCard 缓存路径渲染卡片；
/// 卡片内部像 ReplyItemGrpc._buildSubReplyItem 一样在构建时捕获子回复下标。
class _TestReplyCard extends StatelessWidget {
  const _TestReplyCard({
    super.key,
    required this.item,
    required this.rootIndex,
    required this.onDelete,
    required this.onToggleTop,
  });

  final ReplyInfo item;
  final int rootIndex;
  final _DeleteCallback onDelete;
  final _ToggleTopCallback onToggleTop;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('root-${item.id}'),
              if (item.replyControl.isUpTop) const Text('TOP'),
              Text('共${item.count}条回复'),
              TextButton(
                key: ValueKey('toggle-${item.id}'),
                onPressed: () => onToggleTop(item, rootIndex),
                child: Text('toggle-${item.id}'),
              ),
            ],
          ),
          for (var i = 0; i < item.replies.length; i++)
            Row(
              children: [
                Text('sub-${item.replies[i].id}'),
                TextButton(
                  key: ValueKey('delete-${item.id}-${item.replies[i].id}'),
                  onPressed: () => onDelete(rootIndex, item, i),
                  child: Text('del-${item.replies[i].id}'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ReplyCardHarness extends StatefulWidget {
  const _ReplyCardHarness({
    required this.controller,
    required this.onCardBuild,
  });

  final _TestReplyController controller;
  final void Function(int index) onCardBuild;

  @override
  State<_ReplyCardHarness> createState() => _ReplyCardHarnessState();
}

class _ReplyCardHarnessState extends State<_ReplyCardHarness> {
  final _cache = IndexedWidgetCache();

  void _onDelete(int rootIndex, ReplyInfo item, int? subIndex) {
    widget.controller.onRemove(rootIndex, item, subIndex);
    setState(() {});
  }

  void _onToggleTop(ReplyInfo item, int rootIndex) {
    final list = widget.controller.loadingState.value.data!;
    applyReplyTopMutation(
      list,
      item,
      rootIndex,
      wasUpTop: item.replyControl.isUpTop,
    );
    widget.controller.loadingState.refresh();
    setState(() {});
  }

  /// 模拟分页追加数据后仅刷新列表（数据对象本身不变）。
  void reload() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.loadingState.value;
    if (state case Success(:final response)) {
      final items = response!;
      _cache.trim(items.length);
      return ListView.builder(
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return buildCachedReplyCard(
            cache: _cache,
            index: index,
            replyItem: item,
            stamp: (widget.controller.upMid, 1),
            builder: () {
              widget.onCardBuild(index);
              return _TestReplyCard(
                key: ValueKey('card-${item.id}'),
                item: item,
                rootIndex: index,
                onDelete: _onDelete,
                onToggleTop: _onToggleTop,
              );
            },
          );
        },
      );
    }
    return const SizedBox.shrink();
  }
}

Future<Map<int, int>> _pumpHarness(
  WidgetTester tester,
  _TestReplyController controller,
) async {
  final builds = <int, int>{};
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: _ReplyCardHarness(
          controller: controller,
          onCardBuild: (index) => builds[index] = (builds[index] ?? 0) + 1,
        ),
      ),
    ),
  );
  await tester.pump();
  return builds;
}

void main() {
  group('replyCardStamp', () {
    test('子回复删除/新增、置顶、替换与重排都会改变 stamp', () {
      final s0 = _sub(11);
      final s1 = _sub(12);
      final root = _root(1, replies: [s0, s1]);

      final base = replyCardStamp(root);
      expect(replyCardStamp(root), base, reason: '未变更时应命中缓存');

      // 置顶状态变化
      root.replyControl.isUpTop = true;
      final topChanged = replyCardStamp(root);
      expect(topChanged, isNot(base));
      root.replyControl.isUpTop = false;
      expect(replyCardStamp(root), base);

      // 子回复顺序变化（长度、count 不变）
      root.replies
        ..clear()
        ..addAll([s1, s0]);
      final reordered = replyCardStamp(root);
      expect(reordered, isNot(base));

      // 子回复删除：replies 长度与 count 同时变化
      root.replies
        ..clear()
        ..addAll([s0, s1])
        ..removeAt(0);
      root.count -= Int64(1);
      final removed = replyCardStamp(root);
      expect(removed, isNot(base));

      // 同长度下替换成另一个实例
      root.replies[0] = _sub(13);
      expect(replyCardStamp(root), isNot(removed));
    });
  });

  group('applyReplyTopMutation', () {
    test('index 0 置顶/取消置顶只切换自身标记', () {
      final a = _root(1, isUpTop: false);
      final list = <ReplyInfo>[a];

      applyReplyTopMutation(list, a, 0, wasUpTop: false);
      expect(list.single.replyControl.isUpTop, isTrue);

      applyReplyTopMutation(list, a, 0, wasUpTop: true);
      expect(list.single.replyControl.isUpTop, isFalse);
    });

    test('非首位置顶会移动到首位并清除原首位置顶标记', () {
      final a = _root(1, isUpTop: true);
      final b = _root(2, isUpTop: false);
      final c = _root(3, isUpTop: false);
      final list = <ReplyInfo>[a, b, c];

      applyReplyTopMutation(list, b, 1, wasUpTop: false);
      expect(list.map((e) => e.id).toList(), [Int64(2), Int64(1), Int64(3)]);
      expect(list[0].replyControl.isUpTop, isTrue);
      expect(list[1].replyControl.isUpTop, isFalse);

      // 取消刚置顶的评论：留在原位，仅取消标记
      applyReplyTopMutation(list, b, 0, wasUpTop: true);
      expect(list.map((e) => e.id).toList(), [Int64(2), Int64(1), Int64(3)]);
      expect(list[0].replyControl.isUpTop, isFalse);
    });
  });

  group('ReplyInfo 原地修改与缓存失效', () {
    testWidgets('删除内联子回复后卡片重建；再删同位置不会 RangeError', (tester) async {
      final s0 = _sub(11);
      final s1 = _sub(12);
      final s2 = _sub(13);
      final root = _root(1, replies: [s0, s1, s2]);
      final controller = _TestReplyController([root], totalCount: 5);
      final builds = await _pumpHarness(tester, controller);

      expect(find.text('sub-11'), findsOneWidget);
      expect(find.text('sub-12'), findsOneWidget);
      expect(find.text('sub-13'), findsOneWidget);
      expect(find.text('共3条回复'), findsOneWidget);
      expect(builds[0], 1);

      // 删除中间的子回复：count -= 1, replies.removeAt(1)，再 refresh
      await tester.tap(find.byKey(const ValueKey('delete-1-12')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('sub-12'), findsNothing);
      expect(find.text('sub-11'), findsOneWidget);
      expect(find.text('sub-13'), findsOneWidget);
      expect(find.text('共2条回复'), findsOneWidget);
      expect(controller.count.value, 4);
      expect(builds[0], 2, reason: '原地修改后卡片必须重建');

      // 再删除当前最后一条子回复：应使用重建后的下标 1 而不是旧的 2
      await tester.tap(find.byKey(const ValueKey('delete-1-13')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('sub-13'), findsNothing);
      expect(find.text('sub-11'), findsOneWidget);
      expect(find.text('共1条回复'), findsOneWidget);
      expect(controller.count.value, 3);
      expect(builds[0], 3);

      // 删除最后一条子回复
      await tester.tap(find.byKey(const ValueKey('delete-1-11')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('sub-11'), findsNothing);
      expect(find.text('共0条回复'), findsOneWidget);
      expect(controller.count.value, 2);
      expect(builds[0], 4);
    });

    testWidgets('子回复删除后再删下一条不会误删后面的一条', (tester) async {
      final root = _root(
        1,
        replies: [_sub(11), _sub(12), _sub(13), _sub(14)],
      );
      final controller = _TestReplyController([root]);
      await _pumpHarness(tester, controller);

      await tester.tap(find.byKey(const ValueKey('delete-1-12')));
      await tester.pump();
      expect(find.text('sub-12'), findsNothing);
      expect(find.text('共3条回复'), findsOneWidget);

      // 旧缓存如果未失效，该按钮闭包仍持有旧下标 2，会误删 sub-14
      await tester.tap(find.byKey(const ValueKey('delete-1-13')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('sub-13'), findsNothing, reason: '应删除 sub-13');
      expect(find.text('sub-14'), findsOneWidget, reason: '不能误删 sub-14');
      expect(find.text('sub-11'), findsOneWidget);
      expect(find.text('共2条回复'), findsOneWidget);
      expect(root.replies.map((e) => e.id).toList(), [Int64(11), Int64(14)]);
    });

    testWidgets('index 0 置顶/取消置顶时 TOP 徽标更新', (tester) async {
      final a = _root(1, replies: [_sub(11)]);
      final b = _root(2);
      final controller = _TestReplyController([a, b]);
      final builds = await _pumpHarness(tester, controller);

      expect(find.text('TOP'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('card-1')),
          matching: find.text('TOP'),
        ),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('toggle-1')));
      await tester.pump();
      expect(a.replyControl.isUpTop, isTrue);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('card-1')),
          matching: find.text('TOP'),
        ),
        findsOneWidget,
      );
      expect(find.text('TOP'), findsOneWidget);
      expect(builds[0], 2);

      await tester.tap(find.byKey(const ValueKey('toggle-1')));
      await tester.pump();
      expect(a.replyControl.isUpTop, isFalse);
      expect(find.text('TOP'), findsNothing);
      expect(builds[0], 3);
    });

    testWidgets('非首位置顶：移动到首位并清除原首项 TOP', (tester) async {
      final a = _root(1, isUpTop: true);
      final b = _root(2);
      final controller = _TestReplyController([a, b]);
      await _pumpHarness(tester, controller);

      await tester.tap(find.byKey(const ValueKey('toggle-2')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('card-2')),
          matching: find.text('TOP'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('card-1')),
          matching: find.text('TOP'),
        ),
        findsNothing,
      );
      expect(find.text('TOP'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('card-2'))).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('card-1'))).dy),
      );
    });

    testWidgets('分页追加时，未修改的旧卡片仍命中缓存不重建', (tester) async {
      final items = [
        for (var i = 0; i < 30; i++) _root(100 + i, replies: [_sub(1000 + i)]),
      ];
      final controller = _TestReplyController(items, totalCount: 30);
      final builds = await _pumpHarness(tester, controller);
      final builtBefore = Map<int, int>.of(builds);
      expect(builtBefore, isNotEmpty);

      // 模拟 loadMore：同一批数据对象保持不变，仅追加新评论并刷新
      final more = [
        for (var i = 30; i < 45; i++) _root(100 + i, replies: [_sub(1000 + i)]),
      ];
      controller.loadingState.value.data!.addAll(more);
      controller.count.value = 45;
      controller.loadingState.refresh();
      tester
          .state<_ReplyCardHarnessState>(find.byType(_ReplyCardHarness))
          .reload();
      await tester.pump();

      for (final entry in builtBefore.entries) {
        expect(
          builds[entry.key],
          entry.value,
          reason: '索引 ${entry.key} 的旧卡片不应因分页刷新被重建',
        );
      }

      // 滚动到新增区间，新评论正常构建
      await tester.scrollUntilVisible(
        find.text('root-140'),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(builds.keys.any((k) => k >= 30), isTrue);
      expect(find.text('root-140'), findsOneWidget);
    });
  });
}
