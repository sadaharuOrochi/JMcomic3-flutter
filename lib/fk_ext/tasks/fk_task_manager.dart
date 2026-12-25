import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:jmcomic3/basic/image_files.dart';
import 'package:jmcomic3/basic/log.dart';

import '../data/fk_data_cache.dart';
import '../images/fk_image_activity.dart';
import '../images/fk_image_cache.dart';
import '../list_cache/fk_list_cache.dart';
import '../list_cache/fk_list_identity.dart';

/// Which preload task currently owns the foreground image/network slots.
enum FkPreloadTaskKind { none, list, detail }

/// Which detail payload a load report belongs to.
enum FkDetailDataStage { album, chapter }

/// Whether a detail payload was served by the interface or the local cache.
enum FkDetailDataOrigin { unknown, cache, network }

/// One album/chapter data load, shown in the task manager.
class FkDetailDataLoad {
  FkDetailDataOrigin origin = FkDetailDataOrigin.unknown;

  /// Actual backend request time (zero when only the cache was read).
  Duration networkElapsed = Duration.zero;
  bool networkOk = true;
  bool refreshPending = false;

  bool get usedInterface => origin == FkDetailDataOrigin.network;
  bool get usedCache => origin == FkDetailDataOrigin.cache;

  void reset() {
    origin = FkDetailDataOrigin.unknown;
    networkElapsed = Duration.zero;
    networkOk = true;
    refreshPending = false;
  }
}

/// Progress of the detail preload task (chapter data + page images).
class FkDetailPreloadStats {
  int comicId = 0;
  String comicName = '';
  int chapterId = 0;
  String chapterName = '';
  bool dataLoaded = false;
  int total = 0;
  int alreadyCached = 0;
  int loaded = 0;
  int failed = 0;
  bool running = false;
  DateTime? startedAt;
  String note = '';

  /// Total size of the chapter images already present in the cache when this
  /// detail task scanned them (plus the ones it downloaded later).
  int cachedBytes = 0;

  /// Bytes written by this chapter run, and the time spent in its download
  /// loops, used for the "this run" average speed.
  int loadedBytes = 0;
  DateTime? _downloadStartedAt;
  Duration _downloadElapsed = Duration.zero;

  Duration get downloadElapsed {
    final start = _downloadStartedAt;
    if (start == null) {
      return _downloadElapsed;
    }
    return _downloadElapsed + DateTime.now().difference(start);
  }

  double get averageSpeed {
    final milliseconds = downloadElapsed.inMilliseconds;
    if (milliseconds <= 0) {
      return 0;
    }
    return loadedBytes * 1000 / milliseconds;
  }

  void beginDownloadWindow() {
    _downloadStartedAt ??= DateTime.now();
  }

  void endDownloadWindow() {
    final start = _downloadStartedAt;
    if (start != null) {
      _downloadElapsed += DateTime.now().difference(start);
      _downloadStartedAt = null;
    }
  }

  void resetDownloadWindow() {
    _downloadStartedAt = null;
    _downloadElapsed = Duration.zero;
  }

  final FkDetailDataLoad albumLoad = FkDetailDataLoad();
  final FkDetailDataLoad chapterLoad = FkDetailDataLoad();

  /// Result of the actual-disk recount for [recountChapterId]: how many files
  /// cache A really holds versus the in-memory progress above.
  int recountChapterId = 0;
  int recountCached = 0;
  bool recountRunning = false;
  DateTime? recountedAt;

  int get cached => alreadyCached + loaded;

  int get remaining {
    final left = total - cached - failed;
    return left < 0 ? 0 : left;
  }

  /// Backend request time of the detail payloads, not the wall-clock time the
  /// page has been open. Cache-only loads contribute zero.
  Duration get interfaceElapsed =>
      albumLoad.networkElapsed + chapterLoad.networkElapsed;

  bool get interfaceCalled =>
      albumLoad.usedInterface || chapterLoad.usedInterface;

  Duration get elapsed {
    final start = startedAt;
    if (start == null) {
      return Duration.zero;
    }
    return DateTime.now().difference(start);
  }

