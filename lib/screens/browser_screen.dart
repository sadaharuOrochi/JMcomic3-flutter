import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/basic/navigator.dart';
import 'package:jmcomic3/fk_ext/fk_ext.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/comic_pager.dart';
import 'package:jmcomic3/screens/components/content_builder.dart';
import 'package:jmcomic3/screens/components/floating_search_bar.dart';

import '../configs/categories_sort.dart';
import '../configs/login.dart';
import '../configs/my_tag_insert_index.dart';
import 'components/browser_bottom_sheet.dart';
import 'components/comic_floating_search_bar.dart';
import 'components/content_error.dart';
import 'components/fk_cache_permission_button.dart';
import 'components/content_loading.dart';
import 'components/feedback.dart';
import 'components/types.dart';
import 'week_screen.dart';

class BrowserScreenWrapper extends StatefulWidget {
  final FloatingSearchBarController searchBarController;

  const BrowserScreenWrapper({Key? key, required this.searchBarController})
    : super(key: key);

  @override
  State<StatefulWidget> createState() => _BrowserScreenWrapperState();
}

class _BrowserScreenWrapperState extends State<BrowserScreenWrapper> {
  @override
  void initState() {
    loginEvent.subscribe(_setState);
    super.initState();
  }

  @override
  void dispose() {
    loginEvent.unsubscribe(_setState);
    super.dispose();
  }

  void _setState(_) {
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    switch (loginStatus) {
      case LoginStatus.loginSuccess:
      case LoginStatus.guest:
        return BrowserScreen(searchBarController: widget.searchBarController);
      case LoginStatus.loginField:
        return ContentError(
          error: context.l10n.pleaseLogin,
          stackTrace: StackTrace.current,
          onRefresh: () async {},
        );
      case LoginStatus.logging:
        return ContentLoading(label: context.l10n.loggingIn);
      case LoginStatus.notSet:
        return ContentError(
          error: context.l10n.pleaseLogin,
          stackTrace: StackTrace.current,
          onRefresh: () async {},
        );
    }
  }
}

class BrowserScreen extends StatefulWidget {
  final FloatingSearchBarController searchBarController;

  const BrowserScreen({Key? key, required this.searchBarController})
    : super(key: key);

