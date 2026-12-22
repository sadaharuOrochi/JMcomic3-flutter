import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:jmcomic3/fk_ext/data/fk_data_cache.dart';
import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';
import 'package:jmcomic3/fk_ext/local/fk_block_list.dart';

import 'fk_image_cache.dart';

/// Live cache numbers for one comic, built by [FkImageCacheIndex.buildList].
class FkCachedComicInfo {
  FkCachedComicInfo({
    required this.id,
    required this.name,
    required this.chapterIds,
    required this.imageTotal,
    required this.cachedImages,
    required this.bytes,
    required this.detailAt,
    required this.detailBytes,
  });

  final int id;
  final String name;
  final List<int> chapterIds;

  /// Total pages reported by download metadata, or 0 when unknown.
  final int imageTotal;
  final int cachedImages;
  final int bytes;
  final DateTime? detailAt;
  final int detailBytes;

  bool get hasDetail => detailAt != null;
}

/// Per-comic bookkeeping for the public image cache: which chapters belong to
/// a comic, how many of its images are cached and how big the detail payload is.
///
/// The index only stores the comic -> chapters mapping (small JSON). Counts and
/// sizes are measured from the cache folders when the list is opened, so manual
/// deletions are always reflected and this file cannot drift.
class FkImageCacheIndex {
  FkImageCacheIndex();

  static final FkImageCacheIndex instance = FkImageCacheIndex();

  static const _fileName = 'fkImageCacheIndex.bin';

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Map<int, _ComicRecord> _comics = {};
  final Map<int, int> _chapterToComic = {};
  bool _loaded = false;
  Future<void>? _loading;

  bool get loaded => _loaded;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  /// Records a comic and its chapter ids; newer names win.
  void registerComic({
    required int id,
    required String name,
    required Iterable<int> chapters,
    int imageTotal = 0,
  }) {
    if (id <= 0) {
      return;
    }
    final record = _comics.putIfAbsent(id, () => _ComicRecord(id: id));
    if (name.trim().isNotEmpty) {
      record.name = name.trim();
    }
    if (imageTotal > 0) {
      record.imageTotal = imageTotal;
    }
    for (final chapter in chapters) {
      if (chapter <= 0) {
        continue;
      }
      record.chapters.add(chapter);
      _chapterToComic[chapter] = id;
    }
    _saveSoon();
    _bump();
  }

  void registerChapter(int chapterId, int comicId) {
    if (chapterId <= 0 || comicId <= 0) {
      return;
    }
    final record = _comics.putIfAbsent(
      comicId,
      () => _ComicRecord(id: comicId),
    );
    record.chapters.add(chapterId);
    _chapterToComic[chapterId] = comicId;
    _saveSoon();
  }

  int? comicOfChapter(int chapterId) => _chapterToComic[chapterId];

  /// Total pages reported by download metadata, or 0 when unknown.
  int imageTotalOf(int comicId) => _comics[comicId]?.imageTotal ?? 0;

  /// Images already preloaded into cache A for [comicId], summed over the
  /// chapters this index knows about.
  int preloadedOf(int comicId) => _comics[comicId]?.preloaded ?? 0;

  int chapterPreloadedOf(int comicId, int chapterId) =>
      _comics[comicId]?.chapterCached[chapterId] ?? 0;

  /// Records how many images of one chapter are already in cache A. The detail
  /// page fills this from the real cache contents so the idle task can skip a
  /// full album/chapter scan for fully preloaded favorites.
  void rememberChapterPreloaded({
    required int comicId,
    required int chapterId,
    required int cached,
  }) {
    if (comicId <= 0 || chapterId <= 0) {
      return;
    }
    final record = _comics.putIfAbsent(
      comicId,
      () => _ComicRecord(id: comicId),
    );
    final value = cached < 0 ? 0 : cached;
    if (record.chapterCached[chapterId] == value) {
      return;
    }
    record.chapterCached[chapterId] = value;
    _saveSoon();
    _bump();
  }

  /// Recounts one chapter by measuring the actual page cache folder.
  Future<int> recountChapter(int comicId, int chapterId) async {
    await init();
    if (comicId <= 0 || chapterId <= 0) {
      return 0;
    }
    final stats = await FkImageCache.instance.measure(['detail/$chapterId']);
    rememberChapterPreloaded(
      comicId: comicId,
      chapterId: chapterId,
      cached: stats.files,
    );
    return stats.files;
  }

  /// Recounts every chapter registered for [comicId].
  Future<int> recountComic(int comicId) async {
    await init();
    final record = _comics[comicId];
    if (record == null) {
      return 0;
    }
    record.chapterCached.removeWhere(
      (chapterId, _) => !record.chapters.contains(chapterId),
    );
    for (final chapter in record.chapters.toList(growable: false)) {
      await recountChapter(comicId, chapter);
    }
    return record.preloaded;
  }

  Future<void> recountComics(Iterable<int> ids) async {
    await init();
    for (final id in ids.toList(growable: false)) {
      await recountComic(id);
    }
  }


