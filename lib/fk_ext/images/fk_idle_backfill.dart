import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:jmcomic3/basic/image_files.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

import '../list_cache/fk_list_cache.dart';
import '../local/fk_block_list.dart';
import '../local/fk_local_favorites.dart';
import '../tasks/fk_task_manager.dart';
import 'fk_comic_image_counts.dart';
import 'fk_image_activity.dart';
import 'fk_image_cache.dart';
import 'fk_image_cache_index.dart';

/// How the idle task decides whether it may run.
enum FkIdleMode {
  /// Original behaviour: run only while no preload / foreground download is
  /// active, or while the app is in the background.
  auto,

  /// Run whenever the cache root is writable, ignoring the idle check.
  resident,

  /// Do not run until the user starts it again.
  paused,
}

/// One favorite as shown in the idle task list.
class FkIdleFavoriteStats {
  const FkIdleFavoriteStats({
    required this.comicId,
    required this.name,
    required this.total,
    required this.required,
    required this.loaded,
    required this.failed,
    required this.simple,
    required this.scanning,
    required this.done,
  });

  final int comicId;
  final String name;

  /// Images in all chapters of this favorite.
  final int total;

  /// Images missing when this favorite was scanned for this task.
  final int required;

  /// Images downloaded by this task.
  final int loaded;

  /// Images that failed in this task.
  final int failed;
  final ComicBasic? simple;

  final bool scanning;
  final bool done;

  int get remaining {
    final left = required - loaded - failed;
    return left < 0 ? 0 : left;
  }
}

class FkIdleBackfillStats {
  const FkIdleBackfillStats({
    required this.running,
    required this.pausedByUser,
    required this.waiting,
    required this.done,
    required this.background,
    required this.waitReason,
    required this.favoritesDone,
    required this.favoritesTotal,
    required this.imagesLoaded,
    required this.imagesFailed,
    required this.elapsed,
    required this.note,
    required this.favorites,
    required this.startedAt,
    required this.priorityComicId,
    required this.mode,
    required this.computing,
  });

  final bool running;
  final bool pausedByUser;
  final bool waiting;
  final bool done;
  final bool background;
  final String waitReason;
  final int favoritesDone;
  final int favoritesTotal;
  final int imagesLoaded;
  final int imagesFailed;
  final Duration elapsed;
  final String note;
  final List<FkIdleFavoriteStats> favorites;
  final DateTime? startedAt;
  final int? priorityComicId;
  final FkIdleMode mode;

  /// True while the task list is being recomputed; rows should not be shown
  /// until the computation finishes.
  final bool computing;

  String get stateLabel {
    if (mode == FkIdleMode.paused) {
      return '已暂停';
    }
    if (waiting) {
      return '等待中';
    }
    if (computing) {
      return '计算中';
    }
    if (done) {
      return '已完成';
    }
    if (running) {
      return '运行中';
    }
    return '空闲';
  }
}

/// Idle task: preload the detail images of every favorite.
///
/// It runs when no preload task is executing, or whenever the app is in the
/// background (auto mode), or unconditionally (resident mode). The user can
/// pause it or move one favorite to the head of the task queue and start it
/// immediately. The favorites list is fully recomputed before it is shown.
class FkIdleBackfill with WidgetsBindingObserver {
  FkIdleBackfill._();

  static final FkIdleBackfill instance = FkIdleBackfill._();

  static const _pollInterval = Duration(seconds: 2);
  static const _pausePoll = Duration(milliseconds: 700);
  static const _rescanAfter = Duration(minutes: 10);
  static const _retryDelay = Duration(seconds: 5);
  static const _modeKey = 'fkIdleMode';

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final List<_IdleFavorite> _rows = <_IdleFavorite>[];

  Timer? _timer;
  bool _attached = false;
  bool _running = false;
  bool _modeRestored = false;
  FkIdleMode _mode = FkIdleMode.auto;
  bool _forceRun = false;
  bool _background = false;
  bool _done = false;
  bool _waiting = false;
  bool _computing = false;
  bool _computed = false;
  String _waitReason = '';
  DateTime? _startedAt;
  DateTime? _doneAt;
  int _favoritesDone = 0;
  int _imagesLoaded = 0;
  int _imagesFailed = 0;
  int? _priorityId;
  int _runToken = 0;

  bool get runningNow => _running;

  bool get waitingNow => _waiting;

  FkIdleMode get mode => _mode;

