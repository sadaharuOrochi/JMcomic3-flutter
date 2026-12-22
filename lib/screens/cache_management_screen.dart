import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/image_cache_stats.dart';
import 'package:jmcomic3/fk_ext/data/fk_data_cache.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache_index.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_cache.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_identity.dart';
import 'package:jmcomic3/fk_ext/local/fk_local_favorites.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/comic_info_screen.dart';
import 'package:jmcomic3/screens/comic_search_screen.dart';
import 'package:jmcomic3/screens/components/images.dart';

/// Unified cache management with three tabs: search list caches, detail caches
/// (per comic), and everything else (browse/MY_TAG lists + API payloads).
class CacheManagementScreen extends StatelessWidget {
  const CacheManagementScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.tr('缓存管理', en: 'Cache management')),
          bottom: TabBar(
            tabs: [
              Tab(text: l10n.tr('列表缓存', en: 'List cache')),
              Tab(text: l10n.tr('详情缓存', en: 'Detail cache')),
              Tab(text: l10n.tr('其他缓存', en: 'Other cache')),
            ],
          ),
        ),
        body: const TabBarView(
          children: [
            _SearchListCacheTab(),
            _DetailCacheTab(),
            _OtherCacheTab(),
          ],
        ),
      ),
    );
  }
}

String _time(DateTime? at) {
  if (at == null || at.millisecondsSinceEpoch <= 0) {
    return '—';
  }
  String two(int value) => value.toString().padLeft(2, '0');
  return '${at.year}-${two(at.month)}-${two(at.day)} '
      '${two(at.hour)}:${two(at.minute)}';
}

class _SearchListCacheTab extends StatefulWidget {
  const _SearchListCacheTab();

  @override
  State<_SearchListCacheTab> createState() => _SearchListCacheTabState();
}

typedef _ListRow = ({
  FkListIdentity identity,
  int entries,
  DateTime createdAt,
  DateTime updatedAt,
});

class _SearchListCacheTabState extends State<_SearchListCacheTab> {
  final Set<String> _selected = <String>{};
  bool _selectionMode = false;

  @override
  void initState() {
    super.initState();
    FkListCache.instance.revision.addListener(_onRevision);
    _ensureLoaded();
  }

  @override
  void dispose() {
    FkListCache.instance.revision.removeListener(_onRevision);
    super.dispose();
  }

  void _onRevision() {
    if (mounted) setState(() {});
  }

  /// Restored slots carry only bookkeeping; load the payload so the entry
  /// count and creation/update times reflect the actual cached data.
  Future<void> _ensureLoaded() async {
    final slots = List.of(FkListCache.instance.store.slots);
    for (final slot in slots) {
      if (!slot.loaded) {
        await FkListCache.instance.store.ensureLoaded(slot);
      }
    }
    if (mounted) setState(() {});
  }

  List<_ListRow> get _rows {
    return [
      for (final slot in FkListCache.instance.store.slots)
        if (slot.identity.isSearch)
          (
            identity: slot.identity,
            entries: slot.entryCount,
            createdAt: slot.createdAt,
            updatedAt: slot.updatedAt,
          ),
    ];
  }

