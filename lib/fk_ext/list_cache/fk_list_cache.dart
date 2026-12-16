import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

import 'fk_list_entry.dart';
import 'fk_list_identity.dart';
import 'fk_list_policy.dart';
import 'fk_list_sort.dart';
import 'fk_list_store.dart';

/// A sort-order problem worth showing to the user.
class FkSortAlert {
  const FkSortAlert({
    required this.identity,
    required this.page,
    required this.message,
  });

  final FkListIdentity identity;
  final int page;
  final String message;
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
class FkListCache {
  FkListCache({FkListStore? store}) : store = store ?? FkListStore();

  static final FkListCache instance = FkListCache();

  final FkListStore store;

  /// Replaced whenever there is an ordering problem to report.
  final ValueNotifier<FkSortAlert?> sortAlert = ValueNotifier(null);

  /// Repaint signal for debug dialogs (forwards the store revision).
  ValueNotifier<int> get revision => store.revision;

  final Map<String, int> _active = {};
  final Map<String, Completer<void>> _progress = {};
  int _token = 0;
  bool _disposed = false;

  Future<void> init() async {
    await store.init();
  }

  /// Requests `page` for [identity]. Never issues a backend call itself.
  Future<InnerComicPage> page(FkListIdentity identity, int page) async {
    await store.init();
    final slot = store.slot(identity);
    await store.ensureLoaded(slot);

    final capacity = slot.pageSize > 0 ? slot.pageSize : browseComicPageSize;
    final from = (page - 1) * capacity;
    var entries = store.readRange(slot, from, capacity);
    if (entries.length >= slot.expectedCount(page)) {
      slot.hits++;
      // Opening page 1 is the "refresh" trigger: the engine re-fetches it and
      // walks on from there, so newly published comics still appear.
      if (page == 1) {
        ensurePreload(identity);
      }
    } else {
      slot.misses++;
      ensurePreload(identity);
      if (slot.isEmpty) {
        // Nothing at all cached yet: the caller is the first paint, so it is
        // worth waiting for page 1 instead of flashing a status card.
        entries = await _waitForPage(slot, page, from, capacity);
      } else {
        // Something is cached, so show the preload status immediately and let
        // the user retry rather than blocking behind the 10 second throttle.
        throw StateError(_missMessage(slot, page));
      }
    }
    return InnerComicPage(
      total: slot.total,
      list: [for (final entry in entries) entry.toComicSimple()],
      redirectAid: page == 1 ? slot.redirectAid : null,
      // Re-read: the very first response may have corrected the page size, and
      // the pager uses this value to compute its page count.
      pageSize: slot.pageSize > 0 ? slot.pageSize : capacity,
    );
  }

  /// Starts the background fill if it is not already running for [identity].
  void ensurePreload(
    FkListIdentity identity, {
    int pages = fkPreloadPageCount,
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
    unawaited(_run(identity, token, pages));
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
    debugPrient('FkListCache cleared');
  }

  void dispose() {
    _disposed = true;
    clearAll();
    sortAlert.dispose();
  }

  void _cancel(FkListIdentity identity) {
    _active.remove(identity.key);
    final completer = _progress.remove(identity.key);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  bool _isActive(String key, int token) => !_disposed && _active[key] == token;

  void _signal(String key) {
    final completer = _progress.remove(key);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  Future<List<FkListEntry>> _waitForPage(
    FkSlot slot,
    int page,
    int from,
    int capacity,
  ) async {
    final key = slot.identity.key;
    final deadline = DateTime.now().add(fkCacheWaitTimeout);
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
      if (DateTime.now().isAfter(deadline)) {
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

  Future<void> _run(FkListIdentity identity, int token, int pages) async {
    final key = identity.key;
    final slot = store.slot(identity);
    final preload = slot.preload
      ..reset()
      ..running = true;
    store.revision.value++;

    try {
      // Resume at the first incomplete page, but when the head is cached and a
      // later run is still missing, do not spend a request re-fetching page 1.
      // If everything is cached the run starts at page 1, which refreshes the
      // top of the list so newly published comics show up.
      var startPage = 1;
      if (store.coversFullPage(slot, 1)) {
        for (var page = 2; page <= pages; page++) {
          if (!store.coversFullPage(slot, page)) {
            startPage = page;
            break;
          }
        }
      }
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
        if (page > startPage && store.coversFullPage(slot, page)) {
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
        final waited = await _sleep(fkSuccessDelay, key, token, preload);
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
      try {
        final response = await _call(identity, page);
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
        _reportSort(slot, page, response);
        return true;
      } catch (e) {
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

  void _reportSort(FkSlot slot, int page, ComicsResponse response) {
    // Only the sort modes that upstream orders by `addtime` are checked; likes,
    // views and the boards are ordered by their own metric, so an `addtime`
    // rule would report every one of their pages.
    if (!fkEnforcesAddtimeOrder(slot.identity.sort)) {
      return;
    }
    final offset = (page - 1) * slot.pageSize;
    final batch = <FkListEntry>[
      for (var i = 0; i < response.content.length; i++)
        FkListEntry.fromComic(response.content[i], rank: offset + i),
    ];
    final violations = findOrderViolations(batch);
    if (violations.isEmpty) {
      return;
    }
    final now = DateTime.now();
    final buffer = StringBuffer()
      ..writeln('排序异常：接口本页 addtime 未按降序返回')
      ..writeln('列表：${slot.identity.label}')
      ..writeln('键：${slot.identity.key}')
      ..writeln('页码：第 $page 页（起始 rank $offset，共 ${batch.length} 条）')
      ..writeln('页容量：${slot.pageSize} 总条数：${slot.total}')
      ..writeln('缓存段：${slot.segmentRanges()}')
      ..writeln(
        '时间：${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}',
      )
      ..writeln('以下为接口原始返回顺序中的越界处，共 ${violations.length} 处；')
      ..writeln('缓存已在本页内按 addtime 降序重排，故界面顺序与接口顺序不同。')
      ..writeAll(violations.take(8).map((v) => v.describe()), '\n');
    if (violations.length > 8) {
      buffer.write('\n… 其余 ${violations.length - 8} 处已省略');
    }
    final message = buffer.toString();
    slot.addSortLog(message);
    debugPrient(message);
    sortAlert.value = FkSortAlert(
      identity: slot.identity,
      page: page,
      message: message,
    );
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
