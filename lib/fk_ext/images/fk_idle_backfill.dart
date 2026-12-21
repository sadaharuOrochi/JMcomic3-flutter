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

  String get stateLabel {
    if (pausedByUser) {
      return '已暂停';
    }
    if (done) {
      return '已完成';
    }
    if (waiting) {
      return '等待中';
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
/// background. The user can pause it, resume it, or move one favorite to the
/// head of the task queue and start it immediately.
class FkIdleBackfill with WidgetsBindingObserver {
  FkIdleBackfill._();

  static final FkIdleBackfill instance = FkIdleBackfill._();

  static const _pollInterval = Duration(seconds: 2);
  static const _pausePoll = Duration(milliseconds: 700);
  static const _rescanAfter = Duration(minutes: 10);

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final List<_IdleFavorite> _rows = <_IdleFavorite>[];

  Timer? _timer;
  bool _attached = false;
  bool _running = false;
  bool _pausedByUser = false;
  bool _forceRun = false;
  bool _background = false;
  bool _done = false;
  bool _waiting = false;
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

  FkIdleBackfillStats get stats => FkIdleBackfillStats(
    running: _running,
    pausedByUser: _pausedByUser,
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

  /// Manual start: jumps to the head of the task queue and runs immediately,
  /// even while a preload task is executing. Automatic scheduling still waits.
  void resume() {
    final rescan = _done;
    _pausedByUser = false;
    // A manual start jumps to the head of the task queue and runs now instead
    // of waiting for the preload task to finish.
    _forceRun = true;
    if (rescan) {
      _resetForRescan();
    } else {
      _done = false;
      _doneAt = null;
    }
    _startedAt ??= DateTime.now();
    _bump();
    _maybeRun();
  }

  void pause() {
    if (_pausedByUser) {
      return;
    }
    _pausedByUser = true;
    _waiting = false;
    _waitReason = '';
    _bump();
  }

  /// Starts [comicId] immediately without changing the visible list order.
  void startFavorite(int comicId) {
    final index = _rows.indexWhere((row) => row.comicId == comicId);
    if (index < 0) {
      return;
    }
    final row = _rows[index];
    if (row.scanning) {
      return;
    }
    row
      ..done = false
      ..resetTaskStats();
    _priorityId = comicId;
    _forceRun = true;
    _pausedByUser = false;
    _done = false;
    _doneAt = null;
    _startedAt ??= DateTime.now();
    _bump();
    _maybeRun();
  }

  void _onFavoritesChanged() {
    _syncRows();
    _maybeRun();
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
    _favoritesDone = _rows.where((row) => row.done).length;
    if (_rows.any((row) => !row.done)) {
      _done = false;
      _doneAt = null;
    }
    _bump();
  }

  bool get _canRun {
    if (_forceRun) {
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
    return FkListCache.instance.store.disk.rootPath != null;
  }

  String get _currentWaitReason {
    if (!_background && FkTaskManager.instance.preloadBusy) {
      return '等待预加载任务结束';
    }
    if (!_background && FkImageActivity.instance.busy) {
      return '等待前台图片下载结束';
    }
    return '等待缓存目录可用';
  }

  void _maybeRun() {
    if (!_attached || _running || _pausedByUser) {
      return;
    }
    if (_done) {
      final at = _doneAt;
      if (at != null && DateTime.now().difference(at) < _rescanAfter) {
        return;
      }
      _resetForRescan();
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

  void _resetForRescan() {
    _done = false;
    _doneAt = null;
    _startedAt = null;
    _imagesLoaded = 0;
    _imagesFailed = 0;
    _favoritesDone = 0;
    for (final row in _rows) {
      row.resetTaskStats();
    }
    _bump();
  }

  Future<bool> _awaitCanRun() async {
    while (_attached && !_pausedByUser) {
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

  bool _shouldYield(int comicId) {
    if (!_attached || _pausedByUser) {
      return true;
    }
    return _priorityId != null && _priorityId != comicId;
  }

  bool _current(int comicId, int token) =>
      _attached && token == _runToken && !_shouldYield(comicId);

  _IdleFavorite? _nextRow() {
    final priority = _priorityId;
    if (priority != null) {
      for (final row in _rows) {
        if (row.comicId == priority && !row.done) {
          return row;
        }
      }
    }
    for (final row in _rows) {
      if (!row.done) {
        return row;
      }
    }
    return null;
  }

  Future<void> _run() async {
    final token = ++_runToken;
    try {
      while (_attached && !_pausedByUser) {
        final row = _nextRow();
        if (row == null) {
          _done = true;
          _doneAt = DateTime.now();
          _favoritesDone = _rows.length;
          _forceRun = false;
          _priorityId = null;
          _bump();
          return;
        }
        if (!await _awaitCanRun()) {
          return;
        }
        await _processFavorite(row, token);
        if (row.comicId == _priorityId) {
          _priorityId = null;
          _forceRun = false;
        }
        if (!_attached || token != _runToken) {
          return;
        }
      }
    } catch (error, stack) {
      debugPrient('FkIdleBackfill crashed: $error\n$stack');
    } finally {
      if (token == _runToken) {
        _running = false;
        _waiting = false;
        _bump();
        if (_attached && !_pausedByUser && !_done) {
          Future<void>.delayed(const Duration(seconds: 1), _maybeRun);
        }
      }
    }
  }

  Future<void> _processFavorite(_IdleFavorite row, int token) async {
    row.resetTaskStats();
    row.scanning = true;
    _bump();
    try {
      if (FkBlockList.instance.contains(row.comicId)) {
        row.done = true;
        return;
      }
      final album = await methods.album(row.comicId);
      if (!_current(row.comicId, token)) {
        return;
      }
      final chapterIds = album.series.isEmpty
          ? [album.initialReadableChapterId]
          : [for (final series in album.series) series.id];
      final chapters = <_IdleChapter>[];
      for (final chapterId in chapterIds) {
        if (!await _awaitCanRun() || !_current(row.comicId, token)) {
          return;
        }
        if (chapterId <= 0) {
          continue;
        }
        final chapter = await methods.chapter(chapterId);
        if (!_current(row.comicId, token)) {
          return;
        }
        chapters.add(_IdleChapter(chapterId, chapter.images));
      }
      if (!_current(row.comicId, token)) {
        return;
      }
      final missing = <({int chapterId, String name})>[];
      var total = 0;
      for (final chapter in chapters) {
        total += chapter.images.length;
        for (final name in chapter.images) {
          if (!await _awaitCanRun() || !_current(row.comicId, token)) {
            return;
          }
          final key = FkImageCache.pageKey(chapter.id, name);
          if (await FkImageCache.instance.lookup(key) != null) {
            continue;
          }
          missing.add((chapterId: chapter.id, name: name));
          row
            ..total = total
            ..required = missing.length;
          _bump();
        }
      }
      row
        ..total = total
        ..required = missing.length;
      FkComicImageCounts.instance.remember(row.comicId, total);
      _bump();
      for (final page in missing) {
        if (!await _awaitCanRun() || !_current(row.comicId, token)) {
          return;
        }
        final key = FkImageCache.pageKey(page.chapterId, page.name);
        if (await FkImageCache.instance.lookup(key) != null) {
          continue;
        }
        try {
          final path = await resolvePageImagePath(page.chapterId, page.name);
          if (!_current(row.comicId, token)) {
            return;
          }
          if (!FkImageCache.instance.isCachePath(path)) {
            if (await FkImageCache.instance.lookup(key) == null) {
              await FkImageCache.instance.storeFromPath(key, path);
            }
          }
          row.loaded++;
          _imagesLoaded++;
        } catch (error) {
          if (!_current(row.comicId, token)) {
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
      row.done = true;
      _favoritesDone = _rows.where((item) => item.done).length;
    } catch (error) {
      debugPrient('idle favorite ${row.comicId} failed: $error');
      if (_current(row.comicId, token)) {
        row.done = true;
        row.failed++;
        _imagesFailed++;
        _favoritesDone = _rows.where((item) => item.done).length;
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

  void resetTaskStats() {
    total = 0;
    required = 0;
    loaded = 0;
    failed = 0;
    done = false;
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

class _IdleChapter {
  const _IdleChapter(this.id, this.images);

  final int id;
  final List<String> images;
}
