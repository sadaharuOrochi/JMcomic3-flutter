import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/image_files.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/fk_preload_settings.dart';

import 'fk_list_entry.dart';
import 'fk_list_identity.dart';
import 'fk_list_policy.dart';
import 'fk_list_store.dart';

class FkListUpdateNotice {
  const FkListUpdateNotice({required this.identityKey, required this.syncing});

  final String identityKey;
  final bool syncing;
}

enum FkUpdateCheckPhase {
  idle,
  requesting,
  updating,
  noUpdate,
  synced,
  failed,
}

class FkUpdateCheckState {
  FkUpdateCheckPhase phase = FkUpdateCheckPhase.idle;
  DateTime? startedAt;
  DateTime? finishedAt;
  int pagesFetched = 0;
  bool updated = false;
  String error = '';

  bool get running =>
      phase == FkUpdateCheckPhase.requesting ||
      phase == FkUpdateCheckPhase.updating;

  Duration get elapsed {
    final start = startedAt;
    if (start == null) {
      return Duration.zero;
    }
    return (finishedAt ?? DateTime.now()).difference(start);
  }
}

/// Single entry point for the list cache.
///
/// Contract, in one place:
/// * Screens never call the backend. [page] only reads the cache and asks the
///   preload engine for more data.
/// * The preload engine is the only caller of `methods.comics` /
///   `methods.comicSearch`.
/// * A successful page waits [fkSuccessDelay] before the next one; a failed
///   page is retried after [fkErrorRetryDelay].
/// * Everything is serial per list and cancellable through a token, so
///   switching category/sort never leaves an old run writing into the new list.
/// * Backend ordering is taken as-is: no local re-sorting, no ordering alerts.
class FkListCache {
  FkListCache({FkListStore? store}) : store = store ?? FkListStore();

  static final FkListCache instance = FkListCache();

  final FkListStore store;

  /// Repaint signal for debug dialogs (forwards the store revision).
  ValueNotifier<int> get revision => store.revision;

  final Map<String, int> _active = {};
  final Map<String, Completer<void>> _progress = {};
  int _token = 0;
  bool _disposed = false;

  /// Background list-cover prefetch (bounded, configurable concurrency).
  final Queue<int> _coverQueue = Queue<int>();
  final Set<int> _coverQueued = <int>{};
  final Set<int> _coverPrefetched = <int>{};
  final Set<int> _coverFailed = <int>{};
  final Set<int> _coverTracked = <int>{};
  final Map<int, int> _coverPageOfComic = <int, int>{};
  final Map<int, int> _coverAttempts = <int, int>{};
  int _coverWorkers = 0;
  int _coverCurrentPage = 0;

  final ValueNotifier<FkListUpdateNotice?> updateNotice =
      ValueNotifier<FkListUpdateNotice?>(null);
  final Set<String> _updateChecked = <String>{};
  final Map<String, FkUpdateCheckState> _updateStates =
      <String, FkUpdateCheckState>{};

  FkUpdateCheckState updateStateOf(FkListIdentity identity) =>
      _updateStates.putIfAbsent(
        identity.key,
        () => FkUpdateCheckState(),
      );

  /// Progress of the background list-cover prefetch, for the debug dialog.
  ({int total, int success, int failed, int active, int pending, int page})
  get coverPrefetchStats => (
    total: _coverTracked.length,
    success: _coverPrefetched.length,
    failed: _coverFailed.length,
    active: _coverWorkers,
    pending: _coverQueue.length,
    page: _coverCurrentPage,
  );

  Future<void> init() async {
    await store.init();
  }

