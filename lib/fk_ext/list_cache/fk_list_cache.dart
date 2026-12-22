import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/image_files.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/fk_preload_settings.dart';

import '../images/fk_image_cache.dart';
import '../local/fk_block_list.dart';
import 'fk_list_entry.dart';
import 'fk_list_identity.dart';
import 'fk_list_policy.dart';
import 'fk_list_store.dart';

class FkListUpdateNotice {
  const FkListUpdateNotice({required this.identityKey, required this.syncing});

  final String identityKey;
  final bool syncing;
}

enum FkUpdateCheckPhase { idle, requesting, updating, noUpdate, synced, failed }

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
  final Set<String> _pausedLists = <String>{};
  final Map<String, Completer<void>> _progress = {};
  int _token = 0;
  bool _disposed = false;

  /// Background list-cover prefetch (bounded, configurable concurrency).
  /// Every queued cover is owned by one list identity; switching lists drops
  /// the previous list's queue instead of letting it compete with the new one.
  final Queue<int> _coverQueue = Queue<int>();
  final Set<int> _coverQueued = <int>{};
  final Set<int> _coverPrefetched = <int>{};
  final Set<int> _coverFailed = <int>{};
  final Set<int> _coverTracked = <int>{};
  final Map<int, int> _coverPageOfComic = <int, int>{};
  final Map<int, int> _coverAttempts = <int, int>{};
  final Map<int, String> _coverOwner = <int, String>{};
  int _coverWorkers = 0;
  int _coverCurrentPage = 0;

  String? _foregroundListKey;
  final Map<String, int> _coverLoadedByList = <String, int>{};
  final Map<String, int> _coverFailedByList = <String, int>{};
  final Map<String, int> _coverMissingByList = <String, int>{};
  final Map<String, int> _coverCachedFoundByList = <String, int>{};
  final Map<String, int> _coverActiveByList = <String, int>{};
  final Map<String, bool> _coverScanRunning = <String, bool>{};
  final Map<String, int> _coverScanTokens = <String, int>{};
  int _coverScanSeq = 0;

  final Map<String, int> _updateTokens = <String, int>{};
  int _updateTokenSeq = 0;

  final ValueNotifier<FkListUpdateNotice?> updateNotice =
      ValueNotifier<FkListUpdateNotice?>(null);
  final Set<String> _updateChecked = <String>{};
  final Map<String, FkUpdateCheckState> _updateStates =
      <String, FkUpdateCheckState>{};

  FkUpdateCheckState updateStateOf(FkListIdentity identity) =>
      _updateStates.putIfAbsent(identity.key, () => FkUpdateCheckState());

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

  /// True while any cover is queued or downloading.
  bool get coverPrefetchBusy => _coverWorkers > 0 || _coverQueue.isNotEmpty;

  /// Preload task busy state for [identity], used to decide whether the idle
  /// task may start. This covers page data, the update check, cover scanning
  /// and queued/active covers of that list only.
  bool preloadActive(FkListIdentity identity) {
    final preload = preloadState(identity);
    return (preload?.running ?? false) || updateStateOf(identity).running;
  }

  bool coverTaskBusy(FkListIdentity identity) {
    final key = identity.key;
    if (_coverScanRunning[key] ?? false) {
      return true;
    }
    if ((_coverActiveByList[key] ?? 0) > 0) {
      return true;
    }
    for (final id in _coverQueue) {
      if (_coverOwner[id] == key) {
        return true;
      }
    }
    return false;
  }

  /// Per-list cover progress: how many covers are missing, already cached,
  /// loaded by this task, failed, pending or actively downloading.
  FkListCoverStats listCoverStats(FkListIdentity identity) {
    final key = identity.key;
    final slot = store.peek(identity);
    var pending = 0;
    for (final id in _coverQueue) {
      if (_coverOwner[id] == key) {
        pending++;
      }
    }
    return FkListCoverStats(
      totalEntries: slot?.entryCount ?? 0,
      cachedFound: _coverCachedFoundByList[key] ?? 0,
      missing: _coverMissingByList[key] ?? 0,
      loaded: _coverLoadedByList[key] ?? 0,
      failed: _coverFailedByList[key] ?? 0,
      pending: pending,
      active: _coverActiveByList[key] ?? 0,
      scanning: _coverScanRunning[key] ?? false,
    );
  }

  /// Makes [identity] the only foreground list: cancels other page runs,
  /// drops their cover queues and rescans this list's missing covers.
  void startForeground(FkListIdentity identity, {bool resumePreload = false}) {
    final key = identity.key;
    if (_foregroundListKey != key) {
      stopForeground();
      _foregroundListKey = key;
      _coverLoadedByList[key] = 0;
      _coverFailedByList[key] = 0;
      _coverMissingByList[key] = 0;
      _coverCachedFoundByList[key] = 0;
      _coverActiveByList[key] = 0;
    }
    store.revision.value++;
    if (!(_coverScanRunning[key] ?? false)) {
      unawaited(scanListCovers(identity));
    }
    if (resumePreload) {
      ensurePreload(identity);
    }
  }

  /// Stops every page run and cover queue except [keepKey]. Passing null stops
  /// the whole foreground preload task (detail entry / list screen closed).
  void stopForeground({String? keepKey}) {
    for (final key in _active.keys.toList(growable: false)) {
      if (keepKey == null || key != keepKey) {
        _cancelKey(key);
      }
    }
    final kept = <int>[];
    for (final id in _coverQueue) {
      if (keepKey != null && _coverOwner[id] == keepKey) {
        kept.add(id);
      } else {
        _coverQueued.remove(id);
      }
    }
    _coverQueue
      ..clear()
      ..addAll(kept);
    for (final key in _coverScanTokens.keys.toList(growable: false)) {
      if (keepKey == null || key != keepKey) {
        _coverScanTokens[key] = -1;
        _coverScanRunning[key] = false;
      }
    }
    for (final key in _updateTokens.keys.toList(growable: false)) {
      if (keepKey == null || key != keepKey) {
        _cancelUpdateCheck(key);
      }
    }
    _foregroundListKey = keepKey;
    store.revision.value++;
  }

  /// Scans every cached entry of the foreground list and queues only the
  /// covers that are not in cache A yet.
  Future<void> scanListCovers(FkListIdentity identity) async {
    final key = identity.key;
    if (_disposed || _foregroundListKey != key) {
      return;
    }
    final token = ++_coverScanSeq;
    _coverScanTokens[key] = token;
    _coverScanRunning[key] = true;
    _coverMissingByList[key] = 0;
    _coverCachedFoundByList[key] = 0;
    store.revision.value++;
    try {
      final slot = store.slot(identity);
      await store.ensureLoaded(slot);
      if (_disposed || _foregroundListKey != key) {
        return;
      }
      if (_coverScanTokens[key] != token) {
        return;
      }
      final entries = slot.flatEntries();
      final limit = entries.length > 3000 ? 3000 : entries.length;
      for (var index = 0; index < limit; index++) {
        if (_disposed ||
            _foregroundListKey != key ||
            _coverScanTokens[key] != token) {
          return;
        }
        final id = entries[index].id;
        if (id <= 0 || FkBlockList.instance.contains(id)) {
          continue;
        }
        if (_coverPrefetched.contains(id)) {
          _coverCachedFoundByList[key] =
              (_coverCachedFoundByList[key] ?? 0) + 1;
          continue;
        }
        final existing = await FkImageCache.instance.lookup(
          FkImageCache.cover3x4Key(id),
        );
        if (_disposed ||
            _foregroundListKey != key ||
            _coverScanTokens[key] != token) {
          return;
        }
        if (existing != null) {
          _coverPrefetched.add(id);
          _coverFailed.remove(id);
          _coverCachedFoundByList[key] =
              (_coverCachedFoundByList[key] ?? 0) + 1;
        } else {
          _coverMissingByList[key] = (_coverMissingByList[key] ?? 0) + 1;
          if (_coverFailed.contains(id)) {
            // Still missing after an earlier failure: keep it visible in the
            // failure counter so the retry button has something to do.
            _coverFailedByList[key] = (_coverFailedByList[key] ?? 0) + 1;
          } else if (_coverQueued.add(id)) {
            _coverOwner[id] = key;
            _coverTracked.add(id);
            _coverQueue.add(id);
          }
        }
        if (index % 20 == 0) {
          store.revision.value++;
          _pumpCovers();
        }
      }
    } finally {
      if (_coverScanTokens[key] == token) {
        _coverScanRunning[key] = false;
        store.revision.value++;
        _pumpCovers();
      }
    }
  }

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
    // Cache reads and writes must never run before the root is writable. The
    // app is waiting for the storage grant; abort instead of treating a real
    // cached list as empty and overwriting it with a fresh page-1 fetch.
    if (store.disk.rootPath == null) {
      throw StateError('缓存目录未授权，请授予文件访问权限后重启应用');
    }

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
    await FkBlockList.instance.init();
    // Warm covers for the visible page even when it came from the cache, so a
    // new session fills in any cover images that were never downloaded.
    _enqueueCovers(
      [
        for (final entry in entries)
          if (!FkBlockList.instance.contains(entry.id)) entry.toComicSimple(),
      ],
      page,
      identity.key,
    );
    return InnerComicPage(
      total: slot.total,
      list: [
        for (final entry in entries)
          if (!FkBlockList.instance.contains(entry.id)) entry.toComicSimple(),
      ],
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
  int? controlPage(FkListIdentity identity) =>
      store.peek(identity)?.controlPage;

  /// Records the page picked from the debug control tab.
  void rememberControlPage(FkListIdentity identity, int page) {
    store.markControlPage(store.slot(identity), page);
  }

  /// True while the user paused [identity]'s data preload. A paused list does
  /// not restart on its own (including from scroll-triggered requests) until
  /// [continuePreload] is called.
  bool preloadPaused(FkListIdentity identity) =>
      _pausedLists.contains(identity.key);

  /// Pauses the current list preload and cancels the in-flight request so no
  /// more files are written. Used before a forced app exit.
  void pausePreload(FkListIdentity identity) {
    final key = identity.key;
    _pausedLists.add(key);
    _cancelKey(key);
    final slot = store.peek(identity);
    if (slot != null) {
      slot.preload.stopReason = '已暂停';
    }
    store.revision.value++;
  }

  /// Starts the background fill if it is not already running for [identity].
  void ensurePreload(FkListIdentity identity, {int? pages, int? fromPage}) {
    if (_disposed) {
      return;
    }
    if (_pausedLists.contains(identity.key)) {
      return;
    }
    // Never start a network fill while the cache root is unavailable: the run
    // would write a fresh page 1 over the solidified cache once access returns.
    if (store.disk.rootPath == null) {
      return;
    }
    // Only the foreground list may preload. A stale pager from the list the
    // user just left must not keep consuming network/image slots.
    if (_foregroundListKey != null && _foregroundListKey != identity.key) {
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

  /// Continues from the highest cached page, leaving the already cached data
  /// untouched. Restarting a preload never clears the pages already on disk.
  void continuePreload(FkListIdentity identity) {
    _pausedLists.remove(identity.key);
    final slot = store.peek(identity);
    var startPage = 1;
    if (slot != null) {
      final pages = store.cachedPages(slot);
      if (pages.isNotEmpty) {
        startPage = pages.last + 1;
      }
      if (slot.total > 0 && slot.pageSize > 0) {
        final maxPage = (slot.total + slot.pageSize - 1) ~/ slot.pageSize;
        if (startPage > maxPage) {
          startPage = maxPage < 1 ? 1 : maxPage;
        }
      }
    }
    ensurePreload(identity, fromPage: startPage);
  }

  /// Restarts the current list's page fill, even if a run is already active.
  void retryPreload(FkListIdentity identity) {
    _cancelKey(identity.key);
    continuePreload(identity);
  }

  /// Re-runs the list update check for [identity], even when the automatic
  /// once-per-launch check already ran.
  Future<void> checkUpdatesNow(FkListIdentity identity) async {
    if (_disposed) {
      return;
    }
    await store.init();
    final slot = store.slot(identity);
    await store.ensureLoaded(slot);
    if (store.disk.rootPath == null) {
      return;
    }
    _updateChecked.add(identity.key);
    await _checkListUpdates(identity, slot);
  }

  Future<ComicsResponse> _fetchFreshList(FkListIdentity identity, int page) {
    final sortBy = _sortOf(identity);
    return identity.isSearch
        ? methods.comicSearchFresh(identity.query, sortBy, page)
        : methods.comicsFresh(identity.slug, sortBy, page);
  }

  /// Once per launch and per list: compare the first page with the network and
  /// preload forward until the fresh data overlaps the old cached head.
  Future<void> _checkListUpdates(FkListIdentity identity, FkSlot slot) async {
    final updateToken = ++_updateTokenSeq;
    _updateTokens[identity.key] = updateToken;
    bool active() => !_disposed && _updateTokens[identity.key] == updateToken;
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
      if (!active()) {
        return;
      }
      final freshIds = [for (final comic in fresh.content) comic.id];
      if (oldIds.length == freshIds.length && oldIds.every(freshIds.contains)) {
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
        if (!active()) {
          return;
        }
        final response = page == 1
            ? fresh
            : await _fetchFreshList(identity, page);
        if (!active()) {
          return;
        }
        store.ingest(slot, page, response);
        // Newly updated entries need their covers just like preloaded pages.
        _enqueueCovers(response.content, page, identity.key);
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
    } finally {
      if (_updateTokens[identity.key] == updateToken) {
        _updateTokens.remove(identity.key);
      }
    }
  }

  /// Stops the run for [identity] and forgets its cached data.
  Future<void> invalidate(FkListIdentity identity) async {
    _cancel(identity);
    _pausedLists.remove(identity.key);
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
    _pausedLists.clear();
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
    _coverOwner.clear();
    _coverWorkers = 0;
    _coverCurrentPage = 0;
    _foregroundListKey = null;
    _coverLoadedByList.clear();
    _coverFailedByList.clear();
    _coverMissingByList.clear();
    _coverCachedFoundByList.clear();
    _coverActiveByList.clear();
    _coverScanRunning.clear();
    _coverScanTokens.clear();
    _updateTokens.clear();
    _updateChecked.clear();
    _updateStates.clear();
    updateNotice.value = null;
    debugPrient('FkListCache cleared');
  }

  void dispose() {
    _disposed = true;
    clearAll();
  }

  /// The cache root changed: drop in-memory list slots and cover queues, then
  /// re-activate the current list so its covers are rescanned from the new
  /// root. Disk data is not deleted.
  void refreshAfterRootChange() {
    final key = _foregroundListKey;
    final identity = key == null ? null : FkListIdentity.fromKey(key);
    clearAll();
    if (identity != null) {
      startForeground(identity);
    }
  }

  void _cancel(FkListIdentity identity) {
    _cancelKey(identity.key);
    _updateChecked.remove(identity.key);
  }

  /// Cancels one list's page run without forgetting its cached data.
  void _cancelKey(String key) {
    _active.remove(key);
    final completer = _progress.remove(key);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    final identity = FkListIdentity.fromKey(key);
    final slot = identity == null ? null : store.peek(identity);
    if (slot != null) {
      slot.preload.running = false;
      slot.preload.requestStartedAt = null;
      slot.preload.requestingPage = 0;
      slot.preload.nextRequestAt = null;
    }
    _cancelUpdateCheck(key);
  }

  void _cancelUpdateCheck(String key) {
    if (_updateTokens.remove(key) == null) {
      return;
    }
    final identity = FkListIdentity.fromKey(key);
    final state = identity == null ? null : _updateStates[identity.key];
    if (state != null && state.running) {
      state
        ..phase = FkUpdateCheckPhase.failed
        ..error = '已切换到其他任务'
        ..finishedAt = DateTime.now();
    }
  }

  bool _isActive(String key, int token) => !_disposed && _active[key] == token;

  /// Queues covers for a page that is already cached on disk.
  void _enqueueCoversForCachedPage(FkSlot slot, int page) {
    final capacity = slot.pageSize > 0 ? slot.pageSize : browseComicPageSize;
    final from = (page - 1) * capacity;
    final entries = store.readRange(slot, from, capacity);
    if (entries.isEmpty) {
      return;
    }
    _enqueueCovers(
      [
        for (final entry in entries)
          if (!FkBlockList.instance.contains(entry.id)) entry.toComicSimple(),
      ],
      page,
      slot.identity.key,
    );
  }

  /// Queues the page's 3x4 covers for background caching.
  void _enqueueCovers(List<ComicSimple> comics, int page, String owner) {
    if (_disposed || comics.isEmpty) {
      return;
    }
    var changed = false;
    for (final comic in comics) {
      if (_enqueueCoverId(comic.id, owner)) {
        _coverPageOfComic[comic.id] = page;
        changed = true;
      }
    }
    if (changed) {
      store.revision.value++;
      _pumpCovers();
    }
  }

  bool _enqueueCoverId(int comicId, String owner) {
    if (comicId <= 0 ||
        FkBlockList.instance.contains(comicId) ||
        _coverPrefetched.contains(comicId) ||
        _coverFailed.contains(comicId) ||
        _coverQueued.contains(comicId)) {
      return false;
    }
    // Only the foreground list may grow the queue; a stale page run from a
    // list the user already left must not compete with the new preload task.
    if (_foregroundListKey != null && _foregroundListKey != owner) {
      return false;
    }
    // Keep the backlog bounded; the scan/next page run can enqueue again.
    if (_coverQueue.length > 1200) {
      return false;
    }
    _coverQueued.add(comicId);
    _coverOwner[comicId] = owner;
    _coverTracked.add(comicId);
    _coverQueue.add(comicId);
    return true;
  }

  void _pumpCovers() {
    if (_disposed) {
      return;
    }
    final limit = currentFkPreloadImageConcurrency();
    final retries = currentFkPreloadImageRetries();
    while (_coverWorkers < limit) {
      if (_coverQueue.isEmpty) {
        break;
      }
      final comicId = _coverQueue.removeFirst();
      final owner = _coverOwner[comicId] ?? _foregroundListKey ?? '';
      _coverWorkers++;
      _coverActiveByList[owner] = (_coverActiveByList[owner] ?? 0) + 1;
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
              _coverLoadedByList[owner] = (_coverLoadedByList[owner] ?? 0) + 1;
            })
            .catchError((Object error, StackTrace stackTrace) {
              debugPrient('cover prefetch $comicId failed: $error');
            })
            .whenComplete(() {
              _coverWorkers--;
              final active = (_coverActiveByList[owner] ?? 1) - 1;
              _coverActiveByList[owner] = active < 0 ? 0 : active;
              _coverQueued.remove(comicId);
              if (!ok) {
                if (attempt <= retries &&
                    _foregroundListKey == owner &&
                    _coverQueued.add(comicId)) {
                  // Retry at the head so failures clear first.
                  _coverQueue.addFirst(comicId);
                } else if (attempt > retries) {
                  _coverFailed.add(comicId);
                  _coverFailedByList[owner] =
                      (_coverFailedByList[owner] ?? 0) + 1;
                }
              }
              store.revision.value++;
              _pumpCovers();
            }),
      );
    }
  }

  /// Moves failed covers back to the head of the queue.
  ///
  /// With [identity], only that list's failures are requeued. Returns how many
  /// were requeued.
  int retryFailedCoverPrefetch({FkListIdentity? identity}) {
    if (_disposed || _coverFailed.isEmpty) {
      return 0;
    }
    final key = identity?.key;
    final failed = _coverFailed
        .where((id) => key == null || _coverOwner[id] == key)
        .toList(growable: false);
    if (failed.isEmpty) {
      return 0;
    }
    _coverFailed.removeAll(failed);
    if (key != null) {
      _coverFailedByList[key] = 0;
    } else {
      for (final listKey in _coverFailedByList.keys.toList(growable: false)) {
        _coverFailedByList[listKey] = 0;
      }
    }
    for (final comicId in failed.reversed) {
      _coverAttempts.remove(comicId);
      final owner = _coverOwner[comicId] ?? key ?? _foregroundListKey;
      if (owner == null || owner.isEmpty) {
        continue;
      }
      if (_coverQueued.add(comicId)) {
        _coverOwner[comicId] = owner;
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
        // Everything inside the window is cached, but the list itself may
        // still have uncached pages further on. Walk from page 1 so covers are
        // filled in and continue past the window until the list ends.
        firstMissing = 1;
      }
      final startPage = firstMissing;
      preload.targetPage = startPage + pages - 1;
      // The current list keeps preloading until it is complete: a failed page
      // is retried in place and, once a window is done, the run continues with
      // the next pages instead of stopping and requiring a manual retry.
      var page = startPage;
      while (_isActive(key, token)) {
        if (slot.total > 0 && (page - 1) * slot.pageSize >= slot.total) {
          preload.stopReason = '已到列表末尾';
          return;
        }
        if (page > preload.targetPage) {
          preload.targetPage = page + pages - 1;
          store.revision.value++;
        }
        if (store.coversFullPage(slot, page)) {
          // The page data is solidified, but its cover images may still be
          // missing from cache A after a restart.
          _enqueueCoversForCachedPage(slot, page);
          final length = slot.pageLengths[page];
          if (length == 0) {
            preload.stopReason = '已到列表末尾';
            return;
          }
          page++;
          continue;
        }
        final delivered = await _fetchPage(identity, slot, page, token);
        if (!_isActive(key, token)) {
          return;
        }
        if (!delivered) {
          // Pages are cached as contiguous runs, so jumping over a hole would
          // make every later page unreachable. Keep the run alive and retry the
          // same page after the configured retry interval.
          preload.stopReason = '第 $page 页请求失败，正在重试';
          store.revision.value++;
          final waited = await _sleep(
            Duration(seconds: currentFkPreloadRetryIntervalSeconds()),
            key,
            token,
            preload,
          );
          if (!waited) {
            return;
          }
          continue;
        }
        preload.succeeded++;
        preload.currentPage = page;
        _signal(key);
        store.revision.value++;
        final length = slot.pageLengths[page];
        if (length == 0) {
          preload.stopReason = '已到列表末尾';
          return;
        }
        page++;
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
        if (!_isActive(key, token)) {
          // Paused/cancelled while the request was in flight: do not write the
          // late payload, so a user-initiated pause really stops disk writes.
          return false;
        }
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
        _enqueueCovers(response.content, page, identity.key);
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
        final waited = await _sleep(
          Duration(seconds: currentFkPreloadRetryIntervalSeconds()),
          key,
          token,
          preload,
        );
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

/// Cover progress for one list's preload task.
class FkListCoverStats {
  const FkListCoverStats({
    required this.totalEntries,
    required this.cachedFound,
    required this.missing,
    required this.loaded,
    required this.failed,
    required this.pending,
    required this.active,
    required this.scanning,
  });

  /// Entries currently held by the list cache.
  final int totalEntries;

  /// Covers already present in cache A when the scan inspected them.
  final int cachedFound;

  /// Covers missing at scan time.
  final int missing;

  /// Covers downloaded by this task.
  final int loaded;

  /// Covers that failed after all retries in this task.
  final int failed;

  /// Covers waiting in the queue.
  final int pending;

  /// Covers downloading right now.
  final int active;

  /// True while the missing-cover scan is still running.
  final bool scanning;

  int get processed => loaded + failed;

  int get remaining {
    final left = missing - processed;
    return left < 0 ? 0 : left;
  }
}
