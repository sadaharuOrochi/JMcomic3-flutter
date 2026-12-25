import 'dart:convert';

import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fk_comic_repository.dart';
import 'fk_db.dart';

/// One favorite row plus its snapshot.
class FkFavoriteRow {
  const FkFavoriteRow({
    required this.comic,
    required this.folderId,
    required this.addedAt,
  });

  final ComicSimple comic;
  final int folderId;
  final int addedAt;
}

/// One view-log row plus its snapshot.
class FkViewLogRow {
  const FkViewLogRow({
    required this.comic,
    required this.chapterId,
    required this.page,
    required this.time,
  });

  final ComicSimple comic;
  final int chapterId;
  final int page;
  final int time;
}

/// One persisted idle-task round.
class FkIdleRoundRow {
  const FkIdleRoundRow({
    required this.id,
    required this.number,
    required this.startedAt,
    required this.endedAt,
    required this.elapsed,
    required this.images,
    required this.bytes,
  });

  final int id;

  /// 1-based round number within the launch that created it.
  final int number;
  final DateTime startedAt;
  final DateTime? endedAt;
  final Duration elapsed;
  final int images;
  final int bytes;

  double get bytesPerSecond {
    final milliseconds = elapsed.inMilliseconds;
    if (milliseconds <= 0) {
      return 0;
    }
    return bytes * 1000 / milliseconds;
  }
}

/// SQL access for the local, user-owned tables.
class FkLocalDao {
  FkLocalDao._();

  static final FkLocalDao instance = FkLocalDao._();

  FkDb get _db => FkDb.instance;

  FkComicRepository get _comics => FkComicRepository.instance;

  // ---------------------------------------------------------------------------
  // Favorites
  // ---------------------------------------------------------------------------

