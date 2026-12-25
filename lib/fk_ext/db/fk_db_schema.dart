import 'package:sqlite3/sqlite3.dart';

/// Current schema version stored in `PRAGMA user_version`.
const int fkDbSchemaVersion = 3;

/// Creates every table and index used by the local database.
///
/// The statements are executed one by one so a single unsupported fragment on
/// an old SQLite build fails loudly with its exact SQL instead of an opaque
/// multi-statement error.
void ensureFkDbSchema(Database db) {
  final previous = db.userVersion;
  if (previous >= fkDbSchemaVersion) {
    return;
  }
  for (final statement in _schemaStatements) {
    db.execute(statement);
  }
  if (previous < 2) {
    _migrateToMembershipList(db);
  }
  db.userVersion = fkDbSchemaVersion;
}

/// v1 stored list rows by absolute `rank`; v2 keys them by
/// `(identity_key, comic_id)` and orders locally by update time.
void _migrateToMembershipList(Database db) {
  _addColumnIfMissing(
    db,
    'list_slot',
    'next_server_page',
    'ALTER TABLE list_slot ADD COLUMN next_server_page INTEGER NOT NULL DEFAULT 0',
  );
  _addColumnIfMissing(
    db,
    'list_slot',
    'complete',
    'ALTER TABLE list_slot ADD COLUMN complete INTEGER NOT NULL DEFAULT 0',
  );
  if (!_hasColumn(db, 'list_entry', 'rank')) {
    return;
  }
  db.execute('DROP TABLE IF EXISTS list_entry_v2');
  db.execute('''
CREATE TABLE list_entry_v2 (
  identity_key TEXT NOT NULL,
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
  PRIMARY KEY (identity_key, comic_id),
  FOREIGN KEY (identity_key) REFERENCES list_slot(identity_key) ON DELETE CASCADE
)
''');
  db.execute('''
INSERT OR REPLACE INTO list_entry_v2 (
  identity_key, comic_id, name, author, description, cover,
  update_at, addtime, category_id, category_title, category_sub_id,
  category_sub_title, image_count, approx_bytes, snapshot_at
)
SELECT identity_key, comic_id, name, author, description, cover,
       update_at, addtime, category_id, category_title, category_sub_id,
       category_sub_title, image_count, approx_bytes, snapshot_at
FROM list_entry
ORDER BY snapshot_at ASC, "rank" ASC
''');
  db.execute('DROP TABLE list_entry');
  db.execute('ALTER TABLE list_entry_v2 RENAME TO list_entry');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_list_entry_comic ON list_entry(comic_id)',
  );
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_list_entry_order '
    'ON list_entry(identity_key, update_at DESC, comic_id DESC)',
  );
}

bool _hasColumn(Database db, String table, String column) {
  final rows = db.select('PRAGMA table_info($table)');
  for (final row in rows) {
    if ('${row['name']}' == column) {
      return true;
    }
  }
  return false;
}

void _addColumnIfMissing(
  Database db,
  String table,
  String column,
  String sql,
) {
  if (!_hasColumn(db, table, column)) {
    db.execute(sql);
  }
}

