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
        cache.getOrBuild(i, item, builder: () {
          builds++;
          return const SizedBox();
        });
      }
      expect(cache.length, 5);
      cache.trim(3);
      expect(cache.length, 3);
      // 0..2 仍命中缓存；3 已被清理，需要重建
      cache
        ..getOrBuild(0, item, builder: () => throw StateError('不应重建'))
        ..getOrBuild(3, item, builder: () {
          builds++;
          return const SizedBox();
        });
      expect(builds, 6);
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
