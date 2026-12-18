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
import 'components/feedback.dart';
import 'components/right_click_pop.dart';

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
          ? context.l10n.tr('列表有更新，正在补齐缓存…', en: 'List updated; filling cache…')
          : context.l10n.tr('列表更新已补齐到原缓存', en: 'List update synced with cache'),
    );
  }

  @override
  void dispose() {
    FkListCache.instance.updateNotice.removeListener(_onListUpdateNotice);
    _pagerController.dispose();
    super.dispose();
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
              onPage: (int page) => FkListCache.instance.page(_identity, page),
            ),
          ),
        ),
      ),
    );
  }
}
