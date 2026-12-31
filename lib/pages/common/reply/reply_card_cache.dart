import 'package:PiliPlus/common/widgets/indexed_widget_cache.dart';
import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart'
    show ReplyInfo;
import 'package:flutter/widgets.dart';

/// 评论卡片中会被原地修改的展示状态签名。
///
/// [ReplyInfo] 是可变 protobuf 消息：删除/新增子回复、置顶等操作会直接修改
/// [ReplyInfo.count]、[ReplyInfo.replies] 或 [ReplyInfo.replyControl.isUpTop]，
/// 然后只调用 `loadingState.refresh()`。评论列表的 [IndexedWidgetCache] 必须把
/// 这些字段纳入 stamp，才能感知原地修改并重建卡片；否则会复用同一个 Widget
/// 实例，`Element.updateChild` 直接短接，导致 UI 陈旧且删除回调持有旧的
/// 子回复下标。
Object replyCardStamp(ReplyInfo replyItem) {
  return (
    replyItem.count,
    replyItem.replies.length,
    Object.hashAll(replyItem.replies.map(identityHashCode)),
    replyItem.replyControl.isUpTop,
  );
}

/// 从缓存获取评论卡片：数据对象 + 视图 stamp + ReplyInfo 可变展示状态。
Widget buildCachedReplyCard({
  required IndexedWidgetCache cache,
  required int index,
  required ReplyInfo replyItem,
  required Object stamp,
  required Widget Function() builder,
}) {
  return cache.getOrBuild(
    index,
    replyItem,
    stamp: (stamp, replyCardStamp(replyItem)),
    builder: builder,
  );
}

/// 原地应用“置顶/取消置顶”的服务端成功结果。
///
/// - 切换目标评论的 `isUpTop`；
/// - 若从非置顶改为置顶且不在首项：清除原首项的置顶标记并把目标移到首位；
/// - 调用方需在之后调用 `loadingState.refresh()` 刷新界面。
void applyReplyTopMutation(
  List<ReplyInfo> list,
  ReplyInfo item,
  int index, {
  required bool wasUpTop,
}) {
  item.replyControl.isUpTop = !wasUpTop;
  if (!wasUpTop && index != 0) {
    list
      ..first.replyControl.isUpTop = false
      ..insert(0, list.removeAt(index));
  }
}
