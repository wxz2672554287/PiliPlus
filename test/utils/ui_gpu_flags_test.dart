import 'dart:io' show Directory;

import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/models/common/image_type.dart';
import 'package:PiliPlus/utils/perf/ui_gpu_flags.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/theme_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('UiGpuFlags.parseFlag', () {
    test('仅明确的真值开启，默认关闭', () {
      for (final v in ['1', 'true', 'TRUE', 'on', 'On', 'yes', ' yes ']) {
        expect(UiGpuFlags.parseFlag(v), isTrue, reason: 'value=$v');
      }
      for (final v in [null, '', '0', 'false', 'off', 'no', 'random']) {
        expect(UiGpuFlags.parseFlag(v), isFalse, reason: 'value=$v');
      }
    });

    test('环境变量名保持稳定（供 gui-tester A/B 使用）', () {
      expect(UiGpuFlags.zeroImageFadeEnv, 'PILIPLUS_UI_ZERO_IMAGE_FADE');
      expect(UiGpuFlags.flatCardsEnv, 'PILIPLUS_UI_FLAT_CARDS');
    });
  });

  group('NetworkImgLayer.resolveFadeInDuration', () {
    const defaultAvatar = Duration(milliseconds: 120);
    const defaultNormal = Duration(milliseconds: 60);

    test('默认（开关关闭）：头像 120ms、其它按显式值/默认 60ms', () {
      expect(
        NetworkImgLayer.resolveFadeInDuration(
          type: ImageType.avatar,
          configured: null,
          disableFade: false,
        ),
        defaultAvatar,
      );
      expect(
        NetworkImgLayer.resolveFadeInDuration(
          type: ImageType.def,
          configured: null,
          disableFade: false,
        ),
        defaultNormal,
      );
      expect(
        NetworkImgLayer.resolveFadeInDuration(
          type: ImageType.def,
          configured: defaultNormal,
          disableFade: false,
        ),
        defaultNormal,
      );
      // QA 修复保留：显式传入值优先（含 0 与 120ms）
      expect(
        NetworkImgLayer.resolveFadeInDuration(
          type: ImageType.avatar,
          configured: Duration.zero,
          disableFade: false,
        ),
        Duration.zero,
      );
      expect(
        NetworkImgLayer.resolveFadeInDuration(
          type: ImageType.avatar,
          configured: defaultAvatar,
          disableFade: false,
        ),
        defaultAvatar,
      );
      expect(
        NetworkImgLayer.resolveFadeInDuration(
          type: ImageType.avatar,
          configured: const Duration(milliseconds: 30),
          disableFade: false,
        ),
        const Duration(milliseconds: 30),
      );
    });

    test('ZERO_IMAGE_FADE 开启：所有类型/显式值均归零', () {
      for (final type in ImageType.values) {
        for (final configured in <Duration?>[
          null,
          Duration.zero,
          defaultNormal,
          defaultAvatar,
        ]) {
          expect(
            NetworkImgLayer.resolveFadeInDuration(
              type: type,
              configured: configured,
              disableFade: true,
            ),
            Duration.zero,
            reason: 'type=$type configured=$configured',
          );
        }
      }
    });

    test('widget getter 透传解析逻辑（默认开关下与 QA 规则一致）', () {
      const normal = NetworkImgLayer(src: 'x', width: 10, height: 10);
      expect(normal.fadeInDuration, isNull);
      expect(normal.effectiveFadeInDuration, defaultNormal);
      const avatar = NetworkImgLayer(
        src: 'x',
        width: 10,
        height: 10,
        type: ImageType.avatar,
      );
      expect(avatar.fadeInDuration, isNull);
      expect(avatar.effectiveFadeInDuration, defaultAvatar);
      const explicitZeroAvatar = NetworkImgLayer(
        src: 'x',
        width: 10,
        height: 10,
        type: ImageType.avatar,
        fadeInDuration: Duration.zero,
      );
      expect(explicitZeroAvatar.effectiveFadeInDuration, Duration.zero);
    });
  });

  group('ThemeUtils flatCards A/B', () {
    late Directory tempDir;

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'piliplus-ui-flags-test-',
      );
      Hive.init(tempDir.path);
      GStorage.setting = await Hive.openBox('setting');
      GStorage.video = await Hive.openBox('video');
      GStorage.localCache = await Hive.openBox('localCache');
    });

    tearDownAll(() async {
      await Hive.close();
      await tempDir.delete(recursive: true);
    });

    test(
      'flatCards=false（默认）：保持 elevation=1、transparent shadow 与原 surfaceTint',
      () {
        for (final dark in [false, true]) {
          final scheme = ColorScheme.fromSeed(
            seedColor: Colors.blue,
            brightness: dark ? Brightness.dark : Brightness.light,
          );
          final theme = ThemeUtils.getThemeData(
            colorScheme: scheme,
            isDynamic: false,
            isDark: dark,
            flatCards: false,
          );
          expect(theme.cardTheme.elevation, 1);
          expect(theme.cardTheme.shadowColor, Colors.transparent);
          expect(theme.cardTheme.color, isNull);
          expect(
            theme.cardTheme.surfaceTintColor,
            dark ? scheme.onSurfaceVariant : null,
          );
        }
      },
    );

    test('flatCards=true：elevation=0，预混颜色与默认模式最终渲染色一致', () {
      for (final dark in [false, true]) {
        final scheme = ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: dark ? Brightness.dark : Brightness.light,
        );
        final normal = ThemeUtils.getThemeData(
          colorScheme: scheme,
          isDynamic: false,
          isDark: dark,
          flatCards: false,
        );
        final flat = ThemeUtils.getThemeData(
          colorScheme: scheme,
          isDynamic: false,
          isDark: dark,
          flatCards: true,
        );
        expect(flat.cardTheme.elevation, 0);
        expect(flat.cardTheme.shadowColor, Colors.transparent);
        expect(flat.cardTheme.surfaceTintColor, isNull);
        expect(flat.cardTheme.color, isNotNull);
        // 默认路径 Material 渲染色 = applySurfaceTint(surfaceContainerLow, tint, elevation)
        final expected = ElevationOverlay.applySurfaceTint(
          scheme.surfaceContainerLow,
          normal.cardTheme.surfaceTintColor,
          normal.cardTheme.elevation!,
        );
        expect(flat.cardTheme.color, expected);
        expect(
          flat.cardTheme.color,
          ElevationOverlay.applySurfaceTint(
            scheme.surfaceContainerLow,
            dark ? scheme.onSurfaceVariant : null,
            1,
          ),
        );
      }
    });
  });
}
