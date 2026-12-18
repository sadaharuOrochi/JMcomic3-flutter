import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/image_cache_stats.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache_index.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/comic_info_screen.dart';
import 'package:jmcomic3/screens/components/images.dart';
import 'package:jmcomic3/screens/my_tag_screen.dart';

/// Per-comic view of the public image cache: detail payload age, cached image
/// count, size, and batch deletion.
class CachedComicsScreen extends StatefulWidget {
  const CachedComicsScreen({super.key});

  @override
  State<CachedComicsScreen> createState() => _CachedComicsScreenState();
}

class _CachedComicsScreenState extends State<CachedComicsScreen> {
  List<FkCachedComicInfo> _items = const [];
  final Set<int> _selected = <int>{};
  bool _loading = true;
  bool _deleting = false;
  bool _selectionMode = false;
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
      final items = await FkImageCacheIndex.instance.buildList();
      if (!mounted) return;
      setState(() {
        _items = items;
        _selected.removeWhere((id) => !items.any((item) => item.id == id));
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
        title: Text(l10n.tr('删除缓存', en: 'Delete cache')),
        content: Text(
          l10n.tr(
            '将删除所选 ${_selected.length} 本漫画的图片缓存与详情缓存，下载文件不受影响。确定删除？',
            en: 'This deletes the image cache and cached detail payload for ${_selected.length} selected comics. Downloaded files are kept. Continue?',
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
      await FkImageCacheIndex.instance.removeComics(_selected.toList());
      _selected.clear();
      if (mounted) setState(() => _selectionMode = false);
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
    final totalBytes = _items.fold<int>(0, (sum, item) => sum + item.bytes);
    final totalImages = _items.fold<int>(0, (sum, item) => sum + item.cachedImages);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('缓存列表', en: 'Cache list')),
        actions: [
          if (_selectionMode)
            IconButton(
              tooltip: l10n.tr('退出清理', en: 'Exit selection'),
              onPressed: _deleting
                  ? null
                  : () => setState(() {
                      _selectionMode = false;
                      _selected.clear();
                    }),
              icon: const Icon(Icons.close),
            )
          else ...[
            IconButton(
              tooltip: l10n.tr('刷新', en: 'Refresh'),
              onPressed: _loading || _deleting ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: l10n.tr('标签管理', en: 'Tag management'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const MyTagScreen()),
              ),
              icon: const Icon(Icons.sell_outlined),
            ),
            IconButton(
              tooltip: l10n.tr('清理缓存', en: 'Clear cache'),
              onPressed: _loading || _deleting || _items.isEmpty
                  ? null
                  : () => setState(() => _selectionMode = true),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          if (_loading || _deleting) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.tr(
                      '${_items.length} 本 · $totalImages 张图片 · ${formatCacheBytes(totalBytes)}',
                      en: '${_items.length} comics · $totalImages images · ${formatCacheBytes(totalBytes)}',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (_selectionMode)
                  TextButton(
                    onPressed: _loading || _items.isEmpty
                        ? null
                        : () => setState(() {
                            if (_selected.length == _items.length) {
                              _selected.clear();
                            } else {
                              _selected
                                ..clear()
                                ..addAll(_items.map((item) => item.id));
                            }
                          }),
                    child: Text(
                      _selected.length == _items.length && _items.isNotEmpty
                          ? l10n.tr('取消全选', en: 'Clear selection')
                          : l10n.tr('全选', en: 'Select all'),
                    ),
                  ),
              ],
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
            child: _items.isEmpty && !_loading
                ? Center(
                    child: Text(
                      l10n.tr('暂无图片缓存', en: 'No cached comics'),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  )
                : ListView.builder(
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      return _row(context, item);
                    },
                  ),
          ),
          if (_selectionMode)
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
                      '删除所选缓存（${_selected.length}）',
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

  Widget _row(BuildContext context, FkCachedComicInfo item) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final detail = item.hasDetail
        ? l10n.tr(
            '详情缓存 ${_age(item.detailAt!)} · ${formatCacheBytes(item.detailBytes)}',
            en: 'Detail cached ${_age(item.detailAt!)} · ${formatCacheBytes(item.detailBytes)}',
          )
        : l10n.tr('详情未缓存', en: 'Detail not cached');
    final images = item.imageTotal > 0
        ? l10n.tr(
            '图片 ${item.cachedImages} / ${item.imageTotal}',
            en: 'Images ${item.cachedImages} / ${item.imageTotal}',
          )
        : l10n.tr(
            '已缓存 ${item.cachedImages} 张图片',
            en: '${item.cachedImages} images cached',
          );
    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: JM3x4Cover(comicId: item.id, width: 48, height: 64),
    );
    final title = Text(
      item.name.isEmpty ? 'ID ${item.id}' : item.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final subtitle = Text(
      'ID ${item.id}\n$detail\n$images · ${formatCacheBytes(item.bytes)}',
      style: theme.textTheme.bodySmall,
    );
    if (!_selectionMode) {
      return ListTile(
        leading: cover,
        title: title,
        subtitle: subtitle,
        isThreeLine: true,
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => ComicInfoScreen(item.id, null),
            ),
          );
        },
      );
    }
    return CheckboxListTile(
      value: _selected.contains(item.id),
      onChanged: _deleting
          ? null
          : (value) => setState(() {
              if (value == true) {
                _selected.add(item.id);
              } else {
                _selected.remove(item.id);
              }
            }),
      controlAffinity: ListTileControlAffinity.leading,
      secondary: cover,
      title: title,
      subtitle: subtitle,
      isThreeLine: true,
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