const List<String> _schemaStatements = [
  '''
CREATE TABLE IF NOT EXISTS comic (
  id INTEGER PRIMARY KEY,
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
  image_total INTEGER NOT NULL DEFAULT 0,
  image_total_source INTEGER NOT NULL DEFAULT 0,
  image_total_at INTEGER,
  chapter_count INTEGER NOT NULL DEFAULT 0,
  chapter_totals_known INTEGER NOT NULL DEFAULT 0,
  cached_images INTEGER NOT NULL DEFAULT 0,
  cached_bytes INTEGER NOT NULL DEFAULT 0,
  cached_images_at INTEGER,
  detail_updated_at INTEGER,
  detail_bytes INTEGER NOT NULL DEFAULT 0,
  detail_listed_at INTEGER,
  detail_fetched_at INTEGER,
  is_favorite INTEGER NOT NULL DEFAULT 0,
  favorite_folder_id INTEGER NOT NULL DEFAULT 0,
  favorite_added_at INTEGER,
  is_blocked INTEGER NOT NULL DEFAULT 0,
  index_registered INTEGER NOT NULL DEFAULT 0,
  source_rank INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL DEFAULT 0
)
''',
  'CREATE INDEX IF NOT EXISTS idx_comic_favorite '
      'ON comic(is_favorite, favorite_added_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_comic_update '
      'ON comic(update_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_comic_cached '
      'ON comic(cached_images)',
  'CREATE INDEX IF NOT EXISTS idx_comic_detail '
      'ON comic(detail_updated_at)',
  'CREATE INDEX IF NOT EXISTS idx_comic_blocked '
      'ON comic(is_blocked)',
  '''
CREATE TABLE IF NOT EXISTS comic_chapter (
  chapter_id INTEGER PRIMARY KEY,
  comic_id INTEGER NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  sort TEXT NOT NULL DEFAULT '',
  image_total INTEGER NOT NULL DEFAULT 0,
  cached_images INTEGER NOT NULL DEFAULT 0,
  cached_bytes INTEGER NOT NULL DEFAULT 0,
  images_json TEXT,
  updated_at INTEGER NOT NULL DEFAULT 0,
  FOREIGN KEY (comic_id) REFERENCES comic(id) ON DELETE CASCADE
)
''',
  'CREATE INDEX IF NOT EXISTS idx_chapter_comic '
      'ON comic_chapter(comic_id)',
  '''
CREATE TABLE IF NOT EXISTS list_slot (
  identity_key TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  slug TEXT NOT NULL DEFAULT '',
  query TEXT NOT NULL DEFAULT '',
  sort TEXT NOT NULL DEFAULT '',
  total INTEGER NOT NULL DEFAULT 0,
  page_size INTEGER NOT NULL DEFAULT 0,
  redirect_aid INTEGER,
  control_page INTEGER,
  next_server_page INTEGER NOT NULL DEFAULT 0,
  complete INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL DEFAULT 0
)
''',
  'CREATE INDEX IF NOT EXISTS idx_list_slot_kind '
      'ON list_slot(kind, updated_at DESC)',
  '''
CREATE TABLE IF NOT EXISTS list_entry (
  identity_key TEXT NOT NULL,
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
  PRIMARY KEY (identity_key, comic_id),
  FOREIGN KEY (identity_key) REFERENCES list_slot(identity_key) ON DELETE CASCADE
)
''',
  'CREATE INDEX IF NOT EXISTS idx_list_entry_comic '
      'ON list_entry(comic_id)',
  'CREATE INDEX IF NOT EXISTS idx_list_entry_order '
      'ON list_entry(identity_key, update_at DESC, comic_id DESC)',
  '''
CREATE TABLE IF NOT EXISTS favorite_folder (
  fid INTEGER PRIMARY KEY,
  uid INTEGER NOT NULL DEFAULT 0,
  name TEXT NOT NULL DEFAULT '',
  sort_order INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL DEFAULT 0
)
''',
  '''
CREATE TABLE IF NOT EXISTS favorite_item (
  comic_id INTEGER PRIMARY KEY,
  folder_id INTEGER NOT NULL DEFAULT 0,
  added_at INTEGER NOT NULL DEFAULT 0,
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
  updated_at INTEGER NOT NULL DEFAULT 0,
  FOREIGN KEY (comic_id) REFERENCES comic(id) ON DELETE CASCADE
)
''',
  'CREATE INDEX IF NOT EXISTS idx_favorite_folder '
      'ON favorite_item(folder_id, added_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_favorite_update '
      'ON favorite_item(update_at DESC)',
  '''
CREATE TABLE IF NOT EXISTS view_log (
  comic_id INTEGER PRIMARY KEY,
  chapter_id INTEGER NOT NULL DEFAULT 0,
  page INTEGER NOT NULL DEFAULT 0,
  last_view_time INTEGER NOT NULL DEFAULT 0,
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
  updated_at INTEGER NOT NULL DEFAULT 0,
  FOREIGN KEY (comic_id) REFERENCES comic(id) ON DELETE CASCADE
)
''',
  'CREATE INDEX IF NOT EXISTS idx_view_log_time '
      'ON view_log(last_view_time DESC)',
  '''
CREATE TABLE IF NOT EXISTS api_cache (
  cache_key TEXT PRIMARY KEY,
  bucket TEXT NOT NULL,
  method TEXT NOT NULL DEFAULT '',
  subject_id TEXT NOT NULL DEFAULT '',
  payload TEXT NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL DEFAULT 0,
  entry_count INTEGER NOT NULL DEFAULT 0,
  bytes INTEGER NOT NULL DEFAULT 0
)
''',
  'CREATE INDEX IF NOT EXISTS idx_api_bucket '
      'ON api_cache(bucket, updated_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_api_subject '
      'ON api_cache(method, subject_id)',
  '''
CREATE TABLE IF NOT EXISTS downloads_snapshot (
  album_id INTEGER PRIMARY KEY,
  name TEXT NOT NULL DEFAULT '',
  author TEXT NOT NULL DEFAULT '',
  tags TEXT NOT NULL DEFAULT '',
  works TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  dl_square_cover_status INTEGER NOT NULL DEFAULT 0,
  dl_3x4_cover_status INTEGER NOT NULL DEFAULT 0,
  dl_status INTEGER NOT NULL DEFAULT 0,
  image_count INTEGER NOT NULL DEFAULT 0,
  dled_image_count INTEGER NOT NULL DEFAULT 0,
  last_error_json TEXT,
  updated_at INTEGER NOT NULL DEFAULT 0
)
''',
  '''
CREATE TABLE IF NOT EXISTS download_order (
  comic_id INTEGER PRIMARY KEY,
  seen_at INTEGER NOT NULL DEFAULT 0
)
''',
  'CREATE INDEX IF NOT EXISTS idx_download_order_seen '
      'ON download_order(seen_at DESC)',
  '''
CREATE TABLE IF NOT EXISTS block_list (
  comic_id INTEGER PRIMARY KEY,
  blocked_at INTEGER NOT NULL DEFAULT 0
)
''',
  '''
CREATE TABLE IF NOT EXISTS my_tags (
  tag TEXT PRIMARY KEY,
  sort_order INTEGER NOT NULL DEFAULT 0
)
''',
  '''
CREATE TABLE IF NOT EXISTS search_history (
  "query" TEXT PRIMARY KEY,
  last_search_time INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL DEFAULT 0
)
''',
  'CREATE INDEX IF NOT EXISTS idx_search_history_time '
      'ON search_history(last_search_time DESC)',
  '''
CREATE TABLE IF NOT EXISTS app_meta (
  k TEXT PRIMARY KEY,
  v TEXT NOT NULL DEFAULT ''
)
''',
  '''
CREATE TABLE IF NOT EXISTS idle_round (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  round_no INTEGER NOT NULL DEFAULT 0,
  started_at INTEGER NOT NULL DEFAULT 0,
  ended_at INTEGER,
  elapsed_ms INTEGER NOT NULL DEFAULT 0,
  images INTEGER NOT NULL DEFAULT 0,
  bytes INTEGER NOT NULL DEFAULT 0
)
''',
  'CREATE INDEX IF NOT EXISTS idx_idle_round_started '
      'ON idle_round(started_at DESC)',
];
