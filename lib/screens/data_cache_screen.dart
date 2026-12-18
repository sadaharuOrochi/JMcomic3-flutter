import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/image_cache_stats.dart';
import 'package:jmcomic3/fk_ext/data/fk_data_cache.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_cache.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

class _CacheEntry {
  _CacheEntry({
    required this.selectionId,
    required this.title,
    required this.kind,
    required this.key,
    required this.createdAt,
    required this.updatedAt,
    required this.count,
    required this.bytes,
    this.apiKey,
    this.listIdentityKey,
  });

  final String selectionId;
  final String title;
  final String kind;
  final String key;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final int count;
  final int bytes;
  final String? apiKey;
  final String? listIdentityKey;
}

/// Manage the solidified API and list caches: inspect name, timestamps,
/// entry counts and sizes, then delete selected entries explicitly.
class DataCacheScreen extends StatefulWidget {
  const DataCacheScreen({super.key});

  @override
  State<DataCacheScreen> createState() => _DataCacheScreenState();
}

class _DataCacheScreenState extends State<DataCacheScreen> {
  List<_CacheEntry> _entries = const [];
  final Set<String> _selected = <String>{};
  bool _loading = true;
  bool _deleting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final entries = <_CacheEntry>[];
      for (final stat in FkDataCache.instance.stats) {
        if (!stat.loaded) {
          continue;
        }
        entries.add(
          _CacheEntry(
            selectionId: 'api:${stat.key}',
            title: stat.keyLabel,
            kind: '接口',
            key: stat.key,
            createdAt: stat.createdAt,
            updatedAt: stat.updatedAt,
            count: stat.entryCount,
            bytes: stat.bytes,
            apiKey: stat.key,
          ),
        );
      }
      final store = FkListCache.instance.store;
      for (final slot in store.slots) {
        entries.add(
          _CacheEntry(
            selectionId: 'list:${slot.identity.key}',
            title: slot.identity.label,
            kind: '列表',
            key: slot.identity.key,
            createdAt: slot.createdAt,
            updatedAt: slot.updatedAt,
            count: slot.entryCount,
            bytes: await store.disk.fileSize(slot.identity),
            listIdentityKey: slot.identity.key,
          ),
        );
      }
      entries.sort((a, b) {
        final left = a.updatedAt?.millisecondsSinceEpoch ?? 0;
        final right = b.updatedAt?.millisecondsSinceEpoch ?? 0;
        return right.compareTo(left);
      });
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _selected.removeWhere(
          (id) => !entries.any((entry) => entry.selectionId == id),
        );
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteSelected() async {
    if (_deleting || _selected.isEmpty) return;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('删除数据缓存', en: 'Delete data cache')),
        content: Text(
          l10n.tr(
            '将删除所选 ${_selected.length} 项接口/列表缓存，下次打开相关页面会重新请求。确定删除？',
            en: 'This deletes ${_selected.length} selected API/list cache entries. They will be fetched again next time. Continue?',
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
    if (confirmed != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      for (final entry in _entries) {
        if (!_selected.contains(entry.selectionId)) {
          continue;
        }
        if (entry.apiKey != null) {
          await FkDataCache.instance.removeWithPrefix(entry.apiKey!);
        }
        final identityKey = entry.listIdentityKey;
        if (identityKey != null) {
          final slot = FkListCache.instance.store.peekByIdentityKey(identityKey);
          if (slot != null) {
            await FkListCache.instance.invalidate(slot.identity);
          }
        }
      }
      _selected.clear();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final totalBytes = _entries.fold<int>(0, (sum, entry) => sum + entry.bytes);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('数据缓存', en: 'Data cache')),
        actions: [
          IconButton(
            tooltip: l10n.tr('刷新', en: 'Refresh'),
            onPressed: _loading || _deleting ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: _selected.length == _entries.length &&
                    _entries.isNotEmpty
                ? l10n.tr('取消全选', en: 'Clear selection')
                : l10n.tr('全选', en: 'Select all'),
            onPressed: _loading || _entries.isEmpty
                ? null
                : () => setState(() {
                    if (_selected.length == _entries.length) {
                      _selected.clear();
                    } else {
                      _selected
                        ..clear()
                        ..addAll(_entries.map((entry) => entry.selectionId));
                    }
                  }),
            icon: Icon(
              _selected.length == _entries.length && _entries.isNotEmpty
                  ? Icons.deselect
                  : Icons.select_all,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading || _deleting) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
              l10n.tr(
                '${_entries.length} 项 · ${formatCacheBytes(totalBytes)} · 已选 ${_selected.length}',
                en: '${_entries.length} entries · ${formatCacheBytes(totalBytes)} · ${_selected.length} selected',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l10n.tr('操作失败：$_error', en: 'Operation failed: $_error'),
                  style: TextStyle(color: colors.error),
                ),
              ),
            ),
          Expanded(
            child: _entries.isEmpty && !_loading
                ? Center(
                    child: Text(
                      l10n.tr('暂无数据缓存', en: 'No data cache'),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  )
                : ListView.builder(
                    itemCount: _entries.length,
                    itemBuilder: (context, index) {
                      final entry = _entries[index];
                      return CheckboxListTile(
                        value: _selected.contains(entry.selectionId),
                        onChanged: _deleting
                            ? null
                            : (value) => setState(() {
                                if (value == true) {
                                  _selected.add(entry.selectionId);
                                } else {
                                  _selected.remove(entry.selectionId);
                                }
                              }),
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(entry.title),
                        subtitle: Text(
                          [
                            '${entry.kind} · ${entry.key}',
                            '创建 ${_time(entry.createdAt)} · 更新 ${_time(entry.updatedAt)}',
                            '条目 ${entry.count} · ${formatCacheBytes(entry.bytes)}',
                          ].join('\n'),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        isThreeLine: true,
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _deleting || _selected.isEmpty
                    ? null
                    : _deleteSelected,
                icon: const Icon(Icons.delete_outline),
                label: Text(
                  l10n.tr(
                    '删除所选（${_selected.length}）',
                    en: 'Delete selected (${_selected.length})',
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _time(DateTime? at) {
    if (at == null || at.millisecondsSinceEpoch <= 0) {
      return '—';
    }
    String two(int value) => value.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
  }
}
