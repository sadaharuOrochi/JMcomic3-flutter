import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/fk_ext/images/fk_comic_image_counts.dart';
import 'package:jmcomic3/fk_ext/local/fk_view_log.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/comic_pager.dart';
import 'package:jmcomic3/screens/components/types.dart';

import 'components/browser_bottom_sheet.dart';
import 'components/right_click_pop.dart';

class ViewLogScreen extends StatefulWidget {
  const ViewLogScreen({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _ViewLogScreenState();
}

class _ViewLogScreenState extends State<ViewLogScreen> {
  static const _pageSize = 30;

  final ComicPagerController _pagerController = ComicPagerController();

  @override
  void initState() {
    super.initState();
    // Read the history as soon as the screen opens; a previous startup read may
    // have been skipped while the cache root was not yet authorized.
    unawaited(FkViewLog.instance.init());
    FkViewLog.instance.revision.addListener(_onChanged);
  }

  @override
  void dispose() {
    FkViewLog.instance.revision.removeListener(_onChanged);
    _pagerController.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _confirmDelete(int comicId, String name) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('删除浏览记录', en: 'Delete history')),
        content: Text(
          l10n.tr(
            '删除「${name.isEmpty ? 'ID $comicId' : name}」的浏览记录？',
            en: 'Delete the history entry for "${name.isEmpty ? 'ID $comicId' : name}"?',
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
    if (confirmed != true || !mounted) {
      return;
    }
    await FkViewLog.instance.remove(comicId);
    if (mounted) {
      _pagerController.requestReload();
    }
  }

  /// Multi-select batch delete opened from the top bar.
  Future<void> _showBatchDelete() async {
    final l10n = context.l10n;
    final entries = FkViewLog.instance.all;
    if (entries.isEmpty) {
      return;
    }
    final selected = <int>{};
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final allSelected =
              entries.isNotEmpty && selected.length == entries.length;
          return AlertDialog(
            title: Row(
              children: [
                Expanded(
                  child: Text(l10n.tr('批量删除浏览记录', en: 'Delete history')),
                ),
                TextButton(
                  onPressed: () => setDialogState(() {
                    if (allSelected) {
                      selected.clear();
                    } else {
                      selected.addAll(entries.map((entry) => entry.comic.id));
                    }
                  }),
                  child: Text(
                    allSelected
                        ? l10n.tr('取消全选', en: 'Clear')
                        : l10n.tr('全选', en: 'All'),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final comic = entries[index].comic;
                    return CheckboxListTile(
                      dense: true,
                      value: selected.contains(comic.id),
                      title: Text(
                        comic.name.isEmpty ? 'ID ${comic.id}' : comic.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onChanged: (value) => setDialogState(() {
                        if (value == true) {
                          selected.add(comic.id);
                        } else {
                          selected.remove(comic.id);
                        }
                      }),
                    );
                  },
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.tr('取消', en: 'Cancel')),
              ),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.of(dialogContext).pop(true),
                child: Text(
                  l10n.tr(
                    '删除所选（${selected.length}）',
                    en: 'Delete (${selected.length})',
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || selected.isEmpty || !mounted) {
      return;
    }
    await FkViewLog.instance.removeMany(selected);
    if (mounted) {
      _pagerController.requestReload();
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
              final empty = FkViewLog.instance.all.isEmpty;
              return IconButton(
                tooltip: l10n.tr('批量删除', en: 'Batch delete'),
                onPressed: empty ? null : _showBatchDelete,
                icon: const Icon(Icons.delete_sweep_outlined),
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
              if (entries.isEmpty) {
                return Center(
                  child: Text(
                    l10n.tr('暂无浏览记录', en: 'No history yet'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                );
              }
              return ComicPager(
                key: const ValueKey('view-log-pager'),
                controller: _pagerController,
                showImageCount: false,
                longPressMenuItems: [
                  ComicLongPressMenuItem(
                    l10n.tr('删除记录', en: 'Delete record'),
                    (comic) => _confirmDelete(comic.id, comic.name),
                  ),
                ],
                onPage: (int page) async {
                  final all = FkViewLog.instance.all;
                  final from = (page - 1) * _pageSize;
                  final to = from + _pageSize;
                  final comics = <ComicSimple>[];
                  for (var index = from;
                      index < to && index < all.length;
                      index++) {
                    final comic = all[index].comic;
                    if (comic.imageCount <= 0) {
                      comic.imageCount = FkComicImageCounts.instance.totalOf(
                        comic.id,
                      );
                    }
                    comics.add(comic);
                  }
                  return InnerComicPage(
                    total: all.length,
                    pageSize: _pageSize,
                    list: comics,
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
