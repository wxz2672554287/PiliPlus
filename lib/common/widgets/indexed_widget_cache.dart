import 'package:flutter/widgets.dart';

/// 按列表索引缓存已构建的 Widget。
///
/// 分页追加（loadMore）时已有索引对应的数据对象不变，命中缓存直接返回同一个
/// Widget 实例；Flutter 的 Element.updateChild 在 child.widget == newWidget 时
/// 会跳过 update/build，因此只构建新增区间，不再重建已在屏幕上的卡片。
///
/// 以下情况自动重建对应条目：
/// - 数据对象不是同一个实例（刷新、排序、删除导致移位）；
/// - [stamp] 变化（高亮、选中、附加状态变化）；
/// - 索引超出新的列表长度时由 [trim] 清理。
///
/// 缓存条目数有上限（[maxEntries]，默认 [defaultMaxEntries]），命中时刷新
/// 最近使用顺序，超出后按 LRU 淘汰最久未使用的条目，避免长列表滚动把历史
/// 卡片 Widget 与闭包无限保留；页面进入 Loading/Error/空列表状态时应调用
/// [clear] 释放旧条目。
///
/// 注意：只适用于不捕获 BuildContext 的列表项（闭包只能捕获 State/索引/数据），
/// 否则元素被回收后复用缓存 Widget 可能拿到失效的 Context。
class IndexedWidgetCache {
  IndexedWidgetCache({this.maxEntries = defaultMaxEntries})
    : assert(maxEntries > 0, 'maxEntries must be positive');

  /// 默认 LRU 上限：覆盖典型桌面窗口的可见区 + cacheExtent 预构建卡片，
  /// 同时让长列表滚动后的旧卡片能够被回收。
  static const int defaultMaxEntries = 256;

  /// 最多保留的条目数；超出后淘汰最久未使用的索引。
  final int maxEntries;

  final Map<int, _IndexedCacheEntry> _entries = <int, _IndexedCacheEntry>{};

  Widget getOrBuild(
    int index,
    Object? identity, {
    Object? stamp,
    required Widget Function() builder,
  }) {
    final entry = _entries[index];
    if (entry != null &&
        identical(entry.identity, identity) &&
        entry.stamp == stamp) {
      // Map 字面量保持插入顺序；命中时移到末尾标记为最近使用。
      _entries
        ..remove(index)
        ..[index] = entry;
      return entry.widget;
    }
    final widget = builder();
    _entries
      ..remove(index)
      ..[index] = _IndexedCacheEntry(identity, stamp, widget);
    _evictOverflow();
    return widget;
  }

  /// 清理索引 >= [length] 的过期缓存；[length] 为当前 itemCount。
  void trim(int length) {
    if (_entries.isEmpty) return;
    _entries.removeWhere((key, _) => key >= length);
    _evictOverflow();
  }

  void clear() => _entries.clear();

  int get length => _entries.length;

  void _evictOverflow() {
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }
}

class _IndexedCacheEntry {
  const _IndexedCacheEntry(this.identity, this.stamp, this.widget);

  final Object? identity;
  final Object? stamp;
  final Widget widget;
}
