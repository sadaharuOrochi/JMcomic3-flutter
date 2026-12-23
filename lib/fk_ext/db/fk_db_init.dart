import 'dart:convert';
import 'dart:io';

import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:sqlite3/sqlite3.dart';

import '../list_cache/fk_list_identity.dart';
import '../fk_cache_root_monitor.dart';
import 'fk_comic_repository.dart';
import 'fk_db.dart';
import 'fk_db_backup.dart';
import 'fk_list_dao.dart';
import 'fk_local_dao.dart';

/// Builds the initial database from the legacy file-based cache.
///
/// The old files are only read; they are never deleted. Runtime writes go to
/// SQLite after this import, and API payloads that were not reached here are
/// lazily imported the first time they are accessed.
class FkDbInitService {
  FkDbInitService._();

  /// Rebuilds the database from the legacy files after a safety backup.
  static Future<({int imported, int skipped})> initializeNow() async {
    final database = await FkDb.instance.ensureOpen();
    if (database == null) {
      throw StateError('数据库未打开');
    }
    final safety = await FkDbBackup.instance.backupNow(
      prefix: 'jmcache-pre-init',
      enforceLimit: false,
      reason: 'pre-init',
    );
    if (safety == null) {
      throw StateError('无法生成初始化前的安全备份');
    }
    final result = await run(
      database,
      root: FkDb.instance.rootPath,
      clearBusinessTables: true,
      reason: 'manual',
    );
    await FkCacheRootMonitor.instance.reconfigure();
    return result;
  }

  static Future<({int imported, int skipped})> run(
    Database database, {
    required String root,
    required bool clearBusinessTables,
    required String reason,
  }) async {
    final local = FkLocalDao.instance;
    final repository = FkComicRepository.instance;
    if (clearBusinessTables) {
      local.clearBusinessTables();
    }
    var imported = 0;
    var skipped = 0;

    final favorites = await _readJson(root, const [
      'favorites.bin',
      'favorites.json',
    ]);
    if (favorites is Map) {
      imported += _importFavoriteFolders(favorites['folders']);
      final result = _importFavoriteItems(favorites['items']);
      imported += result.$1;
      skipped += result.$2;
    }

    final block = await _readText(root, const ['block.bin']);
    if (block != null) {
      for (final line in block.split(RegExp(r'\r?\n'))) {
        final id = int.tryParse(line.trim());
        if (id != null && id > 0) {
          local.setBlocked(id, true);
          imported += 1;
        } else if (line.trim().isNotEmpty) {
          skipped += 1;
        }
      }
    }

    final tags = await _readJson(root, const ['my_tags.bin', 'my_tags.json']);
    if (tags is List) {
      final values = <String>[];
      for (final item in tags) {
        final tag = '$item'.trim();
        if (tag.isNotEmpty && !values.contains(tag)) {
          values.add(tag);
        }
      }
      local.replaceTags(values);
      imported += values.length;
    }

    final history = await _readJson(root, const [
      'search_history.bin',
      'search_history.json',
    ]);
    if (history is List) {
      final items = <SearchHistory>[];
      for (final item in history) {
        if (item is! Map) {
          skipped += 1;
          continue;
        }
        try {
          final entry = SearchHistory.fromJson(
            item.map((key, value) => MapEntry('$key', value)),
          );
          if (entry.searchQuery.trim().isNotEmpty) {
            items.add(entry);
          }
        } catch (_) {
          skipped += 1;
        }
      }
      local.replaceSearchHistory(items);
      imported += items.length;
    }

    final viewLog = await _readJson(root, const [
      'view_log.bin',
      'view_log.json',
    ]);
    if (viewLog is List) {
      for (final item in viewLog) {
        if (item is! Map) {
          skipped += 1;
          continue;
        }
        final comic = item['comic'];
        if (comic is! Map) {
          skipped += 1;
          continue;
        }
        try {
          final simple = ComicSimple.fromJson(
            comic.map((key, value) => MapEntry('$key', value)),
          );
          if (simple.id <= 0) {
            skipped += 1;
            continue;
          }
          local.upsertViewLog(
            comic: simple,
            chapterId: _int(item['chapter']),
            page: _int(item['page']),
            time: _int(item['time']),
          );
          imported += 1;
        } catch (_) {
          skipped += 1;
        }
      }
    }

    final downloads = await _readJson(root, const [
      'downloads.bin',
      'downloads.json',
    ]);
    if (downloads is List) {
      final albums = <DownloadAlbum>[];
      for (final item in downloads) {
        if (item is! Map) {
          skipped += 1;
          continue;
        }
        try {
          albums.add(
            DownloadAlbum.fromJson(
              item.map((key, value) => MapEntry('$key', value)),
            ),
          );
        } catch (_) {
          skipped += 1;
        }
      }
      local.replaceDownloads(albums);
      imported += albums.length;
    }

    final order = await _readJson(root, const [
      'download_order.bin',
      'download_order.json',
    ]);
    if (order is Map) {
      final values = <int, int>{};
      order.forEach((key, value) {
        final id = int.tryParse('$key');
        final at = value is int ? value : int.tryParse('$value');
        if (id != null && id > 0 && at != null && at > 0) {
          values[id] = at;
        }
      });
      local.replaceDownloadOrder(values);
      imported += values.length;
    }

    final imageIndex = await _readJson(
      '$root${Platform.pathSeparator}data',
      const ['fkImageCacheIndex.bin', 'fkImageCacheIndex.json'],
    );
    if (imageIndex is Map && imageIndex['comics'] is List) {
      for (final item in imageIndex['comics'] as List) {
        if (item is! Map) {
          skipped += 1;
          continue;
        }
        final id = _int(item['id']);
        if (id <= 0) {
          skipped += 1;
          continue;
        }
        final chapters = <int>[];
        final rawChapters = item['chapters'];
        if (rawChapters is List) {
          for (final chapter in rawChapters) {
            final value = _int(chapter);
            if (value > 0) {
              chapters.add(value);
            }
          }
        }
        repository.registerComic(
          id: id,
          name: '${item['name'] ?? ''}',
          chapters: chapters,
          imageTotal: _int(item['total']),
        );
        final cached = item['cached'];
        if (cached is Map) {
          cached.forEach((key, value) {
            final chapterId = _int(key);
            final count = _int(value);
            if (chapterId > 0 && count > 0) {
              repository.rememberChapterPreloaded(
                comicId: id,
                chapterId: chapterId,
                cached: count,
              );
            }
          });
        }
        imported += 1;
      }
    }

    imported += await _importListSlots();

    debugPrient(
      'FkDbInitService($reason): imported=$imported skipped=$skipped',
    );
    return (imported: imported, skipped: skipped);
  }

