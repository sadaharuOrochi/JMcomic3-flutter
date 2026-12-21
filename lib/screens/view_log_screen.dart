import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/fk_ext/local/fk_view_log.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/comic_info_screen.dart';
import 'package:jmcomic3/screens/components/images.dart';

import 'components/browser_bottom_sheet.dart';
import 'components/right_click_pop.dart';

class ViewLogScreen extends StatefulWidget {
  const ViewLogScreen({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _ViewLogScreenState();
}

class _ViewLogScreenState extends State<ViewLogScreen> {
  final Set<int> _selected = <int>{};
  bool _deleting = false;
  bool _selectionMode = false;

  @override
  void initState() {
    super.initState();
    // Read the history as soon as the screen opens; a previous startup read may
    // have been skipped while the cache root was not yet authorized.
    unawaited(FkViewLog.instance.init());
  }

  Future<void> _deleteSelected() async {
    if (_deleting || _selected.isEmpty) return;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('删除浏览记录', en: 'Delete history')),
        content: Text(
          l10n.tr(
            '将删除所选 ${_selected.length} 条浏览记录，确定继续？',
            en: 'Delete ${_selected.length} selected history entries?',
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
    final ids = _selected.toList(growable: false);
    setState(() => _deleting = true);
    try {
      await FkViewLog.instance.removeMany(ids);
      _selected.clear();
      if (mounted) setState(() => _selectionMode = false);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return rightClickPop(child: buildScreen(context), context: context);
  }

  Widget buildScreen(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.viewHistory),
        actions: [
          ValueListenableBuilder<int>(
            valueListenable: FkViewLog.instance.revision,
            builder: (context, _, _) {
              final total = FkViewLog.instance.all.length;
              final allSelected = total > 0 && _selected.length == total;
              if (!_selectionMode) {
                return IconButton(
                  tooltip: l10n.tr('清理浏览记录', en: 'Manage history'),
                  onPressed: total == 0
                      ? null
                      : () => setState(() => _selectionMode = true),
                  icon: const Icon(Icons.delete_sweep_outlined),
                );
              }
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: allSelected
                        ? l10n.tr('取消全选', en: 'Clear selection')
                        : l10n.tr('全选', en: 'Select all'),
                    onPressed: total == 0
                        ? null
                        : () => setState(() {
                            if (allSelected) {
                              _selected.clear();
                            } else {
                              _selected
                                ..clear()
                                ..addAll(
                                  FkViewLog.instance.all.map(
                                    (entry) => entry.comic.id,
                                  ),
                                );
                            }
                          }),
                    icon: Icon(
                      allSelected ? Icons.deselect : Icons.select_all,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.tr('删除所选', en: 'Delete selected'),
                    onPressed: _deleting || _selected.isEmpty
                        ? null
                        : _deleteSelected,
                    icon: const Icon(Icons.delete_outline),
                  ),
                  IconButton(
                    tooltip: l10n.tr('取消', en: 'Cancel'),
                    onPressed: _deleting
                        ? null
                        : () => setState(() {
                            _selectionMode = false;
                            _selected.clear();
                          }),
                    icon: const Icon(Icons.close),
                  ),
                ],
              );
            },
          ),
          const BrowserBottomSheetAction(),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1440),
          child: ValueListenableBuilder<int>(
            valueListenable: FkViewLog.instance.revision,
            builder: (context, _, _) {
              if (!FkViewLog.instance.loaded) {
                return const Center(child: CircularProgressIndicator());
              }
              final entries = FkViewLog.instance.all;
              _selected.removeWhere(
                (id) => !entries.any((entry) => entry.comic.id == id),
              );
              if (entries.isEmpty) {
                return Center(
                  child: Text(
                    l10n.tr('暂无浏览记录', en: 'No history yet'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                );
              }
              return ListView.builder(
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final comic = entry.comic;
                  final cover = ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: JM3x4Cover(
                      comicId: comic.id,
                      width: 48,
                      height: 64,
                    ),
                  );
                  final title = Text(
                    comic.name.isEmpty ? 'ID ${comic.id}' : comic.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  );
                  final subtitle = Text(
                    'ID ${comic.id} · ${_time(entry.time)}\n'
                    '${l10n.tr('章节', en: 'Chapter')} ${entry.chapterId} · '
                    '${l10n.tr('第 ${entry.page + 1} 页', en: 'Page ${entry.page + 1}')}',
                    style: Theme.of(context).textTheme.bodySmall,
                  );
                  void open() {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ComicInfoScreen(comic.id, comic),
                      ),
                    );
                  }

                  if (!_selectionMode) {
                    return ListTile(
                      leading: cover,
                      title: title,
                      subtitle: subtitle,
                      isThreeLine: true,
                      onTap: open,
                      trailing: const Icon(Icons.chevron_right),
                    );
                  }
                  return CheckboxListTile(
                    value: _selected.contains(comic.id),
                    onChanged: _deleting
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add(comic.id);
                            } else {
                              _selected.remove(comic.id);
                            }
                          }),
                    controlAffinity: ListTileControlAffinity.leading,
                    secondary: cover,
                    title: title,
                    subtitle: subtitle,
                    isThreeLine: true,
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  String _time(int seconds) {
    if (seconds <= 0) {
      return '—';
    }
    final at = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
  }
}
