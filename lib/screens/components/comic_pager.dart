import 'dart:async';

import 'package:event/event.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/pager_controller_mode.dart';
import 'package:jmcomic3/configs/pager_status_expanded.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_monitor.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_cache.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_identity.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/comic_info_screen.dart';
import 'package:jmcomic3/screens/components/content_builder.dart';
import 'package:jmcomic3/screens/components/types.dart';

import '../../configs/is_pro.dart';
import 'comic_list.dart';
import 'pager_pagination.dart';

const _noProMax = 10;
const _pagerPageCacheLimit = 6;
const _streamAutoSkipLimit = 2;
final RegExp _digitsOnlyRegExp = RegExp(r'\d+');
const _badStatePrefix = 'Bad state:';

String _extractErrorMessage(Object error) {
  var message = error.toString().trim();
  if (message.startsWith(_badStatePrefix)) {
    message = message.substring(_badStatePrefix.length).trim();
  }
  return message;
}

bool _isProRequiredMessage(String message) {
  if (message.isEmpty) {
    return false;
  }
  final lower = message.toLowerCase();
  return message.contains('发电') ||
      message.contains('發電') ||
      lower.contains('发电') ||
      lower.contains('pro is required') ||
      lower.contains('activate pro') ||
      lower.contains('need pro') ||
      lower.contains('vip');
}

/// External steering surface for [ComicPager].
///
/// The cache debug dialog's control tab uses it to jump the list to one page:
/// the page is fetched if it is not in the list yet, then the viewport scrolls
/// to that page's header and the pager bar follows.
class ComicPagerController extends ChangeNotifier {
  int? _requestedPage;
  int? _removedComicId;
  bool _reloadRequested = false;
  int _currentPage = 1;

  /// Last page requested through [jumpToPage] that has not been handled yet.
  int? get requestedPage => _requestedPage;

  /// Takes the pending jump request so later repaints do not replay it.
  ///
  /// [reportPage] notifies on every visible page change, and the pager's
  /// listener uses this to tell a fresh jump request from a plain repaint.
  int? consumeRequestedPage() {
    final page = _requestedPage;
    _requestedPage = null;
    return page;
  }

  /// Page the list is currently showing, reported by the pager.
  int get currentPage => _currentPage;

  /// Called by the pager whenever the visible page changes.
  void reportPage(int page) {
    if (page <= 0 || page == _currentPage) {
      return;
    }
    _currentPage = page;
    notifyListeners();
  }

  /// Loads [page] if needed and jumps the list to it.
  void jumpToPage(int page) {
    _requestedPage = page;
    notifyListeners();
  }

  /// Drops the pager's in-memory data and reloads from page 1 (debug refresh).
  void requestReload() {
    _reloadRequested = true;
    notifyListeners();
  }

  /// Removes a blocked comic from the currently rendered list immediately.
  void removeComic(int comicId) {
    _removedComicId = comicId;
    notifyListeners();
  }

  /// Takes the pending removal so later repaints do not replay it.
  int? consumeRemovedComic() {
    final id = _removedComicId;
    _removedComicId = null;
    return id;
  }

  /// Takes the pending reload request so later repaints do not replay it.
  bool consumeReloadRequest() {
    if (!_reloadRequested) {
      return false;
    }
    _reloadRequested = false;
    return true;
  }
}

class ComicPager extends StatefulWidget {
  final Future<InnerComicPage> Function(int page) onPage;
  final List<ComicLongPressMenuItem>? longPressMenuItems;
  final List<Widget>? appendList;
  final ComicPagerController? controller;
  final FkListIdentity? identity;

  /// Favorites list: show the album image count instead of the bookmark.
  final bool showImageCount;

  const ComicPager({
    required this.onPage,
    this.longPressMenuItems,
    this.appendList,
    this.controller,
    this.identity,
    this.showImageCount = false,
    Key? key,
  }) : super(key: key);

  @override
  State<StatefulWidget> createState() => _ComicPagerState();
}

class _ComicPagerState extends State<ComicPager> {
  late PagerControllerMode _mode = currentPagerControllerMode;

  @override
  void initState() {
    super.initState();
    currentPagerControllerModeEvent.subscribe(_onPagerModeChanged);
  }

  @override
  void dispose() {
    currentPagerControllerModeEvent.unsubscribe(_onPagerModeChanged);
    super.dispose();
  }

  void _onPagerModeChanged(_) {
    final latestMode = currentPagerControllerMode;
    if (!mounted || latestMode == _mode) {
      return;
    }
    setState(() {
      _mode = latestMode;
    });
  }

