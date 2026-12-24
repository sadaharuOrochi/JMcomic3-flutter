import 'dart:convert';

import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/method_response_decoder.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fk_db.dart';

/// One row of the `comic` table, used to merge snapshots without REPLACE.
class _ComicData {
  _ComicData(this.id);

  factory _ComicData.fromRow(Row row) {
    final data = _ComicData(_asInt(row['id']));
    data
      ..name = _asText(row['name'])
      ..author = _asText(row['author'])
      ..description = _asText(row['description'])
      ..cover = _asText(row['cover'])
      ..updateAt = _asNullableInt(row['update_at'])
      ..addtime = _asNullableInt(row['addtime'])
      ..categoryId = _asNullableText(row['category_id'])
      ..categoryTitle = _asNullableText(row['category_title'])
      ..categorySubId = _asNullableText(row['category_sub_id'])
      ..categorySubTitle = _asNullableText(row['category_sub_title'])
      ..imageTotal = _asInt(row['image_total'])
      ..imageTotalSource = _asInt(row['image_total_source'])
      ..imageTotalAt = _asNullableInt(row['image_total_at'])
      ..chapterCount = _asInt(row['chapter_count'])
      ..chapterTotalsKnown = _asInt(row['chapter_totals_known'])
      ..cachedImages = _asInt(row['cached_images'])
      ..cachedBytes = _asInt(row['cached_bytes'])
      ..cachedImagesAt = _asNullableInt(row['cached_images_at'])
      ..detailUpdatedAt = _asNullableInt(row['detail_updated_at'])
      ..detailBytes = _asInt(row['detail_bytes'])
      ..detailListedAt = _asNullableInt(row['detail_listed_at'])
      ..detailFetchedAt = _asNullableInt(row['detail_fetched_at'])
      ..isFavorite = _asInt(row['is_favorite'])
      ..favoriteFolderId = _asInt(row['favorite_folder_id'])
      ..favoriteAddedAt = _asNullableInt(row['favorite_added_at'])
      ..isBlocked = _asInt(row['is_blocked'])
      ..indexRegistered = _asInt(row['index_registered'])
      ..sourceRank = _asInt(row['source_rank'])
      ..createdAt = _asInt(row['created_at'])
      ..updatedAt = _asInt(row['updated_at']);
    return data;
  }

  int id;
  String name = '';
  String author = '';
  String description = '';
  String cover = '';
  int? updateAt;
  int? addtime;
  String? categoryId;
  String? categoryTitle;
  String? categorySubId;
  String? categorySubTitle;
  int imageTotal = 0;
  int imageTotalSource = 0;
  int? imageTotalAt;
  int chapterCount = 0;
  int chapterTotalsKnown = 0;
  int cachedImages = 0;
  int cachedBytes = 0;
  int? cachedImagesAt;
  int? detailUpdatedAt;
  int detailBytes = 0;
  int? detailListedAt;
  int? detailFetchedAt;
  int isFavorite = 0;
  int favoriteFolderId = 0;
  int? favoriteAddedAt;
  int isBlocked = 0;
  int indexRegistered = 0;
  int sourceRank = 0;
  int createdAt = 0;
  int updatedAt = 0;
}

/// Consistency transaction center for comic data.
///
/// Every write that changes a comic snapshot, its chapters, favorites, view
/// log, list entries or image counters goes through this class. Related tables
/// are updated inside one SQLite transaction, so no list can observe a stale
/// cover or an outdated image count.
class FkComicRepository {
  FkComicRepository._();

  static final FkComicRepository instance = FkComicRepository._();

  FkDb get _db => FkDb.instance;

