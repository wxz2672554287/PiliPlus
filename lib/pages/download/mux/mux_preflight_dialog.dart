import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/mux/local_mux_service.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:material_ui/material_ui.dart';

/// 便于界面展示的字节格式化（64 位 int 直接计算，>4GiB 不截断）。
String formatMuxBytes(int bytes) {
  if (bytes < 0) return '未知';
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  double value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = value >= 100 || unit == 0 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

/// 打开预检确认面板；返回入队结果（取消/失败返回 null）。
Future<MuxEnqueueResult?> openMuxPreflight(
  BuildContext context,
  List<BiliDownloadEntryInfo> entries, {
  LocalMuxService? service,
}) async {
  final s = service ?? LocalMuxService.maybe;
  if (s == null) return null;
  if (entries.isEmpty) return null;
  final plan = await s.buildPreflight(entries);
  if (!context.mounted) return null;
  final location = await s.preferredLocation();
  if (!context.mounted) return null;
  return showDialog<MuxEnqueueResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        MuxPreflightDialog(service: s, plan: plan, initialLocation: location),
  );
}

class MuxPreflightDialog extends StatefulWidget {
  const MuxPreflightDialog({
    super.key,
    required this.service,
    required this.plan,
    required this.initialLocation,
  });

  final LocalMuxService service;
  final MuxPreflightPlan plan;
  final MuxSaveLocation initialLocation;

  @override
  State<MuxPreflightDialog> createState() => _MuxPreflightDialogState();
}

class _MuxPreflightDialogState extends State<MuxPreflightDialog> {
  late MuxSaveLocation _location;
  MuxPreflightAssessment? _assessment;
  bool _loading = true;
  bool _confirming = false;
  bool _submitting = false;
  MuxContainerStrategy _strategy = MuxContainerStrategy.auto;
  MuxConflictPolicy _conflict = MuxConflictPolicy.rename;

  @override
  void initState() {
    super.initState();
    _location = widget.initialLocation;
    _refreshAssessment();
  }

  Future<void> _refreshAssessment() async {
    final a = await widget.service.assessForPlan(widget.plan, _location);
    if (!mounted) return;
    setState(() {
      _assessment = a;
      _loading = false;
    });
  }

  Future<void> _pickLocation() async {
    if (_submitting) return;
    MuxPickResult res;
    try {
      res = await widget.service.pickLocation(initialDirectory: _location.path);
    } catch (e) {
      if (mounted) _toast('无法打开位置选择器：$e');
      return;
    }
    if (!mounted) return;
    if (res.canceled || res.location == null) {
      // 选择器取消不算失败：保持原位置与任务状态。
      _toast('已取消选择位置，仍使用原保存位置');
      return;
    }
    setState(() {
      _location = res.location!;
      _assessment = null;
      _loading = true;
    });
    await _refreshAssessment();
  }

