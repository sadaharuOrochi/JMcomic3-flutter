import 'package:flutter/foundation.dart';

import 'fk_image_cache_index.dart';

/// Total page counts learned for comics.
///
/// The favorite/idle scanners fetch album + chapter metadata and are the only
/// reliable source of an album's total image count. The image cache index
/// additionally knows the count for downloaded albums. Values are kept in
/// memory; the idle scanner fills them again after a restart.
class FkComicImageCounts {
  FkComicImageCounts._();

  static final FkComicImageCounts instance = FkComicImageCounts._();

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Map<int, int> _totals = <int, int>{};

  /// Total images for [comicId], or 0 when it has not been learned yet.
  int totalOf(int comicId) {
    final known = _totals[comicId];
    if (known != null && known > 0) {
      return known;
    }
    return FkImageCacheIndex.instance.imageTotalOf(comicId);
  }

  void remember(int comicId, int total) {
    if (comicId <= 0 || total <= 0 || _totals[comicId] == total) {
      return;
    }
    _totals[comicId] = total;
    revision.value = revision.value + 1;
  }
}
