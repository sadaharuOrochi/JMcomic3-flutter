import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/fk_ext/data/fk_data_cache.dart';
import 'package:jmcomic3/fk_ext/local/fk_block_list.dart';

import '../db/fk_comic_repository.dart';
import '../db/fk_db.dart';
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

/// Per-comic bookkeeping for the public image cache.
///
/// The data lives in the `comic` / `comic_chapter` tables; this class only
/// coordinates measurements and exposes the synchronous lookups the UI needs.
class FkImageCacheIndex {
  FkImageCacheIndex();

  static final FkImageCacheIndex instance = FkImageCacheIndex();

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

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
    FkComicRepository.instance.registerComic(
      id: id,
      name: name,
      chapters: chapters,
      imageTotal: imageTotal,
    );
    _bump();
  }

  void registerChapter(int chapterId, int comicId) {
    if (chapterId <= 0 || comicId <= 0) {
      return;
    }
    FkComicRepository.instance.registerChapter(chapterId, comicId);
    _bump();
  }

  int? comicOfChapter(int chapterId) =>
      FkComicRepository.instance.comicOfChapter(chapterId);

  /// Total pages reported by download metadata, or 0 when unknown.
  int imageTotalOf(int comicId) =>
      FkComicRepository.instance.imageTotalOf(comicId);

  /// Images already preloaded into cache A for [comicId].
  int preloadedOf(int comicId) =>
      FkComicRepository.instance.cachedImageCountOf(comicId);

  int chapterPreloadedOf(int comicId, int chapterId) =>
      FkComicRepository.instance.cachedChapterCount(chapterId);

  /// Page count recorded for [chapterId], or 0 when it is still unknown.
  int chapterImageTotalOf(int chapterId) =>
      FkComicRepository.instance.chapterImageTotalOf(chapterId);

  /// Records how many images of one chapter are already in cache A.
  void rememberChapterPreloaded({
    required int comicId,
    required int chapterId,
    required int cached,
  }) {
    if (comicId <= 0 || chapterId <= 0) {
      return;
    }
    FkComicRepository.instance.rememberChapterPreloaded(
      comicId: comicId,
      chapterId: chapterId,
      cached: cached,
    );
    _bump();
  }

  /// Recounts one chapter by measuring the actual page cache folder.
  Future<int> recountChapter(int comicId, int chapterId) async {
    await init();
    if (comicId <= 0 || chapterId <= 0) {
      return 0;
    }
    final stats = await FkImageCache.instance.measure(['detail/$chapterId']);
    FkComicRepository.instance.rememberChapterPreloaded(
      comicId: comicId,
      chapterId: chapterId,
      cached: stats.files,
      bytes: stats.bytes,
    );
    _bump();
    return stats.files;
  }

  /// Recounts every chapter registered for [comicId].
  Future<int> recountComic(int comicId) async {
    await init();
    if (comicId <= 0) {
      return 0;
    }
    for (final chapter in FkComicRepository.instance.chapterIdsOf(comicId)) {
      await recountChapter(comicId, chapter);
    }
    return FkComicRepository.instance.cachedImageCountOf(comicId);
  }

  Future<void> recountComics(Iterable<int> ids) async {
    await init();
    for (final id in ids.toList(growable: false)) {
      await recountComic(id);
    }
  }

  /// Reads every registered comic from the database.
  Future<List<FkCachedComicInfo>> buildList() async {
    await init();
    await FkBlockList.instance.init();
    final result = <FkCachedComicInfo>[];
    for (final row in FkComicRepository.instance.cachedComicRows()) {
      result.add(
        FkCachedComicInfo(
          id: row.id,
          name: row.name,
          chapterIds: FkComicRepository.instance.chapterIdsOf(row.id),
          imageTotal: row.imageTotal,
          cachedImages: row.cachedImages,
          bytes: row.cachedBytes,
          detailAt: row.detailUpdatedAt == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(row.detailUpdatedAt!),
          detailBytes: row.detailBytes,
        ),
      );
    }
    return result;
  }

  /// Deletes the comic's image folders and its cached detail payload.
  Future<void> removeComics(Iterable<int> ids) async {
    await init();
    final dirs = <String>[];
    final removed = <int>[];
    final chaptersByComic = <int, List<int>>{};
    for (final id in ids) {
      final chapters = FkComicRepository.instance.chapterIdsOf(id);
      if (chapters.isEmpty) {
        continue;
      }
      chaptersByComic[id] = chapters;
      dirs.add('list/$id');
      for (final chapter in chapters) {
        dirs.add('detail/$chapter');
      }
      removed.add(id);
    }
    if (removed.isEmpty) {
      return;
    }
    FkComicRepository.instance.clearComicCaches(removed);
    await FkImageCache.instance.removeRelativeDirs(dirs);
    for (final id in removed) {
      await FkDataCache.instance.removeWithPrefix('album|$id|');
      await FkDataCache.instance.removeWithPrefix('album_listing_date|$id');
      await FkDataCache.instance.removeWithPrefix('find_view_log|$id');
    }
    for (final chapters in chaptersByComic.values) {
      for (final chapter in chapters) {
        await FkDataCache.instance.removeWithPrefix('chapter|$chapter');
      }
    }
    _bump();
  }

  ValueListenable<int> get revisionListenable => revision;

  /// Drops the in-memory state and re-reads from the database.
  Future<void> reload() async {
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> _restore() async {
    try {
      await FkDb.instance.init();
    } catch (e) {
      debugPrient('FkImageCacheIndex restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
