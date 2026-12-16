import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/fk_ext/fk_ext.dart';
import 'package:jmcomic3/screens/components/floating_search_bar.dart';

import 'components/browser_bottom_sheet.dart';
import 'components/comic_floating_search_bar.dart';
import 'components/comic_pager.dart';
import 'components/actions.dart';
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
  SortBy _sortBy = sortByDefault;

  FkListIdentity get _identity =>
      FkListIdentity.search(_keywords, _sortBy.value);

  @override
  void initState() {
    super.initState();
    FkListCache.instance.sortAlert.addListener(_onSortAlert);
  }

  @override
  void dispose() {
    FkListCache.instance.sortAlert.removeListener(_onSortAlert);
    super.dispose();
  }

  void _onSortAlert() {
    if (!mounted) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        listenFkSortAlerts(context, _identity);
      }
    });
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
              onPressed: () async {
                searchHistories = await methods.lastSearchHistories(20);
                _controller.display(modifyInput: _keywords);
              },
              icon: const Icon(Icons.search),
            ),
            IconButton(
              tooltip: '列表缓存状态',
              onPressed: () => showFkListCacheDebug(context, _identity),
              icon: const Icon(Icons.bug_report_outlined),
            ),
            const BrowserBottomSheetAction(),
            buildOrderSwitch(context, _sortBy, (value) {
              setState(() {
                _sortBy = value;
              });
            }),
          ],
        ),
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1440),
            child: ComicPager(
              key: Key("$_keywords:$_sortBy"),
              onPage: (int page) => FkListCache.instance.page(_identity, page),
            ),
          ),
        ),
      ),
    );
  }
}
