import 'package:material_ui/material_ui.dart';

import '../data/fk_data_cache.dart';
import '../images/fk_idle_backfill.dart';
import '../local/fk_local_favorites.dart';
import 'fk_list_cache.dart';
import 'fk_list_identity.dart';
import 'fk_list_store.dart';

/// Opens the live cache inspector for [identity].
///
/// [onPickPage] connects the dialog's control tab to the visible pager: tapping
/// a page square jumps the list to that page's block (loading it first when it
/// is not in the list yet) and moves the pager bar to it. The cache layer has
/// no navigator key, so the screens own every dialog and pass the action in.
Future<void> showFkListCacheDebug(
  BuildContext context,
  FkListIdentity identity, {
  void Function(int page)? onPickPage,
  void Function()? onRefreshList,
}) async {
  await FkLocalFavorites.instance.init();
  await showDialog<void>(
    context: context,
    builder: (_) => _FkListCacheDebugDialog(
      identity: identity,
      onPickPage: onPickPage,
      onRefreshList: onRefreshList,
    ),
  );
}

class _FkListCacheDebugDialog extends StatefulWidget {
  const _FkListCacheDebugDialog({
    required this.identity,
    this.onPickPage,
    this.onRefreshList,
  });

  final FkListIdentity identity;
  final void Function(int page)? onPickPage;
  final void Function()? onRefreshList;

  @override
  State<_FkListCacheDebugDialog> createState() =>
      _FkListCacheDebugDialogState();
}

class _FkListCacheDebugDialogState extends State<_FkListCacheDebugDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController = TabController(
    length: 3,
    vsync: this,
  );

  @override
  void initState() {
    super.initState();
    _tabController.addListener(_onTabChanged);
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: SizedBox(
          height: 560,
          child: Column(
            children: [
              _header(context),
              TabBar(
                controller: _tabController,
                tabs: const [
                  Tab(text: '控制'),
                  Tab(text: '状态'),
                  Tab(text: '数据'),
                ],
              ),
              const Divider(height: 1),
              Expanded(
                child: IndexedStack(
                  index: _tabController.index,
                  children: [
                    _ControlTab(
                      identity: widget.identity,
                      onPickPage: widget.onPickPage,
                    ),
                    _StatusTab(identity: widget.identity),
                    const _DataTab(),
                  ],
                ),
              ),
              const Divider(height: 1),
              _actions(context),
            ],
          ),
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
                  widget.identity.label,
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

  Widget _actions(BuildContext context) {
    final cache = FkListCache.instance;
    final compact = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(0, 34),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(fontSize: 13),
    );
    final filled = FilledButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 34),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(fontSize: 13),
    );
    final tonal = FilledButton.styleFrom(
      backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
      foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 34),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(fontSize: 13),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      child: Row(
        children: [
          Flexible(
            child: TextButton(
              style: compact,
              onPressed: () async {
                final confirmed = await _confirmClearCache(context);
                if (!confirmed) {
                  return;
                }
                await cache.invalidate(widget.identity);
                if (context.mounted) {
                  Navigator.of(context).pop();
                }
              },
              child: const Text('清除缓存', overflow: TextOverflow.ellipsis),
            ),
          ),
          const SizedBox(width: 4),
          Flexible(
            child: FilledButton(
              style: tonal,
              onPressed: () {
                // Refresh is cache-safe: never delete cached data. Drop only the
                // visible blocks, then reload page 1 from the existing cache.
                widget.onRefreshList?.call();
                Navigator.of(context).pop();
              },
              child: const Text('刷新列表', overflow: TextOverflow.ellipsis),
            ),
          ),
          const SizedBox(width: 4),
          Flexible(
            child: FilledButton(
              style: filled,
              onPressed: () => cache.continuePreload(widget.identity),
              child: const Text('继续预加载', overflow: TextOverflow.ellipsis),
            ),
          ),
        ],
      ),
    );
  }
}

/// Control tab: the cached page numbers as small squares.
class _ControlTab extends StatelessWidget {
  const _ControlTab({required this.identity, this.onPickPage});

  final FkListIdentity identity;
  final void Function(int page)? onPickPage;

