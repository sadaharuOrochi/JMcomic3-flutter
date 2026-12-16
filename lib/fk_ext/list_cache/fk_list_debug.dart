import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:material_ui/material_ui.dart';

import 'fk_list_cache.dart';
import 'fk_list_identity.dart';
import 'fk_list_store.dart';

/// How often [listenFkSortAlerts] retries while an overlay covers the screen.
/// 25 x 400ms = 10s, enough for a dialog to be dismissed, short enough that a
/// permanently covered screen drops the message instead of polling forever.
const int _fkSortAlertRetries = 25;

/// Opens the live cache inspector for [identity].
///
/// The cache layer has no `BuildContext` of its own (and no navigator key), so
/// the screens own every dialog. This function is the only UI inside `fk_ext`,
/// and it is always invoked from a tap.
Future<void> showFkListCacheDebug(
  BuildContext context,
  FkListIdentity identity,
) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _FkListCacheDebugDialog(identity: identity),
  );
}

class _FkListCacheDebugDialog extends StatelessWidget {
  const _FkListCacheDebugDialog({required this.identity});

  final FkListIdentity identity;

  @override
  Widget build(BuildContext context) {
    final cache = FkListCache.instance;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 640),
        child: ValueListenableBuilder<int>(
          valueListenable: cache.revision,
          // The revision value is the whole point: it makes the dialog repaint
          // while the preload fills the cache behind it.
          builder: (context, _, _) {
            final slot = cache.store.peek(identity);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _header(context),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    child: slot == null || slot.isEmpty
                        ? _emptyBody(context)
                        : _body(context, slot),
                  ),
                ),
                const Divider(height: 1),
                _actions(context, slot),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
      child: Row(
        children: [
          const Icon(Icons.bug_report_outlined, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('列表缓存', style: theme.textTheme.titleMedium),
                Text(
                  identity.label,
                  style: theme.textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _emptyBody(BuildContext context) {
    final theme = Theme.of(context);
    final disk = FkListCache.instance.store.disk;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('暂无缓存数据', style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        _kv(context, '落盘目录', disk.rootLabel),
        _kv(
          context,
          '目录状态',
          disk.degraded ? '已降级（主路径不可写）' : '正常',
        ),
        if (disk.resolveError.isNotEmpty)
          _kv(context, '目录错误', disk.resolveError),
        const SizedBox(height: 8),
        Text(
          '预加载不会因为本弹窗而开始；回到列表页即可触发。',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _body(BuildContext context, FkSlot slot) {
    final disk = FkListCache.instance.store.disk;
    final preload = slot.preload;
    final segments = slot.segmentRanges();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _section(context, '列表'),
        _kv(context, '键', slot.identity.key),
        _kv(context, '页容量', '${slot.pageSize}'),
        _kv(context, '总条数', '${slot.total}'),
        _kv(context, '缓存条数', '${slot.entryCount}'),
        _kv(context, '命中 / 未命中', '${slot.hits} / ${slot.misses}'),
        const SizedBox(height: 12),
        _section(context, '段'),
        if (segments.isEmpty)
          Text('（无）', style: Theme.of(context).textTheme.bodySmall)
        else
          for (var i = 0; i < segments.length; i++)
            _kv(
              context,
              '段 ${i + 1}',
              '[${segments[i][0]}..${segments[i][1]}] '
                  '×${segments[i][1] - segments[i][0] + 1}',
            ),
        const SizedBox(height: 12),
        _section(context, '预加载'),
        _kv(
          context,
          '状态',
          preload.running ? '进行中（第 ${preload.currentPage} 页）' : '空闲',
        ),
        _kv(
          context,
          '目标',
          '${preload.targetPage} 页 · 成功 ${preload.succeeded} · 失败 ${preload.failed}',
        ),
        _kv(context, '下次请求', preload.nextRequestLabel),
        if (preload.stopReason.isNotEmpty)
          _kv(context, '停止原因', preload.stopReason),
        const SizedBox(height: 12),
        _section(context, '存储'),
        _kv(context, '落盘目录', disk.rootLabel),
        _kv(context, '目录状态', disk.degraded ? '已降级（主路径不可写）' : '正常'),
        _kv(context, '文件名', slot.identity.fileName),
        const SizedBox(height: 12),
        _section(context, '最近请求'),
        if (preload.recent.isEmpty)
          Text('（无）', style: Theme.of(context).textTheme.bodySmall)
        else
          for (final entry in preload.recent)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                entry.describe(),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        if (slot.sortLogs.isNotEmpty) ...[
          const SizedBox(height: 12),
          _section(context, '排序异常'),
          for (final log in slot.sortLogs)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SelectableText(
                log,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ],
    );
  }

  Widget _actions(BuildContext context, FkSlot? slot) {
    final cache = FkListCache.instance;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      // Wrap instead of Row: three actions plus a Spacer overflow on a phone,
      // and this dialog is reachable from both screens.
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 4,
        children: [
          if (slot != null && slot.sortLogs.isNotEmpty)
            TextButton(
              onPressed: () => copyToClipBoard(
                context,
                '${slot.identity.key}\n'
                '${cache.store.disk.rootLabel}\n\n'
                '${slot.sortLogs.join('\n\n')}',
              ),
              child: const Text('复制排序日志'),
            ),
          TextButton(
            onPressed: () async {
              await cache.invalidate(identity);
              if (context.mounted) {
                Navigator.of(context).pop();
              }
            },
            child: const Text('清除本列表'),
          ),
          FilledButton(
            onPressed: () => cache.ensurePreload(identity),
            child: const Text('重新预加载'),
          ),
        ],
      ),
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    ),
  );

  Widget _kv(BuildContext context, String key, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(key, style: Theme.of(context).textTheme.bodySmall),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    ),
  );
}

/// Shows the newest pending ordering problem for [identity], if any.
///
/// Call from a screen after a frame so the dialog is owned by a live route.
/// The alert is only consumed when it belongs to the calling screen, otherwise
/// a hidden screen could swallow a message meant for the visible one. If
/// something is covering the screen right now (a dialog, a pushed page) the
/// check is retried for a short while instead of dropping the message.
void listenFkSortAlerts(
  BuildContext context,
  FkListIdentity identity, {
  int attempt = 0,
}) {
  if (!context.mounted) {
    return;
  }
  final cache = FkListCache.instance;
  final alert = cache.sortAlert.value;
  if (alert == null || alert.identity.key != identity.key) {
    return;
  }
  if (ModalRoute.of(context)?.isCurrent != true) {
    if (attempt < _fkSortAlertRetries) {
      Timer(const Duration(milliseconds: 400), () {
        if (context.mounted) {
          listenFkSortAlerts(context, identity, attempt: attempt + 1);
        }
      });
    }
    return;
  }
  cache.sortAlert.value = null;
  unawaited(
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('排序异常'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            child: SelectableText(
              alert.message,
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: alert.message));
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    ),
  );
}
