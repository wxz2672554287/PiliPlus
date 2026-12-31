import 'dart:io' show Platform;

/// UI 帧率实验开关（全部默认关闭，保持现状；用环境变量做启动级 A/B）。
///
/// - [zeroImageFadeEnv]：`PILIPLUS_UI_ZERO_IMAGE_FADE=1` 时图片淡入时长归零，
///   消除滚动时每张新进入图片的 opacity 合成层。
/// - [flatCardsEnv]：`PILIPLUS_UI_FLAT_CARDS=1` 时 Card 使用 elevation=0 +
///   等价预混色，跳过正在渲染中每次 paint 的无用 drawShadow 路径。
abstract final class UiGpuFlags {
  static const String zeroImageFadeEnv = 'PILIPLUS_UI_ZERO_IMAGE_FADE';
  static const String flatCardsEnv = 'PILIPLUS_UI_FLAT_CARDS';

  static final bool zeroImageFade = _readFlag(zeroImageFadeEnv);
  static final bool flatCards = _readFlag(flatCardsEnv);

  /// 解析布尔环境变量：1/true/on/yes（忽略大小写与首尾空白）视为开启。
  static bool parseFlag(String? value) {
    if (value == null) return false;
    switch (value.trim().toLowerCase()) {
      case '1':
      case 'true':
      case 'on':
      case 'yes':
        return true;
      default:
        return false;
    }
  }

  static bool _readFlag(String name) {
    try {
      return parseFlag(Platform.environment[name]);
    } catch (_) {
      return false;
    }
  }
}