  /// Stores one API payload and synchronizes all derived comic state.
  void storeApiPayload(
    String key,
    String raw, {
    required int updatedAt,
    required int createdAt,
  }) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    final bucket = _bucketForKey(key);
    final parts = key.split('|');
    final method = parts.isEmpty ? '' : parts.first;
    final subjectId = parts.length > 1 ? parts[1] : '';
    _db.transaction((db) {
      db.execute(
        '''
INSERT INTO api_cache
  (cache_key, bucket, method, subject_id, payload, updated_at, created_at, entry_count, bytes)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(cache_key) DO UPDATE SET
  bucket = excluded.bucket,
  method = excluded.method,
  subject_id = excluded.subject_id,
  payload = excluded.payload,
  updated_at = excluded.updated_at,
  entry_count = excluded.entry_count,
  bytes = excluded.bytes
''',
        [
          key,
          bucket,
          method,
          subjectId,
          raw,
          updatedAt,
          createdAt,
          _countEntries(raw),
          utf8.encode(raw).length,
        ],
      );
      if (key.startsWith('album|')) {
        _applyAlbumPayload(db, raw, updatedAt);
      } else if (key.startsWith('chapter|')) {
        _applyChapterPayload(db, raw, updatedAt);
      } else if (key.startsWith('album_listing_date|')) {
        _applyListingDate(db, subjectId, raw);
      }
    });
  }

  String? readApiPayload(String key) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT payload FROM api_cache WHERE cache_key = ?',
        [key],
      );
      if (rows.isEmpty) {
        return null;
      }
      return _asText(rows.first['payload']);
    } catch (error) {
      debugPrient('FkComicRepository readApiPayload failed [$key]: $error');
      return null;
    }
  }

  int? apiUpdatedAt(String key) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT updated_at, created_at FROM api_cache WHERE cache_key = ?',
        [key],
      );
      if (rows.isEmpty) {
        return null;
      }
      return _asNullableInt(rows.first['updated_at']);
    } catch (_) {
      return null;
    }
  }

  int? apiCreatedAt(String key) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT created_at FROM api_cache WHERE cache_key = ?',
        [key],
      );
      if (rows.isEmpty) {
        return null;
      }
      return _asNullableInt(rows.first['created_at']);
    } catch (_) {
      return null;
    }
  }

  int? apiEntryCount(String key) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT entry_count FROM api_cache WHERE cache_key = ?',
        [key],
      );
      if (rows.isEmpty) {
        return null;
      }
      return _asNullableInt(rows.first['entry_count']);
    } catch (_) {
      return null;
    }
  }

  /// Highest `updated_at` for any cached key with [prefix].
  int? latestApiUpdatedAt(String prefix) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT MAX(updated_at) AS u FROM api_cache WHERE cache_key LIKE ? '
        r"ESCAPE '\'",
        ['${_escapeLike(prefix)}%'],
      );
      if (rows.isEmpty) {
        return null;
      }
      return _asNullableInt(rows.first['u']);
    } catch (_) {
      return null;
    }
  }

  int apiBytesWithPrefix(String prefix) {
    final database = _db.maybeDb;
    if (database == null) {
      return 0;
    }
    try {
      final rows = database.select(
        'SELECT COALESCE(SUM(bytes), 0) AS b FROM api_cache '
        r"WHERE cache_key LIKE ? ESCAPE '\'",
        ['${_escapeLike(prefix)}%'],
      );
      if (rows.isEmpty) {
        return 0;
      }
      return _asInt(rows.first['b']);
    } catch (_) {
      return 0;
    }
  }

  void removeApiWithPrefix(String prefix) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      database.execute(
        r"DELETE FROM api_cache WHERE cache_key LIKE ? ESCAPE '\'",
        ['${_escapeLike(prefix)}%'],
      );
    } catch (error) {
      debugPrient('FkComicRepository removeApiWithPrefix failed: $error');
    }
  }

  void removeApiKey(String key) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      database.execute('DELETE FROM api_cache WHERE cache_key = ?', [key]);
    } catch (error) {
      debugPrient('FkComicRepository removeApiKey failed: $error');
    }
  }

  void clearApiCache() {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      database.execute('DELETE FROM api_cache');
    } catch (error) {
      debugPrient('FkComicRepository clearApiCache failed: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // Album / chapter transactions
  // ---------------------------------------------------------------------------

  void _applyAlbumPayload(Database db, String raw, int updatedAt) {
    final AlbumResponse album;
    try {
      album = decodeEntityResponse(raw, 'album', AlbumResponse.fromJson);
    } catch (error) {
      debugPrient('FkComicRepository album decode failed: $error');
      return;
    }
    if (album.id <= 0) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final data = _readComic(db, album.id) ?? _ComicData(album.id);
    if (data.createdAt == 0) {
      data.createdAt = now;
    }
    _mergeText(album.name, (value) => data.name = value);
    _mergeText(album.author.join('/'), (value) => data.author = value);
    _mergeText(album.description, (value) => data.description = value);
    if (album.images.isNotEmpty) {
      data.cover = album.images.first;
    }
    data.updateAt = album.updateAt ?? data.updateAt;
    data.addtime = album.addtime ?? data.addtime;
    data.detailUpdatedAt = updatedAt;
    data.detailBytes = utf8.encode(raw).length;
    data.detailFetchedAt = now;
    data.sourceRank = 3;
    data.updatedAt = now;

    final chapterIds = <int>{
      album.id,
      for (final series in album.series) series.id,
    };
    for (final series in album.series) {
      _upsertChapter(
        db,
        chapterId: series.id,
        comicId: album.id,
        name: series.name,
        sort: series.sort,
        imageTotal: 0,
        imagesJson: null,
        updatedAt: now,
      );
    }
    _upsertChapter(
      db,
      chapterId: album.id,
      comicId: album.id,
      name: album.name,
      sort: '',
      imageTotal: album.images.length,
      imagesJson: album.images.isEmpty ? null : jsonEncode(album.images),
      updatedAt: now,
    );
    data.chapterCount = chapterIds.length;
    _reconcileChaptersFromApiCache(db, album.id);
    _recountChapterTotals(db, data);

    _writeComic(db, data);
    _syncListEntries(db, data, now);
    _syncFavoriteSnapshot(db, data, now);
    _syncViewLogSnapshot(db, data, now);
  }

  void _applyChapterPayload(Database db, String raw, int updatedAt) {
    final ChapterResponse chapter;
    try {
      chapter = decodeEntityResponse(raw, 'chapter', ChapterResponse.fromJson);
    } catch (error) {
      debugPrient('FkComicRepository chapter decode failed: $error');
      return;
    }
    if (chapter.id <= 0) {
      return;
    }
    final rows = db.select(
      'SELECT comic_id FROM comic_chapter WHERE chapter_id = ?',
      [chapter.id],
    );
    if (rows.isEmpty) {
      // The album has not arrived yet; the chapter payload stays in api_cache
      // and is linked when applyAlbum next runs.
      return;
    }
    final comicId = _asInt(rows.first['comic_id']);
    if (comicId <= 0) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _upsertChapter(
      db,
      chapterId: chapter.id,
      comicId: comicId,
      name: chapter.name,
      sort: '',
      imageTotal: chapter.images.length,
      imagesJson: jsonEncode(chapter.images),
      updatedAt: now,
    );
    final data = _readComic(db, comicId);
    if (data == null) {
      return;
    }
    _recountChapterTotals(db, data);
    data.updatedAt = now;
    _writeComic(db, data);
  }

  void _applyListingDate(Database db, String subjectId, String raw) {
    final id = int.tryParse(subjectId.trim());
    if (id == null || id <= 0) {
      return;
    }
    int? value;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is int) {
        value = decoded;
      } else if (decoded is num) {
        value = decoded.toInt();
      } else if (decoded is String) {
        value = int.tryParse(decoded.trim());
      }
    } catch (_) {}
    if (value == null || value <= 0) {
      return;
    }
    final data = _readComic(db, id);
    if (data == null) {
      return;
    }
    data.detailListedAt = value;
    data.updatedAt = DateTime.now().millisecondsSinceEpoch;
    _writeComic(db, data);
  }

  void _reconcileChaptersFromApiCache(Database db, int comicId) {
    final rows = db.select(
      'SELECT chapter_id FROM comic_chapter '
      'WHERE comic_id = ? AND image_total = 0',
      [comicId],
    );
    if (rows.isEmpty) {
      return;
    }
    for (final row in rows) {
      final chapterId = _asInt(row['chapter_id']);
      if (chapterId <= 0) {
        continue;
      }
      final payloadRows = db.select(
        'SELECT payload FROM api_cache WHERE cache_key = ?',
        ['chapter|$chapterId'],
      );
      if (payloadRows.isEmpty) {
        continue;
      }
      try {
        final chapter = decodeEntityResponse(
          _asText(payloadRows.first['payload']),
          'chapter',
          ChapterResponse.fromJson,
        );
        if (chapter.images.isEmpty) {
          continue;
        }
        db.execute(
          'UPDATE comic_chapter SET image_total = ?, images_json = ? '
          'WHERE chapter_id = ?',
          [chapter.images.length, jsonEncode(chapter.images), chapterId],
        );
      } catch (error) {
        debugPrient('FkComicRepository reconcile chapter failed: $error');
      }
    }
  }

  void _recountChapterTotals(Database db, _ComicData data) {
    final rows = db.select(
      'SELECT COUNT(*) AS c, '
      'SUM(CASE WHEN image_total > 0 THEN 1 ELSE 0 END) AS k, '
      'SUM(image_total) AS s FROM comic_chapter WHERE comic_id = ?',
      [data.id],
    );
    if (rows.isEmpty) {
      return;
    }
    data.chapterCount = _asInt(rows.first['c']);
    data.chapterTotalsKnown = _asInt(rows.first['k']);
    final sum = _asInt(rows.first['s']);
    if (data.chapterCount > 0 &&
        data.chapterTotalsKnown == data.chapterCount &&
        sum > 0) {
      data.imageTotal = sum;
      data.imageTotalSource = 3;
      data.imageTotalAt = DateTime.now().millisecondsSinceEpoch;
    }
  }

  // ---------------------------------------------------------------------------
  // Comic snapshot writes
  // ---------------------------------------------------------------------------

  void upsertComicFromSimple(ComicSimple comic, {required int sourceRank}) {
    final database = _db.maybeDb;
    if (database == null || comic.id <= 0) {
      return;
    }
    _db.transaction((db) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final data = _readComic(db, comic.id) ?? _ComicData(comic.id);
      if (data.createdAt == 0) {
        data.createdAt = now;
      }
      if (data.sourceRank <= sourceRank) {
        _mergeText(comic.name, (value) => data.name = value);
        _mergeText(comic.author, (value) => data.author = value);
        _mergeText(comic.description, (value) => data.description = value);
        _mergeText(comic.image, (value) => data.cover = value);
        if (comic.updateAt != null) {
          data.updateAt = comic.updateAt;
        }
        if (comic.addtime != null) {
          data.addtime = comic.addtime;
        }
        data.categoryId = comic.category.id ?? data.categoryId;
        data.categoryTitle = comic.category.title ?? data.categoryTitle;
        data.categorySubId = comic.categorySub.id ?? data.categorySubId;
        data.categorySubTitle =
            comic.categorySub.title ?? data.categorySubTitle;
      }
      if (data.sourceRank < sourceRank) {
        data.sourceRank = sourceRank;
      }
      if (comic.imageCount > 0 &&
          (data.imageTotal == 0 || data.imageTotalSource <= sourceRank)) {
        data.imageTotal = comic.imageCount;
        data.imageTotalSource = sourceRank.clamp(1, 3);
        data.imageTotalAt = now;
      }
      data.updatedAt = now;
      _writeComic(db, data);
    });
  }

  /// Ensures a minimal `comic` row exists for [comicId].
  void ensureComic(int comicId) {
    final database = _db.maybeDb;
    if (database == null || comicId <= 0) {
      return;
    }
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      database.execute(
        'INSERT OR IGNORE INTO comic (id, created_at, updated_at) '
        'VALUES (?, ?, ?)',
        [comicId, now, now],
      );
    } catch (error) {
      debugPrient('FkComicRepository ensureComic failed: $error');
    }
  }

  void rememberImageTotal(int comicId, int total, {int source = 2}) {
    final database = _db.maybeDb;
    if (database == null || comicId <= 0 || total <= 0) {
      return;
    }
    _db.transaction((db) {
      ensureComic(comicId);
      final data = _readComic(db, comicId);
      if (data == null) {
        return;
      }
      final incomingSource = source.clamp(1, 3);
      if (data.imageTotal > 0 && data.imageTotalSource > incomingSource) {
        return;
      }
      data.imageTotal = total;
      data.imageTotalSource = incomingSource;
      data.imageTotalAt = DateTime.now().millisecondsSinceEpoch;
      data.updatedAt = data.imageTotalAt!;
      _writeComic(db, data);
      _syncListEntries(db, data, data.updatedAt);
      _syncFavoriteSnapshot(db, data, data.updatedAt);
      _syncViewLogSnapshot(db, data, data.updatedAt);
      db.execute(
        'UPDATE list_entry SET image_count = ? WHERE comic_id = ?',
        [total, comicId],
      );
    });
  }

  Map<int, int> knownImageTotals() {
    final database = _db.maybeDb;
    if (database == null) {
      return const {};
    }
    try {
      final rows = database.select(
        'SELECT id, image_total FROM comic WHERE image_total > 0',
      );
      return {
        for (final row in rows) _asInt(row['id']): _asInt(row['image_total']),
      };
    } catch (_) {
      return const {};
    }
  }

  int imageTotalOf(int comicId) {
    final database = _db.maybeDb;
    if (database == null || comicId <= 0) {
      return 0;
    }
    try {
      final rows = database.select(
        'SELECT image_total FROM comic WHERE id = ?',
        [comicId],
      );
      return rows.isEmpty ? 0 : _asInt(rows.first['image_total']);
    } catch (_) {
      return 0;
    }
  }

  int cachedImageCountOf(int comicId) {
    final database = _db.maybeDb;
    if (database == null || comicId <= 0) {
      return 0;
    }
    try {
      final rows = database.select(
        'SELECT cached_images FROM comic WHERE id = ?',
        [comicId],
      );
      return rows.isEmpty ? 0 : _asInt(rows.first['cached_images']);
    } catch (_) {
      return 0;
    }
  }

  int cachedChapterCount(int chapterId) {
    final database = _db.maybeDb;
    if (database == null || chapterId <= 0) {
      return 0;
    }
    try {
      final rows = database.select(
        'SELECT cached_images FROM comic_chapter WHERE chapter_id = ?',
        [chapterId],
      );
      return rows.isEmpty ? 0 : _asInt(rows.first['cached_images']);
    } catch (_) {
      return 0;
    }
  }

  /// Page count recorded for [chapterId], or 0 when it is still unknown.
  int chapterImageTotalOf(int chapterId) {
    final database = _db.maybeDb;
    if (database == null || chapterId <= 0) {
      return 0;
    }
    try {
      final rows = database.select(
        'SELECT image_total FROM comic_chapter WHERE chapter_id = ?',
        [chapterId],
      );
      return rows.isEmpty ? 0 : _asInt(rows.first['image_total']);
    } catch (_) {
      return 0;
    }
  }

  // ---------------------------------------------------------------------------
  // Image cache index
  // ---------------------------------------------------------------------------

  void registerComic({
    required int id,
    required String name,
    required Iterable<int> chapters,
    int imageTotal = 0,
  }) {
    final database = _db.maybeDb;
    if (database == null || id <= 0) {
      return;
    }
    _db.transaction((db) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final data = _readComic(db, id) ?? _ComicData(id);
      if (data.createdAt == 0) {
        data.createdAt = now;
      }
      _mergeText(name, (value) => data.name = value);
      if (imageTotal > 0 &&
          (data.imageTotal == 0 || data.imageTotalSource <= 2)) {
        data.imageTotal = imageTotal;
        data.imageTotalSource = 2;
        data.imageTotalAt = now;
      }
      data.indexRegistered = 1;
      data.updatedAt = now;
      _writeComic(db, data);
      for (final chapter in chapters) {
        if (chapter <= 0) {
          continue;
        }
        _upsertChapter(
          db,
          chapterId: chapter,
          comicId: id,
          name: '',
          sort: '',
          imageTotal: 0,
          imagesJson: null,
          updatedAt: now,
        );
      }
      final recount = _readComic(db, id);
      if (recount != null) {
        _recountChapterCount(db, recount);
        _writeComic(db, recount);
      }
      _syncListEntries(db, data, now);
      _syncFavoriteSnapshot(db, data, now);
      _syncViewLogSnapshot(db, data, now);
    });
  }

  void registerChapter(int chapterId, int comicId) {
    final database = _db.maybeDb;
    if (database == null || chapterId <= 0 || comicId <= 0) {
      return;
    }
    _db.transaction((db) {
      final now = DateTime.now().millisecondsSinceEpoch;
      ensureComic(comicId);
      _upsertChapter(
        db,
        chapterId: chapterId,
        comicId: comicId,
        name: '',
        sort: '',
        imageTotal: 0,
        imagesJson: null,
        updatedAt: now,
      );
    });
  }

  void rememberChapterPreloaded({
    required int comicId,
    required int chapterId,
    required int cached,
    int bytes = 0,
  }) {
    final database = _db.maybeDb;
    if (database == null || comicId <= 0 || chapterId <= 0) {
      return;
    }
    _db.transaction((db) {
      final now = DateTime.now().millisecondsSinceEpoch;
      ensureComic(comicId);
      _upsertChapterCounts(
        db,
        comicId: comicId,
        chapterId: chapterId,
        cached: cached < 0 ? 0 : cached,
        bytes: bytes,
        updatedAt: now,
      );
      final data = _readComic(db, comicId);
      if (data != null) {
        _recountCached(db, data);
        data.updatedAt = now;
        _writeComic(db, data);
      }
    });
  }

  void recountChapterCache(int comicId, int chapterId, int cached, int bytes) {
    rememberChapterPreloaded(
      comicId: comicId,
      chapterId: chapterId,
      cached: cached,
      bytes: bytes,
    );
  }

  void clearComicCaches(Iterable<int> ids) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    _db.transaction((db) {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final id in ids) {
        final data = _readComic(db, id);
        if (data == null) {
          continue;
        }
        db.execute(
          'UPDATE comic_chapter SET cached_images = 0, cached_bytes = 0 '
          'WHERE comic_id = ?',
          [id],
        );
        data
          ..cachedImages = 0
          ..cachedBytes = 0
          ..cachedImagesAt = now
          ..indexRegistered = 0
          ..detailUpdatedAt = null
          ..detailBytes = 0
          ..updatedAt = now;
        _writeComic(db, data);
      }
    });
  }

  List<FkCachedComicRow> cachedComicRows() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        '''
SELECT c.id, c.name, c.image_total, c.cached_images, c.cached_bytes,
       c.detail_updated_at, c.detail_bytes, c.index_registered
FROM comic c
WHERE c.index_registered = 1 AND c.is_blocked = 0
ORDER BY COALESCE(c.detail_updated_at, 0) DESC, c.id ASC
''',
      );
      return [for (final row in rows) FkCachedComicRow.fromRow(row)];
    } catch (error) {
      debugPrient('FkComicRepository cachedComicRows failed: $error');
      return const [];
    }
  }

  List<int> chapterIdsOf(int comicId) {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        'SELECT chapter_id FROM comic_chapter WHERE comic_id = ? '
        'ORDER BY chapter_id ASC',
        [comicId],
      );
      return [for (final row in rows) _asInt(row['chapter_id'])];
    } catch (_) {
      return const [];
    }
  }

  int? comicOfChapter(int chapterId) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final rows = database.select(
        'SELECT comic_id FROM comic_chapter WHERE chapter_id = ?',
        [chapterId],
      );
      if (rows.isEmpty) {
        return null;
      }
      final value = _asInt(rows.first['comic_id']);
      return value > 0 ? value : null;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  _ComicData? _readComic(Database db, int id) {
    final rows = db.select('SELECT * FROM comic WHERE id = ?', [id]);
    if (rows.isEmpty) {
      return null;
    }
    return _ComicData.fromRow(rows.first);
  }

  void _writeComic(Database db, _ComicData data) {
    final exists = db.select(
      'SELECT 1 FROM comic WHERE id = ?',
      [data.id],
    ).isNotEmpty;
    if (!exists) {
      db.execute(
        '''
INSERT INTO comic (
  id, name, author, description, cover, update_at, addtime,
  category_id, category_title, category_sub_id, category_sub_title,
  image_total, image_total_source, image_total_at,
  chapter_count, chapter_totals_known,
  cached_images, cached_bytes, cached_images_at,
  detail_updated_at, detail_bytes, detail_listed_at, detail_fetched_at,
  is_favorite, favorite_folder_id, favorite_added_at,
  is_blocked, index_registered, source_rank, created_at, updated_at
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
''',
        _comicValues(data),
      );
      return;
    }
    final values = _comicValues(data).sublist(1)
      ..add(data.id);
    db.execute(
      '''
UPDATE comic SET
  name=?, author=?, description=?, cover=?, update_at=?, addtime=?,
  category_id=?, category_title=?, category_sub_id=?, category_sub_title=?,
  image_total=?, image_total_source=?, image_total_at=?,
  chapter_count=?, chapter_totals_known=?,
  cached_images=?, cached_bytes=?, cached_images_at=?,
  detail_updated_at=?, detail_bytes=?, detail_listed_at=?, detail_fetched_at=?,
  is_favorite=?, favorite_folder_id=?, favorite_added_at=?,
  is_blocked=?, index_registered=?, source_rank=?, created_at=?, updated_at=?
WHERE id=?
''',
      values,
    );
  }

  List<Object?> _comicValues(_ComicData d) => [
    d.id,
    d.name,
    d.author,
    d.description,
    d.cover,
    d.updateAt,
    d.addtime,
    d.categoryId,
    d.categoryTitle,
    d.categorySubId,
    d.categorySubTitle,
    d.imageTotal,
    d.imageTotalSource,
    d.imageTotalAt,
    d.chapterCount,
    d.chapterTotalsKnown,
    d.cachedImages,
    d.cachedBytes,
    d.cachedImagesAt,
    d.detailUpdatedAt,
    d.detailBytes,
    d.detailListedAt,
    d.detailFetchedAt,
    d.isFavorite,
    d.favoriteFolderId,
    d.favoriteAddedAt,
    d.isBlocked,
    d.indexRegistered,
    d.sourceRank,
    d.createdAt,
    d.updatedAt,
  ];

  void _upsertChapter(
    Database db, {
    required int chapterId,
    required int comicId,
    required String name,
    required String sort,
    required int imageTotal,
    required String? imagesJson,
    required int updatedAt,
  }) {
    db.execute(
      '''
INSERT INTO comic_chapter
  (chapter_id, comic_id, name, sort, image_total, cached_images,
   cached_bytes, images_json, updated_at)
VALUES (?, ?, ?, ?, ?, 0, 0, ?, ?)
ON CONFLICT(chapter_id) DO UPDATE SET
  comic_id = excluded.comic_id,
  name = CASE WHEN excluded.name <> '' THEN excluded.name ELSE comic_chapter.name END,
  sort = CASE WHEN excluded.sort <> '' THEN excluded.sort ELSE comic_chapter.sort END,
  image_total = CASE WHEN excluded.image_total > 0 THEN excluded.image_total ELSE comic_chapter.image_total END,
  images_json = COALESCE(excluded.images_json, comic_chapter.images_json),
  updated_at = excluded.updated_at
''',
      [
        chapterId,
        comicId,
        name,
        sort,
        imageTotal,
        imagesJson,
        updatedAt,
      ],
    );
  }

  void _upsertChapterCounts(
    Database db, {
    required int comicId,
    required int chapterId,
    required int cached,
    required int bytes,
    required int updatedAt,
  }) {
    db.execute(
      '''
INSERT INTO comic_chapter
  (chapter_id, comic_id, name, sort, image_total, cached_images,
   cached_bytes, images_json, updated_at)
VALUES (?, ?, '', '', 0, ?, ?, NULL, ?)
ON CONFLICT(chapter_id) DO UPDATE SET
  comic_id = excluded.comic_id,
  cached_images = excluded.cached_images,
  cached_bytes = CASE WHEN excluded.cached_bytes > 0 THEN excluded.cached_bytes ELSE comic_chapter.cached_bytes END,
  updated_at = excluded.updated_at
''',
      [chapterId, comicId, cached, bytes, updatedAt],
    );
  }

  void _recountChapterCount(Database db, _ComicData data) {
    final rows = db.select(
      'SELECT COUNT(*) AS c FROM comic_chapter WHERE comic_id = ?',
      [data.id],
    );
    if (rows.isNotEmpty) {
      data.chapterCount = _asInt(rows.first['c']);
    }
  }

  void _recountCached(Database db, _ComicData data) {
    final rows = db.select(
      'SELECT COALESCE(SUM(cached_images), 0) AS i, '
      'COALESCE(SUM(cached_bytes), 0) AS b '
      'FROM comic_chapter WHERE comic_id = ?',
      [data.id],
    );
    if (rows.isEmpty) {
      return;
    }
    data.cachedImages = _asInt(rows.first['i']);
    data.cachedBytes = _asInt(rows.first['b']);
    data.cachedImagesAt = DateTime.now().millisecondsSinceEpoch;
  }

  void _syncListEntries(Database db, _ComicData data, int now) {
    db.execute(
      '''
UPDATE list_entry SET
  name=?, author=?, description=?, cover=?, update_at=?, addtime=?,
  category_id=?, category_title=?, category_sub_id=?, category_sub_title=?,
  image_count=?, snapshot_at=?
WHERE comic_id=?
''',
      [
        data.name,
        data.author,
        data.description,
        data.cover,
        data.updateAt,
        data.addtime,
        data.categoryId,
        data.categoryTitle,
        data.categorySubId,
        data.categorySubTitle,
        data.imageTotal,
        now,
        data.id,
      ],
    );
  }

  void _syncFavoriteSnapshot(Database db, _ComicData data, int now) {
    db.execute(
      '''
UPDATE favorite_item SET
  name=?, author=?, description=?, cover=?, update_at=?, addtime=?,
  category_id=?, category_title=?, category_sub_id=?, category_sub_title=?,
  updated_at=?
WHERE comic_id=?
''',
      [
        data.name,
        data.author,
        data.description,
        data.cover,
        data.updateAt,
        data.addtime,
        data.categoryId,
        data.categoryTitle,
        data.categorySubId,
        data.categorySubTitle,
        now,
        data.id,
      ],
    );
  }

  void _syncViewLogSnapshot(Database db, _ComicData data, int now) {
    db.execute(
      '''
UPDATE view_log SET
  name=?, author=?, description=?, cover=?, update_at=?, addtime=?,
  category_id=?, category_title=?, category_sub_id=?, category_sub_title=?,
  updated_at=?
WHERE comic_id=?
''',
      [
        data.name,
        data.author,
        data.description,
        data.cover,
        data.updateAt,
        data.addtime,
        data.categoryId,
        data.categoryTitle,
        data.categorySubId,
        data.categorySubTitle,
        now,
        data.id,
      ],
    );
  }
}

