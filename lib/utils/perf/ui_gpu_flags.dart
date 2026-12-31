import 'dart:io' show Platform;

import 'package:flutter/rendering.dart' show ScrollCacheExtent;

/// UI 帧率实验开关。
///
/// - [zeroImageFadeEnv]：`PILIPLUS_UI_ZERO_IMAGE_FADE=1` 时强制所有图片淡入归零
///   （含显式传入的非零 fadeInDuration）。图片淡入默认时长本身已为 0，此开关
///   保留给需要强制消除显式淡入的 A/B 场景。
/// - [flatCardsEnv]：Card 默认使用 elevation=0 + 等价预混色，跳过正在渲染中
///   每次 paint 的 drawShadow / surfaceTint 路径；`PILIPLUS_UI_FLAT_CARDS=0`
///   （或 false/off/no）可恢复旧的 elevation=1 路径做 A/B。
/// - [cacheExtentEnv]：`PILIPLUS_UI_CACHE_EXTENT=500` 等正数时覆盖 Rcmd / Hot /
///   视频评论列表 viewport 的 cacheExtent（逻辑像素）；未设置或非法时返回
///   null，沿用 Flutter 默认 250。
abstract final class UiGpuFlags {
  static const String zeroImageFadeEnv = 'PILIPLUS_UI_ZERO_IMAGE_FADE';
  static const String flatCardsEnv = 'PILIPLUS_UI_FLAT_CARDS';
  static const String cacheExtentEnv = 'PILIPLUS_UI_CACHE_EXTENT';

  /// 强制图片淡入归零（含显式非零值）。默认关。
  static final bool zeroImageFade = _readFlag(zeroImageFadeEnv);

  /// 扁平卡片：默认开启；显式 `0/false/off/no` 关闭。
  static final bool flatCards = _readFlag(flatCardsEnv, defaultValue: true);

  /// 列表 viewport cacheExtent 覆盖值；未设置/非法时为 null。
  static final double? cacheExtent = _readCacheExtent(cacheExtentEnv);

  /// 直接传给 CustomScrollView.scrollCacheExtent；未设置时为 null（沿用默认）。
  static final ScrollCacheExtent? scrollCacheExtent = cacheExtent == null
      ? null
      : ScrollCacheExtent.pixels(cacheExtent!);

  /// 解析布尔环境变量：1/true/on/yes（忽略大小写与首尾空白）视为开启，
  /// 0/false/off/no 视为关闭；其它值/未设置返回 [defaultValue]。
  static bool parseFlag(String? value, {bool defaultValue = false}) {
    if (value == null) return defaultValue;
    switch (value.trim().toLowerCase()) {
      case '1':
      case 'true':
      case 'on':
      case 'yes':
        return true;
      case '0':
      case 'false':
      case 'off':
      case 'no':
        return false;
      default:
        return defaultValue;
    }
  }

  static bool _readFlag(String name, {bool defaultValue = false}) {
    try {
      return parseFlag(Platform.environment[name], defaultValue: defaultValue);
    } catch (_) {
      return defaultValue;
    }
  }

  /// 解析 cacheExtent 覆盖值：仅接受有限的严格正数，否则返回 null。
  static double? parseCacheExtent(String? value) {
    if (value == null) return null;
    final parsed = double.tryParse(value.trim());
    if (parsed == null || !parsed.isFinite || parsed <= 0) return null;
    return parsed;
  }

  static double? _readCacheExtent(String name) {
    try {
      return parseCacheExtent(Platform.environment[name]);
    } catch (_) {
      return null;
    }
  }
}
