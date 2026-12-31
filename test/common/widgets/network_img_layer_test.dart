import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('网格/评论图片默认淡入 60ms，头像保留 120ms', () {
    const normal = NetworkImgLayer(src: 'x', width: 10, height: 10);
    expect(normal.fadeInDuration, const Duration(milliseconds: 60));
    const adaptive = NetworkImgLayer.adaptive(src: 'x');
    expect(adaptive.fadeInDuration, const Duration(milliseconds: 60));
    expect(
      NetworkImgLayer.avatarFadeInDuration,
      const Duration(milliseconds: 120),
    );
    // 显式传入的时长（单图/富文本等 120ms 或 0）保持不变
    const explicit = NetworkImgLayer(
      src: 'x',
      width: 10,
      height: 10,
      fadeInDuration: Duration(milliseconds: 120),
    );
    expect(explicit.fadeInDuration, const Duration(milliseconds: 120));
  });
}