  void resetChapter() {
    chapterId = 0;
    chapterName = '';
    dataLoaded = false;
    total = 0;
    alreadyCached = 0;
    loaded = 0;
    failed = 0;
    running = false;
    note = '';
    cachedBytes = 0;
    loadedBytes = 0;
    _downloadStartedAt = null;
    _downloadElapsed = Duration.zero;
    chapterLoad.reset();
    recountChapterId = 0;
    recountCached = 0;
    recountRunning = false;
    recountedAt = null;
  }
}

/// Coordinates the two task families:
///
/// * preload task — the current list (update check, page data, missing covers)
///   or the open detail page (chapter data + page images). Entering another
///   list/detail stops the previous preload immediately.
/// * idle task — favorite detail images, owned by `FkIdleBackfill`. It may run
///   only while no preload is executing, or while the app is in background.
class FkTaskManager with WidgetsBindingObserver {
  FkTaskManager._();

  static final FkTaskManager instance = FkTaskManager._();

  static const _detailDataGrace = Duration(seconds: 30);

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  FkPreloadTaskKind _kind = FkPreloadTaskKind.none;
  String _listKey = '';
  String _listLabel = '';
  DateTime? _startedAt;
  String? _suspendedListKey;
  int? _suspendedListOwner;
  int _listOwnerToken = 0;
  int _listOwnerSeq = 0;

  final FkDetailPreloadStats _detail = FkDetailPreloadStats();
  int _detailToken = 0;
  bool _detailLoading = false;
  Timer? _detailLoadingTimer;
  Timer? _detailRetryTimer;
  final List<String> _detailNames = [];
  final Map<String, String> _detailLocalPaths = {};
  final List<String> _detailFailedNames = [];

  bool _background = false;
  bool _attached = false;

  FkPreloadTaskKind get kind => _kind;

  bool get background => _background;

  String get listKey => _listKey;

  String get listLabel => _listLabel;

  DateTime? get taskStartedAt => _startedAt;

  FkDetailPreloadStats get detail => _detail;

  List<String> get detailFailedNames => List.unmodifiable(_detailFailedNames);

  FkListIdentity? get listIdentity => FkListIdentity.fromKey(_listKey);

  /// True while the active preload task is actually executing network/image
  /// work. A list that finished its page fill and cover queue is no longer
  /// busy, so the idle task may start without leaving the list page.
  bool get preloadBusy {
    if (_kind == FkPreloadTaskKind.detail) {
      return _detail.running || _detailLoading;
    }
    if (_kind == FkPreloadTaskKind.list) {
      final identity = listIdentity;
      if (identity == null) {
        return false;
      }
      return FkListCache.instance.preloadActive(identity) ||
          FkListCache.instance.coverTaskBusy(identity);
    }
    return false;
  }

  bool get idleAllowed => _background || !preloadBusy;

  void start() {
    if (_attached) {
      return;
    }
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    _bump();
  }

  void stop() {
    if (!_attached) {
      return;
    }
    _attached = false;
    WidgetsBinding.instance.removeObserver(this);
    _stopDetailLoop();
    _kind = FkPreloadTaskKind.none;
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
  }

  /// Marks the list screen as the current preload task and returns an owner
  /// token. Re-entering the same list keeps its existing run but renews the
  /// token, so a stale pager disposing later cannot stop the new screen.
  int startListTask(FkListIdentity identity, {bool resumePreload = false}) {
    final token = ++_listOwnerSeq;
    if (_kind == FkPreloadTaskKind.list && _listKey == identity.key) {
      _listOwnerToken = token;
      if (resumePreload) {
        FkListCache.instance.startForeground(identity, resumePreload: true);
      }
      _bump();
      return token;
    }
    _suspendedListKey = null;
    _suspendedListOwner = null;
    _stopDetailLoop();
    _detail.resetChapter();
    _kind = FkPreloadTaskKind.list;
    _listKey = identity.key;
    _listLabel = identity.label;
    _startedAt = DateTime.now();
    _listOwnerToken = token;
    FkListCache.instance.startForeground(
      identity,
      resumePreload: resumePreload,
    );
    _bump();
    return token;
  }

