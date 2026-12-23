import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';

import 'data/fk_data_cache.dart';
import 'db/fk_db.dart';
import 'db/fk_db_backup.dart';
import 'fk_cache_alerts.dart';
import 'images/fk_image_cache.dart';
import 'images/fk_image_cache_index.dart';
import 'list_cache/fk_list_cache.dart';
import 'list_cache/fk_list_disk.dart';
import 'local/fk_block_list.dart';
import 'local/fk_download_order.dart';
import 'local/fk_local_favorites.dart';
import 'local/fk_my_tags.dart';
import 'local/fk_view_log.dart';
import 'search/fk_search_history.dart';

/// Periodically verifies that the configured cache root is writable.
///
/// The monitor is read-only: it never asks for unrelated storage permissions
/// and never switches directories. A failure is reported with the path, the
/// real error and the code location through [FkCacheAlerts]; the UI shows a
/// toast, or a copyable diagnostic dialog when the debug switch is on. The
/// user can change the root from Settings. When access returns, the local
/// stores are reloaded so data reappears without a manual restart.
class FkCacheRootMonitor {
  FkCacheRootMonitor._();

  static final FkCacheRootMonitor instance = FkCacheRootMonitor._();

  static const _checkInterval = Duration(seconds: 10);
  static const _noticeInterval = Duration(minutes: 2);

  /// Bumped when access recovers or the root is reconfigured. List pagers use
  /// this to retry a failed page-1 load.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// Live writable state for the navigation-bar indicator.
  final ValueNotifier<bool?> writableNotifier = ValueNotifier<bool?>(null);

  Timer? _timer;
  bool _checking = false;
  bool? _lastWritable;
  DateTime _lastNotice = DateTime.fromMillisecondsSinceEpoch(0);

  /// Last known writable state; null until the first check completes.
  bool? get writable => _lastWritable;

  bool get checking => _checking;

  String get currentRoot => effectiveFkCacheRoot();

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(_checkInterval, (_) => unawaited(check()));
    // Do not hijack the screen at startup. The navigation bar shows an
    // indicator when the root is not writable, and Settings asks explicitly
    // when the user changes the directory.
    unawaited(check());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Re-checks the global cache root.
  ///
  /// [prompt] is kept for source compatibility and ignored: cache root
  /// failures are fixed by choosing a writable directory, not by requesting
  /// unrelated storage permissions.
  Future<void> check({bool prompt = false}) async {
    if (_checking) {
      return;
    }
    _checking = true;
    try {
      final result = await resolveFkCacheRoot(force: _lastWritable == false);
      final writable = result.writable;
      final previous = _lastWritable;
      _lastWritable = writable;
      writableNotifier.value = writable;
      if (previous == false && writable) {
        _bump();
      }
      if (!writable) {
        _notifyFailure(result);
        debugPrient('cache root not writable: ${result.path}');
        return;
      }
      if (previous == false) {
        await _recoverStores();
      }
      await _reloadUnloadedStores();
    } catch (e, stack) {
      debugPrient('FkCacheRootMonitor check failed: $e\n$stack');
      FkCacheAlerts.instance.report(
        '缓存目录检查异常',
        path: currentRoot,
        error: '$e',
        location:
            'lib/fk_ext/fk_cache_root_monitor.dart:FkCacheRootMonitor.check',
        stack: stack.toString(),
      );
    } finally {
      _checking = false;
    }
  }

  /// Re-points every store at the (possibly changed) cache root, reloads local
  /// data and notifies list screens so they can retry their failed pages.
  Future<void> reconfigure() async {
    while (_checking) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    invalidateFkCacheRoot();
    // A user-initiated change must always surface its real result.
    _lastNotice = DateTime.fromMillisecondsSinceEpoch(0);
    FkDbBackup.instance.stop();    FkListDisk.resetAll();
    FkImageCache.instance.resetRoot();
    FkDataCache.instance.resetRoot();
    FkDataCache.instance.resetSession();
    FkListCache.instance.refreshAfterRootChange();
    await _recoverStores(message: null);
    await check();
    unawaited(FkDbBackup.instance.onAppStarted());
    _bump();
  }

  void _bump() {
    revision.value = revision.value + 1;
  }

  void _notifyFailure(FkCacheRootResult result) {
    final now = DateTime.now();
    if (now.difference(_lastNotice) < _noticeInterval) {
      return;
    }
    _lastNotice = now;
    // Consume the startup failure marker: this is the single report for it.
    takeFkCacheRootStartupError();
    FkCacheAlerts.instance.report(
      '缓存主目录不可写，请在设置中选择可写目录',
      path: result.path,
      error: result.error,
      location: result.location,
      stack: result.stack,
    );
  }

  /// Reads stores that never finished their first load (for example because
  /// the root was not yet readable when the app started).
  Future<void> _reloadUnloadedStores() async {
    final pending = <Future<void>>[];
    if (!FkLocalFavorites.instance.loaded) {
      pending.add(FkLocalFavorites.instance.reload());
    }
    if (!FkBlockList.instance.loaded) {
      pending.add(FkBlockList.instance.reload());
    }
    if (!FkViewLog.instance.loaded) {
      pending.add(FkViewLog.instance.reload());
    }
    if (!FkMyTags.instance.loaded) {
      pending.add(FkMyTags.instance.reload());
    }
    if (!FkSearchHistory.instance.loaded) {
      pending.add(FkSearchHistory.instance.reload());
    }
    if (!FkDownloadOrder.instance.loaded) {
      pending.add(FkDownloadOrder.instance.reload());
    }
    if (!FkImageCacheIndex.instance.loaded) {
      pending.add(FkImageCacheIndex.instance.reload());
    }
    if (pending.isEmpty) {
      return;
    }
    try {
      FkListDisk.resetAll();
      FkImageCache.instance.resetRoot();
      FkDataCache.instance.resetRoot();
      await Future.wait<void>(pending);
    } catch (e) {
      debugPrient('FkCacheRootMonitor reload unloaded stores failed: $e');
    }
  }

  /// Re-points every store at the root and re-reads the user data.
  Future<void> _recoverStores({
    String? message = '缓存目录已恢复，正在重新读取本地数据',
  }) async {
    try {
      FkListDisk.resetAll();
      FkImageCache.instance.resetRoot();
      FkDataCache.instance.resetRoot();
      await FkDb.instance.resetRoot();
      await Future.wait<void>([
        FkLocalFavorites.instance.reload(),
        FkBlockList.instance.reload(),
        FkViewLog.instance.reload(),
        FkMyTags.instance.reload(),
        FkSearchHistory.instance.reload(),
        FkDownloadOrder.instance.reload(),
        FkImageCacheIndex.instance.reload(),
      ]);
      if (message != null && message.isNotEmpty) {
        FkCacheAlerts.instance.report(message, isError: false);
      }
    } catch (e) {
      debugPrient('FkCacheRootMonitor recover stores failed: $e');
    }
  }
}