import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

import '../db/fk_db.dart';
import '../db/fk_local_dao.dart';

/// Local, offline-first search history stored in the SQLite database.
class FkSearchHistory {
  FkSearchHistory();

  static final FkSearchHistory instance = FkSearchHistory();

  static const _limit = 50;

  final List<SearchHistory> _items = [];

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool _loaded = false;
  Future<void>? _loading;
  Timer? _saveTimer;
  bool _mergingRemote = false;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  bool get loaded => _loaded;

  List<SearchHistory> get all => List.unmodifiable(_items);

  Future<void> record(String query) async {
    final normalized = query.trim();
    if (normalized.isEmpty) {
      return;
    }
    await init();
    _items.removeWhere((item) => item.searchQuery == normalized);
    _items.insert(
      0,
      SearchHistory(
        searchQuery: normalized,
        lastSearchTime: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
    if (_items.length > _limit) {
      _items.removeRange(_limit, _items.length);
    }
    _saveSoon();
    _bump();
  }

  Future<void> remove(String query) async {
    await init();
    final before = _items.length;
    _items.removeWhere((item) => item.searchQuery == query);
    if (_items.length == before) {
      return;
    }
    _saveSoon();
    _bump();
  }

  Future<void> clear() async {
    await init();
    if (_items.isEmpty) {
      return;
    }
    _items.clear();
    _saveSoon();
    _bump();
  }

  /// Merges backend history once per app run without dropping local entries.
  Future<void> mergeRemote() async {
    if (_mergingRemote) {
      return;
    }
    _mergingRemote = true;
    try {
      await init();
      final remote = await methods.lastSearchHistories(_limit);
      var changed = false;
      for (final entry in remote) {
        final query = entry.searchQuery.trim();
        if (query.isEmpty) {
          continue;
        }
        final existing = _items.indexWhere((item) => item.searchQuery == query);
        if (existing >= 0) {
          if (entry.lastSearchTime > _items[existing].lastSearchTime) {
            _items[existing] = entry;
            changed = true;
          }
          continue;
        }
        _items.add(entry);
        changed = true;
      }
      if (changed) {
        _items.sort((a, b) => b.lastSearchTime.compareTo(a.lastSearchTime));
        if (_items.length > _limit) {
          _items.removeRange(_limit, _items.length);
        }
        _saveSoon();
        _bump();
      }
    } catch (e) {
      debugPrient('FkSearchHistory merge failed: $e');
    } finally {
      _mergingRemote = false;
    }
  }

  /// Drops the in-memory copy and re-reads from the database.
  Future<void> reload() async {
    _items.clear();
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> _restore() async {
    try {
      await FkDb.instance.init();
      _items.addAll(FkLocalDao.instance.searchHistory());
    } catch (e) {
      debugPrient('FkSearchHistory restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 250), () {
      FkLocalDao.instance.replaceSearchHistory(_items);
    });
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
