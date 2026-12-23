import 'dart:async';
import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:sqlite3/sqlite3.dart';

import '../fk_cache_alerts.dart';
import '../fk_cache_root_monitor.dart';
import 'fk_db.dart';
import 'fk_db_settings.dart';

/// One generated database backup.
class FkDbBackupEntry {
  const FkDbBackupEntry({
    required this.path,
    required this.name,
    required this.bytes,
    required this.modified,
  });

  final String path;
  final String name;
  final int bytes;
  final DateTime modified;
}

/// Generates, validates and prunes SQLite backups under `<root>/db`.
class FkDbBackup {
  FkDbBackup._();

  static final FkDbBackup instance = FkDbBackup._();

  Timer? _timer;
  bool _inFlight = false;

  DateTime? _lastBackupAt;

  bool get inFlight => _inFlight;

  DateTime? get lastBackupAt => _lastBackupAt;

  /// Called once all stores are initialized. Runs the startup backup and
  /// starts the periodic timer.
  Future<void> onAppStarted() async {
    _timer?.cancel();
    cleanupTemporaryFiles();
    unawaited(backupNow(reason: 'startup'));
    _startTimer();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void restartTimer() {
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    final last = _lastBackupAt;
    final interval = Duration(minutes: currentFkDbBackupIntervalMinutes());
    if (last != null && DateTime.now().difference(last) < interval) {
      return;
    }
    await backupNow(reason: 'timer');
  }

  /// Creates a verified backup. Returns null when a backup is already running
  /// or the database is not available.
  Future<FkDbBackupEntry?> backupNow({
    String prefix = 'jmcache',
    bool enforceLimit = true,
    String reason = 'manual',
  }) async {
    if (_inFlight) {
      return null;
    }
    if (reason != 'manual' &&
        FkCacheRootMonitor.instance.writable == false) {
      return null;
    }
    final opened = await FkDb.instance.ensureOpen();
    if (opened == null) {
      return null;
    }
    _inFlight = true;
    File? temporary;
    try {
      final directory = Directory(FkDb.instance.backupDirectory);
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      FkDb.instance.checkpoint();
      final stamp = _timestamp();
      final target = File('${directory.path}${Platform.pathSeparator}'
          '$prefix-$stamp.db');
      temporary = File('${directory.path}${Platform.pathSeparator}'
          '$prefix-$stamp.tmp');
      if (await temporary.exists()) {
        await temporary.delete();
      }
      final live = FkDb.instance.maybeDb;
      if (live == null) {
        return null;
      }
      live.execute("VACUUM INTO '${_sqlPath(temporary.path)}'");
      if (!_isHealthy(temporary.path)) {
        await temporary.delete();
        _report('数据库备份校验失败', temporary.path, 'integrity_check 未通过');
        return null;
      }
      if (await target.exists()) {
        await target.delete();
      }
      await temporary.rename(target.path);
      _lastBackupAt = DateTime.now();
      final entry = await _entryOf(target);
      if (enforceLimit) {
        await _prune(currentFkDbBackupMaxCount());
      }
      debugPrient('FkDbBackup($reason): ${entry.name}');
      return entry;
    } catch (error, stack) {
      debugPrient('FkDbBackup backupNow failed: $error\n$stack');
      try {
        if (temporary != null && await temporary.exists()) {
          await temporary.delete();
        }
      } catch (_) {}
      _report('数据库备份失败', FkDb.instance.backupDirectory, '$error', stack);
      return null;
    } finally {
      _inFlight = false;
    }
  }

  /// Deletes half-written temporary files left behind by a crash.
  void cleanupTemporaryFiles() {
    final directory = Directory(FkDb.instance.backupDirectory);
    if (directory.path.isEmpty) {
      return;
    }
    try {
      if (!directory.existsSync()) {
        return;
      }
      for (final entity in directory.listSync()) {
        if (entity is File && entity.path.endsWith('.tmp')) {
          try {
            entity.deleteSync();
          } catch (_) {}
        }
      }
    } catch (error) {
      debugPrient('FkDbBackup cleanupTemporaryFiles failed: $error');
    }
  }

  List<FkDbBackupEntry> listBackups() {
    final directory = Directory(FkDb.instance.backupDirectory);
    if (directory.path.isEmpty) {
      return const [];
    }
    try {
      if (!directory.existsSync()) {
        return const [];
      }
      final entries = <FkDbBackupEntry>[];
      for (final entity in directory.listSync()) {
        if (entity is! File) {
          continue;
        }
        final name = _baseName(entity.path);
        if (!_isBackupName(name)) {
          continue;
        }
        try {
          final stat = entity.statSync();
          entries.add(
            FkDbBackupEntry(
              path: entity.path,
              name: name,
              bytes: stat.size,
              modified: stat.modified,
            ),
          );
        } catch (_) {}
      }
      entries.sort((a, b) => b.name.compareTo(a.name));
      return entries;
    } catch (error) {
      debugPrient('FkDbBackup listBackups failed: $error');
      return const [];
    }
  }

  bool verifyBackup(String path) => _isHealthy(path);

  /// Replaces the live database with [path] after creating a safety backup.
  Future<bool> restoreBackup(String path) async {
    final source = File(path);
    if (!await source.exists() || !_isHealthy(path)) {
      _report('备份已损坏，无法恢复', path, 'integrity_check 未通过');
      return false;
    }
    final safety = await backupNow(
      prefix: 'jmcache-pre-restore',
      enforceLimit: false,
      reason: 'pre-restore',
    );
    if (safety == null) {
      _report('恢复失败：无法生成安全备份', path, '');
      return false;
    }
    stop();
    try {
      final mainPath = FkDb.instance.dbPath;
      FkDb.instance.checkpoint();
      FkDb.instance.close();
      await _deleteJournal(mainPath);
      final temporary = File('$mainPath.restore.tmp');
      if (await temporary.exists()) {
        await temporary.delete();
      }
      await source.copy(temporary.path);
      final mainFile = File(mainPath);
      if (await mainFile.exists()) {
        await mainFile.delete();
      }
      await temporary.rename(mainPath);
      final database = await FkDb.instance.ensureOpen();
      if (database == null || !FkDb.instance.integrityCheck()) {
        FkDb.instance.close();
        await _deleteJournal(mainPath);
        await File(safety.path).copy(mainPath);
        await FkDb.instance.ensureOpen();
        _report('恢复失败，已回滚到安全备份', mainPath, '');
        return false;
      }
      await FkCacheRootMonitor.instance.reconfigure();
      FkCacheAlerts.instance.report(
        '已恢复数据库备份：${_baseName(path)}',
        isError: false,
      );
      return true;
    } catch (error, stack) {
      debugPrient('FkDbBackup restoreBackup failed: $error\n$stack');
      _report('恢复数据库失败', path, '$error', stack);
      return false;
    } finally {
      _startTimer();
    }
  }

  Future<void> _prune(int maxCount) async {
    final directory = Directory(FkDb.instance.backupDirectory);
    if (!await directory.exists()) {
      return;
    }
    final files = <File>[];
    for (final entity in directory.listSync()) {
      if (entity is File && _isBackupName(_baseName(entity.path))) {
        files.add(entity);
      }
    }
    files.sort((a, b) {
      try {
        return a.statSync().modified.compareTo(b.statSync().modified);
      } catch (_) {
        return a.path.compareTo(b.path);
      }
    });
    if (files.length <= maxCount) {
      return;
    }
    for (final file in List<File>.from(files)) {
      if (files.length <= maxCount) {
        break;
      }
      if (_isHealthy(file.path)) {
        continue;
      }
      try {
        await file.delete();
        files.remove(file);
        debugPrient('FkDbBackup deleted invalid ${_baseName(file.path)}');
      } catch (error) {
        debugPrient('FkDbBackup delete invalid failed: $error');
      }
    }
    while (files.length > maxCount) {
      final oldest = files.removeAt(0);
      try {
        await oldest.delete();
        debugPrient('FkDbBackup pruned ${_baseName(oldest.path)}');
      } catch (error) {
        debugPrient('FkDbBackup prune failed: $error');
      }
    }
  }

  Future<void> _deleteJournal(String mainPath) async {
    for (final suffix in const ['-wal', '-shm']) {
      try {
        final file = File('$mainPath$suffix');
        if (await file.exists()) {
          await file.delete();
        }
      } catch (error) {
        debugPrient('FkDbBackup delete journal failed: $error');
      }
    }
  }

  bool _isHealthy(String path) {
    Database? database;
    try {
      database = sqlite3.open(path, mode: OpenMode.readOnly);
      final rows = database.select('PRAGMA integrity_check');
      if (rows.isEmpty) {
        return false;
      }
      return '${rows.first.values.first}'.toLowerCase() == 'ok';
    } catch (error) {
      debugPrient('FkDbBackup integrity check failed ($path): $error');
      return false;
    } finally {
      try {
        database?.dispose();
      } catch (_) {}
    }
  }

  Future<FkDbBackupEntry> _entryOf(File file) async {
    final stat = await file.stat();
    return FkDbBackupEntry(
      path: file.path,
      name: _baseName(file.path),
      bytes: stat.size,
      modified: stat.modified,
    );
  }

  void _report(String message, String path, String error, [StackTrace? stack]) {
    FkCacheAlerts.instance.report(
      message,
      path: path,
      error: error,
      location: 'lib/fk_ext/db/fk_db_backup.dart:FkDbBackup',
      stack: stack?.toString() ?? '',
    );
  }
}

bool _isBackupName(String name) {
  if (!name.startsWith('jmcache-') || !name.endsWith('.db')) {
    return false;
  }
  if (name.contains('broken')) {
    return false;
  }
  return true;
}

String _baseName(String path) {
  final index = path.lastIndexOf(RegExp(r'[\\/]'));
  return index < 0 ? path : path.substring(index + 1);
}

String _sqlPath(String path) => path.replaceAll(r'\', '/').replaceAll("'", "''");

String _timestamp() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
}
