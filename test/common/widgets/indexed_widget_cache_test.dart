import 'package:PiliPlus/common/widgets/indexed_widget_cache.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _Probe extends StatelessWidget {
  const _Probe({required this.id, required this.onBuild});
  final int id;
  final void Function(int id) onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild(id);
    return SizedBox(height: 50, child: Text('item $id'));
  }
}

void main() {
  group('IndexedWidgetCache', () {
    test('相同索引+相同对象+相同 stamp 复用同一 Widget 实例', () {
      final cache = IndexedWidgetCache();
      final item = Object();
      var builds = 0;
      Widget build() => const SizedBox();
      final first = cache.getOrBuild(
        0,
        item,
        stamp: 1,
        builder: () {
          builds++;
          return build();
        },
      );
      final second = cache.getOrBuild(
        0,
        item,
        stamp: 1,
        builder: () {
          builds++;
          return build();
        },
      );
      expect(identical(first, second), isTrue);
      expect(builds, 1);
    });

    test('数据对象、stamp 或索引变化时重建', () {
      final cache = IndexedWidgetCache();
      var builds = 0;
      Widget b() {
        builds++;
        return SizedBox(key: ValueKey(builds));
      }

      final a = cache.getOrBuild(0, Object(), stamp: 1, builder: b);
      final bWidget = cache.getOrBuild(0, Object(), stamp: 1, builder: b);
      expect(identical(a, bWidget), isFalse);
      expect(builds, 2);

      final c = cache.getOrBuild(2, Object(), stamp: 1, builder: b);
      final d = cache.getOrBuild(2, Object(), stamp: 2, builder: b);
      expect(identical(c, d), isFalse);
      expect(builds, 4);
    });

    test('trim 清理超长索引，clear 清空全部', () {
      final cache = IndexedWidgetCache();
      final item = Object();
      var builds = 0;
      for (var i = 0; i < 5; i++) {
        cache.getOrBuild(
          i,
          item,
          builder: () {
            builds++;
            return const SizedBox();
          },
        );
      }
      expect(cache.length, 5);
      cache.trim(3);
      expect(cache.length, 3);
      // 0..2 仍命中缓存；3 已被清理，需要重建
      cache
        ..getOrBuild(0, item, builder: () => throw StateError('不应重建'))
        ..getOrBuild(
          3,
          item,
          builder: () {
            builds++;
            return const SizedBox();
          },
        );
      expect(builds, 6);
      cache.clear();
      expect(cache.length, 0);
    });

    test('LRU 上限：命中刷新最近使用顺序，超出淘汰最久未使用条目', () {
      final cache = IndexedWidgetCache(maxEntries: 3);
      final items = List.generate(10, (_) => Object());
      var builds = 0;
      Widget get(int index) => cache.getOrBuild(
        index,
        items[index],
        builder: () {
          builds++;
          return SizedBox(key: ValueKey(builds));
        },
      );

      get(0);
      get(1);
      get(2);
      expect(cache.length, 3);
      expect(builds, 3);

      // 命中 0 后它变为最近使用；再插入 3 应淘汰 1 而不是 0
      final w0 = get(0);
      expect(builds, 3);
      expect(identical(get(0), w0), isTrue);
      get(3);
      expect(cache.length, 3);
      expect(builds, 4);

      get(0);
      expect(builds, 4, reason: '命中过 0 不应被淘汰');
      get(1);
      expect(builds, 5, reason: '最久未使用的 1 应被淘汰后重建');
      expect(cache.length, 3);
      get(2);
      expect(builds, 6, reason: '再次淘汰 2 后重建');
      expect(cache.length, 3);
    });

    test('默认上限有界：长列表只保留最近 defaultMaxEntries 条', () {
      final cache = IndexedWidgetCache();
      expect(cache.maxEntries, IndexedWidgetCache.defaultMaxEntries);
      final items = List.generate(400, (_) => Object());
      final buildCounts = <int, int>{};
      Widget get(int index) => cache.getOrBuild(
        index,
        items[index],
        builder: () {
          buildCounts[index] = (buildCounts[index] ?? 0) + 1;
          return const SizedBox();
        },
      );

      const count = IndexedWidgetCache.defaultMaxEntries + 20;
      for (var i = 0; i < count; i++) {
        get(i);
      }
      expect(cache.length, IndexedWidgetCache.defaultMaxEntries);

      // 最近条目命中缓存不重建
      get(count - 1);
      expect(buildCounts[count - 1], 1);
      // 最早条目已被 LRU 淘汰，重新访问只重建它且长度仍不超上限
      get(0);
      expect(buildCounts[0], 2);
      expect(cache.length, IndexedWidgetCache.defaultMaxEntries);
      // 紧邻的较旧条目 1 也已被淘汰
      get(1);
      expect(buildCounts[1], 2);
      expect(cache.length, IndexedWidgetCache.defaultMaxEntries);
    });

    test('trim 后若仍超出 maxEntries 也会收敛（窗口/上限约束）', () {
      final cache = IndexedWidgetCache(maxEntries: 3);
      final item = Object();
      for (var i = 0; i < 4; i++) {
        cache.getOrBuild(i, item, builder: () => const SizedBox());
      }
      expect(cache.length, 3);
      // 0 已被淘汰，当前保留 1,2,3；trim(2) 清理越界的 2,3
      cache.trim(2);
      expect(cache.length, 1);
      cache.getOrBuild(0, item, builder: () => const SizedBox());
      expect(cache.length, 2);
      cache.getOrBuild(5, item, builder: () => const SizedBox());
      expect(cache.length, 3);
      cache.getOrBuild(6, item, builder: () => const SizedBox());
      expect(cache.length, 3);
      cache.trim(4);
      expect(cache.length, 1);
      cache.clear();
      expect(cache.length, 0);
    });

    testWidgets('列表分页追加时已构建的卡片不重建', (tester) async {
      final cache = IndexedWidgetCache();
      final items = List.generate(100, (i) => Object());
      final builds = <int, int>{};
      final count = ValueNotifier<int>(20);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder<int>(
            valueListenable: count,
            builder: (context, value, _) => ListView.builder(
              itemCount: value,
              itemExtent: 50,
              itemBuilder: (context, index) => cache.getOrBuild(
                index,
                items[index],
                stamp: value >= index ? index : -1,
                builder: () => _Probe(
                  id: index,
                  onBuild: (id) => builds[id] = (builds[id] ?? 0) + 1,
                ),
              ),
            ),
          ),
        ),
      );
      final builtBefore = Map<int, int>.of(builds);
      expect(builtBefore, isNotEmpty);

      count.value = 40;
      await tester.pump();
      // 已构建过的索引即使重新执行 itemBuilder 也不应重建子 Widget
      for (final entry in builtBefore.entries) {
        expect(
          builds[entry.key],
          entry.value,
          reason: '索引 ${entry.key} 被重复构建',
        );
      }
      // 新增区间仍可正常构建
      expect(find.text('item 21'), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pump();
      expect(builds.keys.any((k) => k >= 20), isTrue);
    });
  });
}