  FkIdleBackfillStats get stats => FkIdleBackfillStats(
    running: _running,
    pausedByUser: _mode == FkIdleMode.paused,
    waiting: _waiting,
    done: _done,
    background: _background,
    waitReason: _waitReason,
    favoritesDone: _favoritesDone,
    favoritesTotal: _rows.length,
    imagesLoaded: _imagesLoaded,
    imagesFailed: _imagesFailed,
    elapsed: _startedAt == null
        ? Duration.zero
        : DateTime.now().difference(_startedAt!),
    note: _done && _doneAt != null ? _summary : '',
    favorites: [for (final row in _rows) row.snapshot()],
    startedAt: _startedAt,
    priorityComicId: _priorityId,
    mode: _mode,
    computing: _computing,
  );

  String get _summary =>
      '收藏 ${_rows.length} 本 · 本次图片 $_imagesLoaded 张 · 失败 $_imagesFailed 张';

  void start() {
    if (_attached) {
      _maybeRun();
      return;
    }
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    FkLocalFavorites.instance.revision.addListener(_onFavoritesChanged);
    _syncRows();
    unawaited(_restoreMode());
    // Resolve the cache root so `_canRun` does not wait for a list page just
    // to learn where cached images live.
    unawaited(FkListCache.instance.init());
    unawaited(
      FkLocalFavorites.instance.init().then((_) {
        if (!_attached) {
          return;
        }
        _syncRows();
        _maybeRun();
      }),
    );
    _timer = Timer.periodic(_pollInterval, (_) => _maybeRun());
    _maybeRun();
  }

  void stop() {
    if (!_attached) {
      return;
    }
    _attached = false;
    _runToken++;
    _running = false;
    _computing = false;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
    FkLocalFavorites.instance.revision.removeListener(_onFavoritesChanged);
    _bump();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final background = state != AppLifecycleState.resumed;
    if (background == _background) {
      return;
    }
    _background = background;
    _bump();
    if (background) {
      _maybeRun();
    }
  }

  /// Cycles auto -> resident -> paused -> auto.
  void cycleMode() {
    switch (_mode) {
      case FkIdleMode.auto:
        setMode(FkIdleMode.resident);
      case FkIdleMode.resident:
        setMode(FkIdleMode.paused);
      case FkIdleMode.paused:
        setMode(FkIdleMode.auto);
    }
  }

  void setMode(FkIdleMode mode) {
    if (mode == _mode) {
      if (mode != FkIdleMode.paused) {
        _maybeRun();
      }
      return;
    }
    final resumed = _mode == FkIdleMode.paused;
    _mode = mode;
    unawaited(_persistMode());
    if (mode == FkIdleMode.paused) {
      _runToken++;
      _running = false;
      _computing = false;
      _waiting = false;
      _waitReason = '';
      _bump();
      return;
    }
    if (resumed) {
      // Starting again re-checks the whole task list before it is shown.
      _restartScan();
    } else {
      _bump();
      _maybeRun();
    }
  }

  /// Manual start: jumps to the head of the task queue and runs immediately.
  void resume() {
    if (_mode == FkIdleMode.paused) {
      setMode(FkIdleMode.auto);
    } else {
      _maybeRun();
    }
  }

  void pause() {
    setMode(FkIdleMode.paused);
  }

  /// Starts [comicId] immediately without changing the visible list order.
  ///
  /// Only the task statistics are reset; the cached detail payloads are reused
  /// (album/chapter requests still resolve from the interface cache).
  void startFavorite(int comicId) {
    final index = _rows.indexWhere((row) => row.comicId == comicId);
    if (index < 0) {
      return;
    }
    final row = _rows[index];
    if (row.scanning) {
      return;
    }
    row.resetTaskStats();
    _priorityId = comicId;
    _forceRun = true;
    if (_mode == FkIdleMode.paused) {
      _mode = FkIdleMode.auto;
      unawaited(_persistMode());
    }
    _done = false;
    _doneAt = null;
    _startedAt ??= DateTime.now();
    _bump();
    _maybeRun();
  }

