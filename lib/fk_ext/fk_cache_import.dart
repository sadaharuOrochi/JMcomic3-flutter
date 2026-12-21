import 'dart:async';
import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';

import 'fk_cache_alerts.dart';
import 'fk_cache_root_monitor.dart';

/// Legacy directory that already holds the user's solidified cache data.
///
/// The user authorizes it once from Settings (设置 → 缓存主目录); once it is
/// readable, its whole content is copied into the new default cache root and
/// that becomes the initial cache data.
const legacyCacheImportSource = '/storage/emulated/0/-/JMC';

const _importDoneMarker = '.fk_legacy_import_done';
const _pollInterval = Duration(seconds: 3);
const _maxPollInterval = Duration(seconds: 60);

class _ImportScan {
  int dirs = 0;
  int files = 0;
  int bytes = 0;
}

/// Copies [legacyCacheImportSource] into the app package cache directory.
///
/// The source needs an explicit grant (select it as the cache root in
/// Settings), so this runs a light watcher until the copy succeeded once. The
/// destination is the app's own package directory and needs no permission.
class FkCacheImporter {
  FkCacheImporter._();

  static final FkCacheImporter instance = FkCacheImporter._();

  Timer? _timer;
  bool _running = false;
  bool _completed = false;
  int _failures = 0;

  bool get completed => _completed;

  void start() {
    if (_completed || !Platform.isAndroid) {
      return;
    }
    _schedule(const Duration(milliseconds: 200));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Called when the app returns to the foreground; re-checks immediately.
  void kick() {
    if (_completed || _running || !Platform.isAndroid) {
      return;
    }
    _schedule(Duration.zero);
  }

  void _schedule(Duration delay) {
    if (_completed) {
      return;
    }
    _timer?.cancel();
    _timer = Timer(delay, () {
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    if (_running || _completed) {
      return;
    }
    _running = true;
    var failed = false;
    try {
      failed = !await _tryImport();
    } catch (error) {
      failed = true;
      debugPrient('legacy cache import failed: $error');
    } finally {
      _running = false;
    }
    if (_completed) {
      stop();
      return;
    }
    if (failed) {
      _failures = _failures >= 20 ? 20 : _failures + 1;
      final backoff = _pollInterval * _failures;
      _schedule(backoff > _maxPollInterval ? _maxPollInterval : backoff);
    } else {
      _failures = 0;
      _schedule(_pollInterval);
    }
  }

  /// Returns false only when the copy was attempted and failed.
  Future<bool> _tryImport() async {
    final destination = await resolveAndroidDefaultCacheRoot();
    if (destination.isEmpty) {
      return true;
    }
    final marker = File('$destination/$_importDoneMarker');
    if (await marker.exists()) {
      _completed = true;
      return true;
    }
    final source = Directory(legacyCacheImportSource);
    // Unreadable/absent source: keep waiting for the user's grant.
    if (!await source.exists()) {
      return true;
    }
    final scan = await _scan(source);
    if (scan.files == 0 && scan.dirs == 0) {
      return true;
    }
    FkCacheAlerts.instance.report(
      '检测到旧缓存目录，开始复制到应用缓存目录：${scan.dirs} 个目录、${scan.files} 个文件（${_formatBytes(scan.bytes)}）',
      window: Duration.zero,
    );
    await _copy(source, destination, scan);
    await marker.writeAsString(DateTime.now().toIso8601String(), flush: true);
    FkCacheAlerts.instance.report(
      '缓存复制完成：${scan.dirs} 个目录、${scan.files} 个文件（${_formatBytes(scan.bytes)}）',
      window: Duration.zero,
    );
    _completed = true;
    // The legacy directory was only selected to grant access; switch back to
    // the permission-free default root so the app stops depending on it.
    if (_normalize(currentFkCacheRoot()) ==
        _normalize(legacyCacheImportSource)) {
      await setFkCacheRoot('');
      await FkCacheRootMonitor.instance.reconfigure();
      FkCacheAlerts.instance.report(
        '已切换到默认缓存目录：$destination',
        window: Duration.zero,
      );
    }
    return true;
  }

  Future<_ImportScan> _scan(Directory source) async {
    final scan = _ImportScan();
    await for (final entity in source.list(recursive: true, followLinks: false)) {
      if (entity is Directory) {
        scan.dirs += 1;
      } else if (entity is File) {
        scan.files += 1;
        try {
          scan.bytes += await entity.length();
        } catch (_) {}
      }
    }
    return scan;
  }

  Future<void> _copy(
    Directory source,
    String destination,
    _ImportScan scan,
  ) async {
    var doneFiles = 0;
    var doneBytes = 0;
    final progress = Timer.periodic(const Duration(seconds: 1), (_) {
      final percent = scan.files == 0
          ? 100
          : (doneFiles * 100 ~/ scan.files).clamp(0, 100);
      FkCacheAlerts.instance.report(
        '正在复制缓存：$doneFiles/${scan.files} 个文件（$percent%），'
        '已复制 ${_formatBytes(doneBytes)}/${_formatBytes(scan.bytes)}',
        window: Duration.zero,
      );
    });
    try {
      await Directory(destination).create(recursive: true);
      await for (final entity
          in source.list(recursive: true, followLinks: false)) {
        final relative = _relativePath(entity.path, source.path);
        if (relative.isEmpty) {
          continue;
        }
        final target = '$destination/$relative';
        if (entity is Directory) {
          await Directory(target).create(recursive: true);
          continue;
        }
        if (entity is! File) {
          continue;
        }
        final targetFile = File(target);
        if (!await targetFile.parent.exists()) {
          await targetFile.parent.create(recursive: true);
        }
        if (await targetFile.exists()) {
          final sourceLength = await entity.length();
          final targetLength = await targetFile.length();
          // Resume-friendly: skip files already copied completely.
          if (sourceLength == targetLength) {
            doneFiles += 1;
            doneBytes += sourceLength;
            continue;
          }
          await targetFile.delete();
        }
        await entity.copy(target);
        doneFiles += 1;
        try {
          doneBytes += await entity.length();
        } catch (_) {}
      }
    } finally {
      progress.cancel();
    }
  }
}

String _normalize(String path) =>
    path.trim().replaceAll(RegExp(r'[\\/]+$'), '');

String _relativePath(String path, String base) {
  final normalizedBase = _normalize(base);
  if (path == normalizedBase) {
    return '';
  }
  if (path.startsWith('$normalizedBase/')) {
    return path.substring(normalizedBase.length + 1);
  }
  return '';
}

String _formatBytes(int bytes) {
  if (bytes <= 0) {
    return '0 B';
  }
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  final text = unit == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}