  List<FavoriteFolderItem> favoriteFolders() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        'SELECT fid, uid, name FROM favorite_folder '
        'ORDER BY sort_order ASC, fid ASC',
      );
      return [
        for (final row in rows)
          FavoriteFolderItem(
            fid: _asInt(row['fid']),
            uid: _asInt(row['uid']),
            name: _asText(row['name']),
          ),
      ];
    } catch (error) {
      debugPrient('FkLocalDao favoriteFolders failed: $error');
      return const [];
    }
  }

  int nextFavoriteFid() {
    final stored = readMeta('favorite_next_fid');
    final parsed = int.tryParse(stored ?? '') ?? 0;
    if (parsed > 0) {
      return parsed;
    }
    final database = _db.maybeDb;
    if (database == null) {
      return 1;
    }
    try {
      final rows = database.select(
        'SELECT COALESCE(MAX(fid), 0) AS m FROM favorite_folder',
      );
      return _asInt(rows.first['m']) + 1;
    } catch (_) {
      return 1;
    }
  }

  List<FkFavoriteRow> favoriteItems() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        '''
SELECT f.*, c.image_total AS dyn_image_total
FROM favorite_item f
LEFT JOIN comic c ON c.id = f.comic_id
''',
      );
      return [
        for (final row in rows)
          FkFavoriteRow(
            comic: _comicFromRow(
              row,
              imageCount: _asInt(row['dyn_image_total']),
            ),
            folderId: _asInt(row['folder_id']),
            addedAt: _asInt(row['added_at']),
          ),
      ];
    } catch (error) {
      debugPrient('FkLocalDao favoriteItems failed: $error');
      return const [];
    }
  }

  void addFavorite(ComicSimple comic, int folderId, {int? addedAt}) {
    final database = _db.maybeDb;
    if (database == null || comic.id <= 0) {
      return;
    }
    _db.transaction((db) {
      _comics.upsertComicFromSimple(comic, sourceRank: 2);
      final now = DateTime.now().millisecondsSinceEpoch;
      final added = addedAt != null && addedAt > 0 ? addedAt : now ~/ 1000;
      db.execute(
        '''
INSERT INTO favorite_item (
  comic_id, folder_id, added_at, name, author, description, cover,
  update_at, addtime, category_id, category_title, category_sub_id,
  category_sub_title, updated_at
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(comic_id) DO UPDATE SET
  folder_id = excluded.folder_id,
  added_at = excluded.added_at,
  name = excluded.name,
  author = excluded.author,
  description = excluded.description,
  cover = excluded.cover,
  update_at = excluded.update_at,
  addtime = excluded.addtime,
  category_id = excluded.category_id,
  category_title = excluded.category_title,
  category_sub_id = excluded.category_sub_id,
  category_sub_title = excluded.category_sub_title,
  updated_at = excluded.updated_at
''',
        [
          comic.id,
          folderId,
          added,
          comic.name,
          comic.author,
          comic.description,
          comic.image,
          comic.updateAt,
          comic.addtime,
          comic.category.id,
          comic.category.title,
          comic.categorySub.id,
          comic.categorySub.title,
          now,
        ],
      );
      db.execute(
        'UPDATE comic SET is_favorite = 1, favorite_folder_id = ?, '
        'favorite_added_at = ?, updated_at = ? WHERE id = ?',
        [folderId, added, now, comic.id],
      );
    });
  }

  void removeFavorite(int comicId) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      db.execute('DELETE FROM favorite_item WHERE comic_id = ?', [comicId]);
      db.execute(
        'UPDATE comic SET is_favorite = 0, favorite_folder_id = 0, '
        'favorite_added_at = NULL, updated_at = ? WHERE id = ?',
        [DateTime.now().millisecondsSinceEpoch, comicId],
      );
    });
  }

  void moveFavorite(int comicId, int folderId) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      db.execute(
        'UPDATE favorite_item SET folder_id = ?, updated_at = ? '
        'WHERE comic_id = ?',
        [folderId, DateTime.now().millisecondsSinceEpoch, comicId],
      );
      db.execute(
        'UPDATE comic SET favorite_folder_id = ?, updated_at = ? WHERE id = ?',
        [folderId, DateTime.now().millisecondsSinceEpoch, comicId],
      );
    });
  }

  int createFavoriteFolder(String name) {
    final database = _db.maybeDb;
    if (database == null) {
      return 0;
    }
    var fid = 0;
    _db.transaction((db) {
      fid = nextFavoriteFid();
      final now = DateTime.now().millisecondsSinceEpoch;
      final orderRows = db.select(
        'SELECT COALESCE(MAX(sort_order), 0) AS m FROM favorite_folder',
      );
      final order = _asInt(orderRows.first['m']) + 1;
      db.execute(
        'INSERT INTO favorite_folder (fid, uid, name, sort_order, created_at, '
        'updated_at) VALUES (?, 0, ?, ?, ?, ?)',
        [fid, name, order, now, now],
      );
      writeMeta('favorite_next_fid', '${fid + 1}');
    });
    return fid;
  }

  void deleteFavoriteFolder(int folderId) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      final now = DateTime.now().millisecondsSinceEpoch;
      db.execute(
        'UPDATE favorite_item SET folder_id = 0, updated_at = ? '
        'WHERE folder_id = ?',
        [now, folderId],
      );
      db.execute(
        'UPDATE comic SET favorite_folder_id = 0, updated_at = ? '
        'WHERE favorite_folder_id = ?',
        [now, folderId],
      );
      db.execute('DELETE FROM favorite_folder WHERE fid = ?', [folderId]);
    });
  }

  void renameFavoriteFolder(int folderId, String name) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      database.execute(
        'UPDATE favorite_folder SET name = ?, updated_at = ? WHERE fid = ?',
        [name, DateTime.now().millisecondsSinceEpoch, folderId],
      );
    } catch (error) {
      debugPrient('FkLocalDao renameFavoriteFolder failed: $error');
    }
  }

  void updateFavoriteComic(ComicSimple comic) {
    final database = _db.maybeDb;
    if (database == null || comic.id <= 0) {
      return;
    }
    _db.transaction((db) {
      _comics.upsertComicFromSimple(comic, sourceRank: 2);
      final rows = db.select(
        'SELECT 1 FROM favorite_item WHERE comic_id = ?',
        [comic.id],
      );
      if (rows.isEmpty) {
        return;
      }
      db.execute(
        '''
UPDATE favorite_item SET
  name=?, author=?, description=?, cover=?, update_at=?, addtime=?,
  category_id=?, category_title=?, category_sub_id=?, category_sub_title=?,
  updated_at=?
WHERE comic_id=?
''',
        [
          comic.name,
          comic.author,
          comic.description,
          comic.image,
          comic.updateAt,
          comic.addtime,
          comic.category.id,
          comic.category.title,
          comic.categorySub.id,
          comic.categorySub.title,
          DateTime.now().millisecondsSinceEpoch,
          comic.id,
        ],
      );
    });
  }

  // ---------------------------------------------------------------------------
  // View log
  // ---------------------------------------------------------------------------

  List<FkViewLogRow> viewLogRows() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        '''
SELECT v.*, c.image_total AS dyn_image_total
FROM view_log v
LEFT JOIN comic c ON c.id = v.comic_id
ORDER BY v.last_view_time DESC
LIMIT 500
''',
      );
      return [
        for (final row in rows)
          FkViewLogRow(
            comic: _comicFromRow(
              row,
              imageCount: _asInt(row['dyn_image_total']),
            ),
            chapterId: _asInt(row['chapter_id']),
            page: _asInt(row['page']),
            time: _asInt(row['last_view_time']),
          ),
      ];
    } catch (error) {
      debugPrient('FkLocalDao viewLogRows failed: $error');
      return const [];
    }
  }

  int? viewProgressChapter(int comicId) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT chapter_id, page FROM view_log WHERE comic_id = ?',
        [comicId],
      );
      if (rows.isEmpty) {
        return null;
      }
      return _asInt(rows.first['chapter_id']);
    } catch (_) {
      return null;
    }
  }

  ({int chapterId, int page})? viewProgress(int comicId) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT chapter_id, page FROM view_log WHERE comic_id = ?',
        [comicId],
      );
      if (rows.isEmpty) {
        return null;
      }
      return (
        chapterId: _asInt(rows.first['chapter_id']),
        page: _asInt(rows.first['page']),
      );
    } catch (_) {
      return null;
    }
  }

  void upsertViewLog({
    required ComicSimple comic,
    required int chapterId,
    required int page,
    required int time,
  }) {
    final database = _db.maybeDb;
    if (database == null || comic.id <= 0) {
      return;
    }
    _db.transaction((db) {
      _comics.upsertComicFromSimple(comic, sourceRank: 2);
      final now = DateTime.now().millisecondsSinceEpoch;
      db.execute(
        '''
INSERT INTO view_log (
  comic_id, chapter_id, page, last_view_time, name, author, description,
  cover, update_at, addtime, category_id, category_title, category_sub_id,
  category_sub_title, updated_at
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(comic_id) DO UPDATE SET
  chapter_id = excluded.chapter_id,
  page = excluded.page,
  last_view_time = excluded.last_view_time,
  name = excluded.name,
  author = excluded.author,
  description = excluded.description,
  cover = excluded.cover,
  update_at = excluded.update_at,
  addtime = excluded.addtime,
  category_id = excluded.category_id,
  category_title = excluded.category_title,
  category_sub_id = excluded.category_sub_id,
  category_sub_title = excluded.category_sub_title,
  updated_at = excluded.updated_at
''',
        [
          comic.id,
          chapterId,
          page,
          time,
          comic.name,
          comic.author,
          comic.description,
          comic.image,
          comic.updateAt,
          comic.addtime,
          comic.category.id,
          comic.category.title,
          comic.categorySub.id,
          comic.categorySub.title,
          now,
        ],
      );
      db.execute(
        '''
DELETE FROM view_log WHERE comic_id NOT IN (
  SELECT comic_id FROM view_log ORDER BY last_view_time DESC LIMIT 500
)
''',
      );
    });
  }

  void removeViewLogs(Iterable<int> comicIds) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    final ids = comicIds.toSet();
    if (ids.isEmpty) {
      return;
    }
    final placeholders = List.filled(ids.length, '?').join(',');
    try {
      database.execute(
        'DELETE FROM view_log WHERE comic_id IN ($placeholders)',
        ids.toList(),
      );
    } catch (error) {
      debugPrient('FkLocalDao removeViewLogs failed: $error');
    }
  }

  void clearViewLogs() {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      database.execute('DELETE FROM view_log');
    } catch (error) {
      debugPrient('FkLocalDao clearViewLogs failed: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // Block list
  // ---------------------------------------------------------------------------

  Set<int> blockedIds() {
    final database = _db.maybeDb;
    if (database == null) {
      return <int>{};
    }
    try {
      final rows = database.select('SELECT comic_id FROM block_list');
      return {for (final row in rows) _asInt(row['comic_id'])};
    } catch (error) {
      debugPrient('FkLocalDao blockedIds failed: $error');
      return <int>{};
    }
  }

  void setBlocked(int comicId, bool blocked) {
    final database = _db.maybeDb;
    if (database == null || comicId <= 0) {
      return;
    }
    _db.transaction((db) {
      final now = DateTime.now().millisecondsSinceEpoch;
      _comics.ensureComic(comicId);
      if (blocked) {
        db.execute(
          'INSERT INTO block_list (comic_id, blocked_at) VALUES (?, ?) '
          'ON CONFLICT(comic_id) DO UPDATE SET blocked_at = excluded.blocked_at',
          [comicId, now],
        );
      } else {
        db.execute('DELETE FROM block_list WHERE comic_id = ?', [comicId]);
      }
      db.execute(
        'UPDATE comic SET is_blocked = ?, updated_at = ? WHERE id = ?',
        [blocked ? 1 : 0, now, comicId],
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Tags / search history
  // ---------------------------------------------------------------------------

  List<String> tags() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        'SELECT tag FROM my_tags ORDER BY sort_order ASC, tag ASC',
      );
      return [for (final row in rows) _asText(row['tag'])];
    } catch (error) {
      debugPrient('FkLocalDao tags failed: $error');
      return const [];
    }
  }

  void replaceTags(List<String> tags) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      db.execute('DELETE FROM my_tags');
      for (var index = 0; index < tags.length; index++) {
        db.execute(
          'INSERT INTO my_tags (tag, sort_order) VALUES (?, ?)',
          [tags[index], index],
        );
      }
    });
  }

  List<SearchHistory> searchHistory() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        r'SELECT "query", last_search_time FROM search_history '
        'ORDER BY last_search_time DESC LIMIT 50',
      );
      return [
        for (final row in rows)
          SearchHistory(
            searchQuery: _asText(row['query']),
            lastSearchTime: _asInt(row['last_search_time']),
          ),
      ];
    } catch (error) {
      debugPrient('FkLocalDao searchHistory failed: $error');
      return const [];
    }
  }

  void replaceSearchHistory(List<SearchHistory> items) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      db.execute('DELETE FROM search_history');
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final item in items.take(50)) {
        final query = item.searchQuery.trim();
        if (query.isEmpty) {
          continue;
        }
        db.execute(
          'INSERT INTO search_history ("query", last_search_time, updated_at) '
          'VALUES (?, ?, ?) ON CONFLICT("query") DO UPDATE SET '
          'last_search_time = excluded.last_search_time, '
          'updated_at = excluded.updated_at',
          [query, item.lastSearchTime, now],
        );
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Downloads / order
  // ---------------------------------------------------------------------------

  List<DownloadAlbum> downloads() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        'SELECT d.* FROM downloads_snapshot d '
        'LEFT JOIN download_order o ON o.comic_id = d.album_id '
        'ORDER BY COALESCE(o.seen_at, 0) DESC, d.album_id DESC',
      );
      final result = <DownloadAlbum>[];
      for (final row in rows) {
        final map = _downloadMap(row);
        try {
          result.add(DownloadAlbum.fromJson(map));
        } catch (error) {
          debugPrient('FkLocalDao download decode failed: $error');
        }
      }
      return result;
    } catch (error) {
      debugPrient('FkLocalDao downloads failed: $error');
      return const [];
    }
  }

  void replaceDownloads(List<DownloadAlbum> downloads) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      db.execute('DELETE FROM downloads_snapshot');
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final entry in downloads) {
        if (entry.id <= 0) {
          continue;
        }
        db.execute(
          '''
INSERT INTO downloads_snapshot (
  album_id, name, author, tags, works, description,
  dl_square_cover_status, dl_3x4_cover_status, dl_status, image_count,
  dled_image_count, last_error_json, updated_at
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
''',
          [
            entry.id,
            entry.name,
            entry.author,
            entry.tags,
            entry.works,
            entry.description,
            entry.dlSquareCoverStatus,
            entry.dl_3x4CoverStatus,
            entry.dlStatus,
            entry.imageCount,
            entry.dledImageCount,
            _failureJson(entry.lastError),
            now,
          ],
        );
      }
    });
  }

  Map<int, int> downloadOrder() {
    final database = _db.maybeDb;
    if (database == null) {
      return <int, int>{};
    }
    try {
      final rows = database.select('SELECT comic_id, seen_at FROM download_order');
      return {
        for (final row in rows)
          _asInt(row['comic_id']): _asInt(row['seen_at']),
      };
    } catch (error) {
      debugPrient('FkLocalDao downloadOrder failed: $error');
      return <int, int>{};
    }
  }

  void replaceDownloadOrder(Map<int, int> seenAt) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      db.execute('DELETE FROM download_order');
      for (final entry in seenAt.entries) {
        if (entry.key <= 0 || entry.value <= 0) {
          continue;
        }
        db.execute(
          'INSERT INTO download_order (comic_id, seen_at) VALUES (?, ?)',
          [entry.key, entry.value],
        );
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Idle rounds
  // ---------------------------------------------------------------------------

  /// Inserts a newly opened idle round and returns its row id (0 when the
  /// database is unavailable).
  int createIdleRound(int number, DateTime startedAt) {
    final database = _db.maybeDb;
    if (database == null) {
      return 0;
    }
    try {
      database.execute(
        'INSERT INTO idle_round (round_no, started_at, elapsed_ms) '
        'VALUES (?, ?, 0)',
        [number, startedAt.millisecondsSinceEpoch],
      );
      return database.lastInsertRowId;
    } catch (error) {
      debugPrient('FkLocalDao createIdleRound failed: $error');
      return 0;
    }
  }

  void updateIdleRound(
    int id, {
    required int images,
    required int bytes,
    required Duration elapsed,
    DateTime? endedAt,
  }) {
    final database = _db.maybeDb;
    if (database == null || id <= 0) {
      return;
    }
    try {
      database.execute(
        'UPDATE idle_round SET images = ?, bytes = ?, elapsed_ms = ?, '
        'ended_at = ? WHERE id = ?',
        [
          images,
          bytes,
          elapsed.inMilliseconds,
          endedAt?.millisecondsSinceEpoch,
          id,
        ],
      );
    } catch (error) {
      debugPrient('FkLocalDao updateIdleRound failed: $error');
    }
  }

  void deleteIdleRound(int id) {
    final database = _db.maybeDb;
    if (database == null || id <= 0) {
      return;
    }
    try {
      database.execute('DELETE FROM idle_round WHERE id = ?', [id]);
    } catch (error) {
      debugPrient('FkLocalDao deleteIdleRound failed: $error');
    }
  }

  List<FkIdleRoundRow> idleRounds({int limit = 300}) {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        'SELECT id, round_no, started_at, ended_at, elapsed_ms, images, bytes '
        'FROM idle_round ORDER BY started_at DESC, id DESC LIMIT ?',
        [limit],
      );
      return [
        for (final row in rows)
          FkIdleRoundRow(
            id: _asInt(row['id']),
            number: _asInt(row['round_no']),
            startedAt: DateTime.fromMillisecondsSinceEpoch(
              _asInt(row['started_at']),
            ),
            endedAt: _asNullableInt(row['ended_at']) == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(
                    _asInt(row['ended_at']),
                  ),
            elapsed: Duration(milliseconds: _asInt(row['elapsed_ms'])),
            images: _asInt(row['images']),
            bytes: _asInt(row['bytes']),
          ),
      ];
    } catch (error) {
      debugPrient('FkLocalDao idleRounds failed: $error');
      return const [];
    }
  }

  // ---------------------------------------------------------------------------
  // Meta / maintenance
  // ---------------------------------------------------------------------------

  String? readMeta(String key) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select('SELECT v FROM app_meta WHERE k = ?', [key]);
      if (rows.isEmpty) {
        return null;
      }
      return _asText(rows.first['v']);
    } catch (_) {
      return null;
    }
  }

  void writeMeta(String key, String value) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      database.execute(
        'INSERT INTO app_meta (k, v) VALUES (?, ?) '
        'ON CONFLICT(k) DO UPDATE SET v = excluded.v',
        [key, value],
      );
    } catch (error) {
      debugPrient('FkLocalDao writeMeta failed: $error');
    }
  }

  /// Deletes user-owned business tables; the API cache is intentionally kept.
  void clearBusinessTables() {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      for (final table in const [
        'favorite_item',
        'favorite_folder',
        'view_log',
        'block_list',
        'my_tags',
        'search_history',
        'downloads_snapshot',
        'download_order',
        'list_entry',
        'list_slot',
        'comic_chapter',
      ]) {
        db.execute('DELETE FROM $table');
      }
      db.execute(
        'UPDATE comic SET is_favorite = 0, favorite_folder_id = 0, '
        'favorite_added_at = NULL, is_blocked = 0, index_registered = 0, '
        'cached_images = 0, cached_bytes = 0, detail_updated_at = NULL, '
        'detail_bytes = 0, chapter_count = 0, chapter_totals_known = 0',
      );
    });
  }
}

