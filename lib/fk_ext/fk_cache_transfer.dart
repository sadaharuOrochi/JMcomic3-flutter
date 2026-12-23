import 'dart:async';
import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';

import 'db/fk_db.dart';
import 'db/fk_db_backup.dart';
import 'fk_cache_alerts.dart';

/// Result of a cache import/export run.
class FkCacheTransferResult {
  const FkCacheTransferResult({
    required this.ok,
    required this.files,
    required this.bytes,
    this.error = '',
  });

  final bool ok;
  final int files;
  final int bytes;
  final String error;
}

/// Copies every file under [sourcePath] into the cache root, overwriting files
/// with the same relative name.
Future<FkCacheTransferResult> importFkCacheFrom(String sourcePath) async {
  FkDbBackup.instance.stop();
  FkDb.instance.checkpoint();
  FkDb.instance.close();
  try {
    return await _copyTree(
      sourcePath: sourcePath,
      targetPath: effectiveFkCacheRoot(),
      label: '导入',
    );
  } finally {
    final root = effectiveFkCacheRoot();
    if (root.isNotEmpty) {
      for (final suffix in const ['-wal', '-shm']) {
        try {
          final journal = File(
            '$root${Platform.pathSeparator}jmcache.db$suffix',
          );
          if (await journal.exists()) {
            await journal.delete();
          }
        } catch (_) {}
      }
    }
    await FkDb.instance.ensureOpen();
  }
}

/// Copies every cache file into [targetPath], overwriting files with the same
/// relative name.
Future<FkCacheTransferResult> exportFkCacheTo(String targetPath) async {
  FkDb.instance.checkpoint();
  return _copyTree(
    sourcePath: effectiveFkCacheRoot(),
    targetPath: targetPath,
    label: '导出',
  );
}

Future<FkCacheTransferResult> _copyTree({
  required String sourcePath,
  required String targetPath,
  required String label,
}) async {
  final source = _normalize(sourcePath);
  final target = _normalize(targetPath);
  if (source.isEmpty || target.isEmpty) {
    return FkCacheTransferResult(
      ok: false,
      files: 0,
      bytes: 0,
      error: '目录为空',
    );
  }
  if (source == target ||
      source.startsWith('$target/') ||
      target.startsWith('$source/')) {
    return FkCacheTransferResult(
      ok: false,
      files: 0,
      bytes: 0,
      error: '源目录和目标目录不能相同或互相嵌套',
    );
  }
  final sourceDir = Directory(source);
  if (!await sourceDir.exists()) {
    return FkCacheTransferResult(
      ok: false,
      files: 0,
      bytes: 0,
      error: '目录不存在：$source',
    );
  }
  FkCacheAlerts.instance.report(
    '$label开始：$source → $target',
    window: Duration.zero,
    isError: false,
  );
  var files = 0;
  var bytes = 0;
  var dirs = 0;
  var started = false;
  final progress = Timer.periodic(const Duration(seconds: 1), (_) {
    if (!started) {
      return;
    }
    FkCacheAlerts.instance.report(
      '$label中：$files 个文件 · ${_formatBytes(bytes)}',
      window: Duration.zero,
      isError: false,
    );
  });
  try {
    await Directory(target).create(recursive: true);
    started = true;
    await for (final entity
        in sourceDir.list(recursive: true, followLinks: false)) {
      final relative = _relativePath(entity.path, source);
      if (relative.isEmpty) {
        continue;
      }
      if (_isJournalOrTemporary(relative)) {
        // Never copy a live WAL/SHM pair or a half-written temporary file.
        continue;
      }
      final destination = '$target/$relative';
      if (entity is Directory) {
        await Directory(destination).create(recursive: true);
        dirs += 1;
        continue;
      }
      if (entity is! File) {
        continue;
      }
      final targetFile = File(destination);
      if (!await targetFile.parent.exists()) {
        await targetFile.parent.create(recursive: true);
      }
      // Overwrite same-name files, including a stale cache entry.
      await entity.copy(destination);
      files += 1;
      try {
        bytes += await entity.length();
      } catch (_) {}
    }
    FkCacheAlerts.instance.report(
      '$label完成：$dirs 个目录、$files 个文件（${_formatBytes(bytes)}）',
      window: Duration.zero,
      isError: false,
    );
    return FkCacheTransferResult(ok: true, files: files, bytes: bytes);
  } catch (error, stack) {
    debugPrient('$label cache failed: $error\n$stack');
    FkCacheAlerts.instance.report(
      '$label失败：$error',
      window: Duration.zero,
      path: target,
      error: '$error',
      location: 'lib/fk_ext/fk_cache_transfer.dart:_copyTree',
      stack: stack.toString(),
    );
    return FkCacheTransferResult(
      ok: false,
      files: files,
      bytes: bytes,
      error: '$error',
    );
  } finally {
    progress.cancel();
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

bool _isJournalOrTemporary(String relative) {
  final name = relative.replaceAll(r'\', '/');
  if (name.endsWith('-wal') || name.endsWith('-shm')) {
    return true;
  }
  if (name.endsWith('.tmp') || name.endsWith('.restore.tmp')) {
    return true;
  }
  return false;
}

String _formatBytes(int bytes) {  if (bytes <= 0) {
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
