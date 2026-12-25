import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/battery_optimization.dart';
import 'package:jmcomic3/configs/idle_keep_alive.dart';
import 'package:jmcomic3/fk_ext/images/fk_idle_backfill.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_cache.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_identity.dart';
import 'package:jmcomic3/fk_ext/local/fk_local_favorites.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/comic_info_screen.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/screens/components/images.dart';

import 'fk_task_manager.dart';

/// Opens the task manager for the current list/detail.
///
/// [identity] is the list visible behind the dialog (browse/search). The detail
/// page passes null and the dialog reads the detail stats from [FkTaskManager].
Future<void> showFkTaskManagerDialog(
  BuildContext context, {
  FkListIdentity? identity,
  VoidCallback? onRefreshList,
}) async {
  // The idle rows need the local favorites; opening before the startup init
  // finished must not show an empty list.
  await FkLocalFavorites.instance.init();
  if (!context.mounted) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) =>
        _FkTaskManagerDialog(identity: identity, onRefreshList: onRefreshList),
  );
}

class _FkTaskManagerDialog extends StatefulWidget {
  const _FkTaskManagerDialog({this.identity, this.onRefreshList});

  final FkListIdentity? identity;
  final VoidCallback? onRefreshList;

  @override
  State<_FkTaskManagerDialog> createState() => _FkTaskManagerDialogState();
}