  @override
  Widget build(BuildContext context) {
    switch (_mode) {
      case PagerControllerMode.stream:
        return _StreamPager(
          onPage: widget.onPage,
          longPressMenuItems: widget.longPressMenuItems,
          appendList: widget.appendList,
          controller: widget.controller,
          identity: widget.identity,
          showImageCount: widget.showImageCount,
        );
      case PagerControllerMode.pager:
        return _PagerPager(
          identity: widget.identity,
          onPage: widget.onPage,
          longPressMenuItems: widget.longPressMenuItems,
          appendList: widget.appendList,
          controller: widget.controller,
          showImageCount: widget.showImageCount,
        );
    }
  }
}

class _StreamPager extends StatefulWidget {
  final Future<InnerComicPage> Function(int page) onPage;
  final List<ComicLongPressMenuItem>? longPressMenuItems;
  final List<Widget>? appendList;
  final ComicPagerController? controller;
  final FkListIdentity? identity;
  final bool showImageCount;

  const _StreamPager({
    Key? key,
    required this.onPage,
    this.longPressMenuItems,
    this.appendList,
    this.controller,
    this.identity,
    this.showImageCount = false,
  }) : super(key: key);

  @override
  State<StatefulWidget> createState() => _StreamPagerState();
}

class _StreamPagerState extends State<_StreamPager> {
  int _maxPage = 1;
  int _nextPage = 1;
  int _total = 0;
  int _pageSize = 0;
  int _currentPage = 1;
  int _visiblePage = 1;
  bool _reachedEnd = false;
  int _consecutiveNoNewPages = 0;
  bool _viewportCheckQueued = false;
  bool _statusExpanded = currentPagerStatusExpanded();
  Timer? _statusTimer;
  Timer? _cacheRootReloadTimer;

  bool get _noPro => !hasProAccess && _nextPage > _noProMax;
  bool get _needsManualNext => _consecutiveNoNewPages > _streamAutoSkipLimit;

  bool _joining = false;
  bool _jumping = false;
  bool _joinSuccess = true;
  bool _joinBlockedByPro = false;
  String _joinErrorMessage = '';
  Timer? _autoRetryTimer;
  int? _taskToken;

  /// One block per fetched page, rendered with a page header before its covers.
  final List<ComicListSection> _sections = [];

  /// Anchor per page, used to scroll to a page header.
  final Map<int, GlobalKey> _sectionKeys = {};

  /// Jump requested while a load was in flight; resumed once it settles.
  int? _pendingJumpPage;

  /// Scroll offsets reported by [ComicList] (grid mode).
  Map<int, double> _sectionOffsets = const {};

  GlobalKey _keyForPage(int page) =>
      _sectionKeys.putIfAbsent(page, () => GlobalKey());

  Future<void> _join({int? requestedPage}) async {
    final page = requestedPage ?? _nextPageToLoad();
    if (_joining) {
      return;
    }
    if (requestedPage == null &&
        (page > _maxPage ||
            _noPro ||
            _joinBlockedByPro ||
            _needsManualNext ||
            _reachedEnd)) {
      return;
    }
    try {
      if (!mounted) {
        return;
      }
      setState(() {
        _joining = true;
        _currentPage = page;
      });
      final response = await widget.onPage(page);
      if (!mounted) {
        return;
      }
      if (page == 1) {
        if (_redirectAid(response.redirectAid, context)) {
          setState(() {
            _reachedEnd = true;
            _joining = false;
          });
          return;
        }
      }
      if (response.pageSize != null && response.pageSize! > 0) {
        _pageSize = response.pageSize!;
      } else if (_pageSize == 0) {
        _pageSize = response.effectivePageSize;
      }
      _total = response.total;
      _maxPage = calcMaxPageFromTotal(_total, _pageSize);
      final seen = _data.map((comic) => comic.id).toSet();
      final incoming = response.list
          .where((comic) => seen.add(comic.id))
          .toList();
      // Empty or already-seen pages still count as fetched pages. Allow two
      // automatic skips, then pause until the user requests the next batch.
      _consecutiveNoNewPages = incoming.isEmpty
          ? _consecutiveNoNewPages + 1
          : 0;
      if (page >= _nextPage) {
        _nextPage = page + 1;
      }
      _sections.add(
        ComicListSection(
          page: page,
          tag: response.sourceTag,
          items: incoming,
          anchorKey: _keyForPage(page),
        ),
      );
      // Keep blocks in page order: loading page 3 from a jump that already
      // appended page 5 must not leave 3 after 5 or hide it at the bottom.
      _sections.sort((a, b) => a.page.compareTo(b.page));
      _data
        ..clear()
        ..addAll([
          for (final section in _sections)
            ...section.items.whereType<ComicSimple>(),
        ]);
      if (!mounted) {
        return;
      }
      setState(() {
        _joinSuccess = true;
        _joinBlockedByPro = false;
        _joinErrorMessage = '';
        _joining = false;
      });
      _stopAutoRetry();
      _scheduleViewportCheck();
      _flushPendingJump();
    } catch (e, st) {
      final message = _extractErrorMessage(e);
      final blockedByPro = _isProRequiredMessage(message);
      debugPrient(blockedByPro ? message : "$e\n$st");
      if (!mounted) {
        return;
      }
      setState(() {
        _joinSuccess = false;
        _joinBlockedByPro = blockedByPro;
        _joinErrorMessage = message;
        _joining = false;
      });
      if (blockedByPro) {
        defaultToast(
          context,
          context.l10n.tr(
            'Please activate Pro first',
            en: 'Please activate Pro first',
          ),
        );
      } else {
        _startAutoRetry();
      }
      _flushPendingJump();
    }
  }