  static int _importFavoriteFolders(Object? raw) {
    if (raw is! List) {
      return 0;
    }
    final local = FkLocalDao.instance;
    var count = 0;
    var maxFid = 0;
    final database = _db();
    if (database == null) {
      return 0;
    }
    for (var index = 0; index < raw.length; index++) {
      final item = raw[index];
      if (item is! Map) {
        continue;
      }
      try {
        final folder = FavoriteFolderItem.fromJson(
          item.map((key, value) => MapEntry('$key', value)),
        );
        if (folder.fid <= 0) {
          continue;
        }
        database.execute(
          'INSERT OR IGNORE INTO favorite_folder '
          '(fid, uid, name, sort_order, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [
            folder.fid,
            folder.uid,
            folder.name,
            index,
            DateTime.now().millisecondsSinceEpoch,
            DateTime.now().millisecondsSinceEpoch,
          ],
        );
        maxFid = folder.fid > maxFid ? folder.fid : maxFid;
        count += 1;
      } catch (_) {}
    }
    final stored = local.readMeta('favorite_next_fid');
    final storedValue = int.tryParse(stored ?? '') ?? 0;
    final next = maxFid + 1;
    local.writeMeta(
      'favorite_next_fid',
      '${next > storedValue ? next : storedValue}',
    );
    return count;
  }

  static (int, int) _importFavoriteItems(Object? raw) {
    if (raw is! List) {
      return (0, 0);
    }
    final local = FkLocalDao.instance;
    var imported = 0;
    var skipped = 0;
    for (final item in raw) {
      if (item is! Map) {
        skipped += 1;
        continue;
      }
      final comic = item['comic'];
      if (comic is! Map) {
        skipped += 1;
        continue;
      }
      try {
        final simple = ComicSimple.fromJson(
          comic.map((key, value) => MapEntry('$key', value)),
        );
        if (simple.id <= 0) {
          skipped += 1;
          continue;
        }
        local.addFavorite(
          simple,
          _int(item['fid']),
          addedAt: _int(item['added']),
        );
        imported += 1;
      } catch (_) {
        skipped += 1;
      }
    }
    return (imported, skipped);
  }

  static Future<int> _importListSlots() async {
    try {
      final raw = await methods.loadProperty('fkListCacheIndex');
      if (raw.isEmpty) {
        return 0;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['slots'] is! List) {
        return 0;
      }
      var count = 0;
      for (final item in decoded['slots'] as List) {
        if (item is! Map) {
          continue;
        }
        final key = '${item['k'] ?? ''}';
        final identity = FkListIdentity.fromKey(key);
        if (identity == null) {
          continue;
        }
        FkListDao.instance.updateSlotMeta(
          identity,
          total: _int(item['t']),
          pageSize: _int(item['p']),
          redirectAid: _int(item['ra']),
          controlPage: _int(item['c']),
          updatedAt: _int(item['u']),
        );
        count += 1;
      }
      return count;
    } catch (error) {
      debugPrient('FkDbInitService list slot import failed: $error');
      return 0;
    }
  }

  static Database? _db() => FkDb.instance.maybeDb;

  static Future<Object?> _readJson(String root, List<String> names) async {
    for (final name in names) {
      final file = File('$root${Platform.pathSeparator}$name');
      try {
        if (!await file.exists()) {
          continue;
        }
        return jsonDecode(await file.readAsString());
      } catch (error) {
        debugPrient('FkDbInitService read $name failed: $error');
      }
    }
    return null;
  }

  static Future<String?> _readText(String root, List<String> names) async {
    for (final name in names) {
      final file = File('$root${Platform.pathSeparator}$name');
      try {
        if (await file.exists()) {
          return await file.readAsString();
        }
      } catch (error) {
        debugPrient('FkDbInitService read $name failed: $error');
      }
    }
    return null;
  }
}

int _int(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse('${value ?? ''}') ?? 0;
}
