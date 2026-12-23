import 'dart:convert';

import 'package:jmcomic3/basic/log.dart';
import 'package:sqlite3/sqlite3.dart';

import '../list_cache/fk_list_entry.dart';
import '../list_cache/fk_list_identity.dart';
import 'fk_comic_repository.dart';
import 'fk_db.dart';

/// Slot metadata used to rebuild [FkSlot] without the old property index.
class FkListSlotRow {
  const FkListSlotRow({
    required this.identity,
    required this.total,
    required this.pageSize,
    required this.redirectAid,
    required this.controlPage,
    required this.nextServerPage,
    required this.complete,
    required this.updatedAt,
  });

  final FkListIdentity identity;
  final int total;
  final int pageSize;
  final int? redirectAid;
  final int? controlPage;
  final int nextServerPage;
  final bool complete;
  final int updatedAt;
}

/// Entries for one list, already converted back to [FkListEntry].
class FkListPageRecord {
  const FkListPageRecord({
    required this.entries,
    required this.total,
    required this.pageSize,
    required this.nextServerPage,
    required this.complete,
    required this.updatedAt,
  });

  final List<FkListEntry> entries;
  final int total;
  final int pageSize;
  final int nextServerPage;
  final bool complete;
  final int updatedAt;
}

/// SQL access for `list_slot` / `list_entry`.
///
/// `list_entry` is a membership set keyed by `(identity_key, comic_id)`, not a
/// positional snapshot. Reads are ordered locally by update time.
class FkListDao {
  FkListDao._();

  static final FkListDao instance = FkListDao._();

  FkDb get _db => FkDb.instance;

  FkComicRepository get _comics => FkComicRepository.instance;

  List<FkListSlotRow> slots() {
    final database = _db.maybeDb;
    if (database == null) {
      return const [];
    }
    try {
      final rows = database.select(
        'SELECT identity_key, total, page_size, redirect_aid, control_page, '
        'next_server_page, complete, updated_at FROM list_slot '
        'ORDER BY updated_at DESC',
      );
      final result = <FkListSlotRow>[];
      for (final row in rows) {
        final identity = FkListIdentity.fromKey(_asText(row['identity_key']));
        if (identity == null) {
          continue;
        }
        result.add(
          FkListSlotRow(
            identity: identity,
            total: _asInt(row['total']),
            pageSize: _asInt(row['page_size']),
            redirectAid: _asNullableInt(row['redirect_aid']),
            controlPage: _asNullableInt(row['control_page']),
            nextServerPage: _asInt(row['next_server_page']),
            complete: _asInt(row['complete']) != 0,
            updatedAt: _asInt(row['updated_at']),
          ),
        );
      }
      return result;
    } catch (error) {
      debugPrient('FkListDao slots failed: $error');
      return const [];
    }
  }

  FkListPageRecord? read(FkListIdentity identity) {
    final database = _db.maybeDb;
    if (database == null) {
      return null;
    }
    try {
      final slotRows = database.select(
        'SELECT total, page_size, next_server_page, complete, updated_at '
        'FROM list_slot WHERE identity_key = ?',
        [identity.key],
      );
      if (slotRows.isEmpty) {
        return null;
      }
      final slot = slotRows.first;
      final entryRows = database.select(
        '''
SELECT le.comic_id, le.name, le.author, le.description, le.cover,
       le.update_at, le.addtime, le.category_id, le.category_title,
       le.category_sub_id, le.category_sub_title,
       c.image_total AS image_count
FROM list_entry le
JOIN comic c ON c.id = le.comic_id
WHERE le.identity_key = ?
ORDER BY COALESCE(NULLIF(le.update_at, 0), le.addtime, 0) DESC,
         le.comic_id DESC
''',
        [identity.key],
      );
      final entries = <FkListEntry>[];
      for (final row in entryRows) {
        final id = _asInt(row['comic_id']);
        if (id <= 0) {
          continue;
        }
        entries.add(FkListEntry(json: _comicJsonFromRow(row, id)));
      }
      return FkListPageRecord(
        entries: entries,
        total: _asInt(slot['total']),
        pageSize: _asInt(slot['page_size']),
        nextServerPage: _asInt(slot['next_server_page']),
        complete: _asInt(slot['complete']) != 0,
        updatedAt: _asInt(slot['updated_at']),
      );
    } catch (error) {
      debugPrient('FkListDao read failed for ${identity.key}: $error');
      return null;
    }
  }