  /// Requests `page` for [identity]. Never issues a backend call itself.
  ///
  /// A page that the preload has not delivered yet is *waited for*: the pager
  /// shows its loading card and the page appears as soon as it arrives. Only a
  /// stalled or failed preload surfaces as an error.
  Future<InnerComicPage> page(FkListIdentity identity, int page) async {
    await store.init();
    final slot = store.slot(identity);
    await store.ensureLoaded(slot);

    final capacity = slot.pageSize > 0 ? slot.pageSize : browseComicPageSize;
    final from = (page - 1) * capacity;
    if (page == 1 && _updateChecked.add(identity.key)) {
      unawaited(_checkListUpdates(identity, slot));
    }
    var entries = store.readRange(slot, from, capacity);
    if (entries.length >= slot.expectedCount(page)) {
      slot.hits++;
    } else {
      slot.misses++;
      ensurePreload(identity, fromPage: page);
      try {
        entries = await _waitForPage(slot, page, from, capacity);
      } on StateError {
        // A previous run may have ended just before reaching this page (for
        // example while scrolling past its 20-page window). Start a run at the
        // requested page and wait once more.
        ensurePreload(identity, fromPage: page);
        entries = await _waitForPage(slot, page, from, capacity);
      }
    }
    return InnerComicPage(
      total: slot.total,
      list: [for (final entry in entries) entry.toComicSimple()],
      redirectAid: page == 1 ? slot.redirectAid : null,
      // Re-read: the very first response may have corrected the page size, and
      // the pager uses this value to compute its page count.
      pageSize: slot.pageSize > 0 ? slot.pageSize : capacity,
      sourceTag: slot.originOf(page).label,
    );
  }

  /// Pages the cache can serve right now, ascending (debug control tab).
  List<int> cachedPages(FkListIdentity identity) {
    final slot = store.peek(identity);
    if (slot == null) {
      return const [];
    }
    return store.cachedPages(slot);
  }

  /// Live preload state for [identity], or null when the list is unknown yet.
  FkPreloadState? preloadState(FkListIdentity identity) =>
      store.peek(identity)?.preload;

  /// Page last picked from the debug control tab, if any.
  int? controlPage(FkListIdentity identity) => store.peek(identity)?.controlPage;

  /// Records the page picked from the debug control tab.
  void rememberControlPage(FkListIdentity identity, int page) {
    store.markControlPage(store.slot(identity), page);
  }

  /// Starts the background fill if it is not already running for [identity].
  void ensurePreload(
    FkListIdentity identity, {
    int? pages,
    int? fromPage,
  }) {
    if (_disposed) {
      return;
    }
    final key = identity.key;
    if (_active.containsKey(key)) {
      return;
    }
    final token = ++_token;
    _active[key] = token;
    unawaited(
      _run(
        identity,
        token,
        pages ?? currentFkPreloadPages(),
        fromPage: fromPage,
      ),
    );
  }

  /// Continues from the first page after the contiguous cached prefix.
  void continuePreload(FkListIdentity identity) {    final slot = store.peek(identity);
    var startPage = 1;
    if (slot != null) {
      while (startPage <= 1000 && store.coversFullPage(slot, startPage)) {
        startPage++;
      }
    }
    ensurePreload(identity, fromPage: startPage);
  }

  Future<ComicsResponse> _fetchFreshList(
    FkListIdentity identity,
    int page,
  ) {
    final sortBy = _sortOf(identity);
    return identity.isSearch
        ? methods.comicSearchFresh(identity.query, sortBy, page)
        : methods.comicsFresh(identity.slug, sortBy, page);
  }

  /// Once per launch and per list: compare the first page with the network and
  /// preload forward until the fresh data overlaps the old cached head.
  Future<void> _checkListUpdates(
    FkListIdentity identity,
    FkSlot slot,
  ) async {
    final state = updateStateOf(identity)
      ..phase = FkUpdateCheckPhase.requesting
      ..startedAt = DateTime.now()
      ..finishedAt = null
      ..pagesFetched = 0
      ..updated = false
      ..error = '';
    try {
      final capacity = slot.pageSize > 0 ? slot.pageSize : browseComicPageSize;
      final old = store.readRange(slot, 0, capacity);
      if (old.isEmpty) {
        state
          ..phase = FkUpdateCheckPhase.noUpdate
          ..finishedAt = DateTime.now();
        return;
      }
      final oldIds = [for (final entry in old) entry.id];
      final oldFirstId = oldIds.first;
      final fresh = await _fetchFreshList(identity, 1);
      final freshIds = [for (final comic in fresh.content) comic.id];
      if (oldIds.length == freshIds.length &&
          oldIds.every(freshIds.contains)) {
        state
          ..phase = FkUpdateCheckPhase.noUpdate
          ..finishedAt = DateTime.now();
        return;
      }
      state
        ..phase = FkUpdateCheckPhase.updating
        ..updated = true;
      updateNotice.value = FkListUpdateNotice(
        identityKey: identity.key,
        syncing: true,
      );
      var overlap = false;
      const maxPages = 20;
      for (var page = 1; page <= maxPages; page++) {
        if (_disposed) {
          return;
        }
        final response = page == 1
            ? fresh
            : await _fetchFreshList(identity, page);
        store.ingest(slot, page, response);
        state.pagesFetched = page;
        if (response.content.any((comic) => comic.id == oldFirstId)) {
          overlap = true;
          break;
        }
        if (response.content.isEmpty) {
          break;
        }
        if (slot.total > 0 && page * slot.pageSize >= slot.total) {
          break;
        }
      }
      state.finishedAt = DateTime.now();
      if (overlap) {
        state.phase = FkUpdateCheckPhase.synced;
        updateNotice.value = FkListUpdateNotice(
          identityKey: identity.key,
          syncing: false,
        );
      } else {
        state
          ..phase = FkUpdateCheckPhase.failed
          ..error = '未找到与旧缓存重叠的页';
      }
    } catch (e) {
      state
        ..phase = FkUpdateCheckPhase.failed
        ..error = '$e'
        ..finishedAt = DateTime.now();
      debugPrient('list update check failed: $e');
    }
  }

