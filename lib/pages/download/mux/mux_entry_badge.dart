import 'package:PiliPlus/models/common/badge_type.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/mux/local_mux_service.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/common/widgets/badge.dart';
import 'package:material_ui/material_ui.dart';

/// 徽标文案：合并中 xx% / 排队中 / 待保存 / 已保存 / 失败。
String? muxBadgeText(MuxJob? job) {
  if (job == null) return null;
  final percent = (job.progress.clamp(0.0, 1.0) * 100).floor();
  final publishPercent = (job.publishProgress.clamp(0.0, 1.0) * 100).floor();
  return switch (job.status) {
    MuxJobStatus.validating || MuxJobStatus.queued => '排队中',
    MuxJobStatus.muxing => '合并中 $percent%',
    MuxJobStatus.verifying || MuxJobStatus.ready => '待保存',
    MuxJobStatus.publishing => '保存中 $publishPercent%',
    MuxJobStatus.needsPermission => '待保存',
    MuxJobStatus.done => job.skipped ? '已跳过' : '已保存',
    MuxJobStatus.failed => '失败',
    MuxJobStatus.canceled => '已取消',
  };
}

PBadgeType muxBadgeType(MuxJob job) => switch (job.status) {
  MuxJobStatus.failed => PBadgeType.error,
  MuxJobStatus.done => job.skipped ? PBadgeType.gray : PBadgeType.secondary,
  MuxJobStatus.muxing || MuxJobStatus.publishing => PBadgeType.primary,
  MuxJobStatus.needsPermission => PBadgeType.gray,
  MuxJobStatus.canceled => PBadgeType.gray,
  _ => PBadgeType.gray,
};

/// 已缓存卡片徽标：只做视觉叠加，不拦截点击播放。
class MuxEntryBadge extends StatelessWidget {
  const MuxEntryBadge({super.key, required this.job});

  final MuxJob? job;

  @override
  Widget build(BuildContext context) {
    final text = muxBadgeText(job);
    if (text == null || job == null) return const SizedBox.shrink();
    return PBadge(
      text: text,
      left: 6.0,
      top: 6.0,
      type: muxBadgeType(job!),
      fontSize: 11,
    );
  }
}

/// 季/分 P 卡片聚合徽标：取最需要关注的任务（合并中 > 保存中 > 排队 >
/// 待保存 > 失败 > 已保存）。
MuxJob? representativeMuxJob(
  Iterable<BiliDownloadEntryInfo> entries,
  LocalMuxService service,
) {
  int priority(MuxJob job) => switch (job.status) {
    MuxJobStatus.muxing => 0,
    MuxJobStatus.publishing => 1,
    MuxJobStatus.verifying || MuxJobStatus.ready => 2,
    MuxJobStatus.validating || MuxJobStatus.queued => 3,
    MuxJobStatus.needsPermission => 4,
    MuxJobStatus.failed => 5,
    MuxJobStatus.done => 6,
    MuxJobStatus.canceled => 7,
  };

  MuxJob? best;
  var bestPriority = 100;
  for (final entry in entries) {
    final job = service.latestJobForEntry(entry);
    if (job == null) continue;
    final p = priority(job);
    if (p < bestPriority) {
      best = job;
      bestPriority = p;
    }
  }
  return best;
}