  void _toast(String message) {
    try {
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger != null) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(message),
              duration: const Duration(seconds: 2),
            ),
          );
      }
    } catch (_) {}
  }

  Future<bool?> _secondaryConfirm({
    required String title,
    required String content,
    required String confirmText,
    required Key confirmKey,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: confirmKey,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmText),
          ),
        ],
      ),
    );
  }

  Future<void> _onConfirm() async {
    if (_confirming || _submitting) return;
    final plan = widget.plan;
    final assessment = _assessment;
    if (plan.eligibleCount == 0) return;
    if (_loading || assessment == null || assessment.errorCode != null) return;
    _confirming = true;
    try {
      if (_conflict == MuxConflictPolicy.overwrite) {
        final ok = await _secondaryConfirm(
          title: '确认覆盖同名文件？',
          content: '同名文件将被覆盖且无法恢复，是否继续？',
          confirmText: '确认覆盖',
          confirmKey: const Key('mux-overwrite-confirm'),
        );
        if (ok != true || !mounted) return;
      }
      if (plan.needsLargeConfirm) {
        final ok = await _secondaryConfirm(
          title: '确认保存大量缓存？',
          content:
              '本次共 ${plan.totalCount} 项，预计峰值占用 ${formatMuxBytes(plan.peakBytes)}，是否继续？',
          confirmText: '继续',
          confirmKey: const Key('mux-large-confirm'),
        );
        if (ok != true || !mounted) return;
      }
      if (!mounted) return;
      setState(() => _submitting = true);
      final service = widget.service;
      final result = await service.enqueueBatch(
        plan: plan,
        containerStrategy: _strategy,
        conflictPolicy: _conflict,
        location: _location,
      );
      if (!mounted) return;
      if (result.ok) {
        Navigator.of(context).pop(result);
        return;
      }
      setState(() => _submitting = false);
      _toast(result.errorMessage ?? '无法开始保存');
    } catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
        _toast('无法开始保存：$e');
      }
    } finally {
      _confirming = false;
    }
  }

  String? _permissionHint(MuxPermissionState state) {
    return switch (state) {
      MuxPermissionState.granted => null,
      MuxPermissionState.denied =>
        _location.kind == 'tree' ? '目录授权已失效，请重新选择保存目录' : '需要存储写入权限，确认后会在保存前申请',
      MuxPermissionState.permanentlyDenied => '存储权限已被永久拒绝，请到系统设置授予后返回重试',
      MuxPermissionState.revoked =>
        _location.kind == 'tree' ? '目录授权已失效，请重新选择保存目录' : '保存目录授权已失效，请重新选择',
      MuxPermissionState.unavailable => '保存目录不可写，请更换保存位置',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = widget.plan;
    final assessment = _assessment;
    final permissionHint = assessment == null
        ? null
        : _permissionHint(assessment.permission);
    final canConfirm =
        plan.eligibleCount > 0 &&
        !_loading &&
        !_submitting &&
        assessment != null &&
        assessment.errorCode == null;

    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
              child: Row(
                children: [
                  Icon(
                    Icons.movie_filter_outlined,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('保存到本地', style: theme.textTheme.titleLarge),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: _submitting
                        ? null
                        : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '可合并 ${plan.mergeCount} 项',
                          key: const Key('mux-merge-count'),
                          style: theme.textTheme.titleSmall,
                        ),
                        if (plan.audioCount > 0)
                          Text(
                            '导出音频 ${plan.audioCount} 项',
                            key: const Key('mux-audio-count'),
                            style: theme.textTheme.titleSmall,
                          ),
                        Text(
                          '跳过 ${plan.skippedCount} 项',
                          key: const Key('mux-skip-count'),
                          style: TextStyle(color: theme.colorScheme.outline),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '源总大小 ${formatMuxBytes(plan.sourceBytes)}',
                      key: const Key('mux-source-size'),
                      style: theme.textTheme.bodySmall,
                    ),
                    if (plan.skippedCount > 0) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('以下项目将跳过：', style: theme.textTheme.labelLarge),
                            const SizedBox(height: 4),
                            for (final item in plan.skippedItems)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 3),
                                child: Text(
                                  '${item.title}：${item.reason?.message ?? ''}',
                                  key: ValueKey('mux-skip-${item.entryKey}'),
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('保存位置', style: theme.textTheme.labelLarge),
                              const SizedBox(height: 2),
                              Text(
                                _location.description,
                                key: const Key('mux-location-desc'),
                                style: theme.textTheme.bodyMedium,
                              ),
                            ],
                          ),
                        ),
                        if (widget.service.saver.supportsDirectoryPicking)
                          TextButton(
                            key: const Key('mux-change-location'),
                            onPressed: _submitting ? null : _pickLocation,
                            child: const Text('更改位置'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text('容器策略', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final strategy in MuxContainerStrategy.values)
                          ChoiceChip(
                            key: ValueKey('mux-strategy-${strategy.name}'),
                            label: Text(strategy.label),
                            selected: _strategy == strategy,
                            onSelected: _submitting
                                ? null
                                : (_) => setState(() => _strategy = strategy),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text('重名处理', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final policy in MuxConflictPolicy.values)
                          ChoiceChip(
                            key: ValueKey('mux-conflict-${policy.name}'),
                            label: Text(policy.label),
                            selected: _conflict == policy,
                            onSelected: _submitting
                                ? null
                                : (_) => setState(() => _conflict = policy),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: _loading || assessment == null
                          ? const Row(
                              children: [
                                SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                SizedBox(width: 8),
                                Text('正在检查空间与保存位置…'),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '预计成品 ${formatMuxBytes(assessment.space.estimatedOutputBytes)}',
                                  key: const Key('mux-est-output'),
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '峰值占用 ${formatMuxBytes(assessment.space.peakBytes)}（暂存成品 + 发布副本 + 64MiB）',
                                  key: const Key('mux-peak'),
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '暂存可用 ${formatMuxBytes(assessment.space.stagingFreeBytes ?? -1)} · 目标可用 ${formatMuxBytes(assessment.space.targetFreeBytes ?? -1)}',
                                  key: const Key('mux-free'),
                                  style: theme.textTheme.bodySmall,
                                ),
                                if (assessment.space.message != null &&
                                    assessment.errorCode == null) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    assessment.space.message!,
                                    key: const Key('mux-space-msg'),
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                                if (assessment.errorCode != null) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    assessment.errorMessage ??
                                        muxErrorText(
                                          assessment.errorCode,
                                          null,
                                        ),
                                    key: const Key('mux-space-error'),
                                    style: TextStyle(
                                      color: theme.colorScheme.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                    ),
                    if (permissionHint != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.folder_shared_outlined,
                            size: 16,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              permissionHint,
                              key: const Key('mux-perm-hint'),
                              style: TextStyle(
                                color: theme.colorScheme.error,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          if (assessment!.permission ==
                              MuxPermissionState.permanentlyDenied)
                            TextButton(
                              key: const Key('mux-open-settings'),
                              onPressed: _submitting
                                  ? null
                                  : () => widget.service.openSettings(),
                              child: const Text('去设置'),
                            )
                          else if (assessment.permission ==
                                  MuxPermissionState.revoked ||
                              assessment.permission ==
                                      MuxPermissionState.denied &&
                                  _location.kind == 'tree')
                            TextButton(
                              onPressed: _submitting ? null : _pickLocation,
                              child: const Text('重新选择'),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    key: const Key('mux-cancel'),
                    onPressed: _submitting
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('mux-confirm'),
                    onPressed: canConfirm ? _onConfirm : null,
                    child: _submitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('开始保存'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
