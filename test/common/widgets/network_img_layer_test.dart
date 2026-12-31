import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/models/common/image_type.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NetworkImgLayer fadeInDuration', () {
    test('未显式传入：普通/自适应默认 60ms，头像默认 120ms', () {
      const normal = NetworkImgLayer(src: 'x', width: 10, height: 10);
      expect(normal.fadeInDuration, isNull);
      expect(normal.effectiveFadeInDuration, const Duration(milliseconds: 60));

      const adaptive = NetworkImgLayer.adaptive(src: 'x');
      expect(adaptive.fadeInDuration, isNull);
      expect(
        adaptive.effectiveFadeInDuration,
        const Duration(milliseconds: 60),
      );

      const avatar = NetworkImgLayer(
        src: 'x',
        width: 10,
        height: 10,
        type: ImageType.avatar,
      );
      expect(avatar.fadeInDuration, isNull);
      expect(
        avatar.effectiveFadeInDuration,
        NetworkImgLayer.avatarFadeInDuration,
      );
      expect(
        NetworkImgLayer.avatarFadeInDuration,
        const Duration(milliseconds: 120),
      );
    });

    test('显式传入按传入值生效（含 Duration.zero 与 120ms）', () {
      // 视频简介 UP 主头像显式传 0：必须保持 0，不能被默认 120ms 覆盖
      const explicitZeroAvatar = NetworkImgLayer(
        src: 'x',
        width: 35,
        height: 35,
        type: ImageType.avatar,
        fadeInDuration: Duration.zero,
      );
      expect(explicitZeroAvatar.fadeInDuration, Duration.zero);
      expect(explicitZeroAvatar.effectiveFadeInDuration, Duration.zero);

      const explicit120Avatar = NetworkImgLayer(
        src: 'x',
        width: 35,
        height: 35,
        type: ImageType.avatar,
        fadeInDuration: Duration(milliseconds: 120),
      );
      expect(
        explicit120Avatar.effectiveFadeInDuration,
        const Duration(milliseconds: 120),
      );

      const explicit30Avatar = NetworkImgLayer(
        src: 'x',
        width: 35,
        height: 35,
        type: ImageType.avatar,
        fadeInDuration: Duration(milliseconds: 30),
      );
      expect(
        explicit30Avatar.effectiveFadeInDuration,
        const Duration(milliseconds: 30),
      );

      const explicit120Normal = NetworkImgLayer(
        src: 'x',
        width: 10,
        height: 10,
        fadeInDuration: Duration(milliseconds: 120),
      );
      expect(
        explicit120Normal.effectiveFadeInDuration,
        const Duration(milliseconds: 120),
      );

      const explicitZeroAdaptive = NetworkImgLayer.adaptive(
        src: 'x',
        type: ImageType.avatar,
        fadeInDuration: Duration.zero,
      );
      expect(explicitZeroAdaptive.effectiveFadeInDuration, Duration.zero);
    });
  });
}