ComicSimple _comicFromRow(Row row, {int imageCount = 0}) {
  return ComicSimple.fromJson(<String, dynamic>{
    'id': _asInt(row['comic_id'] ?? row['id']),
    'name': _asText(row['name']),
    'author': _asText(row['author']),
    'description': _asText(row['description']),
    'image': _asText(row['cover']),
    'update_at': _asNullableInt(row['update_at']),
    'addtime': _asNullableInt(row['addtime']),
    'image_count': imageCount,
    'category': {
      'id': _asNullableText(row['category_id']),
      'title': _asNullableText(row['category_title']),
    },
    'category_sub': {
      'id': _asNullableText(row['category_sub_id']),
      'title': _asNullableText(row['category_sub_title']),
    },
  });
}

Map<String, dynamic> _downloadMap(Row row) {
  final map = <String, dynamic>{
    'id': _asInt(row['album_id']),
    'name': _asText(row['name']),
    'author': _asText(row['author']),
    'tags': _asText(row['tags']),
    'works': _asText(row['works']),
    'description': _asText(row['description']),
    'dl_square_cover_status': _asInt(row['dl_square_cover_status']),
    'dl_3x4_cover_status': _asInt(row['dl_3x4_cover_status']),
    'dl_status': _asInt(row['dl_status']),
    'image_count': _asInt(row['image_count']),
    'dled_image_count': _asInt(row['dled_image_count']),
  };
  final rawError = _asNullableText(row['last_error_json']);
  if (rawError != null) {
    try {
      map['last_error'] = jsonDecode(rawError);
    } catch (_) {}
  }
  return map;
}

String? _failureJson(DownloadFailure? failure) {
  if (failure == null) {
    return null;
  }
  final kind = switch (failure.kind) {
    DownloadFailureKind.chapter => 'chapter',
    DownloadFailureKind.image => 'image',
    DownloadFailureKind.storage => 'storage',
  };
  return jsonEncode({'kind': kind, 'chapter_id': failure.chapterId});
}

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse('${value ?? ''}') ?? 0;
}

int? _asNullableInt(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse('$value');
}

String _asText(Object? value) => value == null ? '' : '$value';

String? _asNullableText(Object? value) {
  if (value == null) {
    return null;
  }
  final text = '$value';
  return text.isEmpty ? null : text;
}