/// A cached comic row used by the image/detail cache list.
class FkCachedComicRow {
  const FkCachedComicRow({
    required this.id,
    required this.name,
    required this.imageTotal,
    required this.cachedImages,
    required this.cachedBytes,
    required this.detailUpdatedAt,
    required this.detailBytes,
  });

  factory FkCachedComicRow.fromRow(Row row) => FkCachedComicRow(
    id: _asInt(row['id']),
    name: _asText(row['name']),
    imageTotal: _asInt(row['image_total']),
    cachedImages: _asInt(row['cached_images']),
    cachedBytes: _asInt(row['cached_bytes']),
    detailUpdatedAt: _asNullableInt(row['detail_updated_at']),
    detailBytes: _asInt(row['detail_bytes']),
  );

  final int id;
  final String name;
  final int imageTotal;
  final int cachedImages;
  final int cachedBytes;
  final int? detailUpdatedAt;
  final int detailBytes;
}

void _mergeText(String value, void Function(String) assign) {
  if (value.trim().isNotEmpty) {
    assign(value);
  }
}

String _bucketForKey(String key) {
  for (final prefix in const [
    'album|',
    'chapter|',
    'forum|',
    'album_listing_date|',
    'find_view_log|',
  ]) {
    if (key.startsWith(prefix)) {
      return 'api_detail';
    }
  }
  for (final prefix in const [
    'comics|',
    'comic_search|',
    'page_view_log|',
    'categories|',
    'week|',
    'week_filter|',
    'games|',
    'tag_block|',
    'last_search_histories|',
  ]) {
    if (key.startsWith(prefix)) {
      return 'api_list';
    }
  }
  return 'api_other';
}

int _countEntries(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded.length;
    }
    if (decoded is Map) {
      for (final key in const [
        'list',
        'content',
        'categories',
        'series',
        'comments',
        'items',
        'images',
      ]) {
        final value = decoded[key];
        if (value is List) {
          return value.length;
        }
      }
    }
  } catch (_) {}
  return 0;
}

String _escapeLike(String input) => input
    .replaceAll(r'\', r'\\')
    .replaceAll('%', r'\%')
    .replaceAll('_', r'\_');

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
  return int.tryParse('${value}');
}

String _asText(Object? value) => value == null ? '' : '$value';

String? _asNullableText(Object? value) {
  if (value == null) {
    return null;
  }
  final text = '$value';
  return text.isEmpty ? null : text;
}
