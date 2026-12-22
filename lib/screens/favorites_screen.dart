import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/login.dart';
import 'package:jmcomic3/configs/pager_column_number.dart';
import 'package:jmcomic3/fk_ext/images/fk_comic_image_counts.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager_button.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager_dialog.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/comic_pager.dart';

import 'components/right_click_pop.dart';

class FavoritesScreen extends StatefulWidget {
  const FavoritesScreen({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _FavoritesScreenState();
}

class _FavoritesScreenState extends State<FavoritesScreen> {
  int _folderId = 0;
  bool _isLoading = true;

  final Map<int, String> _folderMap = {0: ""};

  _chooseFolder() async {
    _folderMap[0] = context.l10n.all;
    int? f = await chooseMapDialog(
      context,
      values: _folderMap.map((key, value) => MapEntry(value, key)),
      title: context.l10n.chooseFolder,
    );
    if (f != null) {
      setState(() {
        _folderId = f;
      });
    }
  }

  String _sort = "mr";

  Map<String, String> _sortNameMap(BuildContext context) {
    return {
      "mr": context.l10n.sortByFavoriteTime,
      "mp": context.l10n.sortByUpdateTime,
    };
  }

  _chooseSort() async {
    final nameMap = _sortNameMap(context);
    String? f = await chooseMapDialog(
      context,
      values: nameMap.map((key, value) => MapEntry(value, key)),
      title: context.l10n.chooseSort,
    );
    if (f != null) {
      setState(() {
        _sort = f;
      });
      await methods.saveProperty("favorites_sort", f);
    }
  }

  @override
  void initState() {
    for (var value in favData) {
      try {
        _folderMap[value.fid] = value.name;
      } catch (e) {
        debugPrient(e);
        defaultToast(context, "$e");
      }
    }
    _loadSort();
    super.initState();
  }

  Future<void> _loadSort() async {
    try {
      final sort = await methods.loadProperty("favorites_sort");
      if (!mounted) return;
      if (sort.isNotEmpty && _sortNameMap(context).containsKey(sort)) {
        setState(() {
          _sort = sort;
          _isLoading = false;
        });
      } else {
        setState(() {
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      // 使用默认值
      setState(() {
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return rightClickPop(child: buildScreen(context), context: context);
  }

  Widget buildScreen(BuildContext context) {
    _folderMap[0] = context.l10n.all;
    final sortNameMap = _sortNameMap(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.favorites),
        actions: [
          FkTaskManagerButton(
            onPressed: () => showFkTaskManagerDialog(context),
          ),
          IconButton(
            onPressed: () async {
              await chooseFavoritesColumnCount(context);
              if (mounted) setState(() {});
            },
            tooltip: context.l10n.tr(
              '每行 $favoritesColumnNumber 列',
              en: '$favoritesColumnNumber per row',
            ),
            icon: const Icon(Icons.view_column_outlined),
          ),
          IconButton(
            onPressed: _chooseSort,
            tooltip: "${context.l10n.chooseSort}: ${sortNameMap[_sort] ?? ""}",
            icon: const Icon(Icons.sort),
          ),
          IconButton(
            onPressed: _chooseFolder,
            tooltip:
                "${context.l10n.chooseFolder}: ${_folderMap[_folderId] ?? context.l10n.all}",
            icon: const Icon(Icons.folder_copy_outlined),
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1440),
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : ComicPager(
                  key: Key("FAVOUR:$_folderId:$_sort"),
                  showImageCount: true,
                  onPage: (int page) async {
                    final response = await methods.favorites(
                      _folderId,
                      page,
                      _sort,
                    );
                    // Carry the known image count with the list payload so the
                    // grid can render it immediately instead of doing async
                    // per-tile lookups.
                    for (final comic in response.list) {
                      if (comic.imageCount <= 0) {
                        comic.imageCount = FkComicImageCounts.instance.totalOf(
                          comic.id,
                        );
                        if (comic.imageCount <= 0) {
                          unawaited(
                            FkComicImageCounts.instance.hydrateFromDetailCache(
                              comic.id,
                            ),
                          );
                        }
                      }
                    }
                    if (mounted) {
                      setState(() {
                        favData = response.folderList;
                        _folderMap
                          ..clear()
                          ..addAll({
                            0: context.l10n.all,
                            for (final folder in response.folderList)
                              folder.fid: folder.name,
                          });
                      });
                    }
                    // count 会随尾页条数变化，分页器应保留首批条数作为容量。
                    return InnerComicPage(
                      total: response.total,
                      list: response.list,
                    );
                  },
                ),
        ),
      ),
    );
  }
}
