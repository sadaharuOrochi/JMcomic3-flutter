import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/fk_ext/fk_ext.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/floating_search_bar.dart';

import 'components/browser_bottom_sheet.dart';
import 'components/comic_floating_search_bar.dart';
import 'components/comic_pager.dart';
import 'components/fk_cache_permission_button.dart';
import 'components/feedback.dart';
import 'components/right_click_pop.dart';
import 'components/types.dart';

class ComicSearchScreen extends StatefulWidget {
  final String initKeywords;

  const ComicSearchScreen({required this.initKeywords, Key? key})
    : super(key: key);

  @override
  State<StatefulWidget> createState() => _ComicSearchScreenState();
}

class _ComicSearchScreenState extends State<ComicSearchScreen> {
  final _controller = FloatingSearchBarController();
  late var _keywords = widget.initKeywords;
  final ComicPagerController _pagerController = ComicPagerController();

  FkListIdentity get _identity =>
      FkListIdentity.search(_keywords, sortByNew.value);

  Future<void> _refreshSearchHistories() async {
    try {
      await FkSearchHistory.instance.mergeRemote();
    } catch (e) {
      debugPrient('load search histories failed: $e');
    }
    searchHistories = FkSearchHistory.instance.all;
  }

  @override
  void initState() {
    super.initState();
    FkListCache.instance.updateNotice.addListener(_onListUpdateNotice);
  }

  void _onListUpdateNotice() {
    final notice = FkListCache.instance.updateNotice.value;
    if (!mounted || notice == null || notice.identityKey != _identity.key) {
      return;
    }
    defaultToast(
      context,
      notice.syncing
          ? context.l10n.tr('列表有新数据…', en: 'List has new data…')
          : context.l10n.tr(
              '列表有新数据，点顶部刷新图标查看最新第一页',
              en: 'New data available; tap the refresh icon to show the latest first page',
            ),
    );
  }

  Future<void> _refreshList() async {
    await FkListCache.instance.checkUpdatesNow(_identity);
    if (mounted) {
      _pagerController.requestReload();
      FkListCache.instance.clearPendingUpdate(_identity);
    }
  }

  @override
  void dispose() {
    FkListCache.instance.updateNotice.removeListener(_onListUpdateNotice);
    _pagerController.dispose();
    super.dispose();
  }

  Future<void> _blockComic(BuildContext context, ComicBasic comic) async {
    final l10n = context.l10n;
    final label = comic.name.trim().isEmpty ? 'ID ${comic.id}' : comic.name;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('屏蔽', en: 'Block')),
        content: Text(
          l10n.tr(
            '将永久屏蔽《$label》，之后不会在列表、浏览记录和详情缓存中显示。确定屏蔽？',
            en: 'Permanently block "$label"? It will be hidden from lists, history and detail cache.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('确定屏蔽', en: 'Block')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await FkBlockList.instance.block(comic.id);
    _pagerController.removeComic(comic.id);
    if (context.mounted) {
      defaultToast(context, l10n.tr('已屏蔽', en: 'Blocked'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return rightClickPop(child: buildScreen(context), context: context);
  }

  Widget buildScreen(BuildContext context) {
    return ComicFloatingSearchBarScreen(
      controller: _controller,
      onQuery: (value) {
        setState(() {
          _keywords = value;
        });
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_keywords),
          actions: [
            const FkCachePermissionButton(),
            IconButton(
              onPressed: () {
                // Local history is shown immediately; backend merges later.
                searchHistories = FkSearchHistory.instance.all;
                _controller.display(modifyInput: _keywords);
                unawaited(_refreshSearchHistories());
              },
              icon: const Icon(Icons.search),
            ),
            FkListDebugButton(
              identity: _identity,
              currentPage: () => _pagerController.currentPage,
              pager: _pagerController,
              onPressed: () => showFkListCacheDebug(
                context,
                _identity,
                onPickPage: _pagerController.jumpToPage,
              ),
            ),
            FkListRefreshButton(identity: _identity, onRefresh: _refreshList),
            FkTaskManagerButton(
              onPressed: () => showFkTaskManagerDialog(
                context,
                identity: _identity,
                onRefreshList: () => unawaited(_refreshList()),
              ),
            ),
            const BrowserBottomSheetAction(),
          ],
        ),
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1440),
            child: ComicPager(
              key: Key(_keywords),
              controller: _pagerController,
              identity: _identity,
              longPressMenuItems: [
                ComicLongPressMenuItem(
                  context.l10n.tr('屏蔽', en: 'Block'),
                  (comic) => _blockComic(context, comic),
                ),
              ],
              onPage: (int page) => FkListCache.instance.page(_identity, page),
            ),
          ),
        ),
      ),
    );
  }
}