  /// Recomputes the preloaded image count of every favorite from the actual
  /// cache contents, then updates the visible counts **in place**.
  ///
  /// Only the cached-image count is re-measured: the detail interface cache
  /// (album/chapter payloads) is important solidified data and is never
  /// cleared, and the scanned task list is not restarted.
  Future<void> refreshPreloadedCounts() async {
    await FkImageCacheIndex.instance.init();
    final ids = [for (final row in _rows) row.comicId];
    await FkImageCacheIndex.instance.recountComics(ids);
    var changed = false;
    for (final row in _rows) {
      if (FkComicImageCounts.instance.totalOf(row.comicId) <= 0) {
        // Read-only hydration from the already cached detail payloads.
        await FkComicImageCounts.instance.hydrateFromDetailCache(row.comicId);
      }
      final total = FkComicImageCounts.instance.totalOf(row.comicId);
      if (total <= 0) {
        continue;
      }
      final cached = FkImageCacheIndex.instance.preloadedOf(row.comicId);
      row.total = total;
      final required = total - cached;
      row.required = required < 0 ? 0 : required;
      if (row.required == 0) {
        row.done = true;
      }
      changed = true;
    }
    if (changed) {
      _favoritesDone = _rows.where((item) => item.done).length;
      _bump();
    }
    _maybeRun();
  }

  /// Restores auto/resident/paused from the previous launch.
  Future<void> _restoreMode() async {
    try {
      final raw = await methods.loadProperty(_modeKey);
      switch (raw.trim().toLowerCase()) {
        case 'resident':
          _mode = FkIdleMode.resident;
        case 'paused':
          _mode = FkIdleMode.paused;
        case 'auto':
          _mode = FkIdleMode.auto;
      }
    } catch (error) {
      debugPrient('idle mode restore failed: $error');
    } finally {
      _modeRestored = true;
      _bump();
      if (_attached) {
        _maybeRun();
      }
    }
  }

  Future<void> _persistMode() async {
    try {
      await methods.saveProperty(_modeKey, _mode.name);
    } catch (error) {
      debugPrient('idle mode save failed: $error');
    }
  }

  void _onFavoritesChanged() {
    _syncRows();
  }

  void _syncRows() {
    final comics = FkLocalFavorites.instance.allComics;
    final existing = <int, _IdleFavorite>{
      for (final row in _rows) row.comicId: row,
    };
    final next = <_IdleFavorite>[];
    for (final comic in comics) {
      final row =
          existing.remove(comic.id) ?? _IdleFavorite(comic.id, comic.name);
      row
        ..name = comic.name
        ..simple = comic;
      next.add(row);
    }
    _rows
      ..clear()
      ..addAll(next);
    // The favorite set changed: cancel the current run and recompute the whole
    // list (counts included) before showing it again.
    _runToken++;
    _running = false;
    _computing = false;
    _computed = false;
    _done = false;
    _doneAt = null;
    _favoritesDone = 0;
    for (final row in _rows) {
      row.resetTaskStats();
    }
    _bump();
    if (_attached) {
      _maybeRun();
    }
  }

  bool get _canRun {
    if (_forceRun) {
      return true;
    }
    if (FkListCache.instance.store.disk.rootPath == null) {
      return false;
    }
    if (_mode == FkIdleMode.resident) {
      return true;
    }
    if (!_background) {
      if (FkTaskManager.instance.preloadBusy) {
        return false;
      }
      if (FkImageActivity.instance.busy) {
        return false;
      }
    }
    return true;
  }

  String get _currentWaitReason {
    if (_mode == FkIdleMode.auto && !_background) {
      if (FkTaskManager.instance.preloadBusy) {
        return '等待预加载任务结束';
      }
      if (FkImageActivity.instance.busy) {
        return '等待前台图片下载结束';
      }
    }
    return '等待缓存目录可用';
  }

  void _maybeRun() {
    if (!_attached || !_modeRestored || _running || _mode == FkIdleMode.paused) {
      return;
    }
    if (_done) {
      final at = _doneAt;
      if (at != null && DateTime.now().difference(at) < _rescanAfter) {
        return;
      }
      _resetForRescan();
    }
    if (!_computed) {
      if (!_computing) {
        _startCompute();
      }
      return;
    }
    if (!_canRun) {
      if (!_waiting) {
        _waiting = true;
        _waitReason = _currentWaitReason;
        _bump();
      }
      return;
    }
    if (_waiting) {
      _waiting = false;
      _waitReason = '';
      _bump();
    }
    _running = true;
    _startedAt ??= DateTime.now();
    _bump();
    unawaited(_run());
  }

  void _startCompute() {
    final token = ++_runToken;
    _computing = true;
    _running = false;
    _bump();
    unawaited(_computeAll(token));
  }