  /// Upserts every membership row for [identity].
  ///
  /// Rows are never deleted here: the list is an append/update set and the
  /// user explicitly accepts eventual consistency instead of a full sweep.
  /// Returns false when the database is unavailable or the transaction failed,
  /// so the caller can keep the slot dirty and retry.
  bool write(
    FkListIdentity identity,
    List<FkListEntry> entries, {
    required int total,
    required int pageSize,
    required int nextServerPage,
    required bool complete,
    required int updatedAt,
  }) {
    final database = _db.maybeDb;
    if (database == null) {
      return false;
    }
    try {
      _db.transaction((db) {
        _upsertSlot(
          db,
          identity,
          total: total,
          pageSize: pageSize,
          updatedAt: updatedAt,
          nextServerPage: nextServerPage,
          complete: complete,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        for (final entry in entries) {
          final id = entry.id;
          if (id <= 0) {
            continue;
          }
          final comic = entry.toComicSimple();
          _comics.upsertComicFromSimple(comic, sourceRank: 1);
          db.execute(
            '''
INSERT INTO list_entry (
  identity_key, comic_id, name, author, description, cover,
  update_at, addtime, category_id, category_title, category_sub_id,
  category_sub_title, image_count, approx_bytes, snapshot_at
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(identity_key, comic_id) DO UPDATE SET
  name = excluded.name,
  author = excluded.author,
  description = excluded.description,
  cover = excluded.cover,
  update_at = excluded.update_at,
  addtime = excluded.addtime,
  category_id = excluded.category_id,
  category_title = excluded.category_title,
  category_sub_id = excluded.category_sub_id,
  category_sub_title = excluded.category_sub_title,
  image_count = excluded.image_count,
  approx_bytes = excluded.approx_bytes,
  snapshot_at = excluded.snapshot_at
''',
            [
              identity.key,
              id,
              comic.name,
              comic.author,
              comic.description,
              comic.image,
              comic.updateAt,
              comic.addtime,
              comic.category.id,
              comic.category.title,
              comic.categorySub.id,
              comic.categorySub.title,
              comic.imageCount,
              utf8.encode(jsonEncode(entry.json)).length + 64,
              now,
            ],
          );
        }
      });
      return true;
    } catch (error) {
      debugPrient('FkListDao write failed for ${identity.key}: $error');
      return false;
    }
  }

  void updateSlotMeta(
    FkListIdentity identity, {
    int? total,
    int? pageSize,
    int? redirectAid,
    int? controlPage,
    int? nextServerPage,
    bool? complete,
    int? updatedAt,
  }) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      _db.transaction((db) {
        final exists = db.select(
          'SELECT 1 FROM list_slot WHERE identity_key = ?',
          [identity.key],
        );
        if (exists.isEmpty) {
          _upsertSlot(
            db,
            identity,
            total: total ?? 0,
            pageSize: pageSize ?? 0,
            updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
            redirectAid: redirectAid,
            controlPage: controlPage,
            nextServerPage: nextServerPage,
            complete: complete,
          );
          return;
        }
        final sets = <String>[];
        final values = <Object?>[];
        if (total != null) {
          sets.add('total = ?');
          values.add(total);
        }
        if (pageSize != null) {
          sets.add('page_size = ?');
          values.add(pageSize);
        }
        if (redirectAid != null) {
          sets.add('redirect_aid = ?');
          values.add(redirectAid);
        }
        if (controlPage != null) {
          sets.add('control_page = ?');
          values.add(controlPage);
        }
        if (nextServerPage != null) {
          sets.add('next_server_page = ?');
          values.add(nextServerPage);
        }
        if (complete != null) {
          sets.add('complete = ?');
          values.add(complete ? 1 : 0);
        }
        if (updatedAt != null) {
          sets.add('updated_at = ?');
          values.add(updatedAt);
        }
        if (sets.isEmpty) {
          return;
        }
        values.add(identity.key);
        db.execute(
          'UPDATE list_slot SET ${sets.join(', ')} WHERE identity_key = ?',
          values,
        );
      });
    } catch (error) {
      debugPrient('FkListDao updateSlotMeta failed: $error');
    }
  }

  void delete(FkListIdentity identity) {
    final database = _db.maybeDb;
    if (database == null) {
      return;
    }
    try {
      database.execute(
        'DELETE FROM list_slot WHERE identity_key = ?',
        [identity.key],
      );
    } catch (error) {
      debugPrient('FkListDao delete failed: $error');
    }
  }

  int fileSize(FkListIdentity identity) {
    final database = _db.maybeDb;
    if (database == null) {
      return 0;
    }
    try {
      final rows = database.select(
        'SELECT COALESCE(SUM(approx_bytes), 0) AS b FROM list_entry '
        'WHERE identity_key = ?',
        [identity.key],
      );
      return _asInt(rows.first['b']);
    } catch (_) {
      return 0;
    }
  }

  void _upsertSlot(
    Database db,
    FkListIdentity identity, {
    required int total,
    required int pageSize,
    required int updatedAt,
    int? redirectAid,
    int? controlPage,
    int? nextServerPage,
    bool? complete,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    db.execute(
      '''
INSERT INTO list_slot (
  identity_key, kind, slug, query, sort, total, page_size,
  redirect_aid, control_page, next_server_page, complete, updated_at, created_at
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(identity_key) DO UPDATE SET
  kind = excluded.kind,
  slug = excluded.slug,
  query = excluded.query,
  sort = excluded.sort,
  total = excluded.total,
  page_size = excluded.page_size,
  redirect_aid = COALESCE(excluded.redirect_aid, list_slot.redirect_aid),
  control_page = COALESCE(excluded.control_page, list_slot.control_page),
  next_server_page = excluded.next_server_page,
  complete = excluded.complete,
  updated_at = excluded.updated_at
''',
      [
        identity.key,
        identity.kind,
        identity.slug,
        identity.query,
        identity.sort,
        total,
        pageSize,
        redirectAid,
        controlPage,
        nextServerPage ?? 0,
        (complete ?? false) ? 1 : 0,
        updatedAt,
        now,
      ],
    );
  }
}

Map<String, dynamic> _comicJsonFromRow(Row row, int id) => <String, dynamic>{
  'id': id,
  'name': _asText(row['name']),
  'author': _asText(row['author']),
  'description': _asText(row['description']),
  'image': _asText(row['cover']),
  'update_at': _asNullableInt(row['update_at']),
  'addtime': _asNullableInt(row['addtime']),
  'image_count': _asInt(row['image_count']),
  'category': {
    'id': _asNullableText(row['category_id']),
    'title': _asNullableText(row['category_title']),
  },
  'category_sub': {
    'id': _asNullableText(row['category_sub_id']),
    'title': _asNullableText(row['category_sub_title']),
  },
};

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse('${value ?? ''}') ?? 0;
}

int? _asNullableInt(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse('$value');
}

String _asText(Object? value) => value == null ? '' : '$value';

String? _asNullableText(Object? value) {
  if (value == null) {
    return null;
  }
  final text = '$value';
  return text.isEmpty ? null : text;
}
