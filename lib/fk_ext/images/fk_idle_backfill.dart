import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:jmcomic3/basic/image_files.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/battery_optimization.dart';
import 'package:jmcomic3/configs/fk_preload_settings.dart';
import 'package:jmcomic3/configs/idle_keep_alive.dart';

import '../db/fk_local_dao.dart';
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
    required this.busy,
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

  /// True while this row is downloading its missing images.
  final bool busy;
  final bool done;

  /// True while the row is either being scanned or downloaded; the row's
  /// "start" action is hidden in that state.
  bool get executing => scanning || busy;

  int get remaining {
    final left = required - loaded;
    return left < 0 ? 0 : left;
  }
}

/// Download counters of one idle round.
///
/// A round covers every pending favorite at the time it starts and ends when
/// all of them are done. Work that appears afterwards starts a new round.
class FkIdleRoundStats {
  const FkIdleRoundStats({
    required this.number,
    required this.images,
    required this.bytes,
    required this.elapsed,
    required this.recentBytesPerSecond,
    required this.done,
  });

  /// 1-based round number within this launch.
  final int number;

  /// Images written into cache A by this round.
  final int images;

  /// Bytes written into cache A by this round.
  final int bytes;

  /// Time from the round start until it finished (or until now).
  final Duration elapsed;

  /// Network speed over the last few seconds; 0 once the round finished.
  final double recentBytesPerSecond;
  final bool done;