  /// Retries the first page once per second while the list cannot load, and
  /// re-checks the cache directory permission on every tick. No tap is needed:
  /// access restored or a transient network error recovers automatically.
  void _startAutoRetry() {
    if (_autoRetryTimer != null) {
      return;
    }
    _autoRetryTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        return;
      }
      unawaited(FkCacheRootMonitor.instance.check());
      if (!_joining && !_joinSuccess && !_joinBlockedByPro) {
        unawaited(_join(requestedPage: 1));
      }
    });
  }

  void _stopAutoRetry() {
    _autoRetryTimer?.cancel();
    _autoRetryTimer = null;
  }

  /// Runs a jump that was clicked while [join] was still loading.
  void _flushPendingJump() {
    final page = _pendingJumpPage;
    if (page == null || _joining) {
      return;
    }
    _pendingJumpPage = null;
    _jumpToPage(page);
  }

  final List<ComicSimple> _data = [];
  late ScrollController _controller;
  final TextEditingController _textEditController = TextEditingController();

  _jumpPage() {
    if (_total == 0 || _joining) {
      return;
    }
    if (!hasProAccess) {
      defaultToast(
        context,
        context.l10n.tr("发电才能跳页哦~", en: "Pro is required to jump pages"),
      );
      return;
    }
    _textEditController.clear();
    _showPageJumpDialog(
      context: context,
      controller: _textEditController,
      maxPage: _maxPage,
      maxDigits: 7,
      onJump: (num) {
        if (_joining) return;
        _data.clear();
        _sections.clear();
        _sectionKeys.clear();
        _sectionOffsets = const {};
        _nextPage = num;
        _reachedEnd = false;
        _consecutiveNoNewPages = 0;
        _join();
        if (_controller.hasClients) _controller.jumpTo(0);
      },
    );
  }

  @override
  void initState() {
    super.initState();
    proEvent.subscribe(_onProChanged);
    widget.controller?.addListener(_onControlPage);
    FkCacheRootMonitor.instance.revision.addListener(_onCacheRootChanged);
    _activateListTask();
    _controller = ScrollController();
    _controller.addListener(_onScroll);
    _join();
    _syncStatusTimer();
  }

  /// The cache root became writable or changed directory: retry a failed or
  /// empty list instead of leaving the old "Error, tap to retry" card.
  void _onCacheRootChanged() {
    if (!mounted || widget.identity == null) {
      return;
    }
    // reconfigure() can bump several times while stores reload; coalesce them
    // into one fresh page-1 request.
    _cacheRootReloadTimer?.cancel();
    _cacheRootReloadTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || FkCacheRootMonitor.instance.writable != true) {
        return;
      }
      _reloadFromStart();
    });
  }

  void _activateListTask() {
    final identity = widget.identity;
    if (identity != null) {
      _taskToken = FkTaskManager.instance.startListTask(identity);
    }
  }

  @override
  void didUpdateWidget(covariant _StreamPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity?.key != widget.identity?.key) {
      final previous = oldWidget.identity;
      if (previous != null) {
        FkTaskManager.instance.stopListTask(previous, ownerToken: _taskToken);
      }
      _activateListTask();
    }
  }

  void _syncStatusTimer() {
    _statusTimer?.cancel();
    if (!_statusExpanded) return;
    _statusTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _toggleStatusExpanded() {
    final expanded = !_statusExpanded;
    setState(() => _statusExpanded = expanded);
    unawaited(setPagerStatusExpanded(expanded));
    _syncStatusTimer();
  }

  @override
  void dispose() {
    final identity = widget.identity;
    if (identity != null) {
      FkTaskManager.instance.stopListTask(identity, ownerToken: _taskToken);
      FkTaskManager.instance.noteListScreenClosed(
        identity,
        ownerToken: _taskToken,
      );
    }
    FkCacheRootMonitor.instance.revision.removeListener(_onCacheRootChanged);
    widget.controller?.removeListener(_onControlPage);
    proEvent.unsubscribe(_onProChanged);
    _textEditController.dispose();
    _controller.removeListener(_onScroll);
    _controller.dispose();
    _statusTimer?.cancel();
    _autoRetryTimer?.cancel();
    _cacheRootReloadTimer?.cancel();
    super.dispose();
  }

  /// Jumps the list to the block of the page picked in the cache control tab.
  void _onControlPage() {
    if (!mounted) {
      return;
    }
    final removed = widget.controller?.consumeRemovedComic();
    if (removed != null) {
      setState(() {
        _data.removeWhere((comic) => comic.id == removed);
        for (final section in _sections) {
          section.items.removeWhere((comic) => comic.id == removed);
        }
      });
      return;
    }
    if (widget.controller?.consumeReloadRequest() == true) {
      _reloadFromStart();
      return;
    }
    // Consume so a plain page-change repaint does not replay the last jump.
    final page = widget.controller?.consumeRequestedPage();
    if (page == null) {
      return;
    }
    _jumpToPage(page);
  }

  /// Drops every loaded block and fetches page 1 again (debug refresh).
  void _reloadFromStart() {
    setState(() {
      _data.clear();
      _sections.clear();
      _sectionKeys.clear();
      _sectionOffsets = const {};
      _maxPage = 1;
      _nextPage = 1;
      _total = 0;
      _pageSize = 0;
      _currentPage = 1;
      _visiblePage = 1;
      _reachedEnd = false;
      _consecutiveNoNewPages = 0;
      _joining = false;
    });
    if (_controller.hasClients) {
      _controller.jumpTo(0);
    }
    widget.controller?.reportPage(1);
    _join();
  }

  Future<void> _jumpToPage(int page) async {
    if (_joining) {
      // The pager is waiting for a page; resume the jump when that settles.
      _pendingJumpPage = page;
      return;
    }
    _jumping = true;
    try {
      if (!_sections.any((section) => section.page == page)) {
        // Not in the list yet: fetch it, which appends its block at the bottom.
        await _join(requestedPage: page);
      }
      if (!mounted) {
        return;
      }
      if (!_sections.any((section) => section.page == page)) {
        // A previous wait may have ended just before this page arrived.
        await _join(requestedPage: page);
      }
      if (!mounted || !_sections.any((section) => section.page == page)) {
        return;
      }
      setState(() {
        _currentPage = page;
        _visiblePage = page;
        _nextPage = page + 1;
        _reachedEnd = false;
        _consecutiveNoNewPages = 0;
      });
      widget.controller?.reportPage(page);
      // Give the new block one frame to lay out before measuring its offset.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_controller.hasClients) {
        return;
      }
      var target = _sectionOffsets[page];
      if (target == null) {
        // ComicList may report offsets one frame later after a sorted insert.
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !_controller.hasClients) {
          return;
        }
        target = _sectionOffsets[page];
      }
      if (target != null) {
        final max = _controller.position.maxScrollExtent;
        final offset = target < 0 ? 0.0 : (target > max ? max : target);
        await _controller.animateTo(
          offset,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
        return;
      }
      // Fallback (info view mode): ask the framework to reveal the header.
      final anchor = _sectionKeys[page]?.currentContext;
      if (anchor != null) {
        try {
          await Scrollable.ensureVisible(
            anchor,
            alignment: 0.0,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOut,
          );
        } catch (e) {
          debugPrient('ComicPager jump to page $page failed: $e');
        }
      }
    } finally {
      _jumping = false;
      _flushPendingJump();
    }
  }

  void _onScroll() {
    if (!_controller.hasClients) {
      return;
    }
    _reportVisiblePage();
    if (_joining ||
        _jumping ||
        !_joinSuccess ||
        _reachedEnd ||
        _needsManualNext ||
        _noPro ||
        _joinBlockedByPro) {
      return;
    }
    final gapPage = _visiblePage + 1;
    final hasGap =
        gapPage > 0 &&
        gapPage <= _maxPage &&
        !_sections.any((section) => section.page == gapPage);
    if (hasGap || _controller.position.extentAfter < 300) {
      _join();
    }
  }

  void _scheduleViewportCheck() {
    if (_viewportCheckQueued) return;
    _viewportCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportCheckQueued = false;
      if (mounted) _onScroll();
    });
  }

  /// Publishes the page the viewport is on, derived from the section offsets
  /// reported by [ComicList]. Falls back to the last loaded page in the info
  /// view, which does not report offsets.
  void _reportVisiblePage() {
    var page = _currentPage;
    if (_sectionOffsets.isNotEmpty) {
      final offset = _controller.hasClients ? _controller.offset : 0.0;
      var bestTop = double.negativeInfinity;
      for (final entry in _sectionOffsets.entries) {
        final top = entry.value;
        if (top <= offset + 8 && top >= bestTop) {
          bestTop = top;
          page = entry.key;
        }
      }
    }
    _visiblePage = page;
    widget.controller?.reportPage(page);
  }

  /// Next page to fetch when the user scrolls down.
  ///
  /// Prefer the page immediately after the visible block, so a gap created by
  /// jumping ahead (1,2,5) is filled with 3,4 instead of appending 6.
  int _nextPageToLoad() {
    final base = _visiblePage > 0 ? _visiblePage : _currentPage;
    for (var candidate = base + 1; candidate <= _maxPage; candidate++) {
      if (!_sections.any((section) => section.page == candidate)) {
        return candidate;
      }
    }
    return _nextPage;
  }

  Widget _gridStatusCard({VoidCallback? onTap, required Widget child}) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Center(
          child: Padding(padding: const EdgeInsets.all(10), child: child),
        ),
      ),
    );
  }

  Widget? _buildLoadingCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_joinBlockedByPro) {
      final message = _joinErrorMessage.isEmpty
          ? context.l10n.tr(
              'Please activate Pro first',
              en: 'Please activate Pro first',
            )
          : _joinErrorMessage;
      return _gridStatusCard(
        onTap: () {
          setState(() {
            _joinBlockedByPro = false;
            _joinSuccess = true;
          });
          _join();
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.power_off_outlined,
              size: 22,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              context.l10n.tr('Tap to retry', en: 'Tap to retry'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.primary,
              ),
            ),
          ],
        ),
      );
    }
    if (_noPro) {
      return _gridStatusCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.power_off_outlined,
              size: 22,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 6),
            Text(
              context.l10n.tr(
                '$_noProMax页以上需要发电鸭',
                en: 'Pro is required beyond page $_noProMax',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      );
    }
    if (_needsManualNext && _nextPage <= _maxPage) {
      return _gridStatusCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.l10n.tr(
                '连续多页暂无新增漫画',
                en: 'No new comics on several pages.',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () {
                setState(() => _consecutiveNoNewPages = 0);
                _join();
              },
              child: Text(context.l10n.tr('手动下一页', en: 'Next page')),
            ),
          ],
        ),
      );
    }
    if (_joining) {
      return _gridStatusCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.l10n.tr('正在加载', en: 'Loading'),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      );
    }
    if (!_joinSuccess) {
      return _gridStatusCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sync_problem_rounded, size: 22, color: scheme.error),
            const SizedBox(height: 6),
            Text(
              context.l10n.tr('加载失败，正在自动重试…', en: 'Load failed, retrying…'),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
              ),
            ),
            if (_joinErrorMessage.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                _joinErrorMessage,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall,
              ),
            ],
          ],
        ),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    _scheduleViewportCheck();
    final loadingCard = _buildLoadingCard();
    return Column(
      children: [
        _buildPagerBar(),
        Expanded(
          child: ComicList(
            controller: _controller,
            data: _data,
            sections: _sections,
            onSectionOffsets: (offsets) => _sectionOffsets = offsets,
            appendList: loadingCard != null
                ? [loadingCard, ...(widget.appendList ?? [])]
                : widget.appendList,
            longPressMenuItems: widget.longPressMenuItems,
            showImageCount: widget.showImageCount,
          ),
        ),
      ],
    );
  }

  Widget _buildPagerBar() {
    final theme = Theme.of(context);
    final counterStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w300,
      color: theme.colorScheme.onSurfaceVariant,
    );
    final statusStyle = theme.textTheme.labelSmall?.copyWith(
      fontSize: 11,
      color: theme.colorScheme.onSurfaceVariant,
    );
    final height = 14 + MediaQuery.textScalerOf(context).scale(12) * 1.35;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            width: .5,
            style: BorderStyle.solid,
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
      ),
      child: Column(
        children: [
          SizedBox(
            height: height,
            child: Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: _jumpPage,
                    behavior: HitTestBehavior.opaque,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            context.l10n.tr(
                              "已加载 $_currentPage / $_maxPage 页",
                              en: "Loaded $_currentPage / $_maxPage pages",
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: counterStyle,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            context.l10n.tr(
                              "已加载 ${_data.length} / $_total 项",
                              en: "Loaded ${_data.length} / $_total items",
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: counterStyle,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  tooltip: _statusExpanded
                      ? context.l10n.tr('收起状态', en: 'Collapse status')
                      : context.l10n.tr('展开状态', en: 'Expand status'),
                  visualDensity: VisualDensity.compact,
                  onPressed: _toggleStatusExpanded,
                  icon: Icon(
                    _statusExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                ),
              ],
            ),
          ),
          if (_statusExpanded)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _updateStatusText(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: statusStyle,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _preloadStatusText(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: statusStyle,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _fmtElapsed(Duration duration) {
    final seconds = duration.inMilliseconds / 1000.0;
    return '${seconds.toStringAsFixed(seconds < 10 ? 1 : 0)}s';
  }

  String _updateStatusText() {
    final identity = widget.identity;
    if (identity == null) {
      return context.l10n.tr('更新检查：未接入列表缓存', en: 'Update check: not connected');
    }
    final state = FkListCache.instance.updateStateOf(identity);
    final elapsed = _fmtElapsed(state.elapsed);
    switch (state.phase) {
      case FkUpdateCheckPhase.idle:
        return context.l10n.tr('更新检查：未开始', en: 'Update check: idle');
      case FkUpdateCheckPhase.requesting:
        return context.l10n.tr(
          '更新检查：请求首页数据中 · $elapsed',
          en: 'Update check: requesting page 1 · $elapsed',
        );
      case FkUpdateCheckPhase.updating:
        return context.l10n.tr(
          '更新检查：发现更新，补齐中 · 第 ${state.pagesFetched} 页 · $elapsed',
          en: 'Update check: filling page ${state.pagesFetched} · $elapsed',
        );
      case FkUpdateCheckPhase.noUpdate:
        return context.l10n.tr(
          '更新检查：已完成，未发现更新 · $elapsed',
          en: 'Update check: done, no updates · $elapsed',
        );
      case FkUpdateCheckPhase.synced:
        return context.l10n.tr(
          '更新检查：发现更新，已与缓存重叠 · ${state.pagesFetched} 页 · $elapsed',
          en: 'Update check: updated and overlapped cache · ${state.pagesFetched} pages · $elapsed',
        );
      case FkUpdateCheckPhase.failed:
        return context.l10n.tr(
          '更新检查：失败 · ${state.error}',
          en: 'Update check: failed · ${state.error}',
        );
    }
  }

  String _preloadStatusText() {
    final identity = widget.identity;
    if (identity == null) {
      return context.l10n.tr('预加载：未接入列表缓存', en: 'Preload: not connected');
    }
    final slot = FkListCache.instance.store.peek(identity);
    final preload = slot?.preload;
    if (preload == null) {
      return context.l10n.tr('预加载：未开始', en: 'Preload: idle');
    }
    final remaining = (preload.targetPage - preload.currentPage).clamp(0, 9999);
    final started = preload.requestStartedAt;
    if (preload.running) {
      if (started != null) {
        return context.l10n.tr(
          '预加载：请求第 ${preload.requestingPage} 页中 · '
          '${_fmtElapsed(DateTime.now().difference(started))} · '
          '已获取 ${preload.succeeded} 页 失败 ${preload.failed} 页 · 剩余 $remaining 页',
          en:
              'Preload: requesting page ${preload.requestingPage} · '
              '${_fmtElapsed(DateTime.now().difference(started))} · '
              '${preload.succeeded} ok / ${preload.failed} failed · $remaining left',
        );
      }
      if (preload.nextRequestAt != null) {
        return context.l10n.tr(
          '预加载：休眠中，${preload.nextRequestLabel}请求下一页 · '
          '已获取 ${preload.succeeded} 页 失败 ${preload.failed} 页 · 剩余 $remaining 页',
          en:
              'Preload: sleeping, next in ${preload.nextRequestLabel} · '
              '${preload.succeeded} ok / ${preload.failed} failed · $remaining left',
        );
      }
      return context.l10n.tr(
        '预加载：准备中 · 已获取 ${preload.succeeded} 页 失败 ${preload.failed} 页 · 剩余 $remaining 页',
        en: 'Preload: preparing · ${preload.succeeded} ok / ${preload.failed} failed · $remaining left',
      );
    }
    final reason = preload.stopReason.isEmpty ? '空闲' : preload.stopReason;
    return context.l10n.tr(
      '预加载：$reason · 成功 ${preload.succeeded} 页 失败 ${preload.failed} 页',
      en: 'Preload: $reason · ${preload.succeeded} ok / ${preload.failed} failed',
    );
  }

  void _onProChanged(EventArgs? args) {
    if (!mounted || _nextPage <= _noProMax) {
      return;
    }
    setState(() {});
  }
}

class _PagerPager extends StatefulWidget {
  final FkListIdentity? identity;
  final Future<InnerComicPage> Function(int page) onPage;
  final List<ComicLongPressMenuItem>? longPressMenuItems;
  final List<Widget>? appendList;
  final ComicPagerController? controller;
  final bool showImageCount;

  const _PagerPager({
    Key? key,
    required this.onPage,
    this.identity,
    this.longPressMenuItems,
    this.appendList,
    this.controller,
    this.showImageCount = false,
  }) : super(key: key);

  @override
  State<StatefulWidget> createState() => _PagerPagerState();
}

class _PagerPagerState extends State<_PagerPager> {
  final TextEditingController _textEditController = TextEditingController(
    text: '',
  );
  late int _currentPage = 1;
  late int _maxPage = 1;
  int _pageSize = 0;
  late final List<ComicSimple> _data = [];
  final Map<int, List<ComicSimple>> _pageCache = <int, List<ComicSimple>>{};
  final Map<int, String?> _pageTags = <int, String?>{};
  String? _currentTag;
  int? _taskToken;
  Timer? _cacheRootReloadTimer;
  late Future<void> _pageFuture = _load();

  void _cachePageData(int page, List<ComicSimple> list, String? tag) {
    if (_pageCache.containsKey(page)) {
      _pageCache.remove(page);
    }
    _pageCache[page] = List<ComicSimple>.unmodifiable(list);
    _pageTags[page] = tag;
    while (_pageCache.length > _pagerPageCacheLimit) {
      final dropped = _pageCache.keys.first;
      _pageCache.remove(dropped);
      _pageTags.remove(dropped);
    }
  }

  Future<void> _load({bool forceRefresh = false}) async {
    final requestedPage = _currentPage;
    if (forceRefresh) {
      _pageCache.remove(requestedPage);
      _pageTags.remove(requestedPage);
    }
    final cached = _pageCache[requestedPage];
    if (cached != null) {
      _currentTag = _pageTags[requestedPage];
      _data
        ..clear()
        ..addAll(cached);
      return;
    }

    final response = await widget.onPage(requestedPage);
    if (!mounted || requestedPage != _currentPage) {
      return;
    }
    if (requestedPage == 1) {
      if (_redirectAid(response.redirectAid, context)) {
        return;
      }
    }
    if (response.pageSize != null && response.pageSize! > 0) {
      _pageSize = response.pageSize!;
    } else if (_pageSize == 0) {
      _pageSize = response.effectivePageSize;
    }
    _maxPage = calcMaxPageFromTotal(response.total, _pageSize);
    final incoming = response.list;
    _currentTag = response.sourceTag;
    _cachePageData(requestedPage, incoming, response.sourceTag);
    _data
      ..clear()
      ..addAll(incoming);
  }

  void _onControlPage() {
    if (!mounted) {
      return;
    }
    final removed = widget.controller?.consumeRemovedComic();
    if (removed != null) {
      setState(() {
        _data.removeWhere((comic) => comic.id == removed);
        for (final key in _pageCache.keys.toList()) {
          _pageCache[key] = List<ComicSimple>.unmodifiable(
            _pageCache[key]!.where((comic) => comic.id != removed),
          );
        }
      });
      return;
    }
    if (widget.controller?.consumeReloadRequest() == true) {
      _pageCache.clear();
      _pageTags.clear();
      setState(() {
        _currentPage = 1;
        _pageFuture = _load(forceRefresh: true);
        _pageFuture.ignore();
      });
      widget.controller?.reportPage(1);
      return;
    }
    final page = widget.controller?.consumeRequestedPage();
    if (page == null) {
      return;
    }
    // A single page is visible at a time here, so opening it *is* the jump.
    _openPage(page);
  }

  @override
  void initState() {
    super.initState();
    final identity = widget.identity;
    if (identity != null) {
      _taskToken = FkTaskManager.instance.startListTask(identity);
    }
    widget.controller?.addListener(_onControlPage);
    FkCacheRootMonitor.instance.revision.addListener(_onCacheRootChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.controller?.reportPage(_currentPage);
      }
    });
  }

  void _onCacheRootChanged() {
    if (!mounted || widget.identity == null) {
      return;
    }
    _cacheRootReloadTimer?.cancel();
    _cacheRootReloadTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || FkCacheRootMonitor.instance.writable != true) {
        return;
      }
      _pageCache.clear();
      _pageTags.clear();
      setState(() {
        _pageFuture = _load(forceRefresh: true);
        _pageFuture.ignore();
      });
    });
  }

  @override
  void didUpdateWidget(covariant _PagerPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity?.key != widget.identity?.key) {
      final previous = oldWidget.identity;
      if (previous != null) {
        FkTaskManager.instance.stopListTask(previous, ownerToken: _taskToken);
      }
      final identity = widget.identity;
      if (identity != null) {
        _taskToken = FkTaskManager.instance.startListTask(identity);
      }
    }
  }

  void _openPage(int page, {bool forceRefresh = false}) {
    if (!hasProAccess && page > _noProMax) {
      defaultToast(
        context,
        context.l10n.tr(
          "$_noProMax页以上需要发电鸭",
          en: "Pro is required beyond page $_noProMax",
        ),
      );
      return;
    }
    if (!forceRefresh && page == _currentPage) {
      return;
    }
    setState(() {
      _currentPage = page;
      _pageFuture = _load(forceRefresh: forceRefresh);
      // A synchronous bridge failure can arrive before the next build attaches
      // FutureBuilder. Observe it now; FutureBuilder still renders the error.
      _pageFuture.ignore();
    });
    widget.controller?.reportPage(page);
  }

  @override
  void dispose() {
    final identity = widget.identity;
    if (identity != null) {
      FkTaskManager.instance.stopListTask(identity, ownerToken: _taskToken);
      FkTaskManager.instance.noteListScreenClosed(
        identity,
        ownerToken: _taskToken,
      );
    }
    FkCacheRootMonitor.instance.revision.removeListener(_onCacheRootChanged);
    _cacheRootReloadTimer?.cancel();
    widget.controller?.removeListener(_onControlPage);
    _textEditController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ContentBuilder(
      future: _pageFuture,
      onRefresh: () async {
        _pageCache.clear();
        _pageTags.clear();
        _openPage(_currentPage, forceRefresh: true);
      },
      successBuilder: (BuildContext context, AsyncSnapshot<dynamic> snapshot) {
        return Column(
          children: [
            _buildPagerBar(),
            Expanded(
              child: ComicList(
                appendList: widget.appendList,
                data: _data,
                sections: [
                  ComicListSection(
                    page: _currentPage,
                    tag: _currentTag,
                    items: _data,
                  ),
                ],
                longPressMenuItems: widget.longPressMenuItems,
                showImageCount: widget.showImageCount,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPagerBar() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            width: .5,
            style: BorderStyle.solid,
            color: scheme.outlineVariant.withValues(alpha: .65),
          ),
        ),
      ),
      child: SizedBox(
        height: 44,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxWidth < 480 ||
                MediaQuery.textScalerOf(context).scale(14) > 20;
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      if (!hasProAccess) {
                        defaultToast(
                          context,
                          context.l10n.tr(
                            "发电才能跳页哦~",
                            en: "Pro is required to jump pages",
                          ),
                        );
                        return;
                      }
                      _textEditController.clear();
                      _showPageJumpDialog(
                        context: context,
                        controller: _textEditController,
                        maxPage: _maxPage,
                        maxDigits: 5,
                        onJump: _openPage,
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ),
                      child: Text(
                        context.l10n.tr(
                          "第 $_currentPage / $_maxPage 页",
                          en: "Page $_currentPage / $_maxPage",
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (compact)
                      IconButton(
                        tooltip: context.l10n.tr('上一页', en: 'Prev'),
                        visualDensity: VisualDensity.compact,
                        onPressed: _currentPage > 1
                            ? () => _openPage(_currentPage - 1)
                            : null,
                        icon: const Icon(Icons.chevron_left),
                      )
                    else
                      TextButton.icon(
                        onPressed: _currentPage > 1
                            ? () => _openPage(_currentPage - 1)
                            : null,
                        icon: const Icon(Icons.chevron_left, size: 18),
                        label: Text(context.l10n.tr('上一页', en: 'Prev')),
                      ),
                    if (compact)
                      IconButton(
                        tooltip: context.l10n.tr('下一页', en: 'Next'),
                        visualDensity: VisualDensity.compact,
                        onPressed: _currentPage < _maxPage
                            ? _handleNextPage
                            : null,
                        icon: const Icon(Icons.chevron_right),
                      )
                    else
                      TextButton.icon(
                        iconAlignment: IconAlignment.end,
                        onPressed: _currentPage < _maxPage
                            ? _handleNextPage
                            : null,
                        icon: const Icon(Icons.chevron_right, size: 18),
                        label: Text(context.l10n.tr('下一页', en: 'Next')),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _handleNextPage() {
    if (!hasProAccess && _currentPage + 1 > _noProMax) {
      defaultToast(
        context,
        context.l10n.tr(
          "$_noProMax页以上需要发电鸭",
          en: "Pro is required beyond page $_noProMax",
        ),
      );
      return;
    }
    _openPage(_currentPage + 1);
  }
}

void _showPageJumpDialog({
  required BuildContext context,
  required TextEditingController controller,
  required int maxPage,
  required int maxDigits,
  required ValueChanged<int> onJump,
}) {
  showDialog<void>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: Text(context.l10n.tr('跳转页码', en: 'Jump to page')),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: context.l10n.tr("请输入页数：", en: "Enter page number:"),
            hintText: '1 - $maxPage',
          ),
          keyboardType: TextInputType.number,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.allow(_digitsOnlyRegExp),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              final text = controller.text;
              if (text.isEmpty || text.length > maxDigits) {
                return;
              }
              final num = int.parse(text);
              if (num == 0 || num > maxPage) {
                return;
              }
              onJump(num);
            },
            child: Text(context.l10n.confirm),
          ),
        ],
      );
    },
  );
}

bool _redirectAid(int? redirectAid, BuildContext context) {
  if (redirectAid != null) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (BuildContext context) {
          return ComicInfoScreen(redirectAid, null);
        },
      ),
    );
    return true;
  }
  return false;
}