  /// Stops the run for [identity] and forgets its cached data.
  Future<void> invalidate(FkListIdentity identity) async {
    _cancel(identity);
    final slot = store.peek(identity);
    if (slot != null) {
      slot.preload.reset();
      slot.preload.running = false;
    }
    await store.forget(identity);
    await store.disk.delete(identity);
  }

  /// Drops every list; called whenever the app clears its response caches.
  void clearAll() {
    _active.clear();
    for (final completer in _progress.values) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
    _progress.clear();
    store.clearAll();
    _coverQueue.clear();
    _coverQueued.clear();
    _coverPrefetched.clear();
    _coverFailed.clear();
    _coverTracked.clear();
    _coverPageOfComic.clear();
    _coverAttempts.clear();
    _coverWorkers = 0;
    _coverCurrentPage = 0;
    _updateChecked.clear();
    _updateStates.clear();
    updateNotice.value = null;
    debugPrient('FkListCache cleared');
  }

  void dispose() {
    _disposed = true;
    clearAll();
  }

  void _cancel(FkListIdentity identity) {
    _active.remove(identity.key);
    final completer = _progress.remove(identity.key);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  bool _isActive(String key, int token) => !_disposed && _active[key] == token;

  /// Queues the page's 3x4 covers for background caching.
  void _enqueueCovers(List<ComicSimple> comics, int page) {
    if (_disposed || comics.isEmpty) {
      return;
    }
    var changed = false;
    for (final comic in comics) {
      if (comic.id <= 0 ||
          _coverPrefetched.contains(comic.id) ||
          _coverFailed.contains(comic.id) ||
          !_coverQueued.add(comic.id)) {
        continue;
      }
      // Keep the backlog bounded; the next page run can enqueue again.
      if (_coverQueue.length > 600) {
        _coverQueued.remove(comic.id);
        continue;
      }
      _coverTracked.add(comic.id);
      _coverPageOfComic[comic.id] = page;
      _coverQueue.add(comic.id);
      changed = true;
    }
    if (changed) {
      store.revision.value++;
    }
    _pumpCovers();
  }

  void _pumpCovers() {
    if (_disposed) {
      return;
    }
    final limit = currentFkPreloadImageConcurrency();
    final retries = currentFkPreloadImageRetries();
    while (_coverWorkers < limit && _coverQueue.isNotEmpty) {
      final comicId = _coverQueue.removeFirst();
      _coverWorkers++;
      final attempt = (_coverAttempts[comicId] ?? 0) + 1;
      _coverAttempts[comicId] = attempt;
      _coverCurrentPage = _coverPageOfComic[comicId] ?? _coverCurrentPage;
      store.revision.value++;
      var ok = false;
      unawaited(
        cachedJm3x4CoverPath(comicId)
            .then<void>((_) {
              ok = true;
              _coverPrefetched.add(comicId);
            })
            .catchError((Object error, StackTrace stackTrace) {
              debugPrient('cover prefetch $comicId failed: $error');
            })
            .whenComplete(() {
              _coverWorkers--;
              _coverQueued.remove(comicId);
              if (!ok) {
                if (attempt <= retries) {
                  // Retry at the head of the queue so failures clear first.
                  if (_coverQueued.add(comicId)) {
                    _coverQueue.addFirst(comicId);
                  }
                } else {
                  _coverFailed.add(comicId);
                }
              }
              store.revision.value++;
              _pumpCovers();
            }),
      );
    }
  }

  /// Moves every failed cover back to the head of the queue.
  ///
  /// Returns how many were requeued; the failed counter drops by that amount.
  int retryFailedCoverPrefetch() {
    if (_disposed || _coverFailed.isEmpty) {
      return 0;
    }
    final failed = _coverFailed.toList(growable: false);
    _coverFailed.clear();
    for (final comicId in failed.reversed) {
      _coverAttempts.remove(comicId);
      if (_coverQueued.add(comicId)) {
        _coverQueue.addFirst(comicId);
      }
    }
    store.revision.value++;
    _pumpCovers();
    return failed.length;
  }

  void _signal(String key) {
    final completer = _progress.remove(key);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// Waits until [page] is fully cached, so the pager can show a loading card
  /// and render the page the moment it lands.
  ///
  /// The watchdog only fires when the preload makes no progress at all for
  /// [fkCacheWaitTimeout]; every delivered page resets it, because waiting
  /// behind the 10 second throttle is normal and expected. When the run stops
  /// (finished, failed, cancelled) the caller gets the status message instead
  /// of an endless spinner.
  Future<List<FkListEntry>> _waitForPage(
    FkSlot slot,
    int page,
    int from,
    int capacity,
  ) async {
    final key = slot.identity.key;
    var delivered = slot.preload.succeeded;
    var lastProgressAt = DateTime.now();
    while (!_disposed) {
      final current = store.readRange(slot, from, capacity);
      final expected = slot.expectedCount(page);
      if (current.isNotEmpty && current.length >= expected) {
        return current;
      }
      if (!_active.containsKey(key)) {
        // Nothing is downloading for this list: report, do not spin.
        break;
      }
      if (slot.preload.succeeded != delivered) {
        delivered = slot.preload.succeeded;
        lastProgressAt = DateTime.now();
      } else if (DateTime.now().difference(lastProgressAt) >
          fkCacheWaitTimeout) {
        break;
      }
      final completer = _progress[key] ?? Completer<void>();
      _progress[key] = completer;
      try {
        await completer.future.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        // Poll again: a page may have landed between signals.
      }
    }
    throw StateError(_missMessage(slot, page));
  }

  String _missMessage(FkSlot slot, int page) {
    final preload = slot.preload;
    if (preload.running) {
      return '预加载中：第$page页 等待数据'
          '（已获取 ${preload.succeeded} 页，失败 ${preload.failed} 页）';
    }
    final reason = preload.stopReason.isEmpty ? '尚未开始' : preload.stopReason;
    return '暂无第$page页缓存：$reason'
        '（已获取 ${preload.succeeded} 页，失败 ${preload.failed} 页）';
  }

  Future<void> _run(
    FkListIdentity identity,
    int token,
    int pages, {
    int? fromPage,
  }) async {
    final key = identity.key;
    final slot = store.slot(identity);
    final preload = slot.preload
      ..reset()
      ..running = true;
    store.revision.value++;

    try {
      // Solidified cache: never re-fetch a page that is already cached. A
      // requested page starts there; otherwise resume at the first missing page
      // inside the configured window.
      int? firstMissing;
      if (fromPage != null && fromPage > 0) {
        firstMissing = fromPage;
      } else {
        for (var page = 1; page <= pages; page++) {
          if (!store.coversFullPage(slot, page)) {
            firstMissing = page;
            break;
          }
        }
      }
      if (firstMissing == null) {
        preload.stopReason = '全部已缓存';
        return;
      }
      final startPage = firstMissing;
      final endPage = startPage + pages - 1;
      preload.targetPage = endPage;
      for (var page = startPage; page <= endPage; page++) {
        if (!_isActive(key, token)) {
          return;
        }
        if (slot.total > 0 && (page - 1) * slot.pageSize >= slot.total) {
          preload.stopReason = '已到列表末尾';
          return;
        }
        if (store.coversFullPage(slot, page)) {
          continue;
        }
        final delivered = await _fetchPage(
          identity,
          slot,
          page,
          token,
        );
        if (!_isActive(key, token)) {
          return;
        }
        if (!delivered) {
          // Pages are cached as contiguous runs, so a hole in the middle would
          // make every later page unreachable from the pager. Stop here and let
          // the next request restart the run.
          preload.stopReason = '第 $page 页连续 $fkMaxRetries 次请求失败，已停止';
          return;
        }
        preload.succeeded++;
        preload.currentPage = page;
        _signal(key);
        store.revision.value++;
        final waited = await _sleep(
          Duration(seconds: currentFkPreloadIntervalSeconds()),
          key,
          token,
          preload,
        );
        if (!waited) {
          return;
        }
      }
      if (_isActive(key, token)) {
        preload.stopReason = '已完成 $pages 页预加载';
      }
    } catch (e, st) {
      debugPrient('FkListCache preload crashed: $e\n$st');
      preload.stopReason = '预加载异常：$e';
    } finally {
      // Another run may have taken over the key; only the owner clears state.
      if (_active[key] == token) {
        _active.remove(key);
        preload.running = false;
        preload.nextRequestAt = null;
      }
      _signal(key);
      store.revision.value++;
    }
  }

  /// One page with retries. Returns true when data was merged into the slot.
  Future<bool> _fetchPage(
    FkListIdentity identity,
    FkSlot slot,
    int page,
    int token,
  ) async {
    final key = identity.key;
    final preload = slot.preload;
    for (var attempt = 1; attempt <= fkMaxRetries; attempt++) {
      if (!_isActive(key, token)) {
        return false;
      }
      final started = DateTime.now();
      preload.requestStartedAt = started;
      preload.requestingPage = page;
      try {
        final response = await _call(identity, page);
        preload.requestStartedAt = null;
        preload.requestingPage = 0;
        final elapsed = DateTime.now().difference(started).inMilliseconds;
        preload.addLog(
          FkRequestLogEntry(
            at: DateTime.now(),
            page: page,
            elapsedMs: elapsed,
            ok: true,
            detail: '${response.content.length} 条',
            attempt: attempt,
          ),
        );
        if (response.redirectAid != null && slot.redirectAid == null) {
          slot.redirectAid = response.redirectAid;
        }
        store.ingest(slot, page, response);
        // Warm the list's cover cache in the background so later visits to this
        // page do not need per-tile requests.
        _enqueueCovers(response.content, page);
        return true;
      } catch (e) {
        preload.requestStartedAt = null;
        preload.requestingPage = 0;
        final elapsed = DateTime.now().difference(started).inMilliseconds;
        preload.addLog(
          FkRequestLogEntry(
            at: DateTime.now(),
            page: page,
            elapsedMs: elapsed,
            ok: false,
            detail: '$e',
            attempt: attempt,
          ),
        );
        debugPrient('FkListCache page $page attempt $attempt failed: $e');
        if (attempt >= fkMaxRetries) {
          preload.failed++;
          return false;
        }
        final waited = await _sleep(fkErrorRetryDelay, key, token, preload);
        if (!waited) {
          return false;
        }
      }
    }
    return false;
  }

  Future<ComicsResponse> _call(FkListIdentity identity, int page) {
    final sortBy = _sortOf(identity);
    final future = identity.isSearch
        ? methods.comicSearch(identity.query, sortBy, page)
        : methods.comics(identity.slug, sortBy, page);
    return future.timeout(fkRequestTimeout);
  }

  /// Waits [duration] while staying cancellable and publishing the countdown.
  Future<bool> _sleep(
    Duration duration,
    String key,
    int token,
    FkPreloadState preload,
  ) async {
    final deadline = DateTime.now().add(duration);
    preload.nextRequestAt = deadline;
    store.revision.value++;
    const step = Duration(milliseconds: 250);
    var lastTick = DateTime.now();
    while (DateTime.now().isBefore(deadline)) {
      if (!_isActive(key, token)) {
        preload.nextRequestAt = null;
        return false;
      }
      await Future<void>.delayed(step);
      // Repaint once per second so the debug dialog's countdown actually counts.
      final now = DateTime.now();
      if (now.difference(lastTick).inSeconds >= 1) {
        lastTick = now;
        store.revision.value++;
      }
    }
    preload.nextRequestAt = null;
    return _isActive(key, token);
  }

  SortBy _sortOf(FkListIdentity identity) {
    for (final sortBy in sorts) {
      if ('${sortBy.value}' == identity.sort) {
        return sortBy;
      }
    }
    return sortByDefault;
  }
}