  Future<void> _delete(List<_ListRow> rows, BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('删除列表缓存', en: 'Delete list cache')),
        content: Text(
          l10n.tr(
            '将删除所选 ${rows.length} 个搜索列表缓存，下次打开会重新请求。',
            en: 'Delete ${rows.length} search-list caches? They will be fetched again.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('确定删除', en: 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    for (final row in rows) {
      await FkListCache.instance.invalidate(row.identity);
    }
    if (mounted) {
      setState(() {
        _selected.clear();
        _selectionMode = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rows = _rows;
    return _CacheTabBody(
      emptyText: l10n.tr('暂无搜索列表缓存', en: 'No search list cache'),
      selectedCount: _selected.length,
      totalCount: rows.length,
      onSelectAll: () => setState(() {
        if (_selected.length == rows.length) {
          _selected.clear();
        } else {
          _selected
            ..clear()
            ..addAll(rows.map((row) => row.identity.key));
        }
      }),
      onDelete: () => _delete(
        rows.where((row) => _selected.contains(row.identity.key)).toList(),
        context,
      ),
      selectionMode: _selectionMode,
      onToggleMode: () => setState(() {
        _selectionMode = !_selectionMode;
        _selected.clear();
      }),
      children: [
        for (final row in rows)
          if (!_selectionMode)
            ListTile(
              title: Text(row.identity.label),
              subtitle: Text(
                '${row.identity.key}\n'
                '创建 ${_time(row.createdAt)} · 更新 ${_time(row.updatedAt)}\n'
                '条目 ${row.entries}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              isThreeLine: true,
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        ComicSearchScreen(initKeywords: row.identity.query),
                  ),
                );
              },
              trailing: const Icon(Icons.chevron_right),
            )
          else
            CheckboxListTile(
              value: _selected.contains(row.identity.key),
              onChanged: (value) => setState(() {
                if (value == true) {
                  _selected.add(row.identity.key);
                } else {
                  _selected.remove(row.identity.key);
                }
              }),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(row.identity.label),
              subtitle: Text(
                '${row.identity.key}\n'
                '创建 ${_time(row.createdAt)} · 更新 ${_time(row.updatedAt)}\n'
                '条目 ${row.entries}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              isThreeLine: true,
            ),
      ],
    );
  }
}

class _DetailCacheTab extends StatefulWidget {
  const _DetailCacheTab();

  @override
  State<_DetailCacheTab> createState() => _DetailCacheTabState();
}

class _DetailCacheTabState extends State<_DetailCacheTab> {
  List<FkCachedComicInfo> _items = const [];
  final Set<int> _selected = <int>{};
  bool _loading = true;
  bool _selectionMode = false;

  @override
  void initState() {
    super.initState();
    unawaited(FkLocalFavorites.instance.init());
    _load();
  }

  Future<void> _load() async {
    final items = await FkImageCacheIndex.instance.buildList();
    if (!mounted) return;
    setState(() {
      _items = items;
      _selected.removeWhere((id) => !items.any((item) => item.id == id));
      _loading = false;
    });
  }

  Future<void> _delete() async {
    final l10n = context.l10n;
    final ids = _selected.toList(growable: false);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('删除详情缓存', en: 'Delete detail cache')),
        content: Text(
          l10n.tr(
            '将删除所选 ${ids.length} 本漫画的图片缓存与详情缓存，下载文件不受影响。',
            en: 'Delete image and detail cache for ${ids.length} comics? Downloads are kept.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('确定删除', en: 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await FkImageCacheIndex.instance.removeComics(ids);
    if (mounted) {
      setState(() {
        _selected.clear();
        _selectionMode = false;
      });
    }
    await _load();
  }

  Future<void> _clearUncollected() async {
    final l10n = context.l10n;
    await FkLocalFavorites.instance.init();
    final ids = [
      for (final item in _items)
        if (!FkLocalFavorites.instance.isFavorite(item.id)) item.id,
    ];
    if (ids.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.tr('没有未收藏的详情缓存', en: 'No uncollected detail cache'),
          ),
        ),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('清理未收藏缓存', en: 'Clear uncollected cache')),
        content: Text(
          l10n.tr(
            '将删除 ${ids.length} 本未收藏漫画的图片缓存与详情缓存，收藏的漫画不受影响。',
            en: 'Delete image and detail cache of ${ids.length} uncollected comics? Favorites are kept.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('确定清理', en: 'Clear')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await FkImageCacheIndex.instance.removeComics(ids);
    if (mounted) {
      setState(() {
        _selected.clear();
        _selectionMode = false;
      });
    }
    await _load();
  }

  Widget _cover(FkCachedComicInfo item) => ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: JM3x4Cover(comicId: item.id, width: 48, height: 64),
  );

  Widget _title(FkCachedComicInfo item) => Text(
    item.name.isEmpty ? 'ID ${item.id}' : item.name,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );

  Widget _subtitle(FkCachedComicInfo item) => Text(
    'ID ${item.id} · '
    '${item.hasDetail ? '详情 ${_time(item.detailAt)} · ${formatCacheBytes(item.detailBytes)}' : '详情未缓存'}\n'
    '图片 ${item.cachedImages}${item.imageTotal > 0 ? ' / ${item.imageTotal}' : ''} · ${formatCacheBytes(item.bytes)}',
    style: Theme.of(context).textTheme.bodySmall,
  );

  void _open(FkCachedComicInfo item) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ComicInfoScreen(item.id, null),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return _CacheTabBody(
      emptyText: l10n.tr('暂无详情缓存', en: 'No detail cache'),
      selectedCount: _selected.length,
      totalCount: _items.length,
      onSelectAll: () => setState(() {
        if (_selected.length == _items.length) {
          _selected.clear();
        } else {
          _selected
            ..clear()
            ..addAll(_items.map((item) => item.id));
        }
      }),
      onDelete: _delete,
      selectionMode: _selectionMode,
      onToggleMode: () => setState(() {
        _selectionMode = !_selectionMode;
        _selected.clear();
      }),
      leadingActions: [
        TextButton(
          onPressed: _items.isEmpty ? null : _clearUncollected,
          child: Text(
            l10n.tr('清理未收藏', en: 'Clear uncollected'),
          ),
        ),
      ],
      children: [
        for (final item in _items)
          if (!_selectionMode)
            ListTile(
              leading: _cover(item),
              title: _title(item),
              subtitle: _subtitle(item),
              isThreeLine: true,
              onTap: () => _open(item),
              trailing: const Icon(Icons.chevron_right),
            )
          else
            CheckboxListTile(
              value: _selected.contains(item.id),
              onChanged: (value) => setState(() {
                if (value == true) {
                  _selected.add(item.id);
                } else {
                  _selected.remove(item.id);
                }
              }),
              controlAffinity: ListTileControlAffinity.leading,
              secondary: _cover(item),
              title: _title(item),
              subtitle: _subtitle(item),
              isThreeLine: true,
            ),
      ],
    );
  }
}

class _OtherCacheTab extends StatefulWidget {
  const _OtherCacheTab();

