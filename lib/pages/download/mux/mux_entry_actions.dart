import 'package:PiliPlus/common/widgets/dialog/simple_dialog_option.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/pages/common/multi_select/base.dart';
import 'package:PiliPlus/pages/download/mux/mux_entry_badge.dart';
import 'package:PiliPlus/pages/download/mux/mux_preflight_dialog.dart';
import 'package:PiliPlus/services/mux/local_mux_service.dart';
import 'package:PiliPlus/services/mux/mux_entry_inspector.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

enum MuxMenuActionKind { merge, audioExport, busy, ineligible }

/// 单条菜单的合并/导出动作决策（同步 stat，可在菜单构建时直接调用）。
class MuxMenuActionInfo {
  final MuxMenuActionKind kind;
  final String label;
  final bool enabled;
  final MuxIneligibleReason? reason;
  final MuxJob? job;

  const MuxMenuActionInfo({
    required this.kind,
    required this.label,
    required this.enabled,
    this.reason,
    this.job,
  });
}

MuxMenuActionInfo muxMenuInfoForEntry(
  BiliDownloadEntryInfo entry, {
  LocalMuxService? service,
}) {
  final s = service ?? LocalMuxService.maybe;
  if (s == null) {
    return const MuxMenuActionInfo(
      kind: MuxMenuActionKind.ineligible,
      label: '本地保存服务未就绪',
      enabled: false,
      reason: MuxIneligibleReason.unsupportedType,
    );
  }
  final info = inspectMuxEntrySync(entry);
  final job = s.latestJobForEntry(entry);

  if (job != null && !job.status.isTerminal) {
    if (job.status == MuxJobStatus.needsPermission) {
      return MuxMenuActionInfo(
        kind: MuxMenuActionKind.busy,
        label: '待保存（请在任务面板重试）',
        enabled: false,
        job: job,
      );
    }
    if (job.status != MuxJobStatus.canceled) {
      return MuxMenuActionInfo(
        kind: MuxMenuActionKind.busy,
        label: '正在保存到本地（${muxBadgeText(job)}）',
        enabled: false,
        job: job,
      );
    }
  }

  if (info.eligibility.canMerge) {
    final handled = job?.status == MuxJobStatus.done;
    return MuxMenuActionInfo(
      kind: MuxMenuActionKind.merge,
      label: handled ? '重新保存到本地…' : '合并并保存到本地…',
      enabled: true,
      job: job,
    );
  }
  if (info.eligibility.canExportAudio) {
    final handled = job?.status == MuxJobStatus.done;
    return MuxMenuActionInfo(
      kind: MuxMenuActionKind.audioExport,
      label: handled ? '重新导出音频…' : '导出音频…',
      enabled: true,
      job: job,
    );
  }
  if (entry.audioOnly) {
    final reason =
        info.eligibility.audioBlock ?? MuxIneligibleReason.audioMissing;
    return MuxMenuActionInfo(
      kind: MuxMenuActionKind.ineligible,
      label: '不可导出音频：${reason.message}',
      enabled: false,
      reason: reason,
      job: job,
    );
  }
  final reason =
      info.eligibility.mergeBlock ?? MuxIneligibleReason.unsupportedType;
  final label = switch (reason) {
    MuxIneligibleReason.type1SingleFile => '无需合并（已是单文件 MP4）',
    _ => '不可合并：${reason.message}',
  };
  return MuxMenuActionInfo(
    kind: MuxMenuActionKind.ineligible,
    label: label,
    enabled: false,
    reason: reason,
    job: job,
  );
}

/// 长按/右键菜单项（单条或多条）。
List<Widget> buildMuxDialogOptions(
  BuildContext context,
  List<BiliDownloadEntryInfo> entries, {
  LocalMuxService? service,
}) {
  final s = service ?? LocalMuxService.maybe;
  if (entries.isEmpty || s == null) return const [];
  if (entries.length == 1) {
    final info = muxMenuInfoForEntry(entries.first, service: s);
    return [
      DialogOption(
        onPressed: info.enabled
            ? () {
                final rootContext = Get.context;
                Get.back();
                if (rootContext != null) {
                  openMuxPreflight(rootContext, entries, service: s);
                }
              }
            : null,
        child: Text(
          info.label,
          key: const Key('mux-dialog-option'),
          style: TextStyle(
            color: info.enabled ? null : Theme.of(context).colorScheme.outline,
          ),
        ),
      ),
    ];
  }

  var anyEligible = false;
  var anyBusy = false;
  for (final entry in entries) {
    final info = inspectMuxEntrySync(entry);
    final job = s.latestJobForEntry(entry);
    if (job != null &&
        !job.status.isTerminal &&
        job.status != MuxJobStatus.canceled) {
      anyBusy = true;
      break;
    }
    if (info.eligibility.eligible) anyEligible = true;
  }
  final label = anyBusy
      ? '正在处理本地保存任务…'
      : anyEligible
      ? '保存到本地…'
      : '保存到本地（没有可合并项目）';
  final enabled = !anyBusy && anyEligible;
  return [
    DialogOption(
      onPressed: enabled
          ? () {
              final rootContext = Get.context;
              Get.back();
              if (rootContext != null) {
                openMuxPreflight(rootContext, entries, service: s);
              }
            }
          : null,
      child: Text(
        label,
        key: const Key('mux-dialog-option'),
        style: TextStyle(
          color: enabled ? null : Theme.of(context).colorScheme.outline,
        ),
      ),
    ),
  ];
}

/// 多选工具栏的「保存到本地」按钮。
class MuxSaveLocalButton extends StatefulWidget {
  const MuxSaveLocalButton({
    super.key,
    required this.ctr,
    required this.entriesBuilder,
    this.onCompleted,
    this.service,
  });

  final MultiSelectBase ctr;
  final List<BiliDownloadEntryInfo> Function() entriesBuilder;
  final VoidCallback? onCompleted;
  final LocalMuxService? service;

  @override
  State<MuxSaveLocalButton> createState() => _MuxSaveLocalButtonState();
}

class _MuxSaveLocalButtonState extends State<MuxSaveLocalButton> {
  bool _busy = false;

  Future<void> _onPressed() async {
    if (_busy) return;
    final entries = widget.entriesBuilder();
    if (entries.isEmpty) return;
    setState(() => _busy = true);
    try {
      final result = await openMuxPreflight(
        context,
        entries,
        service: widget.service ?? LocalMuxService.maybe,
      );
      if (result != null && result.ok && mounted) {
        widget.onCompleted?.call();
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final count = widget.ctr.checkedCount;
      return TextButton(
        key: const Key('mux-save-local-btn'),
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: count == 0 || _busy ? null : _onPressed,
        child: const Text('保存到本地'),
      );
    });
  }
}
