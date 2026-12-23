import 'dart:async';
import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:sqlite3/sqlite3.dart';

import '../fk_cache_alerts.dart';
import 'fk_db_init.dart';
import 'fk_db_schema.dart';

/// Single process-wide SQLite connection for the cache root.
///
/// All stores share this connection. Writes are synchronous (the dataset is
/// small), which also makes every multi-table update trivially serialized.
class FkDb {
  FkDb._();

  static final FkDb instance = FkDb._();

  Database? _db;
  String? _root;
  String? _path;
  Object? _lastError;
  bool _opening = false;
  int _txDepth = 0;

  bool get isOpen => _db != null;

  Database get db {
    final database = _db;
    if (database == null) {
      throw StateError('数据库尚未打开');
    }
    return database;
  }

  Database? get maybeDb => _db;

  String get rootPath => _root ?? '';

  String get dbPath => _path ?? '';

  String get backupDirectory =>
      _root == null ? '' : '${_root!}${Platform.pathSeparator}db';

  Object? get lastError => _lastError;

  /// Opens the database for the current cache root if it is not open yet.
  Future<void> init() async {
    if (_db != null) {
      return;
    }
    await _open();
  }

  Future<Database?> ensureOpen() async {
    if (_db == null) {
      await _open();
    }
    return _db;
  }

  Future<Database?> _open() async {
    if (_opening) {
      while (_opening) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      return _db;
    }
    _opening = true;
    try {
      final result = await resolveFkCacheRoot();
      if (!result.writable || result.root.isEmpty) {
        _lastError = result.error;
        debugPrient('FkDb open failed: ${result.error}');
        return null;
      }
      _root = result.root;
      final backupDir = Directory(backupDirectory);
      if (!await backupDir.exists()) {
        await backupDir.create(recursive: true);
      }
      final path = '${result.root}${Platform.pathSeparator}jmcache.db';
      _path = path;
      final existed = await File(path).exists();
      var recovered = false;
      Database? opened;
      try {
        opened = sqlite3.open(path);
        _applyPragmas(opened);
        if (!_quickCheckOk(opened)) {
          throw StateError('数据库完整性检查失败');
        }
      } catch (error) {
        debugPrient('FkDb open failed, trying backup: $error');
        try {
          opened?.dispose();
        } catch (_) {}
        recovered = await _recoverFromBackup(result.root, path);
        if (!recovered) {
          rethrow;
        }
        opened = sqlite3.open(path);
        _applyPragmas(opened);
      }
      final database = opened;
      ensureFkDbSchema(database);
      _db = database;
      final needsSeed = !(existed || recovered) || _needsSeed(database);
      if (needsSeed) {
        try {
          await FkDbInitService.run(
            database,
            root: result.root,
            clearBusinessTables: !(existed || recovered),
            reason: existed ? 'empty-db' : 'first-open',
          );
        } catch (error, stack) {
          // A malformed legacy file must not take the whole database down;
          // the partial import is already committed and the app can continue.
          debugPrient('FkDb legacy import failed: $error\n$stack');
          FkCacheAlerts.instance.report(
            '旧缓存导入数据库失败',
            path: path,
            error: '$error',
            location: 'lib/fk_ext/db/fk_db.dart:FkDb._open',
            stack: stack.toString(),
          );
        }
      }
      _lastError = null;
      debugPrient('FkDb opened: $path');
      return database;
    } catch (error, stack) {
      _lastError = error;
      debugPrient('FkDb open failed: $error\n$stack');
      final database = _db;
      _db = null;
      try {
        database?.dispose();
      } catch (_) {}
      FkCacheAlerts.instance.report(
        '数据库打开失败',
        path: _path ?? effectiveFkCacheRoot(),
        error: '$error',
        location: 'lib/fk_ext/db/fk_db.dart:FkDb._open',
        stack: stack.toString(),
      );
      return null;
    } finally {
      _opening = false;
    }
  }

  /// Re-opens the database after the cache root changed.
  Future<void> resetRoot() async {
    close();
    _root = null;
    _path = null;
    _lastError = null;
    await _open();
  }

  void close() {
    final database = _db;
    _db = null;
    if (database != null) {
      try {
        database.dispose();
      } catch (error) {
        debugPrient('FkDb close failed: $error');
      }
    }
  }

