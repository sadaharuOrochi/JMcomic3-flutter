import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/fk_ext/fk_ext.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/comic_pager.dart';
import 'package:jmcomic3/screens/components/content_builder.dart';
import 'package:jmcomic3/screens/components/floating_search_bar.dart';

import '../configs/categories_sort.dart';
import '../configs/login.dart';
import 'components/browser_bottom_sheet.dart';
import 'components/comic_floating_search_bar.dart';
import 'components/content_error.dart';
import 'components/content_loading.dart';
import 'components/feedback.dart';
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
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late Future<CategoriesResponse> _future;
  late Key _key;
  String _slug = "";
  String? _myTag;
  final ComicPagerController _pagerController = ComicPagerController();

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
  }

  @override
  void dispose() {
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
          ? context.l10n.tr('列表有更新，正在补齐缓存…', en: 'List updated; filling cache…')
          : context.l10n.tr('列表更新已补齐到原缓存', en: 'List update synced with cache'),
    );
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
                                child: ComicPager(
                                  key: Key("$_slug|${_myTag ?? ''}"),
                                  controller: _pagerController,
                                  identity: _identity,
                                  onPage: (int page) =>
                                      FkListCache.instance.page(_identity, page),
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

  Widget _buildCategoryFilters(
    BuildContext context,
    List<Categories> categories,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final myTags = FkMyTags.instance.all;
    final labels = <String>[
      for (final tag in myTags) tag,
      for (final category in categories) category.name,
    ];
    final selectedIndex = _myTag != null
        ? myTags.indexOf(_myTag!)
        : myTags.length +
              categories.indexWhere((category) => category.slug == _slug);
    void select(int index) {
      if (index < 0) {
        return;
      }
      if (index < myTags.length) {
        setState(() => _myTag = myTags[index]);
        return;
      }
      final categoryIndex = index - myTags.length;
      if (categoryIndex < 0 || categoryIndex >= categories.length) {
        return;
      }
      setState(() {
        _myTag = null;
        _slug = categories[categoryIndex].slug;
      });
    }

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
        child: Row(
          children: [
            Expanded(
              child: _CompactCategoryTabs(
                labels: labels,
                selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
                onTab: select,
              ),
            ),
            _buildDebugButton(context, dense: true),
          ],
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
                  for (final category in categories)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(category.name),
                        selected: _myTag == null && category.slug == _slug,
                        showCheckmark: false,
                        onSelected: (selected) {
                          if (selected) {
                            setState(() {
                              _myTag = null;
                              _slug = category.slug;
                            });
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 6, end: 16),
            child: _buildDebugButton(context),
          ),
        ],
      ),
    );
  }

  Widget _buildDebugButton(BuildContext context, {bool dense = false}) {
    return FkListDebugButton(
      identity: _identity,
      currentPage: () => _pagerController.currentPage,
      pager: _pagerController,
      dense: dense,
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
