import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../db/fk_db.dart';
import '../db/fk_local_dao.dart';

/// Stable download-list ordering by the moment a record was first seen.
class FkDownloadOrder {
  FkDownloadOrder();

  static final FkDownloadOrder instance = FkDownloadOrder();

  final Map<int, int> _seenAt = {};
  bool _loaded = false;
  Future<void>? _loading;

  bool get loaded => _loaded;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  /// Returns [albums] sorted newest-first using the persisted first-seen time.
  Future<List<DownloadAlbum>> sort(List<DownloadAlbum> albums) async {
    await init();
    if (albums.isEmpty) {
      return albums;
    }
    var changed = false;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var index = 0; index < albums.length; index++) {
      final id = albums[index].id;
      if (_seenAt.containsKey(id)) {
        continue;
      }
      // Preserve the first observed backend order instead of randomizing it.
      _seenAt[id] = now - index;
      changed = true;
    }
    if (changed) {
      FkLocalDao.instance.replaceDownloadOrder(_seenAt);
    }
    final sorted = List<DownloadAlbum>.from(albums);
    sorted.sort((a, b) {
      final left = _seenAt[a.id] ?? 0;
      final right = _seenAt[b.id] ?? 0;
      if (left != right) {
        return right.compareTo(left);
      }
      return b.id.compareTo(a.id);
    });
    return sorted;
  }

  /// Drops the in-memory copy and re-reads from the database.
  Future<void> reload() async {
    _seenAt.clear();
    _loaded = false;
    _loading = null;
    await init();
  }

  Future<void> _restore() async {
    try {
      await FkDb.instance.init();
      _seenAt.addAll(FkLocalDao.instance.downloadOrder());
    } catch (e) {
      debugPrient('FkDownloadOrder restore failed: $e');
    }
    _loaded = true;
    _loading = null;
  }
}
