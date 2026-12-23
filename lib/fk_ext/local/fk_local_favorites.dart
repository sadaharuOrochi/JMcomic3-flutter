import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../db/fk_db.dart';
import '../db/fk_local_dao.dart';

/// Guest-mode favorites backed by the local SQLite database.
///
/// The in-memory map mirrors the database so the favorites page can render and
/// toggle synchronously; every change is written to SQLite in the same call.
class FkLocalFavorites {
  FkLocalFavorites();

  static final FkLocalFavorites instance = FkLocalFavorites();

  /// Favorites page size, matching the backend's own paging density.
  static const int pageSize = 30;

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

  /// Drops the in-memory copy and re-reads from the database.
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
      await FkDb.instance.init();
      _folders.addAll(FkLocalDao.instance.favoriteFolders());
      for (final folder in _folders) {
        if (folder.fid >= _nextFid) {
          _nextFid = folder.fid + 1;
        }
      }
      for (final row in FkLocalDao.instance.favoriteItems()) {
        _items[row.comic.id] = row.comic;
        _folderOf[row.comic.id] = row.folderId;
        _addedAt[row.comic.id] = row.addedAt;
      }
      final stored = FkLocalDao.instance.nextFavoriteFid();
      if (stored > _nextFid) {
        _nextFid = stored;
      }
    } catch (e) {
      debugPrient('FkLocalFavorites restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  /// Toggles [comic]; returns true when it is now favorited.
  bool toggle(ComicSimple comic, {int folder = 0}) {
    if (_items.remove(comic.id) != null) {
      _folderOf.remove(comic.id);
      _addedAt.remove(comic.id);
      FkLocalDao.instance.removeFavorite(comic.id);
      _bump();
      return false;
    }
    final added = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _items[comic.id] = comic;
    _folderOf[comic.id] = folder;
    _addedAt[comic.id] = added;
    FkLocalDao.instance.addFavorite(comic, folder, addedAt: added);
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
    FkLocalDao.instance.updateFavoriteComic(comic);
    _bump();
  }

  bool remove(int aid) {
    if (_items.remove(aid) == null) {
      return false;
    }
    _folderOf.remove(aid);
    _addedAt.remove(aid);
    FkLocalDao.instance.removeFavorite(aid);
    _bump();
    return true;
  }

  void move(int aid, int folderId) {
    if (!_items.containsKey(aid)) {
      return;
    }
    _folderOf[aid] = folderId;
    FkLocalDao.instance.moveFavorite(aid, folderId);
    _bump();
  }

  int createFolder(String name) {
    final fid = FkLocalDao.instance.createFavoriteFolder(name);
    if (fid <= 0) {
      return 0;
    }
    _nextFid = fid + 1;
    _folders.add(FavoriteFolderItem(fid: fid, uid: 0, name: name));
    _bump();
    return fid;
  }

  void deleteFolder(int folderId) {
    final removed = _folders.where((folder) => folder.fid == folderId).toList();
    if (removed.isEmpty) {
      return;
    }
    _folders.removeWhere((folder) => folder.fid == folderId);
    for (final aid in _folderOf.keys.toList()) {
      if (_folderOf[aid] == folderId) {
        _folderOf[aid] = 0;
      }
    }
    FkLocalDao.instance.deleteFavoriteFolder(folderId);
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
    FkLocalDao.instance.renameFavoriteFolder(folderId, name);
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

  void _bump() {
    revision.value = revision.value + 1;
  }
}