  /// Runs [action] inside `BEGIN IMMEDIATE`/`COMMIT`, reusing an enclosing
  /// transaction when one is already active.
  ///
  /// Every caller uses this instead of issuing bare writes, so a failure in any
  /// related table rolls the whole change back and no list card can observe a
  /// half-updated snapshot.
  T transaction<T>(T Function(Database db) action) {
    final database = db;
    if (_txDepth > 0) {
      return action(database);
    }
    _txDepth += 1;
    database.execute('BEGIN IMMEDIATE');
    try {
      final result = action(database);
      database.execute('COMMIT');
      return result;
    } catch (error) {
      try {
        database.execute('ROLLBACK');
      } catch (rollbackError) {
        debugPrient('FkDb rollback failed: $rollbackError');
      }
      rethrow;
    } finally {
      _txDepth -= 1;
    }
  }

  /// Flushes the WAL into the main database file.
  void checkpoint() {
    final database = _db;
    if (database == null) {
      return;
    }
    try {
      database.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (error) {
      debugPrient('FkDb checkpoint failed: $error');
    }
  }

  /// Runs SQLite's own consistency check; returns true when it reports `ok`.
  bool integrityCheck() {
    final database = _db;
    if (database == null) {
      return false;
    }
    try {
      final rows = database.select('PRAGMA integrity_check');
      if (rows.isEmpty) {
        return false;
      }
      final value = rows.first.values.first;
      return '$value'.toLowerCase() == 'ok';
    } catch (error) {
      debugPrient('FkDb integrityCheck failed: $error');
      return false;
    }
  }

  bool _quickCheckOk(Database database) {
    try {
      final rows = database.select('PRAGMA quick_check');
      return rows.isNotEmpty &&
          '${rows.first.values.first}'.toLowerCase() == 'ok';
    } catch (error) {
      debugPrient('FkDb quickCheck failed: $error');
      return false;
    }
  }

  /// Moves a broken main database aside and restores the newest healthy backup.
  Future<bool> _recoverFromBackup(String root, String mainPath) async {
    final separator = Platform.pathSeparator;
    final directory = Directory('$root${separator}db');
    if (!await directory.exists()) {
      return false;
    }
    final backups = <File>[];
    try {
      for (final entity in directory.listSync()) {
        if (entity is! File) {
          continue;
        }
        final name = entity.path.split(RegExp(r'[\\/]')).last;
        if (!name.startsWith('jmcache-') ||
            !name.endsWith('.db') ||
            name.contains('broken')) {
          continue;
        }
        backups.add(entity);
      }
    } catch (error) {
      debugPrient('FkDb backup scan failed: $error');
      return false;
    }
    if (backups.isEmpty) {
      return false;
    }
    backups.sort((a, b) => b.path.compareTo(a.path));
    final mainFile = File(mainPath);
    if (await mainFile.exists()) {
      try {
        final broken = File(
          '${directory.path}${separator}jmcache-broken-${_timestamp()}.db',
        );
        await mainFile.rename(broken.path);
      } catch (error) {
        debugPrient('FkDb preserve broken db failed: $error');
      }
    }
    for (final suffix in const ['-wal', '-shm']) {
      try {
        final journal = File('$mainPath$suffix');
        if (await journal.exists()) {
          await journal.delete();
        }
      } catch (_) {}
    }
    for (final backup in backups) {
      if (!_backupHealthy(backup.path)) {
        continue;
      }
      try {
        await backup.copy(mainPath);
        debugPrient('FkDb restored from backup: ${backup.path}');
        FkCacheAlerts.instance.report(
          '数据库损坏，已从备份恢复',
          path: mainPath,
          isError: false,
        );
        return true;
      } catch (error) {
        debugPrient('FkDb restore backup failed: $error');
      }
    }
    return false;
  }

  bool _backupHealthy(String path) {
    Database? database;
    try {
      database = sqlite3.open(path, mode: OpenMode.readOnly);
      final rows = database.select('PRAGMA integrity_check');
      return rows.isNotEmpty &&
          '${rows.first.values.first}'.toLowerCase() == 'ok';
    } catch (_) {
      return false;
    } finally {
      try {
        database?.dispose();
      } catch (_) {}
    }
  }

  void _applyPragmas(Database database) {    database.execute('PRAGMA journal_mode = WAL');
    database.execute('PRAGMA synchronous = FULL');
    database.execute('PRAGMA foreign_keys = ON');
    database.execute('PRAGMA busy_timeout = 5000');
  }

  bool _needsSeed(Database database) {
    const tables = [
      'comic',
      'favorite_folder',
      'favorite_item',
      'view_log',
      'list_slot',
      'api_cache',
      'downloads_snapshot',
      'my_tags',
      'search_history',
    ];
    for (final table in tables) {
      try {
        final rows = database.select('SELECT 1 FROM $table LIMIT 1');
        if (rows.isNotEmpty) {
          return false;
        }
      } catch (_) {
        return true;
      }
    }
    return true;
  }
}

String _timestamp() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
}
