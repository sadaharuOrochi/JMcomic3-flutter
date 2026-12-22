import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../fk_cache_alerts.dart';
import '../list_cache/fk_list_disk.dart';

/// Guest-mode favorites: one JSON file next to the list cache, no backend.
///
/// The file keeps the folder list and the favorited comics (already normalized
/// [ComicSimple] payloads), so the favorites page can render offline and every
/// add/remove/folder action is local and instantaneous.
class FkLocalFavorites {
  FkLocalFavorites({FkListDisk? disk}) : _disk = disk ?? FkListDisk();

  static final FkLocalFavorites instance = FkLocalFavorites();

  /// Favorites page size, matching the backend's own paging density.
  static const int pageSize = 30;

  final FkListDisk _disk;
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Map<int, ComicSimple> _items = {};
  final Map<int, int> _folderOf = {};
  final Map<int, int> _addedAt = {};
  final List<FavoriteFolderItem> _folders = [];
  int _nextFid = 1;

  bool _loaded = false;
  Future<void>? _loading;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  bool get loaded => _loaded;

  List<FavoriteFolderItem> get folders => List.unmodifiable(_folders);

  /// All favorite entries, used by the idle detail-image backfill.
  List<ComicSimple> get allComics => List.unmodifiable(_items.values);

  bool isFavorite(int aid) => _items.containsKey(aid);

  int folderOf(int aid) => _folderOf[aid] ?? 0;

  int get length => _items.length;

  /// Drops the in-memory copy and re-reads from the cache root.
  Future<void> reload() async {
    _items.clear();
    _folderOf.clear();
    _addedAt.clear();
    _folders.clear();
    _nextFid = 1;
    _loaded = false;
    _loading = null;
    _bump();
    await init();
  }

