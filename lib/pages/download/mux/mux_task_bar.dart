import 'package:PiliPlus/services/mux/local_mux_service.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:collection/collection.dart';
import 'package:get/get.dart' show Obx;
import 'package:material_ui/material_ui.dart';

/// 任务面板中的单项状态文案。
String muxJobStatusLine(MuxJob job) {
  final muxPercent = (job.progress.clamp(0.0, 1.0) * 100).floor();
  final publishPercent = (job.publishProgress.clamp(0.0, 1.0) * 100).floor();
  return switch (job.status) {
    MuxJobStatus.validating || MuxJobStatus.queued => '排队中',
    MuxJobStatus.muxing => '合并中 $muxPercent%',
    MuxJobStatus.verifying => '校验成品中',
    MuxJobStatus.ready => '待保存',
    MuxJobStatus.publishing => '保存中 $publishPercent%',
    MuxJobStatus.needsPermission =>
      '待保存：${muxErrorText(job.errorCode, job.errorMessage)}',
    MuxJobStatus.failed =>
      '失败：${muxErrorText(job.errorCode, job.errorMessage)}',
    MuxJobStatus.done =>
      job.skipped
          ? '已跳过：${job.errorMessage ?? '同名文件已存在'}'
          : '已保存：${job.savedName ?? ''}',
    MuxJobStatus.canceled => '已取消',
  };
}

/// 底部任务条：逐项进度与汇总（成功 N/跳过 M/失败 K），页面退出不取消任务。
class MuxTaskBar extends StatefulWidget {
  const MuxTaskBar({super.key, required this.service});

  final LocalMuxService service;

  @override
  State<MuxTaskBar> createState() => _MuxTaskBarState();
}

