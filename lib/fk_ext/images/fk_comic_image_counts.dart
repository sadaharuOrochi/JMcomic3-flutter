import 'package:flutter/foundation.dart';

import '../../basic/entities.dart';
import '../../basic/log.dart';
import '../../basic/method_response_decoder.dart';
import '../data/fk_data_cache.dart';
import '../db/fk_comic_repository.dart';
import '../db/fk_db.dart';

/// Total page counts learned for comics.
///
/// Sources, most authoritative first:
/// 1. the detail payload cache (`album` + every `chapter` JSON in `api_detail`);
/// 2. the favorite/idle scanner;
/// 3. the image cache index for downloaded albums.
///
/// Values are kept in memory and re-hydrated from the detail cache whenever a
/// count is requested but still unknown.
class FkComicImageCounts {
  FkComicImageCounts._();

  static final FkComicImageCounts instance = FkComicImageCounts._();

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Map<int, int> _totals = <int, int>{};
  final Set<int> _hydrating = <int>{};
  final Map<int, DateTime> _lastAttempt = <int, DateTime>{};
  bool _loaded = false;
  Future<void>? _loading;

  static const _retryAfter = Duration(seconds: 5);

  /// Loads the known totals from the `comic` table once per session.
  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      await FkDb.instance.init();
      if (FkDb.instance.isOpen) {
        _totals.addAll(FkComicRepository.instance.knownImageTotals());
      }
    } catch (error) {
      debugPrient('image count load failed: $error');
    }
    _loaded = true;
    _loading = null;
    revision.value = revision.value + 1;
  }

  /// Total images for [comicId], or 0 when it has not been learned yet.
  int totalOf(int comicId) {
    final stored = FkComicRepository.instance.imageTotalOf(comicId);
    if (stored > 0) {
      _totals[comicId] = stored;
      return stored;
    }
    final known = _totals[comicId];
    return known != null && known > 0 ? known : 0;
  }

  void remember(int comicId, int total) {
    if (comicId <= 0 || total <= 0 || _totals[comicId] == total) {
      return;
    }
    _totals[comicId] = total;
    FkComicRepository.instance.rememberImageTotal(comicId, total, source: 2);
    revision.value = revision.value + 1;
  }

  /// Tries to learn the total from the cached detail payloads. Safe to call
  /// from a widget build: it is throttled per comic and never issues requests.
  ///
  /// With [requireComplete] the value is only stored when every expected
  /// chapter payload was available, so an incomplete sum can never be mistaken
  /// for the real total by the idle task's "already complete" shortcut.
  Future<void> hydrateFromDetailCache(
    int comicId, {
    bool requireComplete = false,
  }) async {
    if (comicId <= 0 || _hydrating.contains(comicId)) {
      return;
    }
    if (totalOf(comicId) > 0) {
      return;
    }
    final last = _lastAttempt[comicId];
    if (last != null && DateTime.now().difference(last) < _retryAfter) {
      return;
    }
    _lastAttempt[comicId] = DateTime.now();
    _hydrating.add(comicId);
    try {
      final result = await _detailCachedTotal(comicId);
      if (result.total > 0 && (!requireComplete || result.complete)) {
        remember(comicId, result.total);
      }
    } catch (error) {
      debugPrient('image count hydrate failed for $comicId: $error');
    } finally {
      _hydrating.remove(comicId);
    }
  }

  /// Sums the chapter image lists that are already in the detail cache.
  ///
  /// The detail page caches the album under `album|<id>|<ignoreViewLog>|false`
  /// (it omits the listing date), while other callers use `|true`. Every known
  /// key shape is tried so a visited favorite can still report its count.
  Future<_DetailTotal> _detailCachedTotal(int comicId) async {
    final rawAlbum = await _cachedAlbum(comicId);
    if (rawAlbum == null || rawAlbum.trim().isEmpty) {
      return const _DetailTotal(0, false);
    }
    final album = decodeEntityResponse(
      rawAlbum,
      'album',
      AlbumResponse.fromJson,
    );
    if (album.series.isEmpty) {
      if (album.images.isNotEmpty) {
        return _DetailTotal(album.images.length, true);
      }
      final total = await _chapterImages(album.initialReadableChapterId);
      return _DetailTotal(total, total > 0);
    }
    var total = 0;
    var complete = true;
    for (final series in album.series) {
      final count = await _chapterImages(series.id);
      if (count <= 0) {
        complete = false;
      }
      total += count;
    }
    return _DetailTotal(total, complete && total > 0);
  }

  Future<String?> _cachedAlbum(int comicId) async {
    for (final key in [
      'album|$comicId|false|false',
      'album|$comicId|false|true',
      'album|$comicId|true|false',
      'album|$comicId|true|true',
    ]) {
      final raw = await FkDataCache.instance.peek(key);
      if (raw != null && raw.trim().isNotEmpty) {
        return raw;
      }
    }
    return null;
  }

  Future<int> _chapterImages(int chapterId) async {
    if (chapterId <= 0) {
      return 0;
    }
    final raw = await FkDataCache.instance.peek('chapter|$chapterId');
    if (raw == null || raw.trim().isEmpty) {
      return 0;
    }
    final chapter = decodeEntityResponse(
      raw,
      'chapter',
      ChapterResponse.fromJson,
    );
    return chapter.images.length;
  }
}

class _DetailTotal {
  const _DetailTotal(this.total, this.complete);

  final int total;

  /// True when every expected chapter payload was available.
  final bool complete;
}
