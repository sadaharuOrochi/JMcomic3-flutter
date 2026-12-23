import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';

import '../db/fk_db.dart';
import '../db/fk_local_dao.dart';

/// User-maintained tag list ("MY_TAG"), stored in the local database.
class FkMyTags {
  FkMyTags();

  static final FkMyTags instance = FkMyTags();

  final List<String> _tags = [];

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool _loaded = false;
  Future<void>? _loading;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  bool get loaded => _loaded;

  List<String> get all => List.unmodifiable(_tags);

  bool contains(String tag) => _tags.contains(tag.trim());

  Future<void> add(String tag) async {
    final normalized = tag.trim();
    if (normalized.isEmpty) {
      return;
    }
    await init();
    if (_tags.contains(normalized)) {
      return;
    }
    _tags.add(normalized);
    _persist();
    _bump();
  }

  Future<void> remove(String tag) async {
    await init();
    if (!_tags.remove(tag)) {
      return;
    }
    _persist();
    _bump();
  }

  Future<void> rename(String from, String to) async {
    final target = to.trim();
    if (target.isEmpty) {
      return;
    }
    await init();
    final index = _tags.indexOf(from);
    if (index < 0 || _tags.contains(target)) {
      return;
    }
    _tags[index] = target;
    _persist();
    _bump();
  }

  /// Drops the in-memory copy and re-reads from the database.
  Future<void> reload() async {
    _tags.clear();
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> _restore() async {
    try {
      await FkDb.instance.init();
      _tags.addAll(FkLocalDao.instance.tags());
    } catch (e) {
      debugPrient('FkMyTags restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  void _persist() {
    FkLocalDao.instance.replaceTags(_tags);
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