class _MuxTaskBarState extends State<MuxTaskBar> with WidgetsBindingObserver {
  final Set<String> _hiddenBatchIds = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.paused &&
        widget.service.jobs.any((j) => j.status.isActive)) {
      try {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('合并/保存任务在后台可能被系统暂停，请保持应用在前台，待保存完成后再离开'),
            duration: Duration(seconds: 4),
          ),
        );
      } catch (_) {}
    }
  }

  List<MuxJob> _visibleJobs() {
    return widget.service.jobs.where((job) {
      if (job.status == MuxJobStatus.canceled) return false;
      if (job.status == MuxJobStatus.done) {
        return !_hiddenBatchIds.contains(job.batchId);
      }
      return true;
    }).toList();
  }

  List<MuxSkippedEntry> _selectedSkipped(Iterable<MuxJob> jobs) {
    final batchIds = jobs.map((e) => e.batchId).toSet();
    return [
      for (final batch in widget.service.batches)
        if (batchIds.contains(batch.id)) ...batch.skipped,
    ];
  }

  Future<void> _openPanel() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.72,
          child: MuxTaskPanel(service: widget.service),
        ),
      ),
    );
  }

  String _headline(MuxTaskSummary summary, List<MuxJob> jobs, MuxJob? current) {
    if (current != null) {
      if (current.status == MuxJobStatus.muxing) {
        return '合并中：${current.title} ${(current.progress.clamp(0.0, 1.0) * 100).floor()}%';
      }
      if (current.status == MuxJobStatus.publishing) {
        return '保存中：${current.title} ${(current.publishProgress.clamp(0.0, 1.0) * 100).floor()}%';
      }
      if (current.status == MuxJobStatus.verifying) {
        return '校验中：${current.title}';
      }
      if (current.status == MuxJobStatus.ready) {
        return '待保存：${current.title}';
      }
    }
    if (summary.needsPermission > 0) {
      return '待保存 ${summary.needsPermission} 项（需要权限后重试）';
    }
    if (summary.failed > 0) {
      return '保存失败 ${summary.failed} 项';
    }
    if (summary.running > 0) return '本地保存任务处理中';
    if (summary.waiting > 0) return '排队中 ${summary.waiting} 项';
    return '本地保存完成';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Obx(() {
      widget.service.revision.value;
      final jobs = _visibleJobs();
      if (jobs.isEmpty) return const SizedBox.shrink();
      final skipped = _selectedSkipped(jobs);
      final summary = summarizeMuxJobs(jobs, selectedSkipped: skipped);
      final fallbackNotices = jobs
          .map(muxFallbackNotice)
          .whereType<String>()
          .toList();
      final active = jobs.where((j) => j.status.isActive).toList();
      final current =
          active.firstWhereOrNull(
            (j) =>
                j.status == MuxJobStatus.muxing ||
                j.status == MuxJobStatus.publishing ||
                j.status == MuxJobStatus.verifying ||
                j.status == MuxJobStatus.ready,
          ) ??
          active.firstOrNull;
      final canDismiss =
          !summary.hasActive &&
          summary.needsPermission == 0 &&
          summary.failed == 0;
      double? progress;
      if (current != null) {
        if (current.status == MuxJobStatus.muxing) {
          progress = current.progress;
        } else if (current.status == MuxJobStatus.publishing) {
          progress = current.publishProgress;
        }
      }

      return Material(
        color: theme.colorScheme.surfaceContainerHigh,
        elevation: 3,
        child: InkWell(
          onTap: _openPanel,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.movie_filter_outlined,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _headline(summary, jobs, current),
                            key: const Key('mux-task-headline'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            muxTaskSummaryLine(summary),
                            key: const Key('mux-task-summary'),
                            style: theme.textTheme.bodySmall,
                          ),
                          if (fallbackNotices.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                fallbackNotices.length == 1
                                    ? fallbackNotices.first
                                    : '${fallbackNotices.last}（共 ${fallbackNotices.length} 项自动切换容器）',
                                key: const Key('mux-task-fallback'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    TextButton(
                      key: const Key('mux-task-view'),
                      onPressed: _openPanel,
                      child: const Text('查看'),
                    ),
                    if (canDismiss)
                      IconButton(
                        key: const Key('mux-task-dismiss'),
                        tooltip: '收起',
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          setState(() {
                            _hiddenBatchIds.addAll(
                              jobs
                                  .where((j) => j.status == MuxJobStatus.done)
                                  .map((j) => j.batchId),
                            );
                          });
                        },
                        icon: const Icon(Icons.close, size: 18),
                      ),
                  ],
                ),
                if (progress != null) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: progress,
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }
}

/// 任务面板：逐项进度、失败原因、权限引导与重试/取消。
class MuxTaskPanel extends StatelessWidget {
  const MuxTaskPanel({super.key, required this.service});

  final LocalMuxService service;

  Future<void> _retry(MuxJob job) async {
    if (job.errorCode == 'safPermissionRevoked' ||
        job.errorCode == 'pickedAuthInvalid' ||
        job.errorCode == 'permissionRevoked') {
      await service.changeJobLocationAndRetry(job.id);
    } else {
      await service.retryJob(job.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Obx(() {
      service.revision.value;
      final jobs = service.jobs
          .where((j) => j.status != MuxJobStatus.canceled)
          .toList()
          .reversed
          .toList();
      if (jobs.isEmpty) {
        return const Center(child: Text('暂无本地保存任务'));
      }
      final batchIds = jobs.map((e) => e.batchId).toSet();
      final skipped = <MuxSkippedEntry>[
        for (final batch in service.batches)
          if (batchIds.contains(batch.id)) ...batch.skipped,
      ];
      final summary = summarizeMuxJobs(jobs, selectedSkipped: skipped);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text('本地保存任务', style: theme.textTheme.titleMedium),
                ),
                Text(
                  muxTaskSummaryLine(summary),
                  key: const Key('mux-panel-summary'),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(width: 8),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 12),
              children: [
                for (final job in jobs) _jobTile(context, theme, job),
                if (skipped.isNotEmpty) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Text(
                      '选择时跳过 ${skipped.length} 项',
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  for (final item in skipped)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 2,
                      ),
                      child: Text(
                        '${item.title}：${item.reason}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      );
    });
  }

  Widget _jobTile(BuildContext context, ThemeData theme, MuxJob job) {
    final active =
        job.status.isActive && job.status != MuxJobStatus.needsPermission;
    final progress = job.status == MuxJobStatus.publishing
        ? job.publishProgress
        : job.progress;
    final canRetry =
        job.status == MuxJobStatus.failed ||
        job.status == MuxJobStatus.canceled ||
        job.status == MuxJobStatus.needsPermission;
    return Padding(
      key: ValueKey('mux-task-${job.id}'),
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  job.title.isEmpty ? job.baseName : job.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              if (active && job.status != MuxJobStatus.needsPermission)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => service.cancelJob(job.id),
                  child: const Text('取消'),
                ),
              if (canRetry) ...[
                if (job.status == MuxJobStatus.needsPermission &&
                    job.errorCode == 'permissionPermanentlyDenied')
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => service.openSettings(),
                    child: const Text('去设置'),
                  ),
                TextButton(
                  key: ValueKey('mux-retry-${job.id}'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => _retry(job),
                  child: Text(
                    job.errorCode == 'safPermissionRevoked' ||
                            job.errorCode == 'pickedAuthInvalid'
                        ? '重新选择位置'
                        : '重试',
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Text(
            muxJobStatusLine(job),
            key: ValueKey('mux-status-${job.id}'),
            style: TextStyle(
              fontSize: 12,
              color: job.status == MuxJobStatus.failed
                  ? theme.colorScheme.error
                  : theme.colorScheme.outline,
            ),
          ),
          if (muxFallbackNotice(job) case final notice?)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                notice,
                key: ValueKey('mux-fallback-${job.id}'),
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          if (job.targetDescription.isNotEmpty)
            Text(
              '保存位置：${job.targetDescription}',
              style: TextStyle(fontSize: 11, color: theme.colorScheme.outline),
            ),
          if (active) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: 3,
              borderRadius: BorderRadius.circular(2),
            ),
          ],
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}