  void stopListTask(FkListIdentity identity, {int? ownerToken}) {
    if (ownerToken != null && ownerToken != _listOwnerToken) {
      return;
    }
    if (_kind != FkPreloadTaskKind.list || _listKey != identity.key) {
      return;
    }
    FkListCache.instance.stopForeground();
    _kind = FkPreloadTaskKind.none;
    _listKey = '';
    _listLabel = '';
    _startedAt = null;
    _listOwnerToken = 0;
    _bump();
  }

  /// The screen that owned the suspended list is gone; do not restore it when
  /// the detail page closes.
  void noteListScreenClosed(FkListIdentity identity, {int? ownerToken}) {
    if (_suspendedListKey != identity.key) {
      return;
    }
    if (ownerToken != null &&
        _suspendedListOwner != null &&
        ownerToken != _suspendedListOwner) {
      return;
    }
    _suspendedListKey = null;
    _suspendedListOwner = null;
  }

  /// Enters a detail page. The list preload is suspended (not destroyed) so it
  /// can resume when the detail is popped.
  void enterDetailTask({required int comicId, required String comicName}) {
    if (_kind == FkPreloadTaskKind.detail && _detail.comicId == comicId) {
      if (comicName.trim().isNotEmpty) {
        _detail.comicName = comicName.trim();
      }
      _bump();
      return;
    }
    if (_kind == FkPreloadTaskKind.list) {
      _suspendedListKey = _listKey;
      _suspendedListOwner = _listOwnerToken;
      _listKey = '';
      _listLabel = '';
    } else {
      _suspendedListKey = null;
      _suspendedListOwner = null;
    }
    FkListCache.instance.stopForeground();
    _stopDetailLoop();
    _detail
      ..comicId = comicId
      ..comicName = comicName.trim().isEmpty ? 'ID $comicId' : comicName.trim()
      ..startedAt = DateTime.now()
      ..resetChapter()
      ..albumLoad.reset();
    _kind = FkPreloadTaskKind.detail;
    _startedAt = DateTime.now();
    _beginDetailDataWait();
    _bump();
  }

  void updateDetailComicName(String name) {
    if (_kind != FkPreloadTaskKind.detail || name.trim().isEmpty) {
      return;
    }
    if (_detail.comicName == name.trim()) {
      return;
    }
    _detail.comicName = name.trim();
    _bump();
  }

  /// Records where the detail album/chapter payload came from. The task
  /// manager shows this so a cache hit is not mistaken for an interface wait.
  void noteDetailDataLoad({
    required FkDetailDataStage stage,
    required FkDataLoadInfo info,
  }) {
    if (_kind != FkPreloadTaskKind.detail) {
      return;
    }
    final target = stage == FkDetailDataStage.album
        ? _detail.albumLoad
        : _detail.chapterLoad;
    target
      ..origin = info.source == FkDataLoadSource.network
          ? FkDetailDataOrigin.network
          : FkDetailDataOrigin.cache
      ..networkElapsed = info.networkElapsed
      ..networkOk = info.networkOk
      ..refreshPending = info.refreshPending;
    _bump();
  }

  /// Marks that the real cache-A file count of [chapterId] is being measured.
  void noteDetailRecountStart(int chapterId) {
    if (_kind != FkPreloadTaskKind.detail || chapterId <= 0) {
      return;
    }
    if (_detail.chapterId != chapterId) {
      return;
    }
    _detail
      ..recountChapterId = chapterId
      ..recountRunning = true;
    _bump();
  }

  /// Stores the measured cache-A count so the task manager can compare it with
  /// the in-memory progress.
  void noteDetailRecountDone({required int chapterId, required int cached}) {
    if (_kind != FkPreloadTaskKind.detail) {
      return;
    }
    if (_detail.chapterId != chapterId) {
      return;
    }
    _detail
      ..recountChapterId = chapterId
      ..recountCached = cached
      ..recountRunning = false
      ..recountedAt = DateTime.now();
    _bump();
  }