  @override
  State<_OtherCacheTab> createState() => _OtherCacheTabState();
}

class _OtherCacheTabState extends State<_OtherCacheTab> {
  final Set<String> _selected = <String>{};
  String? _error;

  List<_ListRow> get _listRows {
    return [
      for (final slot in FkListCache.instance.store.slots)
        if (!slot.identity.isSearch)
          (
            identity: slot.identity,
            entries: slot.entryCount,
            createdAt: slot.createdAt,
            updatedAt: slot.updatedAt,
          ),
    ];
  }

  Future<void> _delete(BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('删除其他缓存', en: 'Delete other cache')),
        content: Text(
          l10n.tr(
            '将删除所选的首页/标签列表缓存与接口缓存。',
            en: 'Delete selected home/tag list caches and API caches.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('确定删除', en: 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      for (final stat in FkDataCache.instance.stats) {
        if (_selected.contains('api:${stat.key}')) {
          await FkDataCache.instance.removeWithPrefix(stat.key);
        }
      }
      for (final row in _listRows) {
        if (_selected.contains('list:${row.identity.key}')) {
          await FkListCache.instance.invalidate(row.identity);
        }
      }
      if (mounted) setState(_selected.clear);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final apiStats = FkDataCache.instance.stats.where((stat) => stat.loaded);
    final listRows = _listRows;
    final total = apiStats.length + listRows.length;
    return _CacheTabBody(
      emptyText: l10n.tr('暂无其他缓存', en: 'No other cache'),
      selectedCount: _selected.length,
      totalCount: total,
      error: _error,
      onSelectAll: () => setState(() {
        if (_selected.length == total) {
          _selected.clear();
        } else {
          _selected
            ..clear()
            ..addAll(apiStats.map((stat) => 'api:${stat.key}'))
            ..addAll(listRows.map((row) => 'list:${row.identity.key}'));
        }
      }),
      onDelete: () => _delete(context),
      children: [
        for (final row in listRows)
          CheckboxListTile(
            value: _selected.contains('list:${row.identity.key}'),
            onChanged: (value) => setState(() {
              if (value == true) {
                _selected.add('list:${row.identity.key}');
              } else {
                _selected.remove('list:${row.identity.key}');
              }
            }),
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(row.identity.label),
            subtitle: Text(
              '列表 · ${row.identity.key}\n'
              '更新 ${_time(row.updatedAt)} · 条目 ${row.entries}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            isThreeLine: true,
          ),
        for (final stat in apiStats)
          CheckboxListTile(
            value: _selected.contains('api:${stat.key}'),
            onChanged: (value) => setState(() {
              if (value == true) {
                _selected.add('api:${stat.key}');
              } else {
                _selected.remove('api:${stat.key}');
              }
            }),
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(stat.keyLabel),
            subtitle: Text(
              '接口 · ${stat.key}\n'
              '创建 ${_time(stat.createdAt)} · 更新 ${_time(stat.updatedAt)}\n'
              '条目 ${stat.entryCount} · ${formatCacheBytes(stat.bytes)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            isThreeLine: true,
          ),
      ],
    );
  }
}

class _CacheTabBody extends StatelessWidget {
  const _CacheTabBody({
    required this.children,
    required this.emptyText,
    required this.selectedCount,
    required this.totalCount,
    required this.onSelectAll,
    required this.onDelete,
    this.error,
    this.selectionMode = true,
    this.onToggleMode,
    this.leadingActions = const [],
  });

  final List<Widget> children;
  final String emptyText;
  final int selectedCount;
  final int totalCount;
  final VoidCallback onSelectAll;
  final VoidCallback onDelete;
  final String? error;
  final bool selectionMode;
  final VoidCallback? onToggleMode;
  final List<Widget> leadingActions;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.tr(
                    '$totalCount 项 · 已选 $selectedCount',
                    en: '$totalCount entries · $selectedCount selected',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              if (selectionMode) ...[
                TextButton(
                  onPressed: totalCount == 0 ? null : onSelectAll,
                  child: Text(
                    selectedCount == totalCount && totalCount > 0
                        ? l10n.tr('取消全选', en: 'Clear selection')
                        : l10n.tr('全选', en: 'Select all'),
                  ),
                ),
                TextButton(
                  onPressed: selectedCount == 0 ? null : onDelete,
                  child: Text(l10n.tr('删除所选', en: 'Delete selected')),
                ),
                if (onToggleMode != null)
                  TextButton(
                    onPressed: onToggleMode,
                    child: Text(l10n.tr('取消', en: 'Cancel')),
                  ),
              ] else ...[
                ...leadingActions,
                TextButton(
                  onPressed: onToggleMode,
                  child: Text(l10n.tr('清理', en: 'Manage')),
                ),
              ],
            ],
          ),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              l10n.tr('操作失败：$error', en: 'Operation failed: $error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: children.isEmpty
              ? Center(
                  child: Text(
                    emptyText,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                )
              : ListView(children: children),
        ),
      ],
    );
  }
}