  @override
  State<StatefulWidget> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen>
    with AutomaticKeepAliveClientMixin, RouteAware {
  @override
  bool get wantKeepAlive => true;

  late Future<CategoriesResponse> _future;
  late Key _key;
  String _slug = "";
  String? _myTag;
  final ComicPagerController _pagerController = ComicPagerController();
  ModalRoute<void>? _route;

  /// Selection callback and bounds of the category tabs, refreshed on every
  /// build of the category bar. Horizontal swipes on the list use them to move
  /// to the previous/next tab in both compact and wide layouts.
  void Function(int)? _selectCategoryIndex;
  int _categoryTabCount = 0;
  int _selectedCategoryIndex = 0;

  Future<CategoriesResponse> _categories() async {
    final rsp = await methods.categories();
    blockStore = rsp.blocks;
    sortCategories(rsp.categories);
    return rsp;
  }

  @override
  void initState() {
    _future = _categories();
    _key = UniqueKey();
    // Default to the first MY_TAG when the user configured any, otherwise the
    // first real category is selected once categories load.
    final tags = FkMyTags.instance.all;
    _myTag = tags.isEmpty ? null : tags.first;
    super.initState();
    categoriesSortEvent.subscribe(_resort);
    FkMyTags.instance.revision.addListener(_onMyTagsChanged);
    FkListCache.instance.updateNotice.addListener(_onListUpdateNotice);
    // The startup init can run before the cache root is readable; retry when
    // this screen is shown so tags recovered later are not lost.
    unawaited(_initMyTags());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _route) {
      routeObserver.unsubscribe(this);
      _route = route;
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void didPopNext() {
    // Returning from search/detail/week makes this list the foreground again.
    FkTaskManager.instance.startListTask(_identity, resumePreload: true);
  }

  Future<void> _initMyTags() async {
    await FkMyTags.instance.init();
    if (mounted) {
      _onMyTagsChanged();
    }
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
  void dispose() {
    routeObserver.unsubscribe(this);
    _pagerController.dispose();
    categoriesSortEvent.unsubscribe(_resort);
    FkMyTags.instance.revision.removeListener(_onMyTagsChanged);
    FkListCache.instance.updateNotice.removeListener(_onListUpdateNotice);
    super.dispose();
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

  /// Manual refresh: ask for a fresh first page, then reload the pager. Data
  /// already cached is membership rows, so nothing is cleared.
  Future<void> _refreshList() async {
    await FkListCache.instance.checkUpdatesNow(_identity);
    if (mounted) {
      _pagerController.requestReload();
      FkListCache.instance.clearPendingUpdate(_identity);
    }
  }

  void _onMyTagsChanged() {
    if (!mounted) {
      return;
    }
    final tags = FkMyTags.instance.all;
    setState(() {
      if (_myTag != null && tags.contains(_myTag)) {
        return;
      }
      _myTag = tags.isEmpty ? null : tags.first;
    });
  }

  /// The fork always sorts by publish time ("newest"); there is no sort UI.
  FkListIdentity get _identity => _myTag != null
      ? FkListIdentity.search(_myTag!, sortByNew.value)
      : FkListIdentity.browse(_slug, sortByNew.value);

  _resort(_) {
    setState(() {
      _future = _categories();
      _key = UniqueKey();
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    final compact = MediaQuery.sizeOf(context).width < 840;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.browse),
        actions: [
          const FkCachePermissionButton(),
          _buildDebugButton(context),
          FkListRefreshButton(identity: _identity, onRefresh: _refreshList),
          FkTaskManagerButton(
            onPressed: () => showFkTaskManagerDialog(
              context,
              identity: _identity,
              onRefreshList: () => unawaited(_refreshList()),
            ),
          ),
          IconButton(
            tooltip: l10n.weekMustSee,
            onPressed: () async {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const WeekScreen()),
              );
            },
            icon: const Icon(Icons.calendar_month_outlined),
          ),
          if (compact)
            IconButton(
              tooltip: l10n.tr('搜索', en: 'Search'),
              onPressed: _openSearch,
              icon: const Icon(Icons.search),
            ),
          const BrowserBottomSheetAction(),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                    child: _buildSearchEntry(context),
                  ),
                Expanded(
                  child: ContentBuilder(
                    key: _key,
                    future: _future,
                    onRefresh: () async {
                      setState(() {
                        _future = _categories();
                        _key = UniqueKey();
                      });
                    },
                    successBuilder:
                        (
                          BuildContext context,
                          AsyncSnapshot<CategoriesResponse> snapshot,
                        ) {
                          final categories = snapshot.requireData.categories;
                          if (categories.isEmpty &&
                              FkMyTags.instance.all.isEmpty) {
                            _slug = "";
                            return Center(
                              child: Text(
                                l10n.tr(
                                  "暂无可用分类",
                                  en: "No categories available",
                                ),
                              ),
                            );
                          }
                          if (categories.isNotEmpty) {
                            final slugExists = categories.any(
                              (element) => element.slug == _slug,
                            );
                            if (_slug.isEmpty || !slugExists) {
                              _slug = categories.first.slug;
                            }
                          }
                          return Column(
                            children: [
                              _buildCategoryFilters(context, categories),
                              Expanded(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onHorizontalDragEnd: _onListSwipe,
                                  child: ComicPager(
                                    key: Key("$_slug|${_myTag ?? ''}"),
                                    controller: _pagerController,
                                    identity: _identity,
                                    longPressMenuItems: [
                                      ComicLongPressMenuItem(
                                        context.l10n.tr('屏蔽', en: 'Block'),
                                        (comic) => _blockComic(context, comic),
                                      ),
                                    ],
                                    onPage: (int page) => FkListCache.instance
                                        .page(_identity, page),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Horizontal swipe on the list: move to the previous/next category tab.
  void _onListSwipe(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < 180) {
      return;
    }
    final select = _selectCategoryIndex;
    if (select == null || _categoryTabCount <= 1) {
      return;
    }
    final next = (_selectedCategoryIndex + (velocity < 0 ? 1 : -1))
        .clamp(0, _categoryTabCount - 1);
    if (next == _selectedCategoryIndex) {
      return;
    }
    select(next);
  }

  Future<void> _openSearch() async {
    // Local history is shown immediately; the backend copy merges later.
    searchHistories = FkSearchHistory.instance.all;
    widget.searchBarController.display(modifyInput: '');
    unawaited(_refreshSearchHistories());
  }

  Future<void> _refreshSearchHistories() async {
    try {
      await FkSearchHistory.instance.mergeRemote();
    } catch (e) {
      debugPrient('load search histories failed: $e');
    }
    if (!mounted) return;
    searchHistories = FkSearchHistory.instance.all;
  }

  Widget _buildSearchEntry(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fill = theme.brightness == Brightness.dark
        ? scheme.surfaceContainerLow
        : scheme.surfaceContainerLowest;
    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .85)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _openSearch,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Icon(
                Icons.search_rounded,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.l10n.tr(
                    '搜索漫画、作者或关键词',
                    en: 'Search comics, authors or keywords',
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _categoryChip(Categories category, {required bool selected}) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: ChoiceChip(
        label: Text(category.name),
        selected: selected,
        showCheckmark: false,
        onSelected: (value) {
          if (value) {
            setState(() {
              _myTag = null;
              _slug = category.slug;
            });
          }
        },
      ),
    );
  }

  Widget _buildCategoryFilters(
    BuildContext context,
    List<Categories> categories,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final myTags = FkMyTags.instance.all;
    // Insert the MY_TAG block after `insertAt` system categories: 0 puts it
    // before the first category, 1 before the second, and so on.
    final insertAt = currentMyTagInsertIndex().clamp(0, categories.length);
    final myStart = insertAt;
    final labels = <String>[
      for (var i = 0; i < categories.length; i++)
        if (i < insertAt) categories[i].name,
      for (final tag in myTags) tag,
      for (var i = 0; i < categories.length; i++)
        if (i >= insertAt) categories[i].name,
    ];
    final selectedIndex = _myTag != null
        ? myStart + myTags.indexOf(_myTag!)
        : () {
            final categoryIndex = categories.indexWhere(
              (category) => category.slug == _slug,
            );
            if (categoryIndex < 0) {
              return -1;
            }
            return categoryIndex < insertAt
                ? categoryIndex
                : myStart + myTags.length + (categoryIndex - insertAt);
          }();
    void select(int index) {
      if (index < 0) {
        return;
      }
      if (index >= myStart && index < myStart + myTags.length) {
        setState(() => _myTag = myTags[index - myStart]);
        return;
      }
      final categoryIndex = index < myStart ? index : index - myTags.length;
      if (categoryIndex < 0 || categoryIndex >= categories.length) {
        return;
      }
      setState(() {
        _myTag = null;
        _slug = categories[categoryIndex].slug;
      });
    }

    // Keep the list-swipe target in sync with what is actually displayed.
    _selectCategoryIndex = select;
    _categoryTabCount = labels.length;
    _selectedCategoryIndex = selectedIndex < 0 ? 0 : selectedIndex;

    if (MediaQuery.sizeOf(context).width < 840) {
      // Compact phone bar: horizontal tabs, MY_TAG entries first.
      return Container(
        height: 48,
        decoration: BoxDecoration(
          color: Theme.of(context).appBarTheme.backgroundColor,
          border: Border(
            bottom: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: .55),
              width: .6,
            ),
          ),
        ),
        child: _CompactCategoryTabs(
          labels: labels,
          selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
          onTab: select,
        ),
      );
    }
    // Expanded desktop bar: MY_TAG chips first, then the real categories.
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  for (var i = 0; i < categories.length; i++)
                    if (i < insertAt)
                      _categoryChip(
                        categories[i],
                        selected: _myTag == null && categories[i].slug == _slug,
                      ),
                  for (final tag in myTags)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        avatar: const Icon(Icons.sell_outlined, size: 16),
                        label: Text(tag),
                        selected: _myTag == tag,
                        showCheckmark: false,
                        onSelected: (selected) {
                          if (selected) {
                            setState(() => _myTag = tag);
                          }
                        },
                      ),
                    ),
                  for (var i = 0; i < categories.length; i++)
                    if (i >= insertAt)
                      _categoryChip(
                        categories[i],
                        selected: _myTag == null && categories[i].slug == _slug,
                      ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDebugButton(BuildContext context) {
    return FkListDebugButton(
      identity: _identity,
      currentPage: () => _pagerController.currentPage,
      pager: _pagerController,
      onPressed: () => showFkListCacheDebug(
        context,
        _identity,
        onPickPage: _pagerController.jumpToPage,
      ),
    );
  }
}

class _CompactCategoryTabs extends StatefulWidget {
  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onTab;

  const _CompactCategoryTabs({
    required this.labels,
    required this.selectedIndex,
    required this.onTab,
  });

  @override
  State<_CompactCategoryTabs> createState() => _CompactCategoryTabsState();
}

class _CompactCategoryTabsState extends State<_CompactCategoryTabs>
    with TickerProviderStateMixin {
  late TabController _controller;

  TabController _createController() => TabController(
    length: widget.labels.isEmpty ? 1 : widget.labels.length,
    initialIndex: widget.selectedIndex.clamp(
      0,
      widget.labels.isEmpty ? 0 : widget.labels.length - 1,
    ),
    vsync: this,
  );

  @override
  void initState() {
    super.initState();
    _controller = _createController();
  }

  @override
  void didUpdateWidget(covariant _CompactCategoryTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.labels.length != widget.labels.length) {
      _controller.dispose();
      _controller = _createController();
    } else if (_controller.index != widget.selectedIndex) {
      _controller.index = widget.selectedIndex.clamp(
        0,
        widget.labels.isEmpty ? 0 : widget.labels.length - 1,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return TabBar(
      controller: _controller,
      onTap: widget.onTab,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      dividerColor: Colors.transparent,
      indicatorSize: TabBarIndicatorSize.tab,
      padding: const EdgeInsets.only(left: 6, right: 6, top: 6),
      labelPadding: const EdgeInsets.symmetric(horizontal: 12),
      indicator: _GroundedTabIndicator(
        fillColor: scheme.primary.withValues(alpha: dark ? .16 : .10),
        accentColor: scheme.primary,
      ),
      tabs: widget.labels.map((label) => Tab(height: 40, text: label)).toList(),
    );
  }
}

/// Rounded top, flat bottom sitting flush on the divider, paired with a bold
/// bottom accent bar so the active category tab feels grounded and crisp.
class _GroundedTabIndicator extends Decoration {
  const _GroundedTabIndicator({
    required this.fillColor,
    required this.accentColor,
  });

  final Color fillColor;
  final Color accentColor;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _GroundedTabIndicatorPainter(this);
}

class _GroundedTabIndicatorPainter extends BoxPainter {
  _GroundedTabIndicatorPainter(this.decoration);

  final _GroundedTabIndicator decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;
    final rect = offset & size;
    final rrect = RRect.fromRectAndCorners(
      rect,
      topLeft: const Radius.circular(8),
      topRight: const Radius.circular(8),
    );
    canvas.drawRRect(rrect, Paint()..color = decoration.fillColor);
    const barHeight = 2.5;
    canvas.drawRect(
      Rect.fromLTWH(rect.left, rect.bottom - barHeight, rect.width, barHeight),
      Paint()..color = decoration.accentColor,
    );
  }
}
