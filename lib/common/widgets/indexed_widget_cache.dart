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
/// 注意：只适用于不捕获 BuildContext 的列表项（闭包只能捕获 State/索引/数据），
/// 否则元素被回收后复用缓存 Widget 可能拿到失效的 Context。
class IndexedWidgetCache {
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
      return entry.widget;
    }
    final widget = builder();
    _entries[index] = _IndexedCacheEntry(identity, stamp, widget);
    return widget;
  }

  /// 清理索引 >= [length] 的过期缓存；[length] 为当前 itemCount。
  void trim(int length) {
    if (_entries.isEmpty) return;
    _entries.removeWhere((key, _) => key >= length);
  }

  void clear() => _entries.clear();

  int get length => _entries.length;
}

class _IndexedCacheEntry {
  const _IndexedCacheEntry(this.identity, this.stamp, this.widget);

  final Object? identity;
  final Object? stamp;
  final Widget widget;
}