  /// Scans every favorite first so the list appears with its counts already
  /// resolved, instead of showing half-computed rows.
  Future<void> _computeAll(int token) async {
    try {
      for (final row in List<_IdleFavorite>.of(_rows)) {
        if (!_alive(token)) {
          return;
        }
        if (!await _awaitCanRun(token)) {
          return;
        }
        if (!_alive(token)) {
          return;
        }
        try {
          await _scanRow(row, token);
        } catch (error) {
          debugPrient('idle favorite ${row.comicId} scan failed: $error');
          row.scanned = false;
        }
        if (!_alive(token)) {
          return;
        }
        _favoritesDone = _rows.where((item) => item.done).length;
        _bump();
      }
      _computed = true;
    } finally {
      if (token == _runToken) {
        _computing = false;
        _bump();
        if (_alive(token)) {
          _maybeRun();
        }
      }
    }
  }

  void _resetForRescan() {
    _done = false;
    _doneAt = null;
    _startedAt = null;
    _imagesLoaded = 0;
    _imagesFailed = 0;
    _favoritesDone = 0;
    _forceRun = false;
    _priorityId = null;
    for (final row in _rows) {
      row.resetTaskStats();
    }
    _computed = false;
    _bump();
  }

  /// Re-checks the task list from scratch (keeps the cached images/payloads).
  void _restartScan() {
    _done = false;
    _doneAt = null;
    _startedAt = null;
    _imagesLoaded = 0;
    _imagesFailed = 0;
    _favoritesDone = 0;
    _forceRun = false;
    _priorityId = null;
    for (final row in _rows) {
      row.resetTaskStats();
    }
    _computed = false;
    _computing = false;
    _bump();
    _maybeRun();
  }

  bool _alive(int token) =>
      _attached && token == _runToken && _mode != FkIdleMode.paused;

  Future<bool> _awaitCanRun(int token) async {
    while (_alive(token)) {
      if (_canRun) {
        if (_waiting) {
          _waiting = false;
          _waitReason = '';
          _bump();
        }
        return true;
      }
      if (!_waiting) {
        _waiting = true;
        _waitReason = _currentWaitReason;
        _bump();
      }
      await Future<void>.delayed(_pausePoll);
    }
    return false;
  }

  Future<void> _run() async {
    final token = ++_runToken;
    try {
      while (_alive(token)) {
        final pending = [
          for (final row in _rows)
            if (!row.done) row,
        ];
        if (pending.isEmpty) {
          _done = true;
          _doneAt = DateTime.now();
          _favoritesDone = _rows.length;
          _forceRun = false;
          _priorityId = null;
          _bump();
          return;
        }
        final priority = _priorityId;
        if (priority != null) {
          pending.sort((a, b) {
            final left = a.comicId == priority ? 0 : 1;
            final right = b.comicId == priority ? 0 : 1;
            return left.compareTo(right);
          });
        }
        for (final row in pending) {
          if (!_alive(token)) {
            return;
          }
          if (row.done) {
            continue;
          }
          if (!await _awaitCanRun(token)) {
            return;
          }
          await _processFavorite(row, token);
          if (row.comicId == _priorityId) {
            _priorityId = null;
            _forceRun = false;
          }
          _favoritesDone = _rows.where((item) => item.done).length;
          _bump();
          if (!_alive(token)) {
            return;
          }
        }
        if (_rows.every((row) => row.done)) {
          continue;
        }
        // Not everything could be loaded (failed downloads / album errors):
        // wait briefly and start another pass until every task is complete.
        await Future<void>.delayed(_retryDelay);
      }
    } catch (error, stack) {
      debugPrient('FkIdleBackfill crashed: $error\n$stack');
    } finally {
      if (token == _runToken) {
        _running = false;
        _waiting = false;
        _bump();
        if (_attached && _mode != FkIdleMode.paused && !_done) {
          Future<void>.delayed(const Duration(seconds: 1), _maybeRun);
        }
      }
    }
  }

