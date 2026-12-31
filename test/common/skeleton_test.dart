import 'package:PiliPlus/common/skeleton/skeleton.dart';
import 'package:PiliPlus/common/skeleton/video_card_v.dart';
import 'package:PiliPlus/common/skeleton/video_reply.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Skeleton 静态占位：无 Ticker、无 ShaderMask、子组件原样渲染', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: Skeleton(
            child: SizedBox(
              key: ValueKey('skeleton-child'),
              width: 120,
              height: 40,
            ),
          ),
        ),
      ),
    );
    expect(tester.binding.transientCallbackCount, 0);
    expect(find.byType(ShaderMask), findsNothing);
    expect(find.byKey(const ValueKey('skeleton-child')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('skeleton-child'))),
      const Size(120, 40),
    );
    // 等待任意时间也不会产生调度帧/重建
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多个骨架同时存在不产生任何常驻动画', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SingleChildScrollView(
          child: Column(
            children: [
              SizedBox(width: 800, height: 600, child: VideoCardVSkeleton()),
              SizedBox(width: 800, height: 600, child: VideoCardVSkeleton()),
              SizedBox(width: 800, height: 140, child: VideoReplySkeleton()),
              SizedBox(width: 800, height: 140, child: VideoReplySkeleton()),
              SizedBox(width: 800, height: 140, child: VideoReplySkeleton()),
            ],
          ),
        ),
      ),
    );
    expect(tester.binding.transientCallbackCount, 0);
    expect(find.byType(ShaderMask), findsNothing);
    expect(find.byType(Skeleton), findsNWidgets(5));
    await tester.pump(const Duration(seconds: 2));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });
}