  /// Stops the old chapter's image work before its replacement is fetched.
  void prepareDetailChapter({
    required int chapterId,
    required String chapterName,
  }) {
    if (_kind != FkPreloadTaskKind.detail) {
      return;
    }
    _stopDetailLoop();
    _detail
      ..chapterId = chapterId
      ..chapterName = chapterName
      ..dataLoaded = false
      ..total = 0
      ..alreadyCached = 0
      ..loaded = 0
      ..failed = 0
      ..note = ''
      ..cachedBytes = 0
      ..loadedBytes = 0
      ..chapterLoad.reset()
      ..recountChapterId = 0
      ..recountCached = 0
      ..recountRunning = false
      ..recountedAt = null;
    _detail.resetDownloadWindow();
    _detailNames.clear();
    _detailLocalPaths.clear();
    _detailFailedNames.clear();
    _beginDetailDataWait();
    _bump();
  }

  /// Chapter data arrived: scan cache A and then download only the missing
  /// images. The detail grid/viewer never downloads images on its own.
  void updateDetailChapter({
    required int chapterId,
    required String chapterName,
    required List<String> images,
    required Map<String, String> localPaths,
  }) {
    if (_kind != FkPreloadTaskKind.detail) {
      return;
    }
    _stopDetailLoop();
    _detailLoading = false;
    _detailLoadingTimer?.cancel();
    _detail
      ..chapterId = chapterId
      ..chapterName = chapterName
      ..dataLoaded = true
      ..total = images.length
      ..alreadyCached = 0
      ..loaded = 0
      ..failed = 0
      ..note = ''
      ..cachedBytes = 0
      ..loadedBytes = 0
      ..running = images.isNotEmpty;
    _detail.resetDownloadWindow();
    _detailNames
      ..clear()
      ..addAll(images);
    _detailLocalPaths
      ..clear()
      ..addAll(localPaths);
    _detailFailedNames.clear();
    _bump();
    if (images.isEmpty) {
      return;
    }
    final token = _detailToken;
    unawaited(_scanAndDownloadDetail(token));
  }

  void retryDetailFailed() {
    if (_kind != FkPreloadTaskKind.detail || _detail.running) {
      return;
    }
    if (_detailFailedNames.isEmpty) {
      return;
    }
    final failed = List<String>.from(_detailFailedNames);
    _detailFailedNames.clear();
    _detail
      ..failed = 0
      ..running = true;
    _bump();
    final token = ++_detailToken;
    unawaited(_downloadDetailNames(token, failed));
  }

  void exitDetailTask(int comicId) {
    if (_kind != FkPreloadTaskKind.detail || _detail.comicId != comicId) {
      return;
    }
    _stopDetailLoop();
    _kind = FkPreloadTaskKind.none;
    _startedAt = null;
    _detail.running = false;
    _detailLoading = false;
    final suspended = _suspendedListKey;
    _suspendedListKey = null;
    if (suspended != null) {
      final identity = FkListIdentity.fromKey(suspended);
      if (identity != null) {
        _kind = FkPreloadTaskKind.list;
        _listKey = identity.key;
        _listLabel = identity.label;
        _startedAt = DateTime.now();
        _listOwnerToken = _suspendedListOwner ?? _listOwnerToken;
        FkListCache.instance.startForeground(identity, resumePreload: true);
      }
    } else {
      _listOwnerToken = 0;
    }
    _suspendedListOwner = null;
    _bump();
  }

  void _beginDetailDataWait() {
    _detailLoading = true;
    _detailLoadingTimer?.cancel();
    _detailLoadingTimer = Timer(_detailDataGrace, () {
      if (_kind != FkPreloadTaskKind.detail) {
        return;
      }
      _detailLoading = false;
      _bump();
    });
  }

  void _stopDetailLoop() {
    _detailToken++;
    _detail.running = false;
    _detailLoading = false;
    _detailLoadingTimer?.cancel();
    _detailLoadingTimer = null;
    _detailRetryTimer?.cancel();
    _detailRetryTimer = null;
  }