  double get bytesPerSecond {
    final milliseconds = elapsed.inMilliseconds;
    if (milliseconds <= 0) {
      return 0;
    }
    return bytes * 1000 / milliseconds;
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
    required this.rounds,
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

  /// True while the task list is being recomputed. Rows that cannot be
  /// confirmed as complete from the database are shown immediately with their
  /// pending state so the scan progress is visible.
  final bool computing;

  /// Idle download rounds of this launch, oldest first. The last entry can be
  /// the round that is still running.
  final List<FkIdleRoundStats> rounds;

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

  /// Finished rounds of this launch; the running round is kept separately so a
  /// round that downloads nothing can be dropped without leaving a gap.
  final List<_IdleRound> _rounds = <_IdleRound>[];
  _IdleRound? _currentRound;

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
  int? _priorityId;
  int _runToken = 0;
  int _pollTicks = 0;

  /// Foreground notification held while the idle task has pending work.
  bool _keepAliveRunning = false;
  bool _keepAlivePending = false;
  String _keepAliveTitle = '';
  String _keepAliveContent = '';
  DateTime? _keepAliveRetryAt;

  bool get runningNow => _running;

  bool get waitingNow => _waiting;

  FkIdleMode get mode => _mode;

  FkIdleBackfillStats get stats {
    // Rows appear as soon as their scan starts or finishes, so a long scan no
    // longer hides every favorite behind a single "computing" state.
    final visibleRows = [
      for (final row in _rows)
        if (row.shouldShow) row,
    ];
    final rounds = <_IdleRound>[..._rounds, ?_currentRound];
    final currentElapsed = rounds.isEmpty ? Duration.zero : rounds.last.elapsed;
    return FkIdleBackfillStats(
      running: _running,
      pausedByUser: _mode == FkIdleMode.paused,
      waiting: _waiting,
      done: _done,
      background: _background,
      waitReason: _waitReason,
      favoritesDone: visibleRows.where((row) => row.done).length,
      favoritesTotal: visibleRows.length,
      imagesLoaded: visibleRows.fold(
        0,
        (sum, row) => sum + row.loaded,
      ),
      imagesFailed: visibleRows.fold(
        0,
        (sum, row) => sum + row.failed,
      ),
      elapsed: currentElapsed,
      note: _done && _doneAt != null ? _summary : '',
      favorites: [for (final row in visibleRows) row.snapshot()],
      startedAt: _startedAt,
      priorityComicId: _priorityId,
      mode: _mode,
      computing: _computing,
      rounds: [for (final round in rounds) round.snapshot()],
    );
  }

  String get _summary {
    final visible = [
      for (final row in _rows)
        if (row.shouldShow) row,
    ];
    final loaded = visible.fold(0, (sum, row) => sum + row.loaded);
    final failed = visible.fold(0, (sum, row) => sum + row.failed);
    return '收藏 ${visible.length} 本 · 本次图片 $loaded 张 · 失败 $failed 张';
  }

  void start() {
    if (_attached) {
      _maybeRun();
      return;
    }
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    FkLocalFavorites.instance.revision.addListener(_onFavoritesChanged);
    idleKeepAliveEvent.subscribe(_onKeepAliveConfig);
    _syncRows();
    unawaited(_restoreMode());
    // Resolve the cache root so `_canRun` does not wait for a list page just
    // to learn where cached images live.
    unawaited(FkListCache.instance.init());
    unawaited(refreshFkBatteryStatus());
    unawaited(
      FkLocalFavorites.instance.init().then((_) {
        if (!_attached) {
          return;
        }
        _syncRows();
        _maybeRun();
      }),
    );
    _timer = Timer.periodic(_pollInterval, (_) {
      _pollTicks++;
      // Re-read the power state regularly so turning Battery Saver off while
      // the app stays in the background resumes the task on its own.
      if (_pollTicks % 15 == 0) {
        unawaited(refreshFkBatteryStatus());
      }
      _syncCurrentRoundLogIfDue();
      _maybeRun();
    });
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
    final round = _currentRound;
    if (round != null) {
      // Persist the final numbers of the round the detached task was filling.
      if (round.images > 0 || round.bytes > 0) {
        _syncRoundLog(round, finished: true);
      } else {
        _deleteRoundLog(round);
      }
    }
    WidgetsBinding.instance.removeObserver(this);
    FkLocalFavorites.instance.revision.removeListener(_onFavoritesChanged);
    idleKeepAliveEvent.unsubscribe(_onKeepAliveConfig);
    _stopKeepAlive();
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
    // The power state decides whether background requests are even possible.
    unawaited(
      refreshFkBatteryStatus().then((_) {
        if (_attached) {
          _bump();
          _maybeRun();
        }
      }),
    );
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
      // Do not let a long manual pause inflate this round's elapsed time.
      _currentRound?.pause();
      final round = _currentRound;
      if (round != null) {
        _syncRoundLog(round);
      }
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
  /// The per-run counters are kept: clicking "start" must not drop this
  /// session's loaded/failed numbers back to zero. Only the queue position is
  /// changed; the cached detail payloads are reused (album/chapter requests
  /// still resolve from the interface cache).
  void startFavorite(int comicId) {
    final index = _rows.indexWhere((row) => row.comicId == comicId);
    if (index < 0) {
      return;
    }
    final row = _rows[index];
    if (row.scanning || row.loading || row.done) {
      return;
    }
    // The dialog hides the action while the idle task is executing; guard the
    // callback too so a stale tap cannot reorder a running pass.
    if (_computing || _running) {
      return;
    }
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
      // Do not touch `required` here: it was frozen when the favorite first
      // entered the task list. Refresh only re-counts how much of that fixed
      // requirement has been satisfied (including downloads made by the detail
      // page or any other path).
      if (row.initialCached != null) {
        row.loaded = (cached - row.initialCached!)
            .clamp(0, row.required)
            .toInt();
        row.done = cached >= total;
        if (row.done) {
          row.failed = 0;
        }
      }
      changed = true;
    }
    if (changed) {
      _bump();
    }
    _maybeRun();
  }

  /// Puts one favorite back into the idle queue after a detail-page check
  /// found that its recorded "complete" marker is stale.
  void recheckComic(int comicId) {
    _IdleFavorite? row;
    for (final item in _rows) {
      if (item.comicId == comicId) {
        row = item;
        break;
      }
    }
    if (row == null) {
      return;
    }
    if (_running || _computing) {
      // Cancel the current pass so its finally block cannot overwrite
      // `_computed = false` with a completed scan that still trusts the old
      // "done" rows.
      _runToken++;
      _running = false;
      _computing = false;
      _waiting = false;
    }
    row.resetTaskStats(clearBaseline: true);
    _done = false;
    _doneAt = null;
    _computed = false;
    _bump();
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
      final existingRow = existing.remove(comic.id);
      final row = existingRow ?? _IdleFavorite(comic.id, comic.name);
      if (existingRow == null && FkImageCacheIndex.instance.loaded) {
        // Freeze the "already cached" baseline when the favorite first enters
        // the idle task list, so images fetched later by the detail page count
        // towards this task's loaded total.
        final cached = FkImageCacheIndex.instance.preloadedOf(comic.id);
        final stored = FkImageCacheIndex.instance.imageTotalOf(comic.id);
        final total = stored > 0 ? stored : comic.imageCount;
        row.initialCached = cached;
        row.total = total;
        if (total > 0) {
          row.required = (total - cached).clamp(0, total).toInt();
          row.requiredFixed = true;
        }
      }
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
    for (final row in _rows) {
      row.resetTaskStats();
    }
    _confirmCompleteFromIndex();
    _bump();
    if (_attached) {
      _maybeRun();
    }
  }

  /// Confirms favorites that the database already records as fully cached.
  ///
  /// The recorded totals/counts are trusted exactly like the per-row shortcut
  /// in [_doScanRow], but synchronously: complete favorites disappear from the
  /// visible task list immediately, while everything else stays visible in the
  /// "pending scan" state until its scan finishes.
  void _confirmCompleteFromIndex() {
    if (!FkImageCacheIndex.instance.loaded) {
      return;
    }
    for (final row in _rows) {
      final total = FkImageCacheIndex.instance.imageTotalOf(row.comicId);
      if (total <= 0) {
        continue;
      }
      final cached = FkImageCacheIndex.instance.preloadedOf(row.comicId);
      if (cached < total) {
        continue;
      }
      row.total = total;
      row.initialCached ??= cached;
      if (!row.requiredFixed) {
        row.required = (total - row.initialCached!)
            .clamp(0, total)
            .toInt();
        row.requiredFixed = true;
      }
      row.loaded = (cached - row.initialCached!)
          .clamp(0, row.required)
          .toInt();
      row.failed = 0;
      row.done = true;
      row.scanned = true;
      row.missing.clear();
    }
  }

  /// Battery Saver denies network access to background apps that are not on
  /// the power-save allowlist. A running keep-alive foreground service lifts
  /// that restriction, so the task may continue in that case.
  bool get _backgroundNetworkBlocked =>
      _background &&
      fkBatteryStatus.value.blocksBackgroundNetwork &&
      !_keepAliveRunning;

  bool get _hasPendingWork => _computing || _rows.any((row) => !row.done);

  /// Starts/stops the foreground notification that keeps background network
  /// available.
  ///
  /// It follows the activation toggle: turning it on starts the service right
  /// away (even while the app is in the foreground), and it closes as soon as
  /// there is no pending idle work, the task is paused, or the toggle is turned
  /// off. Starting from the foreground also avoids the Android 12+ restriction
  /// on starting foreground services from the background.
  void _syncKeepAlive() {
    if (!_attached) {
      return;
    }
    final wanted =
        idleKeepAliveEnabled() &&
        _mode != FkIdleMode.paused &&
        _hasPendingWork;
    final title = idleKeepAliveTitle();
    final content = idleKeepAliveContent();
    // Re-issue the start so changed notification texts are applied.
    if (wanted &&
        _keepAliveRunning &&
        (_keepAliveTitle != title || _keepAliveContent != content)) {
      _keepAliveRunning = false;
    }
    if (wanted == _keepAliveRunning || _keepAlivePending) {
      return;
    }
    final retryAt = _keepAliveRetryAt;
    if (wanted && retryAt != null && DateTime.now().isBefore(retryAt)) {
      return;
    }
    _keepAlivePending = true;
    unawaited(
      (wanted
              ? methods.androidStartIdleKeepAlive(title, content)
              : methods.androidStopIdleKeepAlive())
          .then((_) {
            _keepAliveRunning = wanted;
            _keepAliveTitle = wanted ? title : '';
            _keepAliveContent = wanted ? content : '';
            _keepAliveRetryAt = null;
            _bump();
            if (wanted) {
              _maybeRun();
            }
          })
          .catchError((Object error) {
            _keepAliveRunning = false;
            _keepAliveTitle = '';
            _keepAliveContent = '';
            // Do not hammer the platform when it keeps refusing the service.
            _keepAliveRetryAt = DateTime.now().add(const Duration(seconds: 30));
            debugPrient('idle keep-alive failed: $error');
          })
          .whenComplete(() {
            _keepAlivePending = false;
          }),
    );
  }

  void _stopKeepAlive() {
    _keepAliveRunning = false;
    _keepAlivePending = false;
    _keepAliveTitle = '';
    _keepAliveContent = '';
    _keepAliveRetryAt = null;
    unawaited(
      methods.androidStopIdleKeepAlive().catchError((Object error) {
        debugPrient('idle keep-alive stop failed: $error');
      }),
    );
  }

  void _onKeepAliveConfig(_) {
    if (!_attached) {
      return;
    }
    _keepAliveRetryAt = null;
    _bump();
    _syncKeepAlive();
  }

  bool get _canRun {
    // Battery Saver denies network access to background apps that are not on
    // the power-save allowlist; attempting requests would only fail them.
    if (_backgroundNetworkBlocked) {
      return false;
    }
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
    if (_backgroundNetworkBlocked) {
      return idleKeepAliveEnabled()
          ? '后台网络受限，正在启动前台保活'
          : '省电模式已禁止后台联网，请在空闲任务中激活后台保活或允许忽略电池优化';
    }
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
      // `_done` only means every row finished, so a rescan would find nothing
      // to retry. Skip it until the row list actually changes (for example a
      // new favorite), otherwise the task loop would re-scan forever and the
      // keep-alive notification would reappear every few seconds.
      if (!_rows.any((row) => !row.done)) {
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
    _beginRound();
    _currentRound?.resume();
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

  /// Scans the favorites with a bounded worker pool (see the "空闲任务扫描
  /// 并发数" setting); each row is shown as soon as it is done.
  Future<void> _computeAll(int token) async {
    try {
      final queue = List<_IdleFavorite>.of(_rows);
      final cursor = _ScanCursor(queue.length);
      final concurrency =
          currentFkIdleScanConcurrency().clamp(1, 16).toInt();
      await Future.wait([
        for (var i = 0; i < concurrency; i++)
          _scanWorker(queue, cursor, token),
      ]);
      if (_alive(token)) {
        _computed = true;
      }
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

  Future<void> _scanWorker(
    List<_IdleFavorite> queue,
    _ScanCursor cursor,
    int token,
  ) async {
    while (_alive(token)) {
      final index = cursor.take();
      if (index >= queue.length) {
        return;
      }
      final row = queue[index];
      if (row.done && row.scanned) {
        // Confirmed complete from the database: no album/chapter request and
        // no per-image check is needed.
        continue;
      }
      if (!await _awaitCanRun(token)) {
        return;
      }
      try {
        await _scanRow(row, token);
      } catch (error) {
        debugPrient('idle favorite ${row.comicId} scan failed: $error');
        row.scanned = false;
        if (_alive(token)) {
          // Keep the row visible so the failure is not silently dropped.
          row.failed++;
        }
      }
      if (!_alive(token)) {
        return;
      }
      _bump();
    }
  }

  void _resetForRescan() {
    _done = false;
    _doneAt = null;
    _startedAt = null;
    _forceRun = false;
    _priorityId = null;
    for (final row in _rows) {
      row.resetTaskStats();
    }
    _confirmCompleteFromIndex();
    _computed = false;
    _bump();
  }

  /// Re-checks the task list from scratch (keeps the cached images/payloads).
  void _restartScan() {
    _done = false;
    _doneAt = null;
    _startedAt = null;
    _forceRun = false;
    _priorityId = null;
    for (final row in _rows) {
      row.resetTaskStats();
    }
    _confirmCompleteFromIndex();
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
          _finishRound();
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

  /// Runs [_doScanRow] while marking the row as executing, so the dialog can
  /// show a spinner and hide the row's "start" action.
  Future<void> _scanRow(_IdleFavorite row, int token) async {
    row.scanning = true;
    _bump();
    try {
      await _doScanRow(row, token);
    } finally {
      row.scanning = false;
      _bump();
    }
  }

  /// Resolves the total and the missing image list for [row] using the detail
  /// interface cache (album + chapter payloads) and mirrored download files,
  /// without downloading anything.
  Future<void> _doScanRow(_IdleFavorite row, int token) async {
    if (FkBlockList.instance.contains(row.comicId)) {
      row.total = 0;
      row.required = 0;
      row.requiredFixed = true;
      row.loaded = 0;
      row.failed = 0;
      row.missing.clear();
      row.done = true;
      row.scanned = true;
      return;
    }
    // Details already marked complete in the database are skipped entirely.
    // Entering the detail page re-measures the actual cache (recountComic) and
    // calls recheckComic when the recorded count no longer matches, so a stale
    // marker is corrected there instead of paying a full scan for every
    // favorite on each idle computation.
    var markedTotal = FkImageCacheIndex.instance.imageTotalOf(row.comicId);
    var markedCached = FkImageCacheIndex.instance.preloadedOf(row.comicId);
    if (markedTotal <= 0) {
      // Learn the total from the already cached detail payloads (no network)
      // so a complete favorite can take the shortcut from the next run on.
      await FkComicImageCounts.instance.hydrateFromDetailCache(
        row.comicId,
        requireComplete: true,
      );
      if (!_alive(token)) {
        return;
      }
      markedTotal = FkImageCacheIndex.instance.imageTotalOf(row.comicId);
      markedCached = FkImageCacheIndex.instance.preloadedOf(row.comicId);
    }
    if (markedTotal > 0 && markedCached >= markedTotal) {
      row.total = markedTotal;
      if (row.initialCached == null) {
        row.initialCached = markedCached;
        row.required = 0;
        row.requiredFixed = true;
      } else if (!row.requiredFixed) {
        row.required = (markedTotal - row.initialCached!)
            .clamp(0, markedTotal)
            .toInt();
        row.requiredFixed = true;
      }
      row.loaded = (markedCached - row.initialCached!)
          .clamp(0, row.required)
          .toInt();
      row.missing.clear();
      row.done = true;
      row.scanned = true;
      return;
    }
    // Resolve the cache root once so the per-image checks below can use the
    // synchronous lookup without awaiting the resolver for every file.
    await FkImageCache.instance.ensureReadyRoot();
    if (!_alive(token)) {
      return;
    }
    final album = await methods.album(row.comicId);
    if (!_alive(token)) {
      return;
    }
    final chapterIds = <int>{
      album.id,
      if (album.series.isEmpty) album.initialReadableChapterId,
      for (final series in album.series) series.id,
    }.where((id) => id > 0).toList(growable: false);
    var downloaded = false;
    try {
      final download = await methods.downloadAlbumById(row.comicId);
      downloaded = download?.isDownloaded ?? false;
    } catch (_) {
      downloaded = false;
    }
    if (!_alive(token)) {
      return;
    }
    var total = 0;
    var cachedBefore = 0;
    var chaptersComplete = true;
    var lookups = 0;
    final missing = <_IdleMissing>[];
    for (final chapterId in chapterIds) {
      if (!await _awaitCanRun(token)) {
        return;
      }
      // A chapter already marked as fully cached needs neither its payload nor
      // a per-image disk check: trust the chapter-level counter recorded by a
      // previous scan / detail-page recount.
      final markedChapterTotal =
          FkImageCacheIndex.instance.chapterImageTotalOf(chapterId);
      final markedChapterCached = FkImageCacheIndex.instance.chapterPreloadedOf(
        row.comicId,
        chapterId,
      );
      if (markedChapterTotal > 0 && markedChapterCached >= markedChapterTotal) {
        total += markedChapterTotal;
        cachedBefore += markedChapterTotal;
        continue;
      }
      List<String> names;
      var chapterLoaded = false;
      var chapterComplete = false;
      try {
        final chapter = await methods.chapter(chapterId);
        names = List<String>.from(chapter.images);
        chapterLoaded = true;
        chapterComplete = true;
      } catch (error) {
        debugPrient(
          'idle favorite ${row.comicId} chapter $chapterId load failed: '
          '$error',
        );
        names = <String>[];
      }
      if (!_alive(token)) {
        return;
      }
      // Downloaded albums expose their own image names and local paths. Prefer
      // the chapter's full image list, but fill in local copies so idle can
      // mirror files when the online page endpoint is unavailable. When the
      // online chapter payload cannot be loaded, fall back to the download
      // list as the authoritative set.
      final localPaths = <String, String>{};
      if (downloaded) {
        try {
          final downloads = await methods.dlImageByChapterId(chapterId);
          if (!chapterLoaded && downloads.isNotEmpty) {
            names = [for (final image in downloads) image.name];
            chapterComplete = true;
          }
          for (final image in downloads) {
            final path = image.localPath?.trim();
            if (path != null && path.isNotEmpty) {
              localPaths[image.name] = path;
            }
          }
        } catch (_) {
          // The album reports downloaded but the backend has no per-image
          // listing for this chapter; fall back to online.
        }
      }
      if (!_alive(token)) {
        return;
      }
      if (!chapterComplete) {
        chaptersComplete = false;
      }
      if (names.isEmpty) {
        continue;
      }
      total += names.length;
      var cachedInChapter = 0;
      for (final name in names) {
        lookups++;
        final key = FkImageCache.pageKey(chapterId, name);
        // Synchronous stat: the scan only needs existence + non-empty length,
        // and avoiding two awaits per image is what makes big favorites finish.
        if (FkImageCache.instance.lookupSync(key) != null) {
          cachedInChapter++;
          cachedBefore++;
        } else {
          missing.add(
            _IdleMissing(
              chapterId: chapterId,
              name: name,
              localPath: localPaths[name],
            ),
          );
        }
        // Keep the UI responsive while a large chapter is being checked.
        if (lookups % 100 == 0) {
          await Future<void>.delayed(Duration.zero);
          if (!_alive(token)) {
            return;
          }
        }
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
    // The amount that needs loading is frozen the first time a complete scan
    // is available. Earlier incomplete scans only provide a provisional value.
    // `loaded` always measures against the baseline captured when the favorite
    // entered the task list, so detail-page downloads count too.
    if (row.initialCached == null) {
      row.initialCached = cachedBefore;
    }
    if (chaptersComplete && total > 0) {
      if (!row.requiredFixed) {
        row.required = (total - row.initialCached!)
            .clamp(0, total)
            .toInt();
        row.requiredFixed = true;
      }
    } else if (!row.requiredFixed) {
      row.required = (total - row.initialCached!)
          .clamp(0, total)
          .toInt();
    }
    row.loaded = (cachedBefore - row.initialCached!)
        .clamp(0, row.required)
        .toInt();
    row.missing
      ..clear()
      ..addAll(missing);
    row.done = missing.isEmpty;
    row.scanned = true;
    if (chaptersComplete && total > 0) {
      // Only a complete count is persisted: storing a partial sum would let the
      // "already complete" shortcut mark this favorite as done forever.
      FkComicImageCounts.instance.remember(row.comicId, total);
    }
  }

  Future<void> _processFavorite(_IdleFavorite row, int token) async {
    if (!row.scanned) {
      try {
        await _scanRow(row, token);
      } catch (error) {
        debugPrient('idle favorite ${row.comicId} scan failed: $error');
        if (_alive(token)) {
          row.failed++;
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
    row.loading = true;
    _bump();
    try {
      final pages = List<_IdleMissing>.of(row.missing);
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
        // Resident mode runs even while a detail/reader download is active.
        // Yield while foreground images are being fetched so the shared image
        // queue/backend limits do not make the idle task fail continuously.
        while (_alive(token) && FkImageActivity.instance.busy) {
          await Future<void>.delayed(_pausePoll);
        }
        if (!_alive(token)) {
          return;
        }
        try {
          final path = await _resolveIdleImage(page);
          if (!_alive(token)) {
            return;
          }
          if (!FkImageCache.instance.isCachePath(path)) {
            if (await FkImageCache.instance.lookup(key) == null) {
              final storedPath = await FkImageCache.instance.storeFromPath(
                key,
                path,
              );
              if (storedPath != null) {
                _noteRoundImage(storedPath);
              }
            }
          }
          row.missing.remove(page);
          row.loaded = (row.loaded + 1).clamp(0, row.required);
        } catch (error) {
          if (!_alive(token)) {
            return;
          }
          debugPrient(
            'idle favorite ${row.comicId}/${page.chapterId}/${page.name} '
            'failed: $error',
          );
          row.failed++;
        }
        _bump();
      }
      row.done = row.missing.isEmpty;
      if (row.done) {
        row.failed = 0;
      }
    } finally {
      row.loading = false;
      _bump();
    }
  }

  /// Prefer a downloaded local file (like the detail page), then fall back to
  /// the online page endpoint.
  Future<String> _resolveIdleImage(_IdleMissing page) async {
    final local = page.localPath?.trim();
    if (local != null && local.isNotEmpty) {
      try {
        return await resolvePageImagePath(
          page.chapterId,
          page.name,
          localPath: local,
          localOnly: true,
        );
      } catch (error) {
        debugPrient(
          'idle local image ${page.chapterId}/${page.name} unavailable: '
          '$error',
        );
      }
    }
    return resolvePageImagePath(page.chapterId, page.name);
  }

  /// Opens the download-statistics round that the next run will fill.
  void _beginRound() {
    if (_currentRound != null) {
      return;
    }
    final round = _IdleRound(_rounds.length + 1);
    _currentRound = round;
    _syncRoundLog(round);
  }

  /// Closes the running round once every pending favorite is done.
  void _finishRound() {
    final round = _currentRound;
    if (round == null) {
      return;
    }
    round.finishedAt = DateTime.now();
    _currentRound = null;
    // A pass that wrote nothing (for example every row turned out to be cached
    // already) is not interesting and must not shift the numbering.
    if (round.images > 0 || round.bytes > 0) {
      _syncRoundLog(round, finished: true);
      _rounds.add(round);
    } else {
      _deleteRoundLog(round);
    }
  }

  /// Persists the round log at most once a minute while the round is running.
  void _syncCurrentRoundLogIfDue() {
    final round = _currentRound;
    if (round == null) {
      return;
    }
    final syncedAt = round.logSyncedAt;
    if (syncedAt != null &&
        DateTime.now().difference(syncedAt) < const Duration(minutes: 1)) {
      return;
    }
    _syncRoundLog(round);
  }

  /// Writes/updates the database row of [round] as a pure log entry; failure
  /// never affects the idle task itself.
  void _syncRoundLog(_IdleRound round, {bool finished = false}) {
    final dao = FkLocalDao.instance;
    var id = round.dbId;
    if (id == null) {
      id = dao.createIdleRound(round.number, round.startedAt);
      if (id <= 0) {
        round.logSyncedAt = DateTime.now();
        return;
      }
      round.dbId = id;
    }
    dao.updateIdleRound(
      id,
      images: round.images,
      bytes: round.bytes,
      elapsed: round.elapsed,
      endedAt: finished ? DateTime.now() : null,
    );
    round.logSyncedAt = DateTime.now();
  }

  void _deleteRoundLog(_IdleRound round) {
    final id = round.dbId;
    if (id != null) {
      FkLocalDao.instance.deleteIdleRound(id);
    }
  }

  /// Records one image that this round actually wrote into cache A, using the
  /// size of the stored file as the transferred byte count.
  void _noteRoundImage(String cachePath) {
    final round = _currentRound;
    if (round == null) {
      return;
    }
    var bytes = 0;
    try {
      bytes = File(cachePath).lengthSync();
    } catch (error) {
      debugPrient('idle round image size failed: $error');
    }
    round.noteImage(bytes);
  }

  void _bump() {
    revision.value = revision.value + 1;
    // Only keeps the already running notification in sync; when the toggle is
    // off there is nothing to start or stop here.
    if (idleKeepAliveEnabled()) {
      _syncKeepAlive();
    }
  }
}

/// One full idle pass. Numbers are only kept for rounds that wrote at least
/// one image into cache A.
class _IdleRound {
  _IdleRound(this.number);

  static const _recentWindow = Duration(seconds: 5);

  final int number;
  final DateTime startedAt = DateTime.now();
  DateTime? finishedAt;
  DateTime? _pausedAt;
  Duration _pausedTotal = Duration.zero;
  int images = 0;
  int bytes = 0;

  /// Database row of this round; null until the insert succeeded.
  int? dbId;

  /// Last time the row was written, used for the once-a-minute log update.
  DateTime? logSyncedAt;

  /// Recent image writes used to estimate the live network speed.
  final List<_IdleByteSample> _recent = <_IdleByteSample>[];

  void noteImage(int size) {
    images++;
    bytes += size;
    final now = DateTime.now();
    _recent.add(_IdleByteSample(now, size));
    _pruneRecent(now);
  }

  void _pruneRecent(DateTime now) {
    final cutoff = now.subtract(_recentWindow);
    _recent.removeWhere((sample) => sample.at.isBefore(cutoff));
  }

  /// Bytes per second over the last few seconds (0 after the round ended).
  double get recentBytesPerSecond {
    if (finishedAt != null) {
      return 0;
    }
    final now = DateTime.now();
    _pruneRecent(now);
    if (_recent.isEmpty) {
      return 0;
    }
    var total = 0;
    for (final sample in _recent) {
      total += sample.bytes;
    }
    final span = now.difference(_recent.first.at).inMilliseconds;
    final milliseconds = span < 1000 ? 1000 : span;
    return total * 1000 / milliseconds;
  }

  /// Freezes the elapsed time while the idle task is paused by the user.
  void pause() {
    if (_pausedAt == null && finishedAt == null) {
      _pausedAt = DateTime.now();
    }
  }

  void resume() {
    final pausedAt = _pausedAt;
    if (pausedAt != null) {
      _pausedTotal += DateTime.now().difference(pausedAt);
      _pausedAt = null;
    }
  }

  Duration get elapsed {
    final end = finishedAt ?? _pausedAt ?? DateTime.now();
    final duration = end.difference(startedAt) - _pausedTotal;
    return duration.isNegative ? Duration.zero : duration;
  }

  FkIdleRoundStats snapshot() => FkIdleRoundStats(
    number: number,
    images: images,
    bytes: bytes,
    elapsed: elapsed,
    recentBytesPerSecond: recentBytesPerSecond,
    done: finishedAt != null,
  );
}

class _IdleByteSample {
  const _IdleByteSample(this.at, this.bytes);

  final DateTime at;
  final int bytes;
}

class _IdleFavorite {
  _IdleFavorite(this.comicId, this.name);

  final int comicId;
  String name;
  ComicBasic? simple;
  int total = 0;
  int required = 0;

  /// True once [required] has been frozen for this task-list entry.
  bool requiredFixed = false;

  /// Cached images when this favorite first entered the task list. `loaded` is
  /// measured against it so images fetched by the detail page (or anything
  /// else) also count towards this task.
  int? initialCached;
  int loaded = 0;
  int failed = 0;
  bool scanning = false;

  /// True while this row's missing images are being downloaded.
  bool loading = false;
  bool done = false;
  bool scanned = false;
  final List<_IdleMissing> missing = <_IdleMissing>[];

  /// Hide favorites that were already fully cached before this launch.
  ///
  /// Keep rows that still need work, are being processed, or were completed by
  /// this session (loaded/failed counters are per launch). A row that has not
  /// been scanned yet is shown right away in its "pending scan" state, so the
  /// list always shows what the computation still has to look at.
  bool get shouldShow =>
      scanning ||
      loading ||
      !done ||
      required > 0 ||
      loaded > 0 ||
      failed > 0 ||
      missing.isNotEmpty;

  void resetTaskStats({bool clearBaseline = false}) {
    if (clearBaseline) {
      total = 0;
      required = 0;
      requiredFixed = false;
      initialCached = null;
    }
    loaded = 0;
    failed = 0;
    done = false;
    scanned = false;
    scanning = false;
    loading = false;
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
    busy: loading,
    done: done,
  );
}

/// Hands out the next favorite index to each scan worker.
class _ScanCursor {
  _ScanCursor(this._length);

  final int _length;
  int _next = 0;

  int take() {
    if (_next >= _length) {
      return _length;
    }
    final value = _next;
    _next++;
    return value;
  }
}

/// One image still missing from cache A, with an optional downloaded copy.
class _IdleMissing {
  const _IdleMissing({
    required this.chapterId,
    required this.name,
    this.localPath,
  });

  final int chapterId;
  final String name;
  final String? localPath;
}
