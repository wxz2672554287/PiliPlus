import 'dart:io' show Directory, Platform;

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

    test('defaultValue：未设置/非法值走默认，显式 0/false 关闭', () {
      expect(UiGpuFlags.parseFlag(null, defaultValue: true), isTrue);
      expect(UiGpuFlags.parseFlag('random', defaultValue: true), isTrue);
      for (final v in ['0', 'false', 'FALSE', 'off', 'no', ' no ']) {
        expect(
          UiGpuFlags.parseFlag(v, defaultValue: true),
          isFalse,
          reason: 'value=$v',
        );
      }
      for (final v in ['1', 'true', 'on', 'yes']) {
        expect(UiGpuFlags.parseFlag(v, defaultValue: false), isTrue);
      }
    });

    test('环境变量名保持稳定（供 gui-tester A/B 使用）', () {
      expect(UiGpuFlags.zeroImageFadeEnv, 'PILIPLUS_UI_ZERO_IMAGE_FADE');
      expect(UiGpuFlags.flatCardsEnv, 'PILIPLUS_UI_FLAT_CARDS');
      expect(UiGpuFlags.cacheExtentEnv, 'PILIPLUS_UI_CACHE_EXTENT');
      expect(UiGpuFlags.rcmdCoverScaleEnv, 'PILIPLUS_UI_RCMD_COVER_SCALE');
      expect(UiGpuFlags.rcmdCoverMaskEnv, 'PILIPLUS_UI_RCMD_COVER_MASK');
      expect(
        UiGpuFlags.rcmdCoverBoundaryEnv,
        'PILIPLUS_UI_RCMD_COVER_BOUNDARY',
      );
      expect(UiGpuFlags.rcmdNoInkEnv, 'PILIPLUS_UI_RCMD_NO_INK');
    });

    test('Rcmd 开关：COVER_MASK 默认开启，其余实验开关默认关闭', () {
      // r2b（2.2.2+5873，54f9b82ac）六变体实测仅 COVER_MASK 有一致正向信号：
      // 稳态 raster p50 2.80–2.91ms → 1.94–2.09ms，改为默认开启（显式
      // 0/false/off/no 关闭）；SCALE/BOUNDARY/NO_INK 仍默认关。与 flatCards
      // 测试同一策略：若本机显式设置了 A/B 环境变量则只校验解析结果一致。
      final rawMask = Platform.environment[UiGpuFlags.rcmdCoverMaskEnv];
      expect(
        UiGpuFlags.rcmdCoverMask,
        UiGpuFlags.parseFlag(rawMask, defaultValue: true),
      );
      if (rawMask == null) {
        expect(UiGpuFlags.rcmdCoverMask, isTrue);
      }
      for (final (name, actual) in [
        (UiGpuFlags.rcmdCoverBoundaryEnv, UiGpuFlags.rcmdCoverBoundary),
        (UiGpuFlags.rcmdNoInkEnv, UiGpuFlags.rcmdNoInk),
      ]) {
        final raw = Platform.environment[name];
        expect(actual, UiGpuFlags.parseFlag(raw), reason: 'name=$name');
        if (raw == null) {
          expect(actual, isFalse, reason: 'name=$name');
        }
      }
      final rawScale = Platform.environment[UiGpuFlags.rcmdCoverScaleEnv];
      expect(UiGpuFlags.rcmdCoverScale, UiGpuFlags.parseScale(rawScale));
      if (rawScale == null) {
        expect(UiGpuFlags.rcmdCoverScale, isNull);
      }
    });

    test('flatCards 默认开启（未设置环境变量时为 true）', () {
      // flutter test 不会注入 PILIPLUS_UI_FLAT_CARDS；若本机显式设置了该
      // 环境变量（A/B），则只校验解析结果与开关一致。
      final raw = Platform.environment[UiGpuFlags.flatCardsEnv];
      expect(
        UiGpuFlags.flatCards,
        UiGpuFlags.parseFlag(raw, defaultValue: true),
      );
      if (raw == null) {
        expect(UiGpuFlags.flatCards, isTrue);
      }
    });
  });

  group('UiGpuFlags.parseCacheExtent', () {
    test('仅接受正的有限数，其余返回 null', () {
      expect(UiGpuFlags.parseCacheExtent('500'), 500);
      expect(UiGpuFlags.parseCacheExtent('800'), 800);
      expect(UiGpuFlags.parseCacheExtent(' 250 '), 250);
      expect(UiGpuFlags.parseCacheExtent('123.5'), 123.5);
      for (final v in [
        null,
        '',
        '0',
        '-1',
        'abc',
        'NaN',
        'Infinity',
      ]) {
        expect(
          UiGpuFlags.parseCacheExtent(v),
          isNull,
          reason: 'value=$v',
        );
      }
    });
  });

  group('UiGpuFlags.parseScale', () {
    test('仅 (0,1) 内的有限数生效，其余返回 null（不缩放）', () {
      expect(UiGpuFlags.parseScale('0.75'), 0.75);
      expect(UiGpuFlags.parseScale('0.5'), 0.5);
      expect(UiGpuFlags.parseScale(' 0.6 '), 0.6);
      for (final v in [
        null,
        '',
        '0',
        '-0.5',
        '1',
        '1.0',
        '1.5',
        'abc',
        'NaN',
        'Infinity',
      ]) {
        expect(UiGpuFlags.parseScale(v), isNull, reason: 'value=$v');
      }
    });
  });

  group('NetworkImgLayer.resolveFadeInDuration', () {
    const defaultAvatar = Duration.zero;
    const defaultNormal = Duration.zero;

    test('默认（开关关闭）：未显式传入不淡入，显式非零值仍然生效', () {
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
          configured: const Duration(milliseconds: 60),
          disableFade: false,
        ),
        const Duration(milliseconds: 60),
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
          configured: const Duration(milliseconds: 120),
          disableFade: false,
        ),
        const Duration(milliseconds: 120),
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
          const Duration(milliseconds: 60),
          const Duration(milliseconds: 120),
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

    test('widget getter 透传解析逻辑（默认不淡入，显式值优先）', () {
      const normal = NetworkImgLayer(src: 'x', width: 10, height: 10);
      expect(normal.fadeInDuration, isNull);
      expect(normal.effectiveFadeInDuration, Duration.zero);
      const avatar = NetworkImgLayer(
        src: 'x',
        width: 10,
        height: 10,
        type: ImageType.avatar,
      );
      expect(avatar.fadeInDuration, isNull);
      expect(avatar.effectiveFadeInDuration, Duration.zero);
      const explicitZeroAvatar = NetworkImgLayer(
        src: 'x',
        width: 10,
        height: 10,
        type: ImageType.avatar,
        fadeInDuration: Duration.zero,
      );
      expect(explicitZeroAvatar.effectiveFadeInDuration, Duration.zero);
      const explicitFade = NetworkImgLayer(
        src: 'x',
        width: 10,
        height: 10,
        fadeInDuration: Duration(milliseconds: 80),
      );
      expect(
        explicitFade.effectiveFadeInDuration,
        const Duration(milliseconds: 80),
      );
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
      'flatCards=false（显式关闭 A/B）：保持 elevation=1、transparent shadow 与原 surfaceTint',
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

    test('未显式传入 flatCards 时跟随 UiGpuFlags.flatCards（默认扁平）', () {
      for (final dark in [false, true]) {
        final scheme = ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: dark ? Brightness.dark : Brightness.light,
        );
        final theme = ThemeUtils.getThemeData(
          colorScheme: scheme,
          isDynamic: false,
          isDark: dark,
        );
        expect(theme.cardTheme.elevation, UiGpuFlags.flatCards ? 0 : 1);
        expect(
          theme.cardTheme.surfaceTintColor,
          UiGpuFlags.flatCards ? null : (dark ? scheme.onSurfaceVariant : null),
        );
      }
    });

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
