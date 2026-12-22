import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';

import 'data/fk_data_cache.dart';
import 'fk_cache_alerts.dart';
import 'fk_storage.dart';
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
/// Android's "all files access" grant cannot be kept by the app itself: the
/// system may revoke or lose effective access (for example after a reinstall
/// or a restart). This monitor therefore re-checks the root, asks for the
/// permission once when it is missing, and reports a toast through
/// [FkCacheAlerts] so the UI can warn the user. When access returns, the local
/// stores are reloaded so data reappears without a manual restart.
class FkCacheRootMonitor {
  FkCacheRootMonitor._();

  static final FkCacheRootMonitor instance = FkCacheRootMonitor._();

  static const _checkInterval = Duration(seconds: 30);
  static const _noticeInterval = Duration(minutes: 2);

  final FkListDisk _probe = FkListDisk();

  /// Bumped when access recovers or the root is reconfigured. List pagers use
  /// this to retry a failed page-1 load.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// Live writable state for the navigation-bar permission button.
  final ValueNotifier<bool?> writableNotifier = ValueNotifier<bool?>(null);

  Timer? _timer;
  bool _checking = false;
  bool? _lastWritable;
  bool _prompted = false;
  DateTime _lastNotice = DateTime.fromMillisecondsSinceEpoch(0);

  /// Last known writable state; null until the first check completes.
  bool? get writable => _lastWritable;

  bool get checking => _checking;

  String get currentRoot => effectiveFkCacheRoot();

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(_checkInterval, (_) => unawaited(check()));
    // Do not hijack the screen at startup. The navigation bar shows an
    // authorization button when the root is not writable, and Settings asks
    // explicitly when the user changes the directory.
    unawaited(check());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Checks the root and, when [prompt] is true, opens the system permission
  /// page once if access is missing.
  Future<void> check({bool prompt = false}) async {
    if (_checking) {
      return;
    }
    _checking = true;
    try {
      _probe.resetResolution();
      await _probe.ensureReady();
      final writable = _probe.rootPath != null;
      final previous = _lastWritable;
      _lastWritable = writable;
      writableNotifier.value = writable;
      if (previous == false && writable) {
        _bump();
      }
      if (!writable) {
        // Prefer the startup error (it carries the real errno) over the
        // generic hint, and report it only once.
        final detail = takeFkCacheRootStartupError();
        if (detail.isNotEmpty) {
          _lastNotice = DateTime.now();
          FkCacheAlerts.instance.report('缓存目录创建失败：$detail');
        } else {
          _notifyMissing();
        }
        debugPrient('cache root not writable: ${currentRoot}');
        if (prompt) {
          await _askForPermission();
        }
        return;
      }
      if (previous == false) {
        await _recoverStores();
      }
      await _reloadUnloadedStores();
      _prompted = false;
    } catch (e) {
      debugPrient('FkCacheRootMonitor check failed: $e');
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
    FkListDisk.resetAll();
    FkImageCache.instance.resetRoot();
    FkDataCache.instance.resetRoot();
    FkDataCache.instance.resetSession();
    FkListCache.instance.refreshAfterRootChange();
    await _recoverStores(message: null);
    await check();
    _bump();
  }

  void _bump() {
    revision.value = revision.value + 1;
  }

  void _notifyMissing() {
    final now = DateTime.now();
    if (now.difference(_lastNotice) < _noticeInterval) {
      return;
    }
    _lastNotice = now;
    final root = currentRoot;
    FkCacheAlerts.instance.report(
      root.isEmpty
          ? '缓存主目录无写入权限，请点击右上角授权按钮'
          : '缓存主目录无写入权限（$root），请点击右上角授权按钮',
    );
  }

  Future<void> _askForPermission() async {
    if (_prompted) {
      return;
    }
    _prompted = true;
    try {
      await requestAndroidStoragePermissions();
    } catch (e) {
      debugPrient('cache root permission request failed: $e');
    }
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
  Future<void> _recoverStores({String? message = '缓存目录已恢复，正在重新读取本地数据'}) async {
    try {
      FkListDisk.resetAll();
      FkImageCache.instance.resetRoot();
      FkDataCache.instance.resetRoot();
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
        FkCacheAlerts.instance.report(message);
      }
    } catch (e) {
      debugPrient('FkCacheRootMonitor recover stores failed: $e');
    }
  }
}