  /// Keeps retrying the failed detail images after a run finishes, until every
  /// image of the chapter is cached. The detail page itself never downloads.
  void _scheduleDetailRetry() {
    if (_kind != FkPreloadTaskKind.detail) {
      return;
    }
    if (_detail.running || _detailFailedNames.isEmpty) {
      return;
    }
    _detailRetryTimer?.cancel();
    _detailRetryTimer = Timer(const Duration(seconds: 5), () {
      _detailRetryTimer = null;
      if (_kind != FkPreloadTaskKind.detail) {
        return;
      }
      if (_detail.running || _detailFailedNames.isEmpty) {
        return;
      }
      retryDetailFailed();
    });
  }

  bool _detailActive(int token) =>
      _kind == FkPreloadTaskKind.detail && token == _detailToken;

  Future<void> _scanAndDownloadDetail(int token) async {
    final chapterId = _detail.chapterId;
    final names = List<String>.from(_detailNames);
    final locals = Map<String, String>.from(_detailLocalPaths);
    final activity = FkImageActivity.instance;
    activity.begin();
    try {
      final pending = <String>[];
      for (final name in names) {
        if (!_detailActive(token)) {
          return;
        }
        final local = locals[name]?.trim();
        if (local != null && local.isNotEmpty) {
          _detail.alreadyCached++;
          _detail.cachedBytes += _fileBytes(local);
          continue;
        }
        final hit = await FkImageCache.instance.lookup(
          FkImageCache.pageKey(chapterId, name),
        );
        if (!_detailActive(token)) {
          return;
        }
        if (hit != null) {
          _detail.alreadyCached++;
          _detail.cachedBytes += _fileBytes(hit);
        } else {
          pending.add(name);
        }
        if (_detail.alreadyCached % 5 == 0) {
          _bump();
        }
      }
      _bump();
      if (pending.isEmpty) {
        return;
      }
      await _downloadDetailNames(token, pending);
    } finally {
      activity.end();
      if (_detailActive(token)) {
        _detail.running = false;
        _bump();
        _scheduleDetailRetry();
      }
    }
  }

  Future<void> _downloadDetailNames(int token, List<String> names) async {
    final chapterId = _detail.chapterId;
    final locals = Map<String, String>.from(_detailLocalPaths);
    final activity = FkImageActivity.instance;
    activity.begin();
    _detail.beginDownloadWindow();
    try {
      for (final name in names) {
        if (!_detailActive(token)) {
          return;
        }
        try {
          final local = locals[name]?.trim();
          final key = FkImageCache.pageKey(chapterId, name);
          final hit = await FkImageCache.instance.lookup(key);
          if (!_detailActive(token)) {
            return;
          }
          if (hit != null) {
            _detail.alreadyCached++;
            _detail.cachedBytes += _fileBytes(hit);
            _bump();
            continue;
          }
          final path = await resolvePageImagePath(
            chapterId,
            name,
            localPath: local == null || local.isEmpty ? null : local,
            localOnly: local != null && local.isNotEmpty,
          );
          if (!_detailActive(token)) {
            return;
          }
          var cachedPath = path;
          if (!FkImageCache.instance.isCachePath(cachedPath)) {
            final existing = await FkImageCache.instance.lookup(key);
            if (!_detailActive(token)) {
              return;
            }
            if (existing != null) {
              cachedPath = existing;
            } else {
              cachedPath =
                  await FkImageCache.instance.storeFromPath(key, path) ?? path;
            }
          }
          if (!_detailActive(token)) {
            return;
          }
          final bytes = _fileBytes(cachedPath);
          _detail.loaded++;
          _detail.loadedBytes += bytes;
          _detail.cachedBytes += bytes;
        } catch (error) {
          if (!_detailActive(token)) {
            return;
          }
          debugPrient('detail preload $chapterId/$name failed: $error');
          _detail.failed++;
          _detailFailedNames.add(name);
        }
        _bump();
      }
    } finally {
      activity.end();
      if (_detailActive(token)) {
        _detail.endDownloadWindow();
        _detail.running = false;
        _bump();
        _scheduleDetailRetry();
      }
    }
  }

  /// File size of a cached image, or 0 when it cannot be read.
  int _fileBytes(String? path) {
    if (path == null || path.isEmpty) {
      return 0;
    }
    try {
      return File(path).lengthSync();
    } catch (error) {
      debugPrient('detail preload size failed [$path]: $error');
      return 0;
    }
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
