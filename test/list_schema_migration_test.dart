import 'package:flutter_test/flutter_test.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_schema.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('v1 positional list rows migrate to the id membership table', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.dispose);
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('''
CREATE TABLE list_slot (
  identity_key TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  slug TEXT NOT NULL DEFAULT '',
  query TEXT NOT NULL DEFAULT '',
  sort TEXT NOT NULL DEFAULT '',
  total INTEGER NOT NULL DEFAULT 0,
  page_size INTEGER NOT NULL DEFAULT 0,
  redirect_aid INTEGER,
  control_page INTEGER,
  updated_at INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL DEFAULT 0
)
''');
    db.execute('''
CREATE TABLE list_entry (
  identity_key TEXT NOT NULL,
  "rank" INTEGER NOT NULL,
  comic_id INTEGER NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  author TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  cover TEXT NOT NULL DEFAULT '',
  update_at INTEGER,
  addtime INTEGER,
  category_id TEXT,
  category_title TEXT,
  category_sub_id TEXT,
  category_sub_title TEXT,
  image_count INTEGER NOT NULL DEFAULT 0,
  approx_bytes INTEGER NOT NULL DEFAULT 0,
  snapshot_at INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (identity_key, "rank")
)
''');
    db.execute(
      'INSERT INTO list_slot (identity_key, kind, total, page_size) '
      'VALUES (?,?,?,?)',
      ['browse|all||mr', 'browse', 1, 30],
    );
    for (final rank in [1, 2]) {
      db.execute(
        'INSERT INTO list_entry (identity_key, "rank", comic_id, name, '
        'update_at, snapshot_at) VALUES (?,?,?,?,?,?)',
        ['browse|all||mr', rank, 42, 'comic $rank', rank, rank],
      );
    }
    db.userVersion = 1;

    ensureFkDbSchema(db);

    expect(db.userVersion, fkDbSchemaVersion);
    final columns = db.select('PRAGMA table_info(list_entry)');
    expect(
      columns.map((row) => '${row['name']}'),
      isNot(contains('rank')),
    );
    final slotColumns = db.select('PRAGMA table_info(list_slot)');
    final slotNames = slotColumns.map((row) => '${row['name']}').toSet();
    expect(slotNames, contains('next_server_page'));
    expect(slotNames, contains('complete'));
    final rows = db.select('SELECT comic_id, name, snapshot_at FROM list_entry');
    expect(rows.length, 1);
    expect(rows.first['comic_id'], 42);
    expect(rows.first['snapshot_at'], 2);
    final idleColumns = db
        .select('PRAGMA table_info(idle_round)')
        .map((row) => '${row['name']}')
        .toSet();
    expect(
      idleColumns,
      containsAll(<String>[
        'round_no',
        'started_at',
        'ended_at',
        'elapsed_ms',
        'images',
        'bytes',
      ]),
    );
  });
}