  /// Measures every registered comic against the current cache contents.
  Future<List<FkCachedComicInfo>> buildList() async {
    await init();
    await FkBlockList.instance.init();
    final result = <FkCachedComicInfo>[];
    for (final record in _comics.values) {
      if (FkBlockList.instance.contains(record.id)) {
        continue;
      }
      final chapters = record.chapters.toList(growable: false);
      final dirs = <String>[
        'list/${record.id}',
        for (final chapter in chapters) 'detail/$chapter',
      ];
      final stats = await FkImageCache.instance.measure(dirs);
      final detail = FkDataCache.instance.statWithPrefix('album|${record.id}|');
      result.add(
        FkCachedComicInfo(
          id: record.id,
          name: record.name,
          chapterIds: chapters,
          imageTotal: record.imageTotal,
          cachedImages: stats.files,
          bytes: stats.bytes,
          detailAt: detail?.updatedAt,
          detailBytes: detail?.bytes ?? 0,
        ),
      );
    }
    result.sort((a, b) {
      final left = a.detailAt?.millisecondsSinceEpoch ?? 0;
      final right = b.detailAt?.millisecondsSinceEpoch ?? 0;
      if (left != right) {
        return right.compareTo(left);
      }
      return a.id.compareTo(b.id);
    });
    return result;
  }

  /// Deletes the comic's image folders and its cached detail payload.
  Future<void> removeComics(Iterable<int> ids) async {
    await init();
    final dirs = <String>[];
    final removed = <int>[];
    for (final id in ids) {
      final record = _comics[id];
      if (record == null) {
        continue;
      }
      dirs.add('list/$id');
      for (final chapter in record.chapters) {
        dirs.add('detail/$chapter');
        _chapterToComic.remove(chapter);
      }
      removed.add(id);
      _comics.remove(id);
    }
    if (removed.isEmpty) {
      return;
    }
    await FkImageCache.instance.removeRelativeDirs(dirs);
    for (final id in removed) {
      await FkDataCache.instance.removeWithPrefix('album|$id|');
      await FkDataCache.instance.removeWithPrefix('album_listing_date|$id');
      await FkDataCache.instance.removeWithPrefix('find_view_log|$id');
    }
    // Chapter payloads are keyed only by chapter id.
    for (final dir in dirs) {
      if (!dir.startsWith('detail/')) {
        continue;
      }
      final chapter = int.tryParse(dir.substring(7));
      if (chapter != null) {
        await FkDataCache.instance.removeWithPrefix('chapter|$chapter');
      }
    }
    await _persist();
    _bump();
  }

  ValueListenable<int> get revisionListenable => revision;

  /// Drops the in-memory copy and re-reads from the cache root.
  Future<void> reload() async {
    _comics.clear();
    _chapterToComic.clear();
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> _restore() async {
    try {
      final root = await FkImageCache.instance.ensureReadyRoot();
      if (root == null) {
        _loading = null;
        return;
      }
      var file = File('$root/$_fileName');
      if (!await file.exists()) {
        final legacy = File('$root/fkImageCacheIndex.json');
        if (await legacy.exists()) {
          file = legacy;
        }
      }
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map && decoded['comics'] is List) {
          for (final item in decoded['comics'] as List) {
            if (item is! Map) {
              continue;
            }
            final id = _intOf(item['id']);
            if (id <= 0) {
              continue;
            }
            final record = _ComicRecord(id: id)
              ..name = '${item['name'] ?? ''}'
              ..imageTotal = _intOf(item['total']);
            final chapters = item['chapters'];
            if (chapters is List) {
              for (final chapter in chapters) {
                final value = _intOf(chapter);
                if (value > 0) {
                  record.chapters.add(value);
                  _chapterToComic[value] = id;
                }
              }
            }
            final cached = item['cached'];
            if (cached is Map) {
              for (final entry in cached.entries) {
                final chapterId = _intOf(entry.key);
                final value = _intOf(entry.value);
                if (chapterId > 0 && value > 0) {
                  record.chapterCached[chapterId] = value;
                }
              }
            }
            _comics[id] = record;
          }
        }
      }
    } catch (e) {
      debugPrient('FkImageCacheIndex restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  void _saveSoon() {
    // Writes are cheap and rare (one per opened detail page).
    Future<void>.delayed(const Duration(milliseconds: 200), _persist);
  }

  Future<void> _persist() async {
    try {
      final root = await FkImageCache.instance.ensureReadyRoot();
      if (root == null) {
        reportFkCacheStoreFailure(
          '图片缓存索引保存失败：缓存目录不可写（${effectiveFkCacheRoot()}）',
          location:
              'lib/fk_ext/images/fk_image_cache_index.dart:FkImageCacheIndex._persist',
        );
        return;
      }
      final data = {
        'comics': [
          for (final record in _comics.values)
            {
              'id': record.id,
              'name': record.name,
              'total': record.imageTotal,
              'chapters': record.chapters.toList(growable: false),
              'cached': {
                for (final entry in record.chapterCached.entries)
                  '${entry.key}': entry.value,
              },
            },
        ],
      };
      await File('$root/$_fileName')
          .writeAsString(jsonEncode(data), flush: true);
    } catch (e, stack) {
      debugPrient('FkImageCacheIndex save failed: $e\n$stack');
      reportFkCacheStoreFailure(
        '图片缓存索引保存失败：缓存目录不可写（${effectiveFkCacheRoot()}）',
        location:
            'lib/fk_ext/images/fk_image_cache_index.dart:FkImageCacheIndex._persist',
        error: e,
        stack: stack,
      );
    }
  }

  void _bump() {
    revision.value = revision.value + 1;
  }

  static int _intOf(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse('${value ?? ''}') ?? 0;
  }
}

class _ComicRecord {
  _ComicRecord({required this.id});

  final int id;
  String name = '';
  int imageTotal = 0;
  final Set<int> chapters = <int>{};
  final Map<int, int> chapterCached = <int, int>{};

  int get preloaded {
    var sum = 0;
    for (final value in chapterCached.values) {
      sum += value;
    }
    return sum;
  }
}