  @override
  Widget build(BuildContext context) {
    final cache = FkListCache.instance;
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: Listenable.merge([
        cache.revision,
        FkLocalFavorites.instance.revision,
      ]),
      builder: (context, _) {
        final pages = cache.cachedPages(identity);
        final picked = cache.controlPage(identity);
        final slot = cache.store.peek(identity);
        final favoritePages = <int>{};
        if (slot != null && slot.pageSize > 0) {
          for (final page in pages) {
            final entries = cache.store.readRange(
              slot,
              (page - 1) * slot.pageSize,
              slot.pageSize,
            );
            if (entries.any(
              (entry) => FkLocalFavorites.instance.isFavorite(entry.id),
            )) {
              favoritePages.add(page);
            }
          }
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '缓存内的页码（点击跳转到列表中该页的位置，未加载时会先加载）',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              if (pages.isEmpty)
                Text('（暂无完整缓存的页）', style: theme.textTheme.bodySmall)
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final page in pages)
                      _pageSquare(
                        context,
                        page,
                        selected: page == picked,
                        hasFavorite: favoritePages.contains(page),
                      ),
                  ],
                ),
              if (picked != null) ...[
                const SizedBox(height: 14),
                Text('上次点击：第 $picked 页', style: theme.textTheme.bodySmall),
              ],
              if (onPickPage == null) ...[
                const SizedBox(height: 8),
                Text('当前页面尚未连接分页器，点击只记录页码。', style: theme.textTheme.labelSmall),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _pageSquare(
    BuildContext context,
    int page, {
    required bool selected,
    required bool hasFavorite,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final background = hasFavorite
        ? Colors.red
        : selected
        ? scheme.primary
        : scheme.surfaceContainerHighest;
    final foreground = hasFavorite
        ? Colors.white
        : selected
        ? scheme.onPrimary
        : scheme.onSurfaceVariant;
    final pick = onPickPage;
    return Material(
      color: background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(
          color: hasFavorite
              ? Colors.red
              : selected
              ? scheme.primary
              : scheme.outlineVariant,
          width: hasFavorite || selected ? 1.4 : .6,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: pick == null ? null : () => _pick(context, pick, page),
        child: SizedBox(
          width: 42,
          height: 34,
          child: Center(
            child: Text(
              '$page',
              style: theme.textTheme.labelMedium?.copyWith(
                color: foreground,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _pick(BuildContext context, void Function(int page) pick, int page) {
    FkListCache.instance.rememberControlPage(identity, page);
    pick(page);
    // Close so the list is visible while it jumps to the picked page; the
    // square stays highlighted the next time this dialog is opened.
    Navigator.of(context).pop();
  }
}

/// Status tab: everything the cache knows about this list.
class _StatusTab extends StatelessWidget {
  const _StatusTab({required this.identity});

  final FkListIdentity identity;

  @override
  Widget build(BuildContext context) {
    final cache = FkListCache.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([
        cache.revision,
        FkIdleBackfill.instance.revision,
      ]),
      builder: (context, _) {
        final slot = cache.store.peek(identity);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: slot == null || slot.isEmpty
              ? _emptyBody(context)
              : _body(context, slot),
        );
      },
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
        _kv(context, '目录状态', disk.degraded ? '已降级（主路径不可写）' : '正常'),
        if (disk.resolveError.isNotEmpty)
          _kv(context, '目录错误', disk.resolveError),
        const SizedBox(height: 8),
        Text('打开列表页即会触发预加载。', style: theme.textTheme.bodySmall),
        const SizedBox(height: 12),
        _idleBackfillSection(context),
      ],
    );
  }

  Widget _idleBackfillSection(BuildContext context) {
    final stats = FkIdleBackfill.instance.stats;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _section(context, '空闲任务（收藏详情图片）'),
        _kv(context, '状态', stats.stateLabel),
        if (stats.waitReason.isNotEmpty) _kv(context, '等待原因', stats.waitReason),
        _kv(
          context,
          '收藏',
          '${stats.favoritesDone} / ${stats.favoritesTotal} 本',
        ),
        _kv(
          context,
          '本次图片',
          '成功 ${stats.imagesLoaded} · 失败 ${stats.imagesFailed}',
        ),
        _kv(context, '耗时', _idleElapsed(stats.elapsed)),
        if (stats.note.isNotEmpty) _kv(context, '备注', stats.note),
      ],
    );
  }

  String _idleElapsed(Duration duration) {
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

  Widget _body(BuildContext context, FkSlot slot) {
    final disk = FkListCache.instance.store.disk;
    final preload = slot.preload;
    final cover = FkListCache.instance.listCoverStats(identity);
    final segments = slot.segmentRanges();
    final pages = FkListCache.instance.cachedPages(identity);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _section(context, '列表'),
        _kv(context, '键', slot.identity.key),
        _kv(context, '页容量', '${slot.pageSize}'),
        _kv(context, '总条数', '${slot.total}'),
        _kv(context, '缓存条数', '${slot.entryCount}'),
        _kv(context, '命中 / 未命中', '${slot.hits} / ${slot.misses}'),
        _kv(context, '可服务页', pages.isEmpty ? '（无）' : pages.join('、')),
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
        _section(context, '列表图片预加载'),
        _kv(context, '缺失 / 已缓存', '${cover.missing} / ${cover.cachedFound}'),
        _kv(context, '本次新增 / 失败', '${cover.loaded} / ${cover.failed}'),
        _kv(
          context,
          '进行中 / 待处理',
          '${cover.active} / ${cover.pending}'
              '${cover.scanning ? ' · 扫描中' : ''}',
        ),
        _kv(context, '列表条目', '${cover.totalEntries}'),
        Align(
          alignment: Alignment.centerLeft,
          child: Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: cover.failed > 0
                    ? () => FkListCache.instance.retryFailedCoverPrefetch(
                        identity: identity,
                      )
                    : null,
                icon: const Icon(Icons.replay, size: 18),
                label: Text('重试失败图片（${cover.failed}）'),
              ),
              TextButton.icon(
                onPressed: () => FkListCache.instance.scanListCovers(identity),
                icon: const Icon(Icons.search, size: 18),
                label: const Text('重新扫描缺失'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _idleBackfillSection(context),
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
      ],
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      title,
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(fontWeight: FontWeight.w600),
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

/// Data tab: every backend read that goes through [FkDataCache], with the
/// background refresh progress (cached payload first, refresh in the back).
class _DataTab extends StatelessWidget {
  const _DataTab();

  @override
  Widget build(BuildContext context) {
    final cache = FkDataCache.instance;
    final theme = Theme.of(context);
    return ValueListenableBuilder<int>(
      valueListenable: cache.revision,
      builder: (context, _, _) {
        final stats = cache.stats;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('数据接口：先展示缓存，过期后在后台异步刷新。', style: theme.textTheme.bodySmall),
              const SizedBox(height: 10),
              Text(
                '已记录 ${stats.length} 个接口',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              if (stats.isEmpty)
                Text('（暂无数据请求）', style: theme.textTheme.bodySmall)
              else
                for (final stat in stats) _row(context, stat),
            ],
          ),
        );
      },
    );
  }

  Widget _row(BuildContext context, FkDataStat stat) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = stat.running
        ? scheme.primary
        : stat.lastOk == false
        ? scheme.error
        : scheme.onSurfaceVariant;
    final state = stat.running
        ? '更新中…'
        : stat.lastOk == null
        ? '未请求'
        : stat.lastOk!
        ? '成功'
        : '失败';
    final updatedAt = stat.updatedAt;
    final age = updatedAt == null ? '' : ' · ${_age(updatedAt)}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            stat.running
                ? Icons.sync
                : stat.lastOk == false
                ? Icons.error_outline
                : Icons.check_circle_outline,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  stat.keyLabel,
                  style: theme.textTheme.bodySmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '$state$age${stat.error.isEmpty ? '' : ' · ${stat.error}'}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(color: color),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _age(DateTime at) {
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) {
      return '刚刚';
    }
    if (diff.inHours < 1) {
      return '${diff.inMinutes} 分钟前';
    }
    if (diff.inDays < 1) {
      return '${diff.inHours} 小时前';
    }
    return '${diff.inDays} 天前';
  }
}

/// Asks before deleting the cached pages of a list.
Future<bool> _confirmClearCache(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('清除列表缓存'),
      content: const Text('将删除本列表已缓存的分页数据与落盘文件，需要重新预加载。确定清除？'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('确定清除'),
        ),
      ],
    ),
  );
  return result ?? false;
}