  Future<void> _restore() async {
    try {
      final root = await _root();
      if (root == null) {
        // Root not writable (permission missing): stay unloaded so a later
        // retry can read the files once access is restored.
        _loading = null;
        return;
      }
      var file = File('$root/favorites.bin');
      if (!await file.exists()) {
        final legacy = File('$root/favorites.json');
        if (await legacy.exists()) {
          file = legacy;
        }
      }
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          _decodeFolders(decoded['folders']);
          _decodeItems(decoded['items']);
        }
      }
    } catch (e) {
      debugPrient('FkLocalFavorites restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  void _decodeFolders(Object? raw) {
    if (raw is! List) {
      return;
    }
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      try {
        final folder = FavoriteFolderItem.fromJson(
          item.map((key, value) => MapEntry('$key', value)),
        );
        if (folder.fid <= 0) {
          continue;
        }
        _folders.add(folder);
        if (folder.fid >= _nextFid) {
          _nextFid = folder.fid + 1;
        }
      } catch (e) {
        debugPrient('FkLocalFavorites folder decode failed: $e');
      }
    }
  }

  void _decodeItems(Object? raw) {
    if (raw is! List) {
      return;
    }
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      final comic = item['comic'];
      if (comic is! Map) {
        continue;
      }
      try {
        final simple = ComicSimple.fromJson(
          comic.map((key, value) => MapEntry('$key', value)),
        );
        if (simple.id <= 0) {
          continue;
        }
        _items[simple.id] = simple;
        _folderOf[simple.id] = _intOf(item['fid']);
        _addedAt[simple.id] = _intOf(item['added']);
      } catch (e) {
        debugPrient('FkLocalFavorites item decode failed: $e');
      }
    }
  }

  /// Toggles [comic]; returns true when it is now favorited.
  bool toggle(ComicSimple comic, {int folder = 0}) {
    if (_items.remove(comic.id) != null) {
      _folderOf.remove(comic.id);
      _addedAt.remove(comic.id);
      _saveSoon();
      _bump();
      return false;
    }
    _items[comic.id] = comic;
    _folderOf[comic.id] = folder;
    _addedAt[comic.id] = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _saveSoon();
    _bump();
    return true;
  }

  /// Replaces the stored metadata for an existing favorite without changing
  /// its folder, added time or favorite state.
  Future<void> updateComic(ComicSimple comic) async {
    await init();
    if (!_items.containsKey(comic.id)) {
      return;
    }
    _items[comic.id] = comic;
    _saveSoon();
    _bump();
  }

  bool remove(int aid) {
    if (_items.remove(aid) == null) {
      return false;
    }
    _folderOf.remove(aid);
    _addedAt.remove(aid);
    _saveSoon();
    _bump();
    return true;
  }

  void move(int aid, int folderId) {
    if (!_items.containsKey(aid)) {
      return;
    }
    _folderOf[aid] = folderId;
    _saveSoon();
    _bump();
  }

  int createFolder(String name) {
    final folder = FavoriteFolderItem(fid: _nextFid++, uid: 0, name: name);
    _folders.add(folder);
    _saveSoon();
    _bump();
    return folder.fid;
  }

  void deleteFolder(int folderId) {
    _folders.removeWhere((folder) => folder.fid == folderId);
    for (final aid in _folderOf.keys.toList()) {
      if (_folderOf[aid] == folderId) {
        _folderOf[aid] = 0;
      }
    }
    _saveSoon();
    _bump();
  }

  void renameFolder(int folderId, String name) {
    final index = _folders.indexWhere((folder) => folder.fid == folderId);
    if (index < 0) {
      return;
    }
    _folders[index] = FavoriteFolderItem(
      fid: _folders[index].fid,
      uid: _folders[index].uid,
      name: name,
    );
    _saveSoon();
    _bump();
  }

  /// Builds one page in the same wire shape the favorites screen expects.
  Favorite page(int folderId, int page, String sort) {
    final ids = _items.keys
        .where((aid) => folderId == 0 || _folderOf[aid] == folderId)
        .toList();
    ids.sort((a, b) => _compare(a, b, sort));
    final from = (page - 1) * pageSize;
    final slice = from >= ids.length
        ? <ComicSimple>[]
        : ids.sublist(from, (from + pageSize).clamp(0, ids.length));
    return Favorite.fromJson({
      'total': ids.length,
      'count': ids.length,
      'list': [for (final id in slice) _items[id]!.toJson()],
      'folder_list': [for (final folder in _folders) folder.toJson()],
    });
  }

  int _compare(int a, int b, String sort) {
    final comicA = _items[a];
    final comicB = _items[b];
    final primary = sort == 'mp'
        ? (comicB?.updateAt ?? 0) - (comicA?.updateAt ?? 0)
        : (_addedAt[b] ?? 0) - (_addedAt[a] ?? 0);
    if (primary != 0) {
      return primary;
    }
    return b - a;
  }

  Future<String?> _root() async {
    await _disk.ensureReady();
    return _disk.rootPath;
  }

  void _saveSoon() {
    // Favorites are user-owned data: persist immediately so a quick restart
    // cannot lose the latest change.
    unawaited(_persist());
  }

  Future<void> _persist() async {
    try {
      final root = await _root();
      if (root == null) {
        reportFkCacheStoreFailure(
          '收藏保存失败：缓存目录不可写',
          location:
              'lib/fk_ext/local/fk_local_favorites.dart:FkLocalFavorites._persist',
        );
        return;
      }
      final file = File('$root/favorites.bin');
      final data = {
        'folders': [for (final folder in _folders) folder.toJson()],
        'items': [
          for (final aid in _items.keys)
            {
              'aid': aid,
              'fid': _folderOf[aid] ?? 0,
              'added': _addedAt[aid] ?? 0,
              'comic': _items[aid]!.toJson(),
            },
        ],
      };
      await file.writeAsString(jsonEncode(data), flush: true);
    } catch (e, stack) {
      debugPrient('FkLocalFavorites save failed: $e\n$stack');
      reportFkCacheStoreFailure(
        '收藏保存失败：缓存目录不可写',
        location:
            'lib/fk_ext/local/fk_local_favorites.dart:FkLocalFavorites._persist',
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