class _FkTaskManagerDialogState extends State<_FkTaskManagerDialog> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: SizedBox(
          height: 620,
          child: Column(
            children: [
              _header(context),
              const Divider(height: 1),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _preloadSection(context),
                      const SizedBox(height: 18),
                      const Divider(height: 1),
                      const SizedBox(height: 14),
                      _idleSection(context),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
      child: Row(
        children: [
          const Icon(Icons.pending_actions, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.tr('任务管理', en: 'Task manager'),
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  context.l10n.tr(
                    '预加载任务优先，空闲任务仅在空闲或后台运行',
                    en: 'Preload first; idle task runs while idle or in background',
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: context.l10n.tr('关闭', en: 'Close'),
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _preloadSection(BuildContext context) {
    final manager = FkTaskManager.instance;
    final kind = manager.kind;
    final identity = widget.identity ?? manager.listIdentity;
    final listPaused =
        identity != null && FkListCache.instance.preloadPaused(identity);
    final status = listPaused
        ? context.l10n.tr('已暂停', en: 'Paused')
        : manager.preloadBusy
        ? context.l10n.tr('执行中', en: 'Running')
        : kind == FkPreloadTaskKind.none
        ? context.l10n.tr('无任务', en: 'None')
        : context.l10n.tr('已停止', en: 'Stopped');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(
          context,
          Icons.downloading,
          context.l10n.tr('预加载任务', en: 'Preload task'),
          status,
        ),
        const SizedBox(height: 8),
        if (kind == FkPreloadTaskKind.detail)
          _detailBlock(context)
        else if (identity != null)
          _listBlock(context, identity)
        else
          _emptyText(
            context,
            context.l10n.tr('当前没有预加载任务', en: 'No preload task'),
          ),
      ],
    );
  }

  Widget _sectionTitle(
    BuildContext context,
    IconData icon,
    String title,
    String status,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: scheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            status,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSecondaryContainer,
            ),
          ),
        ),
      ],
    );
  }

  Widget _emptyText(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(text, style: Theme.of(context).textTheme.bodySmall),
  );

  Widget _listBlock(BuildContext context, FkListIdentity identity) {
    final cache = FkListCache.instance;
    final preload = cache.preloadState(identity);
    final update = cache.updateStateOf(identity);
    final covers = cache.listCoverStats(identity);
    final cachedPages = cache.cachedPages(identity).length;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final neededCovers =
        covers.loaded + covers.failed + covers.pending + covers.active;
    final dataRunning = preload?.running ?? false;
    final paused = cache.preloadPaused(identity);
    final dataState = paused
        ? context.l10n.tr('已暂停', en: 'Paused')
        : dataRunning
        ? preload?.requestStartedAt != null
              ? context.l10n.tr(
                  '请求第 ${preload?.requestingPage ?? 0} 页中',
                  en: 'Requesting page ${preload?.requestingPage ?? 0}',
                )
              : preload?.nextRequestAt != null
              ? context.l10n.tr(
                  '休眠中，${preload?.nextRequestLabel}请求下一页',
                  en: 'Sleeping; next in ${preload?.nextRequestLabel}',
                )
              : context.l10n.tr('准备中', en: 'Preparing')
        : (preload?.stopReason.isNotEmpty ?? false)
        ? preload!.stopReason
        : context.l10n.tr('尚未开始', en: 'Not started');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(identity.label, style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        _blockCard(
          context,
          title: context.l10n.tr('数据预加载', en: 'Page data'),
          icon: Icons.cloud_download_outlined,
          streak: cache.dataRequestStreak(identity),
          progress: _progressRatio(
            done: (preload?.succeeded ?? 0) + (preload?.failed ?? 0),
            failed: preload?.failed ?? 0,
            total: _maxInt(
              preload?.targetPage ?? 0,
              (preload?.succeeded ?? 0) + (preload?.failed ?? 0),
            ),
          ),
          lines: const [],
          rows: [
            _infoRow(context, context.l10n.tr('状态', en: 'State'), dataState),
            _infoRow(
              context,
              context.l10n.tr('成功页', en: 'OK pages'),
              context.l10n.tr(
                '本次 ${preload?.succeeded ?? 0} 页',
                en: '${preload?.succeeded ?? 0} this run',
              ),
            ),
            _infoRow(
              context,
              context.l10n.tr('失败页', en: 'Failed'),
              context.l10n.tr(
                '本次 ${preload?.failed ?? 0} 页',
                en: '${preload?.failed ?? 0} this run',
              ),
              valueColor: (preload?.failed ?? 0) > 0 ? scheme.error : null,
            ),
            _infoRow(
              context,
              context.l10n.tr('可服务', en: 'Cached'),
              context.l10n.tr('$cachedPages 页', en: '$cachedPages pages'),
            ),
            _infoRow(
              context,
              context.l10n.tr('更新检查', en: 'Update'),
              _updateCheckLine(context, update),
            ),
          ],
          actions: [
            OutlinedButton.icon(
              onPressed: () => unawaited(cache.checkUpdatesNow(identity)),
              icon: const Icon(Icons.update, size: 17),
              label: Text(context.l10n.tr('检查更新', en: 'Check updates')),
            ),
            OutlinedButton.icon(
              onPressed: () => cache.continuePreload(identity),
              icon: const Icon(Icons.play_arrow, size: 17),
              label: Text(context.l10n.tr('继续预加载', en: 'Continue preload')),
            ),
            OutlinedButton.icon(
              // Pausing cancels the in-flight request, so no files are written
              // if the app is force-closed afterwards.
              onPressed: paused ? null : () => cache.pausePreload(identity),
              icon: const Icon(Icons.pause, size: 17),
              label: Text(context.l10n.tr('暂停预加载', en: 'Pause preload')),
            ),
            OutlinedButton.icon(
              onPressed: widget.onRefreshList == null
                  ? null
                  : () {
                      // Cache-safe: drop only the visible blocks, then reload
                      // page 1 from the existing solidified cache.
                      widget.onRefreshList!.call();
                      Navigator.of(context).pop();
                    },
              icon: const Icon(Icons.refresh, size: 17),
              label: Text(context.l10n.tr('刷新列表', en: 'Refresh list')),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _blockCard(
          context,
          title: context.l10n.tr('图片预加载', en: 'Cover images'),
          icon: Icons.image_outlined,
          streak: cache.coverRequestStreak(identity),
          progress: _progressRatio(
            done: covers.loaded,
            failed: covers.failed,
            total:
                covers.loaded + covers.failed + covers.pending + covers.active,
          ),
          lines: const [],
          rows: [
            _infoRowPair(
              context,
              _infoRow(
                context,
                context.l10n.tr('列表条目', en: 'Entries'),
                context.l10n.tr(
                  '${covers.totalEntries} 项',
                  en: '${covers.totalEntries} entries',
                ),
              ),
              _infoRow(
                context,
                context.l10n.tr('已缓存', en: 'Cached'),
                context.l10n.tr(
                  '${covers.cachedFound} 项',
                  en: '${covers.cachedFound} entries',
                ),
              ),
            ),
            _infoRowPair(
              context,
              _infoRow(
                context,
                context.l10n.tr('缺失', en: 'Missing'),
                context.l10n.tr(
                  '${covers.missing} 项',
                  en: '${covers.missing} entries',
                ),
              ),
              _infoRow(
                context,
                context.l10n.tr('本次需要', en: 'Needed'),
                context.l10n.tr(
                  '$neededCovers 项',
                  en: '$neededCovers entries',
                ),
              ),
            ),
            _infoRowPair(
              context,
              _infoRow(
                context,
                context.l10n.tr('已完成', en: 'Done'),
                context.l10n.tr(
                  '${covers.loaded} 项',
                  en: '${covers.loaded} entries',
                ),
              ),
              _infoRow(
                context,
                context.l10n.tr('失败', en: 'Failed'),
                context.l10n.tr(
                  '${covers.failed} 项',
                  en: '${covers.failed} entries',
                ),
                valueColor: covers.failed > 0 ? scheme.error : null,
              ),
            ),
            _infoRowPair(
              context,
              _infoRow(
                context,
                context.l10n.tr('待处理', en: 'Pending'),
                context.l10n.tr(
                  '${covers.pending} 项',
                  en: '${covers.pending} entries',
                ),
              ),
              _infoRow(
                context,
                context.l10n.tr('进行中', en: 'Active'),
                context.l10n.tr(
                  '${covers.active} 项',
                  en: '${covers.active} entries',
                ),
              ),
            ),
            if (covers.scanning)
              _infoRow(
                context,
                context.l10n.tr('扫描', en: 'Scan'),
                context.l10n.tr('正在扫描列表缺失图片…', en: 'Scanning missing covers…'),
              ),
          ],
          actions: [
            OutlinedButton.icon(
              onPressed: covers.failed > 0
                  ? () => cache.retryFailedCoverPrefetch(identity: identity)
                  : null,
              icon: const Icon(Icons.replay, size: 17),
              label: Text(context.l10n.tr('失败重试', en: 'Retry failed')),
            ),
            OutlinedButton.icon(
              onPressed: () => cache.scanListCovers(identity),
              icon: const Icon(Icons.refresh, size: 17),
              label: Text(context.l10n.tr('重新加载', en: 'Reload')),
            ),
          ],
        ),
      ],
    );
  }

  int _maxInt(int a, int b) => a > b ? a : b;

  /// Segmented progress: green = done, red = failed, grey = remaining.
  Widget? _progressRatio({
    required int done,
    required int failed,
    required int total,
  }) {
    if (total <= 0) {
      return null;
    }
    final green = done.clamp(0, total).toInt();
    final red = failed.clamp(0, total - green).toInt();
    final grey = (total - green - red).clamp(0, total).toInt();
    return _segmentedBar(green: green, red: red, grey: grey);
  }

  Widget _segmentedBar({
    required int green,
    required int red,
    required int grey,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: SizedBox(
          height: 6,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (green > 0)
                Expanded(
                  flex: green,
                  child: const ColoredBox(color: Color(0xFF2E7D32)),
                ),
              if (red > 0)
                Expanded(
                  flex: red,
                  child: ColoredBox(color: scheme.error),
                ),
              if (grey > 0)
                Expanded(
                  flex: grey,
                  child: ColoredBox(color: scheme.surfaceContainerHighest),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _updateCheckLine(BuildContext context, FkUpdateCheckState update) {
    final elapsed = _formatElapsed(update.elapsed);
    switch (update.phase) {
      case FkUpdateCheckPhase.idle:
        return context.l10n.tr('未开始', en: 'idle');
      case FkUpdateCheckPhase.requesting:
        return context.l10n.tr(
          '请求首页中 · $elapsed',
          en: 'requesting page 1 · $elapsed',
        );
      case FkUpdateCheckPhase.updating:
        return context.l10n.tr(
          '发现更新，补齐第 ${update.pagesFetched} 页 · $elapsed',
          en: 'filling page ${update.pagesFetched} · $elapsed',
        );
      case FkUpdateCheckPhase.noUpdate:
        return context.l10n.tr(
          '已完成，无更新 · $elapsed',
          en: 'done, no update · $elapsed',
        );
      case FkUpdateCheckPhase.synced:
        return context.l10n.tr(
          '已补齐到原缓存 · ${update.pagesFetched} 页 · $elapsed',
          en: 'synced · ${update.pagesFetched} pages · $elapsed',
        );
      case FkUpdateCheckPhase.failed:
        return context.l10n.tr(
          '失败 · ${update.error}',
          en: 'failed · ${update.error}',
        );
    }
  }

  Widget _detailBlock(BuildContext context) {
    final manager = FkTaskManager.instance;
    final stats = manager.detail;
    final scheme = Theme.of(context).colorScheme;
    if (stats.comicId <= 0) {
      return _emptyText(
        context,
        context.l10n.tr('当前没有详情预加载任务', en: 'No detail preload task'),
      );
    }
    final albumSource = _detailDataSource(context, stats.albumLoad);
    final chapterSource = _detailDataSource(context, stats.chapterLoad);
    final runLine = stats.running
        ? context.l10n.tr('正在预加载图片', en: 'Downloading images')
        : stats.failed > 0
        ? context.l10n.tr('已停止，有失败图片', en: 'Stopped with failures')
        : stats.total > 0
        ? context.l10n.tr('已完成', en: 'Done')
        : context.l10n.tr('等待数据', en: 'Waiting for data');
    final chapterLabel = stats.chapterName.isEmpty
        ? context.l10n.tr(
            '章节 ${stats.chapterId}',
            en: 'Chapter ${stats.chapterId}',
          )
        : stats.chapterName;
    final imageProgress = stats.dataLoaded
        ? context.l10n.tr(
            '已缓存 ${stats.cached} / ${stats.total} · '
            '${_formatWholeBytes(stats.cachedBytes)} · 剩余 ${stats.remaining}',
            en:
                '${stats.cached} / ${stats.total} cached · '
                '${_formatWholeBytes(stats.cachedBytes)} · ${stats.remaining} left',
          )
        : context.l10n.tr('章节数据加载中…', en: 'Loading chapter data…');
    final thisRun = context.l10n.tr(
      '新增 ${stats.loaded} 张 · 失败 ${stats.failed} · '
      '平均 ${_formatWholeSpeed(stats.averageSpeed)}',
      en:
          '${stats.loaded} loaded · ${stats.failed} failed · '
          'avg ${_formatWholeSpeed(stats.averageSpeed)}',
    );
    final apiTime = stats.interfaceCalled
        ? context.l10n.tr(
            '${_formatApiElapsed(stats.interfaceElapsed)}（详情 + 章节接口）',
            en: '${_formatApiElapsed(stats.interfaceElapsed)} (album + chapter)',
          )
        : context.l10n.tr(
            '0s（未调用接口，使用缓存）',
            en: '0s (cache only, no interface call)',
          );
    return _blockCard(
      context,
      title: context.l10n.tr('详情任务', en: 'Detail task'),
      icon: Icons.menu_book_outlined,
      progress: _progressRatio(
        done: stats.cached,
        failed: stats.failed,
        total: stats.total,
      ),
      lines: const [],
      rows: [
        _infoRow(
          context,
          context.l10n.tr('作品', en: 'Comic'),
          stats.comicName.trim().isEmpty
              ? 'ID ${stats.comicId}'
              : stats.comicName,
        ),
        _infoRow(context, context.l10n.tr('章节', en: 'Chapter'), chapterLabel),
        _infoRow(
          context,
          context.l10n.tr('图片进度', en: 'Images'),
          imageProgress,
          bold: true,
        ),
        _infoRow(context, context.l10n.tr('本次新增', en: 'This run'), thisRun),
        _infoRow(
          context,
          context.l10n.tr('详情接口', en: 'Album API'),
          albumSource,
        ),
        _infoRow(
          context,
          context.l10n.tr('章节接口', en: 'Chapter API'),
          chapterSource,
        ),
        _infoRow(
          context,
          context.l10n.tr('数量校准', en: 'Disk recount'),
          _recountLine(context, stats),
        ),
        _infoRow(context, context.l10n.tr('接口耗时', en: 'API time'), apiTime),
        _infoRow(
          context,
          context.l10n.tr('任务状态', en: 'Status'),
          runLine,
          valueColor: stats.failed > 0 ? scheme.error : null,
        ),
      ],
      actions: const [],
    );
  }

  /// Compares the measured cache-A file count with the in-memory progress,
  /// which is the "actual cached images" calibration the detail page runs when
  /// a chapter finishes preloading.
  String _recountLine(BuildContext context, FkDetailPreloadStats stats) {
    if (stats.recountRunning) {
      return context.l10n.tr(
        '正在测量磁盘实际数量…',
        en: 'Measuring actual cache files…',
      );
    }
    if (stats.recountChapterId != stats.chapterId ||
        stats.recountedAt == null) {
      return context.l10n.tr(
        '等待本章预加载完成后校准',
        en: 'Runs when this chapter finishes preloading',
      );
    }
    final diff = stats.cached - stats.recountCached;
    return context.l10n.tr(
      '磁盘实际 ${stats.recountCached} 张 · 界面计数 ${stats.cached} 张'
      '${diff == 0 ? '（一致）' : '（差 $diff）'} · ${_formatClock(stats.recountedAt!)}',
      en:
          'disk ${stats.recountCached} · shown ${stats.cached}'
          '${diff == 0 ? ' (match)' : ' (diff $diff)'} · ${_formatClock(stats.recountedAt!)}',
    );
  }

  String _formatClock(DateTime time) {
    String two(int value) => value < 10 ? '0$value' : '$value';
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  /// Puts two info rows side by side so compact counters take half the height.
  Widget _infoRowPair(BuildContext context, Widget left, Widget right) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: left),
        const SizedBox(width: 10),
        Expanded(child: right),
      ],
    );
  }

  Widget _infoRow(
    BuildContext context,
    String label,
    String value, {
    Color? valueColor,
    bool bold = false,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                color: valueColor,
                fontWeight: bold ? FontWeight.w600 : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _blockCard(
    BuildContext context, {
    required String title,
    required IconData icon,
    required List<String> lines,
    required List<Widget> actions,
    Widget? progress,
    List<Widget> rows = const [],
    ({bool ok, int count})? streak,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: .7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(
                title,
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (streak != null) ...[
                const SizedBox(width: 8),
                _streakIndicator(context, streak),
              ],
            ],
          ),
          const SizedBox(height: 6),
          ?progress,
          ...rows,
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(line, style: theme.textTheme.bodySmall),
            ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 4, children: actions),
          ],
        ],
      ),
    );
  }

  /// Round status light: green when the latest request succeeded, red when it
  /// failed; the number is the current consecutive success/failure streak.
  Widget _streakIndicator(BuildContext context, ({bool ok, int count}) streak) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = streak.ok ? const Color(0xFF2E7D32) : scheme.error;
    return Tooltip(
      message: streak.ok
          ? context.l10n.tr(
              '最近连续成功 ${streak.count} 次',
              en: '${streak.count} consecutive successes',
            )
          : context.l10n.tr(
              '最近连续失败 ${streak.count} 次',
              en: '${streak.count} consecutive failures',
            ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(
            '${streak.count}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _idleSection(BuildContext context) {
    final stats = FkIdleBackfill.instance.stats;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final idle = FkIdleBackfill.instance;
    final visible = stats.favorites;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(
          context,
          Icons.hourglass_bottom,
          context.l10n.tr('空闲任务', en: 'Idle task'),
          stats.stateLabel,
        ),
        const SizedBox(height: 8),
        Text(
          context.l10n.tr(
            '预加载收藏的详情图片。没有预加载任务在执行（或应用切到后台）时自动运行。',
            en: 'Preloads favorite detail images when no preload task is running or the app is in background.',
          ),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(
              onPressed: idle.cycleMode,
              icon: stats.computing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(_idleModeIcon(stats.mode), size: 18),
              label: Text(_idleModeLabel(context, stats.mode)),
            ),
            OutlinedButton.icon(
              onPressed: stats.computing
                  ? null
                  : () => unawaited(idle.refreshPreloadedCounts()),
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(context.l10n.tr('刷新', en: 'Refresh')),
            ),
            _keepAliveButton(context),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          context.l10n.tr(
            '后台保活：激活后立即显示前台通知（前台也显示），保持网络可用；没有空闲任务或全部完成时自动关闭。',
            en: 'Keep-alive: while active a foreground notification is shown (also in the foreground) so the network stays available; it closes when there is no idle work left or everything is done.',
          ),
          style: theme.textTheme.bodySmall,
        ),
        _batteryBanner(context),
        if (stats.rounds.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            context.l10n.tr('执行记录：', en: 'Execution log:'),
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          for (final round in stats.rounds)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    _idleRoundLine(context, round),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _idleRoundAverage(context, round),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
        ],
        if (stats.waiting && stats.waitReason.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(Icons.hourglass_top, size: 14, color: scheme.tertiary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  stats.waitReason,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.tertiary,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        if (visible.isEmpty)
          _emptyText(
            context,
            stats.computing
                ? context.l10n.tr('正在计算收藏…', en: 'Scanning favorites…')
                : context.l10n.tr(
                    '没有需要加载的收藏（本次启动前已完整的不会显示）',
                    en: 'No favorites need loading (already complete ones are hidden)',
                  ),
          )
        else
          for (final favorite in visible)
            _favoriteRow(
              context,
              favorite,
              stats.priorityComicId,
              idleBusy: stats.computing || stats.running,
            ),
      ],
    );
  }

  /// Warns when the app is not on the power-save allowlist: Battery Saver then
  /// cuts background network, which is exactly when the idle task is supposed
  /// to run.
  Widget _batteryBanner(BuildContext context) {
    final status = fkBatteryStatus.value;
    if (!status.supported || status.ignoringOptimizations) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(
              Icons.battery_alert_outlined,
              size: 16,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                status.powerSaveMode
                    ? context.l10n.tr(
                        '未加入电池白名单，且当前开启了省电模式：后台无法联网，空闲任务会一直等待',
                        en: 'Not on the battery allowlist and Battery Saver is on: background network is blocked and the idle task waits',
                      )
                    : context.l10n.tr(
                        '未加入电池白名单：开启省电模式后后台将无法联网下载',
                        en: 'Not on the battery allowlist: Battery Saver would block background downloads',
                      ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: () => unawaited(_openBatteryOptimization()),
              child: Text(context.l10n.tr('去授权', en: 'Allow')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openBatteryOptimization() async {
    try {
      await requestIgnoreBatteryOptimizations();
    } catch (error) {
      if (mounted) {
        defaultToast(context, '$error');
      }
    }
    // The system dialog returns immediately; give the setting a moment to land.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await refreshFkBatteryStatus();
    if (mounted) {
      setState(() {});
    }
  }

  Widget _keepAliveButton(BuildContext context) {
    final active = idleKeepAliveEnabled();
    final icon = Icon(
      active ? Icons.notifications_active : Icons.notifications_off_outlined,
      size: 18,
    );
    final label = Text(
      active
          ? context.l10n.tr('已激活', en: 'Active')
          : context.l10n.tr('未激活', en: 'Inactive'),
    );
    Future<void> toggle() async {
      await setIdleKeepAliveEnabled(!active);
      if (mounted) setState(() {});
    }

    return active
        ? FilledButton.icon(
            onPressed: () => unawaited(toggle()),
            icon: icon,
            label: label,
          )
        : OutlinedButton.icon(
            onPressed: () => unawaited(toggle()),
            icon: icon,
            label: label,
          );
  }

  String _idleModeLabel(BuildContext context, FkIdleMode mode) {
    switch (mode) {
      case FkIdleMode.auto:
        return context.l10n.tr('自动', en: 'Auto');
      case FkIdleMode.resident:
        return context.l10n.tr('常驻', en: 'Always');
      case FkIdleMode.paused:
        return context.l10n.tr('暂停', en: 'Paused');
    }
  }

  IconData _idleModeIcon(FkIdleMode mode) {
    switch (mode) {
      case FkIdleMode.auto:
        return Icons.autorenew;
      case FkIdleMode.resident:
        return Icons.all_inclusive;
      case FkIdleMode.paused:
        return Icons.pause;
    }
  }

  Widget _favoriteRow(
    BuildContext context,
    FkIdleFavoriteStats favorite,
    int? priorityComicId, {
    required bool idleBusy,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final idle = FkIdleBackfill.instance;
    final prioritized = priorityComicId == favorite.comicId;
    final detail =
        favorite.total == 0 &&
            favorite.required == 0 &&
            favorite.loaded == 0 &&
            favorite.failed == 0 &&
            !favorite.executing &&
            !favorite.done
        ? context.l10n.tr('待统计', en: 'Pending scan')
        : favorite.required == 0 && favorite.failed == 0 && favorite.done
        ? context.l10n.tr('已完整缓存', en: 'Fully cached')
        : context.l10n.tr(
            '需要 ${favorite.required} · 本次 ${favorite.loaded} · 失败 ${favorite.failed}',
            en: '${favorite.required} needed · ${favorite.loaded} loaded · ${favorite.failed} failed',
          );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 38,
            height: 50,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: JM3x4Cover(
                      comicId: favorite.comicId,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                if (favorite.executing)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Colors.black38,
                      child: Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (favorite.failed > 0)
                  Positioned(
                    right: 1,
                    bottom: 1,
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: scheme.error,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.error,
                        size: 11,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => _openFavoriteDetail(context, favorite),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '[${favorite.total > 0 ? favorite.total : '--'}P]',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            favorite.name.trim().isEmpty
                                ? 'ID ${favorite.comicId}'
                                : favorite.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: favorite.failed > 0
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    _favoriteProgressBar(context, favorite),
                  ],
                ),
              ),
            ),
          ),
          if (!favorite.executing && !favorite.done && !idleBusy)
            IconButton(
              tooltip: context.l10n.tr('开始', en: 'Start'),
              visualDensity: VisualDensity.compact,
              onPressed: () => idle.startFavorite(favorite.comicId),
              icon: Icon(
                prioritized ? Icons.play_circle : Icons.play_circle_outline,
                size: 20,
                color: prioritized ? scheme.primary : null,
              ),
            ),
        ],
      ),
    );
  }

  /// One segment per **needed** image: green = loaded this session,
  /// red = failed, grey = still pending. The bar width is the number of images
  /// that were missing when the favorite was scanned, not the total image
  /// count (already cached images from previous launches are not shown).
  Widget _favoriteProgressBar(
    BuildContext context,
    FkIdleFavoriteStats favorite,
  ) {
    final required = favorite.required;
    if (required <= 0) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final green = favorite.loaded.clamp(0, required).toInt();
    final afterGreen = required - green;
    final red = favorite.failed.clamp(0, afterGreen).toInt();
    final pending = required - green - red;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: SizedBox(
          height: 6,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (green > 0)
                Expanded(
                  flex: green,
                  child: const ColoredBox(color: Color(0xFF2E7D32)),
                ),
              if (red > 0)
                Expanded(
                  flex: red,
                  child: ColoredBox(color: scheme.error),
                ),
              if (pending > 0)
                Expanded(
                  flex: pending,
                  child: ColoredBox(color: scheme.surfaceContainerHighest),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _openFavoriteDetail(BuildContext context, FkIdleFavoriteStats favorite) {
    final navigator = Navigator.of(context);
    navigator.pop();
    navigator.push(
      MaterialPageRoute(
        builder: (_) => ComicInfoScreen(favorite.comicId, favorite.simple),
      ),
    );
  }

  String _detailDataSource(BuildContext context, FkDetailDataLoad load) {
    switch (load.origin) {
      case FkDetailDataOrigin.unknown:
        return context.l10n.tr('等待中', en: 'pending');
      case FkDetailDataOrigin.cache:
        return load.refreshPending
            ? context.l10n.tr(
                '缓存（后台接口刷新中）',
                en: 'cache (background interface refresh)',
              )
            : context.l10n.tr('缓存', en: 'cache');
      case FkDetailDataOrigin.network:
        if (!load.networkOk) {
          return context.l10n.tr(
            '接口失败，已回退缓存',
            en: 'interface failed; cache used',
          );
        }
        return context.l10n.tr(
          '接口 ${_formatApiElapsed(load.networkElapsed)}',
          en: 'interface ${_formatApiElapsed(load.networkElapsed)}',
        );
    }
  }

  String _formatApiElapsed(Duration duration) {
    final milliseconds = duration.inMilliseconds;
    if (milliseconds < 1000) {
      return '${milliseconds}ms';
    }
    if (milliseconds < 60000) {
      return '${(milliseconds / 1000).toStringAsFixed(1)}s';
    }
    return _formatElapsed(duration);
  }

  String _idleRoundLine(BuildContext context, FkIdleRoundStats round) {
    final parts = <String>[
      '#${round.number}',
      '${round.images}P',
      _formatWholeBytes(round.bytes),
      if (!round.done) _formatWholeSpeed(round.recentBytesPerSecond),
      _formatRoundElapsed(round.elapsed),
    ];
    return parts.join(' · ');
  }

  String _idleRoundAverage(BuildContext context, FkIdleRoundStats round) {
    final average = context.l10n.tr('平均', en: 'avg');
    return '$average ${_formatWholeSpeed(round.bytesPerSecond)}';
  }

  String _formatWholeBytes(int bytes) {
    if (bytes < 1024) {
      return '${bytes}B';
    }
    final kb = bytes / 1024;
    if (kb < 1024) {
      return '${kb.round()}KB';
    }
    final mb = kb / 1024;
    if (mb < 1024) {
      return '${mb.round()}MB';
    }
    return '${(mb / 1024).round()}GB';
  }

  String _formatWholeSpeed(double bytesPerSecond) {
    if (!bytesPerSecond.isFinite || bytesPerSecond <= 0) {
      return '0B/s';
    }
    return '${_formatWholeBytes(bytesPerSecond.round())}/s';
  }

  String _formatRoundElapsed(Duration duration) {
    final seconds = duration.inSeconds;
    if (seconds < 60) {
      return '${seconds}s';
    }
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    if (minutes < 60) {
      return '${minutes}m${rest}s';
    }
    return '${minutes ~/ 60}h${minutes % 60}m';
  }

  String _formatElapsed(Duration duration) {
    final seconds = duration.inSeconds;
    if (seconds < 60) {
      return '${seconds}s';
    }
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    if (minutes < 60) {
      return '${minutes}m ${rest}s';
    }
    return '${minutes ~/ 60}h ${minutes % 60}m';
  }
}
