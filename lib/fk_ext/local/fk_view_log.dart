import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../db/fk_db.dart';
import '../db/fk_local_dao.dart';
import '../images/fk_comic_image_counts.dart';
import 'fk_block_list.dart';

class FkViewLogEntry {
  FkViewLogEntry({
    required this.comic,
    required this.chapterId,
    required this.page,
    required this.time,
  });

  final ComicSimple comic;
  final int chapterId;
  final int page;

  /// Seconds since epoch.
  final int time;
}

/// Local browsing history ("view log") backed by the SQLite database.
///
/// Opening a detail page records the comic immediately; the reader updates the
/// chapter/page. The backend copy is best-effort only and never required to
/// render the history screen.
class FkViewLog {
  FkViewLog();

  static final FkViewLog instance = FkViewLog();

  static const _limit = 500;

  final List<FkViewLogEntry> _items = [];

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

  /// Newest first, excluding permanently blocked comics.
  List<FkViewLogEntry> get all {
    final sorted = [
      for (final entry in _items)
        if (!FkBlockList.instance.contains(entry.comic.id)) entry,
    ];
    sorted.sort((a, b) => b.time.compareTo(a.time));
    return List.unmodifiable(sorted);
  }

  Future<void> recordAlbum(AlbumResponse album) async {
    await init();
    final existing = _indexOf(album.id);
    final comic = _comicFromAlbum(album);
    final chapterId = existing >= 0
        ? _items[existing].chapterId
        : album.initialReadableChapterId;
    final page = existing >= 0 ? _items[existing].page : 0;
    final entry = FkViewLogEntry(
      comic: comic,
      chapterId: chapterId,
      page: page,
      time: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    _upsert(entry);
  }

  Future<void> recordProgress(ComicBasic comic, int chapterId, int page) async {
    await init();
    final index = _indexOf(comic.id);
    final simple = index >= 0 ? _items[index].comic : null;
    _upsert(
      FkViewLogEntry(
        comic: simple ?? _comicFromBasic(comic),
        chapterId: chapterId,
        page: page,
        time: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
  }

  ViewLog? find(int comicId) {
    final index = _indexOf(comicId);
    if (index < 0) {
      return null;
    }
    final entry = _items[index];
    return ViewLog(
      id: entry.comic.id,
      author: entry.comic.author,
      description: entry.comic.description,
      name: entry.comic.name,
      lastViewTime: entry.time,
      lastViewChapterId: entry.chapterId,
      lastViewPage: entry.page,
    );
  }

  Future<void> remove(int comicId) async {
    await init();
    final before = _items.length;
    _items.removeWhere((entry) => entry.comic.id == comicId);
    if (_items.length == before) {
      return;
    }
    FkLocalDao.instance.removeViewLogs([comicId]);
    _bump();
  }

  Future<void> removeMany(Iterable<int> comicIds) async {
    await init();
    final ids = comicIds.toSet();
    final before = _items.length;
    _items.removeWhere((entry) => ids.contains(entry.comic.id));
    if (_items.length == before) {
      return;
    }
    FkLocalDao.instance.removeViewLogs(ids);
    _bump();
  }

  Future<void> clear() async {
    await init();
    if (_items.isEmpty) {
      return;
    }
    _items.clear();
    FkLocalDao.instance.clearViewLogs();
    _bump();
  }

  void _upsert(FkViewLogEntry entry) {
    final index = _indexOf(entry.comic.id);
    if (index >= 0) {
      _items.removeAt(index);
    }
    _items.add(entry);
    if (_items.length > _limit) {
      _items.sort((a, b) => b.time.compareTo(a.time));
      _items.removeRange(_limit, _items.length);
    }
    FkLocalDao.instance.upsertViewLog(
      comic: entry.comic,
      chapterId: entry.chapterId,
      page: entry.page,
      time: entry.time,
    );
    _bump();
  }

  int _indexOf(int comicId) =>
      _items.indexWhere((entry) => entry.comic.id == comicId);

  ComicSimple _comicFromAlbum(AlbumResponse album) => ComicSimple(
    id: album.id,
    author: album.author.join('/'),
    description: album.description,
    name: album.name,
    image: album.images.isEmpty ? '' : album.images.first,
    updateAt: album.updateAt,
    addtime: album.addtime,
    category: ComicSimpleCategory(),
    categorySub: ComicSimpleCategory(),
    imageCount: FkComicImageCounts.instance.totalOf(album.id),
  );

  ComicSimple _comicFromBasic(ComicBasic comic) => ComicSimple(
    id: comic.id,
    author: comic.author,
    description: comic.description,
    name: comic.name,
    image: comic.image,
    updateAt: comic.updateAt,
    addtime: comic.addtime,
    category: ComicSimpleCategory(),
    categorySub: ComicSimpleCategory(),
    imageCount: FkComicImageCounts.instance.totalOf(comic.id),
  );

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
      if (!FkDb.instance.isOpen) {
        // Startup already waits for the database; a late call (root restored)
        // opens it in the background and the monitor reloads afterwards.
        unawaited(FkDb.instance.init());
      } else {
        for (final row in FkLocalDao.instance.viewLogRows()) {
          _items.add(
            FkViewLogEntry(
              comic: row.comic,
              chapterId: row.chapterId,
              page: row.page,
              time: row.time,
            ),
          );
        }
      }
    } catch (e) {
      debugPrient('FkViewLog restore failed: $e');
    }
    _loaded = true;
    _loading = null;
    _bump();
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