  /// Resolves the total and the missing image list for [row] using the detail
  /// interface cache (album + chapter payloads), without downloading anything.
  Future<void> _scanRow(_IdleFavorite row, int token) async {
    if (FkBlockList.instance.contains(row.comicId)) {
      row.total = 0;
      row.required = 0;
      row.missing.clear();
      row.done = true;
      row.scanned = true;
      return;
    }
    // Fast path: when the recorded preloaded count already covers the known
    // total, the favorite is fully cached and needs no album/chapter scan.
    var knownTotal = FkComicImageCounts.instance.totalOf(row.comicId);
    if (knownTotal <= 0) {
      // Cheap first: learn the total from the detail payload cache if possible.
      await FkComicImageCounts.instance.hydrateFromDetailCache(row.comicId);
      knownTotal = FkComicImageCounts.instance.totalOf(row.comicId);
    }
    if (knownTotal > 0 &&
        FkImageCacheIndex.instance.preloadedOf(row.comicId) >= knownTotal) {
      row.total = knownTotal;
      row.required = 0;
      row.missing.clear();
      row.done = true;
      row.scanned = true;
      return;
    }
    final album = await methods.album(row.comicId);
    if (!_alive(token)) {
      return;
    }
    final chapterIds = album.series.isEmpty
        ? [album.initialReadableChapterId]
        : [for (final series in album.series) series.id];
    var total = 0;
    final missing = <({int chapterId, String name})>[];
    for (final chapterId in chapterIds) {
      if (!await _awaitCanRun(token)) {
        return;
      }
      if (chapterId <= 0) {
        continue;
      }
      final chapter = await methods.chapter(chapterId);
      if (!_alive(token)) {
        return;
      }
      total += chapter.images.length;
      var cachedInChapter = 0;
      for (final name in chapter.images) {
        final key = FkImageCache.pageKey(chapterId, name);
        if (await FkImageCache.instance.lookup(key) != null) {
          cachedInChapter++;
          continue;
        }
        missing.add((chapterId: chapterId, name: name));
      }
      FkImageCacheIndex.instance.rememberChapterPreloaded(
        comicId: row.comicId,
        chapterId: chapterId,
        cached: cachedInChapter,
      );
    }
    if (!_alive(token)) {
      return;
    }
    row.total = total;
    row.required = missing.length;
    row.missing
      ..clear()
      ..addAll(missing);
    row.done = missing.isEmpty;
    row.scanned = true;
    FkComicImageCounts.instance.remember(row.comicId, total);
  }

  Future<void> _processFavorite(_IdleFavorite row, int token) async {
    if (!row.scanned) {
      try {
        await _scanRow(row, token);
      } catch (error) {
        debugPrient('idle favorite ${row.comicId} scan failed: $error');
        if (_alive(token)) {
          row.failed++;
          _imagesFailed++;
          _bump();
        }
        return;
      }
      if (!_alive(token) || row.done) {
        return;
      }
    }
    if (row.done) {
      return;
    }
    row.scanning = true;
    _bump();
    try {
      final pages = List<({int chapterId, String name})>.of(row.missing);
      for (final page in pages) {
        if (!_alive(token)) {
          return;
        }
        if (!await _awaitCanRun(token)) {
          return;
        }
        final key = FkImageCache.pageKey(page.chapterId, page.name);
        if (await FkImageCache.instance.lookup(key) != null) {
          row.missing.remove(page);
          continue;
        }
        try {
          final path = await resolvePageImagePath(page.chapterId, page.name);
          if (!_alive(token)) {
            return;
          }
          if (!FkImageCache.instance.isCachePath(path)) {
            if (await FkImageCache.instance.lookup(key) == null) {
              await FkImageCache.instance.storeFromPath(key, path);
            }
          }
          row.missing.remove(page);
          row.loaded++;
          _imagesLoaded++;
        } catch (error) {
          if (!_alive(token)) {
            return;
          }
          debugPrient(
            'idle favorite ${row.comicId}/${page.chapterId}/${page.name} '
            'failed: $error',
          );
          row.failed++;
          _imagesFailed++;
        }
        _bump();
      }
      row.done = row.missing.isEmpty;
      if (row.done) {
        row.failed = 0;
      }
    } finally {
      row.scanning = false;
      _bump();
    }
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}

class _IdleFavorite {
  _IdleFavorite(this.comicId, this.name);

  final int comicId;
  String name;
  ComicBasic? simple;
  int total = 0;
  int required = 0;
  int loaded = 0;
  int failed = 0;
  bool scanning = false;
  bool done = false;
  bool scanned = false;
  final List<({int chapterId, String name})> missing =
      <({int chapterId, String name})>[];

  void resetTaskStats() {
    total = 0;
    required = 0;
    loaded = 0;
    failed = 0;
    done = false;
    scanned = false;
    missing.clear();
  }

  FkIdleFavoriteStats snapshot() => FkIdleFavoriteStats(
    comicId: comicId,
    name: name,
    total: total,
    required: required,
    loaded: loaded,
    failed: failed,
    simple: simple,
    scanning: scanning,
    done: done,
  );
}
