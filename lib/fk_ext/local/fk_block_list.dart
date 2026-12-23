import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';

import '../db/fk_db.dart';
import '../db/fk_local_dao.dart';

/// Permanently hidden comics.
///
/// Ids live in the local `block_list` table and the `comic.is_blocked` flag.
/// Blocked entries are filtered from browse/search lists, the local view log
/// and the per-comic detail cache. There is intentionally no in-app management
/// screen.
class FkBlockList {
  FkBlockList();

  static final FkBlockList instance = FkBlockList();

  final Set<int> _ids = <int>{};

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

  bool contains(int id) => _ids.contains(id);

  /// Drops the in-memory copy and re-reads from the database.
  Future<void> reload() async {
    _ids.clear();
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> block(int id) async {
    if (id <= 0) {
      return;
    }
    await init();
    if (_ids.add(id)) {
      FkLocalDao.instance.setBlocked(id, true);
      _bump();
    }
  }

  Future<void> unblock(int id) async {
    await init();
    if (_ids.remove(id)) {
      FkLocalDao.instance.setBlocked(id, false);
      _bump();
    }
  }

  Future<void> _restore() async {
    try {
      await FkDb.instance.init();
      _ids.addAll(FkLocalDao.instance.blockedIds());
    } catch (e) {
      debugPrient('FkBlockList restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
