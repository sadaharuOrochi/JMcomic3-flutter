import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

import '../fk_cache_alerts.dart';
import '../list_cache/fk_list_disk.dart';

/// Local, offline-first search history.
///
/// The backend keeps its own copy, but the panel must stay usable when the
/// backend/network is unavailable, so entries are persisted as JSON next to the
/// list cache and shown immediately when the search bar opens.
class FkSearchHistory {
  FkSearchHistory({FkListDisk? disk}) : _disk = disk ?? FkListDisk();

  static final FkSearchHistory instance = FkSearchHistory();

  static const _fileName = 'search_history.bin';
  static const _limit = 50;

  final FkListDisk _disk;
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

  /// Drops the in-memory copy and re-reads from the cache root.
  Future<void> reload() async {
    _items.clear();
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> _restore() async {
    try {
      final root = await _root();
      if (root == null) {
        _loading = null;
        return;
      }
      var file = File('$root/$_fileName');
      if (!await file.exists()) {
        final legacy = File('$root/search_history.json');
        if (await legacy.exists()) {
          file = legacy;
        }
      }
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map) {
              continue;
            }
            final entry = SearchHistory.fromJson(
              item.map((key, value) => MapEntry('$key', value)),
            );
            if (entry.searchQuery.trim().isNotEmpty) {
              _items.add(entry);
            }
          }
        }
      }
    } catch (e) {
      debugPrient('FkSearchHistory restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  Future<String?> _root() async {
    await _disk.ensureReady();
    return _disk.rootPath;
  }

  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_persist()),
    );
  }

  Future<void> _persist() async {
    try {
      final root = await _root();
      if (root == null) {
        reportFkCacheStoreFailure(
          '搜索历史保存失败：缓存目录不可写',
          location:
              'lib/fk_ext/search/fk_search_history.dart:FkSearchHistory._persist',
        );
        return;
      }
      final data = [for (final entry in _items) entry.toJson()];
      await File('$root/$_fileName')
          .writeAsString(jsonEncode(data), flush: true);
    } catch (e, stack) {
      debugPrient('FkSearchHistory save failed: $e\n$stack');
      reportFkCacheStoreFailure(
        '搜索历史保存失败：缓存目录不可写',
        location:
            'lib/fk_ext/search/fk_search_history.dart:FkSearchHistory._persist',
        error: e,
        stack: stack,
      );
    }
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
