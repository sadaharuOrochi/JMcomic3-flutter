# 数据库改造方案（SQLite + 备份 + 设置项）

本文是 JMcomic3-flutter（`act.fk.jmc`）把缓存文件化数据统一改为 SQLite 的修改方案。当前只做方案设计，不改代码。范围包括：数据库位置与表结构、列表字段列化、详情更新事务、旧文件迁移、备份与恢复、初始化、设置页 UI、逐文件修改清单、测试与风险。

> 配套文档：术语沿用 `README-FK.md`，原有扩展结构见 `intro-扩展代码.md`。本方案落地后，两处文档与本文保持一致。

---

## 1. 目标与结论

1. 缓存主目录下的接口数据和本地业务数据统一保存到 SQLite：`<缓存主目录>/jmcache.db`。
2. **列表渲染需要的字段全部落成表列，读取列表时不再逐条解析 JSON**。涉及：浏览/搜索列表、收藏（含文件夹）、浏览记录、图片缓存列表、详情缓存列表、下载列表。
3. 列表卡片统一需要的动态字段：`image_total`（图片总数）、`cached_images`（已缓存数）、`is_favorite`（收藏状态）、详情缓存时间/大小等，由作品主表提供，列表查询直接 JOIN 取得，并按 `comic_id` 建索引。
4. **更新作品详情（`album` / `chapter` / 收藏 / 浏览记录 / 图片计数）必须在同一个事务里同步维护作品主表、列表快照、收藏、浏览记录、章节计数的一致性**，不允许出现“列表显示旧封面/旧图片数”或“已收藏但列表未标记”的中间状态。
5. 数据库备份统一写入 `<缓存主目录>/db/`：启动时备份一次 + 定时备份 + 立即备份；每次备份生成后先 `PRAGMA integrity_check` 校验；数量超过上限时**先删除无效备份，再删除最旧的有效备份**。
6. 设置页新增：定时备份间隔、备份数量上限、立即备份、数据库备份列表（点击确认“是否恢复此备份”后恢复）、初始化（从当前缓存文件建立初始数据库）。
7. 不再用文件保存接口/缓存数据（`api_*/*.bin`、`lists/*.bin`、`favorites.bin` 等只作为初始化/兼容导入来源，运行期不再写入）。
8. 保留既有对外接口和业务语义：`FkDataCache` 的会话快照与 `stats`、`FkListStore` 的同步读槽位/分页预加载、各 store 的 `init()/reload()/revision`、固化缓存只允许手动删除。
9. 不迁移的内容明确边界：图片 `.jmc` 字节文件、下载目录文件、运行日志（`runtime_log`）、偏好属性（`loadProperty/saveProperty` 除列表索引外）、Rust 后端维护的数据和 `MethodChannel('methods')` 后端接口本身。
10. 前置依赖（必须先解决）：当前 `pubspec.yaml` 没有任何 SQLite 包，`_cache/pub-cache/hosted/pub.dev` 没有 `sqlite3/sqflite/drift` 缓存，Windows 发行目录和 Android `jniLibs` 也没有现成 SQLite 原生库。建议引入 `sqlite3` + `sqlite3_flutter_libs`，并同步更新 `pubspec.lock` 与 Windows/Android 构建脚本（第 14 节）。

---

## 2. 数据库基础设计

### 2.1 位置与命名

- 主库：`<缓存主目录>/jmcache.db`。根路径只通过 `lib/configs/fk_cache_root.dart` 的 `resolveFkCacheRoot()` 获取；主目录不可写时显式报错（`FkCacheAlerts.instance.report` / `reportFkCacheRootFailure`），**不静默回退其他目录**。
- 伴随文件：`jmcache.db-wal`、`jmcache.db-shm`。
- 备份目录：`<缓存主目录>/db/`，文件名 `jmcache-yyyyMMdd-HHmmss.db`（同秒冲突追加 `-1`、`-2` 或改用毫秒）。恢复前安全备份 `jmcache-pre-restore-*.db`，初始化前安全备份 `jmcache-pre-init-*.db`（命名规则统一为 `jmcache-*.db`，保留策略统一枚举）。
- 缓存主目录切换后：主库、`db/` 备份目录、WAL 文件全部跟随新根，旧根数据不动。

### 2.2 连接与 PRAGMA

建立连接后统一执行：

```sql
PRAGMA journal_mode = WAL;
PRAGMA synchronous = FULL;      -- 固化缓存 + 用户数据，优先断电安全；实测写入过慢再评估 NORMAL
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;
```

- 所有写操作使用事务；列表整页写入、初始化导入、详情联动更新用 `BEGIN IMMEDIATE`，多表更新必须同一事务提交。
- 读操作和写操作共用同一个串行执行队列（`FkDbExecutor`），避免读快照与提交交错；列表页大小在 1 万行量级，读取是单条 SQL JOIN，不做逐行 JSON 解码。
- `PRAGMA user_version` 作为 schema 版本。打开时若版本低于当前代码版本，在事务中逐级执行迁移；迁移失败回滚并报错。

### 2.3 模块与线程约束

新增目录 `lib/fk_ext/db/`：

| 文件 | 职责 |
| --- | --- |
| `fk_db.dart` | 单例 `FkDb.instance`：打开/关闭/重开、PRAGMA、根目录切换 `resetRoot()`、`user_version` 迁移入口。全局同一时刻只允许一个主写连接。 |
| `fk_db_executor.dart` | 串行执行队列。写操作、备份生成、`PRAGMA integrity_check`、恢复替换排队执行；`inFlight` 防重入。重操作（备份校验、全量校验）放后台任务/临时只读连接。 |
| `fk_db_schema.dart` | 全部建表/索引 DDL 与升级迁移步骤。 |
| `fk_comic_repository.dart` | **作品详情一致性事务中心**：列表页写入、album/chapter 详情写入、收藏变更、浏览记录写入、图片计数更新、屏蔽、删除缓存等事务，以及列表卡片 SQL 查询（第 4、5 节）。 |
| `fk_local_dao.dart`、`fk_list_dao.dart`、`fk_api_cache_dao.dart` | 各表 SQL 读写，只处理数据，不处理业务语义。 |
| `fk_db_init.dart` | “初始化”按钮逻辑：从旧缓存文件解析并导入数据库（第 9 节）。 |
| `fk_db_backup.dart` | 定时备份、立即备份、`integrity_check` 校验、保留策略（第 10 节）。 |
| `fk_db_restore.dart` | 启动损坏恢复与备份列表手动恢复（第 11 节）。 |
| `fk_db_settings.dart` | 备份间隔、数量上限的属性读写与边界校验。 |

`lib/fk_ext/fk_ext.dart` 补充导出。

约束：
- SQLite 单连接不跨 isolate；首版在主 isolate 内用 `FkDbExecutor` 串行队列 + 少量 `await` 让出事件循环。`PRAGMA integrity_check` 对单个备份在独立临时只读连接执行（可在后台 isolate），写事务始终走主连接队列。
- 任何写入失败、打开失败、校验失败都通过 `FkCacheAlerts.instance.report` 或 `reportFkCacheStoreFailure` 报告真实错误和代码位置，不允许静默吞掉后再写其他位置。
- `FkDataCache`、`FkListDisk` 等旧类保留原有 public API，内部改调 DAO/repository；大部分调用方无需改动。

---

## 3. 表结构总览

### 3.1 作品主表 `comic`（列表卡片统一来源）

每个作品一行，是列表卡片动态字段的唯一来源。

```sql
CREATE TABLE comic (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL DEFAULT '',
  author TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  cover TEXT NOT NULL DEFAULT '',            -- 封面 URL / 路径（原 image 字段）
  update_at INTEGER,
  addtime INTEGER,
  category_id TEXT,
  category_title TEXT,
  category_sub_id TEXT,
  category_sub_title TEXT,

  -- 图片数量（替代 FkComicImageCounts 的松散内存表）
  image_total INTEGER NOT NULL DEFAULT 0,    -- 总图片数，0 = 未知
  image_total_source INTEGER NOT NULL DEFAULT 0, -- 0 未知 1 列表 2 下载/收藏扫描 3 详情章节汇总
  image_total_at INTEGER,
  chapter_count INTEGER NOT NULL DEFAULT 0,  -- 详情已知章节数
  chapter_totals_known INTEGER NOT NULL DEFAULT 0, -- 已知图片数的章节数

  -- 已缓存图片数（替代 FkImageCacheIndex.preloaded/buildList 的逐次统计）
  cached_images INTEGER NOT NULL DEFAULT 0,
  cached_bytes INTEGER NOT NULL DEFAULT 0,
  cached_images_at INTEGER,

  -- 详情缓存状态（原来通过 FkDataCache.statWithPrefix('album|id|') 临时计算）
  detail_updated_at INTEGER,                 -- album 缓存更新时间
  detail_bytes INTEGER NOT NULL DEFAULT 0,
  detail_listed_at INTEGER,                  -- album_listing_date 缓存时间
  detail_fetched_at INTEGER,

  -- 收藏状态（列表角标直接取此列；由 favorite_item 变更事务同步）
  is_favorite INTEGER NOT NULL DEFAULT 0,
  favorite_folder_id INTEGER NOT NULL DEFAULT 0,
  favorite_added_at INTEGER,

  -- 屏蔽与索引状态
  is_blocked INTEGER NOT NULL DEFAULT 0,
  index_registered INTEGER NOT NULL DEFAULT 0, -- 是否出现在图片缓存/详情缓存列表
  source_rank INTEGER NOT NULL DEFAULT 0,      -- 信息优先级：3 详情 > 2 收藏/浏览记录 > 1 列表页/下载
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE INDEX idx_comic_favorite ON comic(is_favorite, favorite_added_at DESC);
CREATE INDEX idx_comic_update ON comic(update_at DESC);
CREATE INDEX idx_comic_cached ON comic(cached_images);
CREATE INDEX idx_comic_detail ON comic(detail_updated_at);
CREATE INDEX idx_comic_blocked ON comic(is_blocked);
```

说明：
- `source_rank` 用于合并不同来源的快照：详情（album）字段最完整，不得被列表页/收藏页的短快照覆盖；短快照只能补齐空字段或更新更新的 `update_at/addtime`。详见第 4 节。
- `album.is_favorite` 后端可能过期，**本地收藏状态只由 `favorite_item` 的变更事务维护**，详情写入不得覆盖 `is_favorite`（`comic_info_screen.dart:110` 已有同样的本地优先注释）。
- `image_total` 已知才写入并标记 `image_total_source`；未知保持 0，UI 仍显示 `--P`，与现有行为一致。

### 3.2 章节表 `comic_chapter`

替代 `FkImageCacheIndex` 中的 `chapters` / `chapterCached` 以及详情章节缓存的计数部分。

```sql
CREATE TABLE comic_chapter (
  chapter_id INTEGER PRIMARY KEY,              -- 章节 id；首章沿用 album.id（与现有 registerComic 一致）
  comic_id INTEGER NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  sort TEXT NOT NULL DEFAULT '',
  image_total INTEGER NOT NULL DEFAULT 0,      -- 该章 images.length
  cached_images INTEGER NOT NULL DEFAULT 0,    -- 该章已预加载/缓存数量
  cached_bytes INTEGER NOT NULL DEFAULT 0,
  images_json TEXT,                            -- 仅阅读页需要时解码，不用于任何列表
  updated_at INTEGER NOT NULL,
  FOREIGN KEY (comic_id) REFERENCES comic(id) ON DELETE CASCADE
);
CREATE INDEX idx_chapter_comic ON comic_chapter(comic_id);
```

- `images_json` 只作为阅读页取页图列表的来源；列表、详情页顶部、空闲回填只读 `image_total`/`cached_images` 列。
- `comic.cached_images` 在每次章节 `cached_images` 变更的事务内用 `SUM` 重算，不依赖内存 `_ComicRecord.preloaded`。

### 3.3 列表缓存 `list_slot` / `list_entry`

替代 `lists/<md5>.bin` 和 `fkListCacheIndex` 属性。

```sql
CREATE TABLE list_slot (
  identity_key TEXT PRIMARY KEY,   -- 'kind|slug|query|sort'，保留原 key 便于 FkListIdentity.fromKey
  kind TEXT NOT NULL,              -- browse / search，单独成列避免每次解析 key
  slug TEXT NOT NULL DEFAULT '',
  query TEXT NOT NULL DEFAULT '',
  sort TEXT NOT NULL DEFAULT '',
  total INTEGER NOT NULL DEFAULT 0,
  page_size INTEGER NOT NULL DEFAULT 0,
  redirect_aid INTEGER,
  control_page INTEGER,
  updated_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX idx_list_slot_kind ON list_slot(kind, updated_at DESC);

CREATE TABLE list_entry (
  identity_key TEXT NOT NULL,
  rank INTEGER NOT NULL,
  comic_id INTEGER NOT NULL,
  -- 列表页快照列（与 ComicSimple 字段一一对应，不存整段 JSON）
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
  snapshot_at INTEGER NOT NULL,
  PRIMARY KEY (identity_key, rank),
  FOREIGN KEY (identity_key) REFERENCES list_slot(identity_key) ON DELETE CASCADE,
  FOREIGN KEY (comic_id) REFERENCES comic(id) ON DELETE CASCADE
);
CREATE INDEX idx_list_entry_comic ON list_entry(comic_id);
```

- 原 `segmentRanges` 不单独建表：按 `list_entry.rank` 排序后根据相邻 rank 是否连续还原区间，即可重建 `FkSegment`；`FkSlot.flatEntries()`、`total`、`pageSize` 语义不变。
- 列表读取不解析任何 JSON：`list_entry` 提供快照列，`comic` 提供动态列（第 5.1 节查询）。
- 列表页写入时的 `FkListEntry.json` 在 repository 内一次性拆字段入库；`FkListEntry.toComicSimple()` 由 DAO 用行数据重新组装成 `ComicSimple`，不再从磁盘 JSON decode。

### 3.4 收藏 `favorite_folder` / `favorite_item`

替代 `favorites.bin`。收藏列表同样是卡片列表，需要自带快照列；动态列 JOIN `comic`。

```sql
CREATE TABLE favorite_folder (
  fid INTEGER PRIMARY KEY,
  uid INTEGER NOT NULL DEFAULT 0,
  name TEXT NOT NULL DEFAULT '',
  sort_order INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE favorite_item (
  comic_id INTEGER PRIMARY KEY,
  folder_id INTEGER NOT NULL DEFAULT 0,        -- 0 = 未分组
  added_at INTEGER NOT NULL,                  -- 秒级时间戳，原 favorites.bin 的 added
  -- 快照列（与 ComicSimple 对应，不存整段 JSON）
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
  updated_at INTEGER NOT NULL,
  FOREIGN KEY (comic_id) REFERENCES comic(id) ON DELETE CASCADE
);
CREATE INDEX idx_favorite_folder ON favorite_item(folder_id, added_at DESC);
CREATE INDEX idx_favorite_update ON favorite_item(update_at DESC);
```

- `_nextFid` 存入 `app_meta(k='favorite_next_fid')`，切换根目录/重启/恢复后自增 id 不重置。
- 收藏排序 `sort='mp'` 走 `favorite_item.update_at`（由详情更新事务同步更新），否则走 `favorite_item.added_at`，都可用索引，不在内存排序后逐条取对象。
- `folder=0` 是“全部/未分组”的既有语义，不建外键到 `favorite_folder`。
- `isFavorite(aid)` / 列表角标读取内存 `Set<int>`（启动时 `SELECT comic_id FROM favorite_item` 一次装载，写入事务同步维护），不再持有完整 `ComicSimple` 对象以避开 JSON 解析。

### 3.5 浏览记录 `view_log`

替代 `view_log.bin`，上限 500 语义保留。

```sql
CREATE TABLE view_log (
  comic_id INTEGER PRIMARY KEY,
  chapter_id INTEGER NOT NULL DEFAULT 0,
  page INTEGER NOT NULL DEFAULT 0,
  last_view_time INTEGER NOT NULL,             -- 秒级，newest first 排序
  -- 快照列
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
  updated_at INTEGER NOT NULL,
  FOREIGN KEY (comic_id) REFERENCES comic(id) ON DELETE CASCADE
);
CREATE INDEX idx_view_log_time ON view_log(last_view_time DESC);
```

- `recordAlbum` / `recordProgress` 事务：upsert `view_log`（保留已有进度时按原逻辑取 `chapterId/page`），同步 upsert `comic` 快照（不降级高优先级字段），超出 500 条时在同一事务删除最旧记录。
- `find(comicId)` 直接读 `view_log` 行（`ViewLog` 需要的 id/author/description/name/lastViewTime/lastViewChapterId/lastViewPage 均为列）。
- 浏览记录页查询 JOIN `comic` 取 `image_total/cached_images/is_favorite`，并过滤 `is_blocked=0`。

### 3.6 图片缓存 / 详情缓存索引

不再单独建 `image_index` 文件表；并入 `comic` + `comic_chapter`：

- `registerComic(id, name, chapters, imageTotal)`：事务内 upsert `comic`（`index_registered=1`，name 非空才覆盖，`image_total` 仅在未知或来源优先级不高于新值时更新，`image_total_source=3` 或下载来源），upsert `comic_chapter` 映射（保留已有缓存计数）。
- `registerChapter(chapterId, comicId)`：事务内 upsert `comic_chapter`，必要时补 `comic` 行。
- `rememberChapterPreloaded` / `recountChapter`：更新 `comic_chapter.cached_images/cached_bytes`，事务内重算 `comic.cached_images` 与 `cached_images_at`。
- `recountComic`：循环章节测量后一次事务批量更新，最后统一重算汇总。
- `buildList()`：SQL 查 `comic WHERE index_registered=1` + 对应章节；`chapterIds` 来自 `comic_chapter`；`cachedImages/cachedBytes` 用列值（页面如有实时测量需求再按目录测量覆盖）；`detailAt/detailBytes` 来自 `comic.detail_updated_at/detail_bytes`；过滤 `is_blocked=0`；按 `detail_updated_at DESC, id` 排序。
- `removeComics(ids)`：事务内把相关章节 `cached_images/cached_bytes=0`，`comic` 的 `index_registered=0`、`cached_images=0`、`detail_updated_at=NULL`、`detail_bytes=0`；**不删除 `comic`、`favorite_item`、`view_log` 行**（收藏和浏览记录独立于图片缓存），并删除对应 `api_cache` 行；图片 `.jmc` 文件仍按现有 `removeRelativeDirs` 删除。
- `FkComicImageCounts.totalOf/remember/hydrateFromDetailCache` 保留签名：`totalOf` 读内存表（启动时从 `comic.image_total` 装载），`remember` 写内存并经事务更新 `comic.image_total`（`image_total_source` 取最高）。`_detailCachedTotal` 改为直接读 `comic_chapter.image_total`/`comic.image_total` 列，不再从 `api_detail` 的 JSON 反推。

### 3.7 接口缓存 `api_cache`

替代 `api_list/*.bin`、`api_detail/*.bin`、`api_other/*.bin`。

```sql
CREATE TABLE api_cache (
  cache_key TEXT PRIMARY KEY,     -- 原 key，如 'album|123|false|false'、'chapter|456'
  bucket TEXT NOT NULL,           -- api_list / api_detail / api_other
  method TEXT NOT NULL DEFAULT '',-- album / chapter / ...（从 key 解析一次后落列）
  subject_id TEXT NOT NULL DEFAULT '', -- 123 / 456 等主体 id，便于关联清理
  payload TEXT NOT NULL,          -- raw JSON 字符串；阅读/解码仍用原文，保证返回完全一致
  updated_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  entry_count INTEGER NOT NULL DEFAULT 0,
  bytes INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX idx_api_bucket ON api_cache(bucket, updated_at DESC);
CREATE INDEX idx_api_subject ON api_cache(method, subject_id);
```

- `payload` 保留原始响应文本，`decodeEntityResponse` 逻辑不变；列表卡片不读取 `payload`。
- `FkDataCache` 保留 `stats`、`peek`、`removeWithPrefix`、`statWithPrefix` 签名，`FkDataStat` 字段保持：`key/label/loaded/running/lastOk/updatedAt/lastAttemptAt/error/bytes/createdAt/entryCount`。`label`、`loaded`、`running`、`lastAttemptAt`、`error` 仍是会话内存态；其余来自表列。
- 写入 key 为 `album|...` 或 `chapter|...` 时，**同一事务**内调用 `FkComicRepository.applyAlbum/applyChapter` 同步作品/章节/关联快照（第 4 节）；不是先写文件再异步更新索引。
- 旧文件兼容：`_read` 先查 `api_cache`；未命中再按现逻辑检查 `api_legacy/*.bin|*.json`、旧 `data/*.json`（只读兼容，命中后可由初始化或首次写入回填数据库）。

### 3.8 下载、屏蔽、标签、搜索历史、元数据

```sql
-- downloads.bin：下载列表也是卡片列表，字段列化
CREATE TABLE downloads_snapshot (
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
  last_error_json TEXT,              -- 仅状态机读取
  updated_at INTEGER NOT NULL
);

CREATE TABLE download_order (
  comic_id INTEGER PRIMARY KEY,
  seen_at INTEGER NOT NULL              -- 毫秒时间戳，与现有 _seenAt 一致
);
CREATE INDEX idx_download_order_seen ON download_order(seen_at DESC);

CREATE TABLE block_list (
  comic_id INTEGER PRIMARY KEY,
  blocked_at INTEGER NOT NULL
);

CREATE TABLE my_tags (
  tag TEXT PRIMARY KEY,
  sort_order INTEGER NOT NULL           -- 保持现有首页插入顺序
);

CREATE TABLE search_history (
  query TEXT PRIMARY KEY,               -- 已 trim 的搜索词
  last_search_time INTEGER NOT NULL,    -- 秒级
  updated_at INTEGER NOT NULL
);
CREATE INDEX idx_search_history_time ON search_history(last_search_time DESC);

CREATE TABLE app_meta (
  k TEXT PRIMARY KEY,
  v TEXT NOT NULL
);
-- 示例：favorite_next_fid、favorite_updated_at、view_log_revision 等单例元数据
```

- 下载列表查询 `downloads_snapshot d LEFT JOIN download_order o ON o.comic_id=d.album_id ORDER BY o.seen_at DESC, d.album_id DESC`，不解析整段 JSON；`author/tags/works` 等仍按现有 `_downloadMetadataList` 规则在构造 `DownloadAlbum` 时处理。
- 屏蔽事务：插入 `block_list` 并 `comic.is_blocked=1`；取消屏蔽反之。列表、浏览记录、图片缓存列表 SQL 均直接过滤 `comic.is_blocked=0`（或 JOIN 时排除），不再每次进内存判断。
- `my_tags`、`search_history` 的增删改都是单表事务；`search_history` 去重/截断 50 条在一个事务内完成。

### 3.9 统一列表卡片读取

所有卡片列表共用同一列集合（在 SQL 中显式列出，不 `SELECT *`）：

```
comic_id, name, author, description, cover, update_at, addtime,
category_id, category_title, category_sub_id, category_sub_title,
image_total, cached_images, cached_bytes, detail_updated_at, detail_bytes,
is_favorite, favorite_folder_id
```

各列表的列来源：

| 列表 | 快照字段列来源 | 动态字段列来源 | 过滤/排序 |
| --- | --- | --- | --- |
| 浏览/搜索列表 `list_entry` | `list_entry` 自身列 | JOIN `comic` | `identity_key=?`，按 `rank`；可过滤 `comic.is_blocked=0` |
| 收藏 `favorite_item` | `favorite_item` 自身列 | JOIN `comic` | `folder_id=?`，`added_at DESC` 或 `update_at DESC`；`is_favorite=1` |
| 浏览记录 `view_log` | `view_log` 自身列 | JOIN `comic` | `last_view_time DESC`，`is_blocked=0`，限 500 |
| 下载列表 `downloads_snapshot` | 自身列 | LEFT JOIN `download_order` 取 `seen_at` | `seen_at DESC` |
| 图片/详情缓存列表 | `comic` 自身列 + `comic_chapter` | `cached_images/cached_bytes/detail_updated_at/detail_bytes` | `index_registered=1 AND is_blocked=0`，按详情时间倒序 |

示例 SQL（列表分页）：

```sql
SELECT le.rank, le.comic_id, le.name, le.author, le.description, le.cover,
       le.update_at, le.addtime,
       le.category_id, le.category_title, le.category_sub_id, le.category_sub_title,
       c.image_total, c.cached_images, c.cached_bytes,
       c.is_favorite, c.favorite_folder_id, c.detail_updated_at, c.detail_bytes
FROM list_entry le
JOIN comic c ON c.id = le.comic_id
WHERE le.identity_key = ? AND le.rank >= ? AND le.rank < ?
ORDER BY le.rank;
```

示例 SQL（收藏分页，`mp` 为更新时间排序）：

```sql
SELECT f.comic_id, f.folder_id, f.added_at,
       f.name, f.author, f.description, f.cover, f.update_at, f.addtime,
       f.category_id, f.category_title, f.category_sub_id, f.category_sub_title,
       c.image_total, c.cached_images, c.cached_bytes,
       c.is_favorite, c.detail_updated_at, c.detail_bytes
FROM favorite_item f
JOIN comic c ON c.id = f.comic_id
WHERE (? = 0 OR f.folder_id = ?)
ORDER BY CASE WHEN ? = 'mp' THEN COALESCE(f.update_at, 0) ELSE f.added_at END DESC,
         f.comic_id DESC
LIMIT ? OFFSET ?;
```

`ComicSimple.imageCount` 不再依赖后端 JSON 里的 `image_count` 或 `FkComicImageCounts.totalOf` 逐张补齐：DAO 组装 `ComicSimple` 时直接填 `image_total`；`comic_list.dart:451` 的 `_imageCountBadge` 仍优先读 `ComicSimple.imageCount`，取不到时才回退 `FkComicImageCounts.totalOf`。收藏页 `favorites_screen.dart:160-174`、浏览记录页 `view_log_screen.dart:236-246` 的逐条 hydrate 可改为直接使用查询列；`FkComicImageCounts.instance.revision` / `FkImageCacheIndex.instance.revision` 仍由 repository 在事务提交后 `_bump`，列表继续自动刷新。

---

## 4. 详情更新事务与关联数据一致性

### 4.1 事务入口

所有会改变作品展示信息或关联状态的写操作统一走 `FkComicRepository`，**不允许调用方分别调用多个 store 导致跨表不同步**：

| 事务方法 | 触发位置 |
| --- | --- |
| `applyAlbum(AlbumResponse album, {rawKey, rawPayload, updatedAt})` | `FkDataCache` 写入 `album|*` 时（`methods.dart` 的 `album()` 走 `FkDataCache.load` 后，后台刷新写回与 `forceRefresh` 都经过） |
| `applyChapter(ChapterResponse chapter, {rawPayload, updatedAt})` | `FkDataCache` 写入 `chapter|*` 时 |
| `applyFavoriteToggle/Update/Move/Remove`、`applyFavoriteFolder*` | `FkLocalFavorites` 的 `toggle/updateComic/remove/move/createFolder/deleteFolder/renameFolder` |
| `recordViewAlbum/recordViewProgress/removeViewLog/clearViewLog` | `FkViewLog` 的 `recordAlbum/recordProgress/remove/removeMany/clear` |
| `registerComic/registerChapter` | `FkImageCacheIndex`（`comic_info_screen.dart:122`、`fk_image_cache.dart:186`） |
| `recountChapter/rememberChapterPreloaded/recountComic` | `FkImageCacheIndex`、`fk_idle_backfill.dart:741` |
| `rememberImageTotal` | `FkComicImageCounts.remember`（`fk_idle_backfill.dart:757`） |
| `writeListPage` / `applyListPage` | `FkListDisk.write` / `FkListCache` 页缓存写入 |
| `block/unblock` | `FkBlockList.block/unblock` |
| `removeCachedComics` | `FkImageCacheIndex.removeComics` |
| `writeDownloadsSnapshot` | `FkDownloadCache.write` |

`FkDataCache._write` 对 album/chapter 的写入必须变成“事务提交成功才算缓存写入成功”；失败时记录错误并沿用现有失败告警，但不能只写部分表。

### 4.2 `applyAlbum` 事务步骤

输入：`AlbumResponse album`、原始 `rawPayload`、缓存 key、`updatedAt`。在 `BEGIN IMMEDIATE ... COMMIT` 内按顺序：

1. **写接口缓存**：upsert `api_cache(cache_key, bucket='api_detail', method='album', subject_id='<album.id>', payload, updated_at, ...)`。
2. **upsert 作品主表**（`ON CONFLICT(id) DO UPDATE`，带优先级保护）：
   - 当 `comic.source_rank < 3` 时，用 album 覆盖 `name/author/description/cover/update_at/addtime/category_*/detail_updated_at/detail_bytes/detail_listed_at/detail_fetched_at`，并设 `source_rank=3`；
   - 当 `source_rank = 3` 时，用非空新值覆盖（作者数组用现有 `join('/')` 规则；`cover` 取 `album.images.first`，为空则保留旧值）；
   - 永远不覆盖 `is_favorite/favorite_folder_id/favorite_added_at/is_blocked/index_registered/cached_images/image_total_source`（收藏、屏蔽、缓存计数由各自事务维护；`album.is_favorite` 不采用）。
3. **同步章节**：按 `album.series`（含首章 `album.id`，与 `comic_info_screen.dart:122` 的 chapters 规则一致）upsert `comic_chapter`，更新 `name/sort`，保留既有 `image_total/cached_images/cached_bytes/images_json`；删除不再属于该作品的章节行前，先把它们的 `cached_images` 影响体现到汇总（图片目录清理走 `FkImageCache` 的现有逻辑，不在本事务里删文件）；更新 `comic.chapter_count`、`chapter_totals_known`。
4. **汇总图片数量**：`UPDATE comic SET image_total = (SELECT COALESCE(SUM(image_total),0) FROM comic_chapter WHERE comic_id=?) WHERE id=?`，仅当 `chapter_count>0 AND chapter_totals_known=chapter_count AND SUM>0` 时采用，`image_total_source=3`；否则保留已知值（不把已知总数退化成 0）。
5. **联动列表快照**：`UPDATE list_entry SET name=?, author=?, description=?, cover=?, update_at=?, addtime=?, category_id=?, category_title=?, category_sub_id=?, category_sub_title=?, snapshot_at=? WHERE comic_id=?`。这样任何已缓存列表中该作品的封面/标题/分类都同步更新，列表查询无需回退旧快照。
6. **联动收藏快照**：若 `favorite_item` 存在该 `comic_id`，同样更新其快照列和 `updated_at`（`favorite_item.update_at` 参与 `mp` 排序）。
7. **联动浏览记录快照**：若 `view_log` 存在该 `comic_id`，同样更新快照列和 `updated_at`。
8. 若 `comic.detail_listed_at` 需要更新（`methods.albumListingDate` 走 `album_listing_date|id` 的属主事务），在 `applyApiOther` 或其他统一事务入口里更新 `comic.detail_listed_at`；不单独散写。
9. **提交**；失败回滚并按现有错误路径告警。提交后 `revision.value++` 通知（`FkListCache`、`FkComicImageCounts`、`FkImageCacheIndex`、`FkLocalFavorites` 的监听者按需触发一次刷新）。

关键点：以上 1–8 要么全部成功，要么全部回滚；不会出现“详情缓存已是新封面，列表还是旧封面”或“列表封面已更新但收藏页未更新”。

### 4.3 `applyChapter` 事务步骤

1. upsert `api_cache(cache_key='chapter|<id>', method='chapter', subject_id='<chapter.id>')`。
2. 根据 `comic_chapter WHERE chapter_id=?` 找到 `comic_id`；找不到时先写 `comic_chapter(chapter_id, comic_id=0, ...)` 待关联（等 `applyAlbum` / `registerComic` 时认领，`comic_id=0` 不建外键约束或将外键改为延迟检查，实际实现可先不插 `comic_chapter` 而只写 `api_cache`，在 album 到达后再解析——方案采用后者，避免孤儿外键）。
3. 更新 `comic_chapter`：`name`、`sort`、`image_total=chapter.images.length`、`images_json`（供阅读页）、`updated_at`。
4. 重算 `comic.chapter_totals_known`、`comic.image_total=SUM(image_total)`（若全部章节已知）、`image_total_source=3`。
5. 若章节有 `cached_images` 语义的来源变化（从文件测量走 `recountChapter`），在同一事务重算 `comic.cached_images`。
6. 提交并 `_bump`。章节接口不含作品的标题/封面，不更新 `list_entry/favorite_item/view_log` 的快照列。

### 4.4 收藏事务

- `toggle(comic, folder)` 添加：
  1. upsert `comic`（快照源等级 2，仅在 `source_rank<2` 时覆盖展示字段；`is_favorite=1`、`favorite_folder_id`、`favorite_added_at=nowSec` 无论如何更新）；
  2. upsert `favorite_item`（快照列来自 `ComicSimple.toJson()` 拆列）；
  3. 提交后更新内存 `Set<int>` 与 `revision`。
- `toggle` 取消 / `remove(aid)`：删除 `favorite_item`，`UPDATE comic SET is_favorite=0, favorite_folder_id=0, favorite_added_at=NULL`；同一事务。
- `move(aid, folderId)`：更新 `favorite_item.folder_id` 与 `comic.favorite_folder_id`。
- `deleteFolder`：`favorite_item.folder_id=0 WHERE folder_id=?`、`comic.favorite_folder_id=0 WHERE favorite_folder_id=?`、删除目录行，三表一个事务。
- `createFolder`：`app_meta('favorite_next_fid')` 自增与插入 `favorite_folder` 同一事务，避免自增高丢。
- `updateComic(comic)`：只更新 `favorite_item` 快照列，并通过统一 `applyComicSnapshot` 合并到 `comic`（不改变收藏状态；不降低 `source_rank`）。

### 4.5 浏览记录事务

- `recordAlbum(album)`：事务内读现有 `view_log` 行保留 `chapter_id/page`（不存在则 `album.initialReadableChapterId` / 0），upsert `view_log`；同时 upsert `comic`（源等级 2，`image_total` 用现有 `FkComicImageCounts.totalOf` 已知值/0）且仅当 `source_rank<2` 时书写快照列；超过 500 条按 `last_view_time` 删除最旧；提交后更新内存并 `_bump`。
- `recordProgress(comic, chapterId, page)`：事务 upsert `view_log`（保留已有漫画快照，只用 `comic` 补空字段），`last_view_time=now`，超限截断；同步维护 `comic`（若缺失则插入最小行）。
- `remove/removeMany/clear`：单表 `DELETE`（`clear` 额外把所有记录的 `comic` 仅保留 `source_rank>=3` 的详情数据，不删除 `comic` 行，避免影响收藏/列表），事务提交后 `_bump`。

### 4.6 图片计数事务

- `rememberImageTotal(comicId, total, source)`
  `BEGIN IMMEDIATE; INSERT OR IGNORE comic(...); UPDATE comic SET image_total=?, image_total_source=?, image_total_at=? WHERE id=? AND (image_total=0 OR image_total_source<=?); COMMIT;`
  这样来源等级低的扫描结果不会覆盖详情汇总值，且 `FkComicImageCounts.revision` 与 `FkImageCacheIndex.revision` 在提交后 `_bump`。
- `recountChapter(comicId, chapterId, cached, bytes)`：更新 `comic_chapter` 后，同一事务执行
  `UPDATE comic SET cached_images=(SELECT COALESCE(SUM(cached_images),0) FROM comic_chapter WHERE comic_id=?), cached_bytes=(SELECT COALESCE(SUM(cached_bytes),0) FROM comic_chapter WHERE comic_id=?), cached_images_at=? WHERE id=?`。
- `rememberChapterPreloaded` 走同一事务方法（不经过文件系统测量时 bytes 保持或传 0）。
- `removeCachedComics` 在一个事务内清空章节缓存计数、`comic.index_registered=0`、`cached_images/cached_bytes=0`、`detail_updated_at=NULL/detail_bytes=0`，并删除 `api_cache` 中该作品的 `album|id|%`、`album_listing_date|id`、`find_view_log|id`、`chapter|<各章节>` 行；图片文件删除仍在事务提交后执行，若文件删除失败只记录不改计数（下次 `recount` 会纠正，保证不出现 DB 与文件都不一致的中间状态）。

### 4.7 列表页写入事务

`FkListDisk.write(identity, entries, segmentRanges, total, pageSize, updatedAt)` 改为 `writeListPage` 事务：

1. upsert `list_slot`（含 kind/slug/query/sort 解析列、total、page_size、redirect_aid、control_page、updated_at）。
2. 删除该 `identity_key` 旧 `list_entry`，批量插入新行（`rank`、`comic_id` + 快照列）。
3. 对每个 `comic_id`：`INSERT OR IGNORE INTO comic(id, ..., created_at, updated_at)` 建最小行（`source_rank=1`）；若已有行且 `source_rank<=1`，用列表快照更新展示字段（`update_at` 更新或字段为空时）；**`source_rank>=2`（收藏/浏览/详情）的行不被列表快照降级覆盖**。
4. 提交。`FkListDisk.read(identity)` 用 `list_slot` + `list_entry` 行还原 `FkDiskPayload`（`segmentRanges` 按 rank 连续性计算），不解析 JSON。
5. `FkListStore._restoreIndex()` 从 `list_slot` 读槽位元数据（不再 `methods.loadProperty('fkListCacheIndex')`）；`_persistIndex` 改为 upsert `list_slot`（无需 800ms 延迟写属性，只保留 `_scheduleSave` 对脏槽的合并写入）。
6. `fileSize` 返回 `SUM(length(CAST(entry_json...)))` → 改为各列按 UTF-8 估算的 `SUM(length(cover)+length(name)+...+64)`，或直接 `SUM(字节数列)`——在 `list_entry` 可加 `approx_bytes INTEGER` 列由写入时计算，`fileSize` 直接读该列求和；`data_cache_screen.dart:93` 的展示含义保持不变（单位 bytes）。

### 4.8 数据一致性核对与修复

- 正常路径全部走上述事务，不提供“先写 A 再异步补 B”的路径。
- 启动时如果 `PRAGMA foreign_key_check` 发现异常（例如旧版本升级或异常中断后残留），把异常明细记入 `runtime_log` 并由 `fk_db_restore` 按备份恢复流程处理；不静默删行。
- 可提供只读诊断 SQL（调试弹窗/日志使用）核对：`comic.cached_images` 与 `SUM(comic_chapter.cached_images)` 是否一致、`comic.is_favorite` 与 `favorite_item` 是否存在是否一致；发现不一致时用单事务重算修正（仅在启动自检或手动“初始化”时执行，不平时自动删数据）。

---

## 5. 各列表读取与性能说明

- 列表页（30 条/页）查询是 1 条 `JOIN` SQL + 1 条 `COUNT`（`list_slot.total` 已知时不需要 COUNT），无 JSON decode、无逐条异步查询。1 万行规模下毫秒级。
- `FkListStore`、`FkDataCache`、本地 store 仍保留内存镜像以保证同步读接口（`FkListStore.slot`、`FkLocalFavorites.isFavorite` 等在 build 中同步调用）。内存镜像在 `init()` 时一次性从 DB 装载，写入时同步更新并 `_bump`。
- 不再需要的运行时逻辑（保留方法签名兼容调用方）：
  - 收藏页/浏览记录页每页逐条 `hydrateFromDetailCache` 补齐 `imageCount`（`favorites_screen.dart:160-174`、`view_log_screen.dart:236-246`）；
  - `FkImageCacheIndex.buildList()` 每次打开都 `statWithPrefix('album|id|')` 和目录测量得到 `detailBytes`（可改为直接读 `comic` 列，仍保留 `FkImageCache.measure` 用于手动刷新/空闲回填）。
- `FkImageCacheIndex.preloadedOf/imageTotalOf/chapterPreloadedOf/comicOfChapter` 保留同步接口，读内存镜像；卸载到 DB 后由 `init()` 装载 `comic`+`comic_chapter`。

---

## 6. 旧缓存文件迁移逐项

原则：保留旧类的类名、单例、public 方法签名与 `revision/loaded`；内部从文件 IO 改为 DB DAO；旧文件在运行期不再写入，只作为首次初始化/兼容导入来源，**不自动删除**。

| 旧文件/位置 | 新表与列映射 | 相关类与要点 |
| --- | --- | --- |
| `api_list/*.bin`、`api_detail/*.bin`、`api_other/*.bin`（格式 `{u,c,d}`） | `api_cache`：key 由文件名 md5 反查不可行——初始化时重新遍历已知 key 规则匹配，或按原 `md5(key)` 索引不保留 key 时无法还原；**必须**改为在旧文件旁记录 key 或初始化时只按可读取的旧文件表（见下方说明） | 见下文说明 |
| `api_legacy/*.bin|*.json`、`data/*.json` | `api_cache`（`bucket='api_other'` 或 `api_legacy` 列） | 兼容读取；旧文件只读 |
| `lists/<md5>.bin`（JSONL，首行 `_seg/_total/_pageSize/_updatedAt`） | `list_slot` + `list_entry` + `comic`（最小行） | `FkListDisk` 内部替换；`FkListIdentity` 的 key 在文件名 md5 中，需要槽位索引恢复 key：从旧 `fkListCacheIndex` 属性的 `k` + md5(k) 反查文件名，其余无 key 的孤立文件无法归属，按原逻辑忽略并记日志 |
| `fkListCacheIndex` 属性（`methods.loadProperty`） | `list_slot` 各列 | 首次启动读取并导入；不再 `saveProperty` 写回 |
| `favorites.bin` / `favorites.json`（`{folders, items:[{aid,fid,added,comic}]}`） | `favorite_folder`、`favorite_item`、`comic`（源 2）、`app_meta('favorite_next_fid')` | `_nextFid` 由 max(fid)+1 恢复；`folder` 序号写入 `sort_order` |
| `block.bin`（每行 id） | `block_list` + `comic.is_blocked=1` | 非法行跳过并计数 |
| `my_tags.bin`（JSON 数组） | `my_tags`（`sort_order` 按数组顺序） | 保持顺序与去重 |
| `view_log.bin` / `view_log.json`（`[{comic,chapter,page,time}]`） | `view_log` + `comic`（源 2） | 时间秒级；按 `last_view_time` 保留 500 条 |
| `downloads.bin` / `downloads.json` | `downloads_snapshot` 各列；`last_error` 存 JSON | `DownloadAlbum.fromJson` 仍可从行组装 |
| `download_order.bin` / `download_order.json`（`{id:seenAt}`） | `download_order` | `_seenAt` 直接映射 |
| `search_history.bin` / `search_history.json` | `search_history` | `SearchHistory` 的 query/time 列 |
| `data/fkImageCacheIndex.bin` / `.json`（`comics[].id/name/imageTotal/chapters/chapterCached/cached`） | `comic`（`index_registered=1`、name、image_total、cached_images、cached_bytes）、`comic_chapter`（image_total/cached_images/cached_bytes）、`comic.index_registered` | `chapterCached` 逐章写列；旧 `cached` 作为 `cached_bytes` 历史值保留；`imageTotal` 写入 `comic.image_total`（source=2/3 按原来源） |
| 图片 `.jmc` 文件与 `data/list|detail|avatar` 目录 | 不迁移 | `FkImageCache` 继续按文件系统管理图片，仅索引/计数进 DB |
| `runtime_log`、下载根、导出目录、`favorites.json` 之外的普通属性 | 不迁移 | `loadProperty/saveProperty` 保持不变 |

**关于 `api_*.bin` 文件名的说明**：现有文件名是 `md5(key)`，无法从 32 位摘要反推出可读 key。实施初始化时需要采用以下之一：
- 在改造前给 `api_cache` 旧文件保留一个旁路索引（例如首次写 DB 后旧文件不再使用，不要求旧 `api_*` 可回填），初始化只导入其他已知文件；或
- 旧 `api_*` 文件仅做兼容读取（`_read` 列出目录按 md5 无法匹配 key，实际上现有 `_file(root,key)` 也是直接计算 md5 查找，所以**只有当 key 已由业务流程提供时才能查到旧文件**）：运行期 `FkDataCache.load(key)` 在 DB 未命中时仍按 `md5(key)` 检查旧路径，命中则解码并**在首次写入 DB 时回填**。历史所有 key 的完整回填不保证覆盖（未被访问过的 key 留在旧文件中），这符合固化数据不删除约定；文档需写明“旧接口缓存按访问懒导入，其余业务数据在初始化时全量导入”。

`lib/fk_ext/fk_migrate.dart` 继续保留现有旧目录搬移逻辑（`/JMC/<包名>/`、`/JMC/tmp`、`/JMC/images`、`.json/.jsonl` → 新根 `.bin`），它把旧文件归位到 `<root>` 后才由 `fk_db_init.dart` 解析；`_migrateApi` 搬到 `api_legacy` 的旧接口缓存同样走懒导入。

---

## 7. 缓存主目录切换与启动流程

### 7.1 启动顺序（`lib/configs/configs.dart:74` 附近）

现有顺序：`ensureFkCacheRootDirectory()` → `migrateLegacyCacheLayout()` → 各 store `init()`（`Future.wait`）。

改为：

1. `ensureFkCacheRootDirectory()`（不变）。
2. `migrateLegacyCacheLayout()`（不变，旧布局归位）。
3. `await FkDb.instance.init()`：打开/创建 `jmcache.db`、设置 PRAGMA、执行 `user_version` 迁移；若主库不存在且 `<root>` 下存在旧缓存文件，自动调用 `FkDbInit` 建立初始数据库；若打开或校验失败，进入启动损坏恢复流程（第 11.1 节）。
4. 执行 `initFkDbBackupSettings()`（备份间隔/上限属性，须在备份服务启动前完成）。
5. 原有 `Future.wait` 中各 store `init()` 保持不变（它们现在从 DB 装载：`FkListCache.init`、`FkLocalFavorites.init`、`FkBlockList.init`、`FkDataCache.init`、`FkImageCacheIndex.init`、`FkSearchHistory.init`、`FkMyTags.init`、`FkViewLog.init`；`FkDownloadCache`/`FkDownloadOrder` 仍按原调用时机 init）。
6. 所有 store 初始化完成后调用 `FkDbBackup.instance.onAppStarted()`（异步，不阻塞进入主界面）：启动时备份一次、启动定时器、清扫 `db/*.tmp`。
7. `AppScreen` 生命周期回调：应用回到前台时触发到期检查；切后台时不强行终止正在进行的备份，只取消定时器并在下次启动/回前台补算。

启动失败且无有效备份时：记录 `FkCacheAlerts`，应用仍可进入，但缓存功能退化为内存态（所有 DB 读写报错并提示用户到设置页“初始化”），不静默切换目录。

### 7.2 切换缓存主目录 / 恢复默认

`FkCacheRootMonitor.reconfigure()`（`lib/fk_ext/fk_cache_root_monitor.dart:112-131`）需要补充：

1. `await FkDbBackup.instance.stop()`：取消定时器，等待 `inFlight` 当前备份结束（或取消未开始的排队任务）。
2. `await FkDb.instance.resetRoot()`：关闭旧连接、清理 DB 内存镜像、按新根重新执行第 7.1 的打开/初始化/损坏恢复流程。
3. 保留现有 `FkListDisk.resetAll()`、`FkImageCache.instance.resetRoot()`、`FkDataCache.instance.resetRoot()/resetSession()`、`FkListCache.instance.refreshAfterRootChange()`，以及 `_recoverStores`/`_reloadUnloadedStores` 重载全部本地 store。
4. `FkDbBackup.instance.onAppStarted()`：在新根 `db/` 下重建定时器和启动备份。
5. `_finishChange`（`fk_cache_root_setting.dart`）在 `reconfigure()` 成功后才提示“缓存主目录已更新”；新根 DB 打开/初始化失败时由 `FkCacheAlerts` 展示真实错误（目前已有 `resolveFkCacheRoot` 可写性检查作为前置）。

`reconfigure()` 也是恢复成功后全量重载 store 的统一入口（第 11.2 节）。

### 7.3 导入 / 导出（`lib/fk_ext/fk_cache_transfer.dart`）

- 导出：先停止备份服务并让当前事务结束，然后对 DB 执行 `PRAGMA wal_checkpoint(TRUNCATE)`（或 `PASSIVE`），使用 SQLite Online Backup API 或 `VACUUM INTO '<临时文件>'` 产出与主库一致的 `jmcache.db` 快照，校验后放入导出目录；**禁止直接复制 `jmcache.db + -wal + -shm`**。是否包含 `<root>/db/` 历史备份建议包含（用户备份属于用户数据，导入后备份列表可见），必须排除 `*.tmp`、`-wal/-shm`。
- 导入：停止备份 → 关闭 DB → 先校验导入包中的 DB（`PRAGMA integrity_check`），并清理目标位置旧的 `-wal/-shm` → 复制到 `<root>/jmcache.db` → 用新根重新 `FkDb.init()`，失败则恢复导入前旧库（可先把原 `jmcache.db` 备份到临时位置）→ 成功后执行 `FkCacheRootMonitor.instance.reconfigure()` 重载全部 store 并重启备份服务。导入包无 DB 时按首次启动规则由旧文件初始化或建空库。
- `preload_settings_screen.dart` 中“导入数据/导出数据”的调用入口不变，补充进度/失败提示文案。

---

## 8. 设置项与持久化

- 新文件 `lib/fk_ext/db/fk_db_settings.dart`，沿用 `lib/configs/fk_preload_settings.dart` + `lib/configs/int_property.dart` 的属性模式（`methods.loadProperty/saveProperty`、`parseBoundedIntPropertyValue`），在 `configs.dart` 中 `initFkDbBackupSettings()` 初始化：
  - `fkDbBackupIntervalMinutes`：定时备份间隔（分钟），默认例如 30，范围 5–1440（具体默认/范围待确认，UI 只允许可选值）。
  - `fkDbBackupMaxCount`：备份数量上限，默认例如 5，范围 1–30。
- 属性读写失败时保留默认值并在设置页显示当前实际值，不静默写入错误值。
- 修改设置后重启定时器；不额外立即触发备份（立即备份由按钮触发）。

---

## 9. 初始化（从当前缓存文件建立初始数据库）

- 入口：设置页“数据库”分组里的“初始化”按钮（第 12 节）。点击弹出确认框：明确说明会扫描 `<root>` 下现有缓存文件并导入/覆盖数据库当前数据；**执行前自动把当前 `jmcache.db` 备份为 `jmcache-pre-init-yyyyMMdd-HHmmss.db`**（已完成校验）以降低误操作风险。
- 执行流程（`fk_db_init.dart`，在 DB 串行队列执行，按钮置灰防重复）：
  1. 确保 DB 打开；损坏时先关闭并重建空库（损坏旧库改名保留为 `jmcache-broken-<time>.db`，不直接删除）。
  2. 单个事务内：清空 `favorite_folder/favorite_item/block_list/my_tags/search_history/view_log/downloads_snapshot/download_order/list_entry/list_slot` 等业务表；`comic` 的缓存/计数列清零（`is_blocked` 由 `block_list` 重建）；`api_cache` 是否清空需明确：建议仅保留旧数据并在导入新文件时 upsert，避免误删；若用户意图是“重建初始数据库”，确认框需说明。默认策略：业务表重建，`api_cache` 不清空（接口缓存为固化缓存，不自动删除）。
  3. 用第 6 节映射逐文件解析；`favorites.bin` 等文件不存在时跳过；解析失败的记录跳过并累计 `skipped`，不中断整体导入；每类完成插入后汇总数量。
  4. `favorite_next_fid` 写回 `app_meta`（max(fid)+1 与旧 `_nextFid` 取大）。
  5. 提交；输出“导入 N 条，跳过 M 条”的结果。**旧文件不删除**（固化缓存约定），导入完成后运行期不再读写旧文件（除 `api_*` 懒回填）。
- 首次启动：`FkDb.init()` 发现 `jmcache.db` 不存在且存在旧缓存文件时自动执行同样的导入（不弹确认框、不生成 `pre-init` 备份）；若没有任何旧文件则创建空库。
- 完成后调用重载流程（同恢复：重置各 store 内存缓存/`revision` 通知/重启备份定时器）。
- 与备份、恢复互斥：通过同一 DB 队列排队；初始化进行中“立即备份”按钮禁用或排队。

---

## 10. 备份子系统

### 10.1 生成备份

- 写入 `<root>/db/`；目录不存在则递归创建；目录不可写时通过 `FkCacheAlerts.instance.report` 报错并停止定时重试（下游 `FkCacheRootMonitor` 恢复可写后由下一次触发继续）。
- 实现：通过 `FkDbExecutor` 在主连接执行 `wal_checkpoint(PASSIVE)` 后使用 SQLite Online Backup API（`sqlite3_backup_init/step/finish`）或 `VACUUM INTO '<root>/db/jmcache-<time>.tmp'` 写出临时文件；完成后在临时只读连接执行 `PRAGMA integrity_check`，返回 `ok` 才原子重命名为 `jmcache-yyyyMMdd-HHmmss.db`；任何失败删除临时文件并记录错误、静默不替换主库。
- 备份对象只包括 `jmcache.db`（SQLite 文件本身包含全部表数据）；不复制图片 `.jmc`、下载文件。用户数据如图片缓存删除后不会随数据库恢复回来，这一点在恢复确认框中提示。
- `inFlight` 互斥：定时任务、启动备份、“立即备份”按钮共用同一锁；正在进行时新的触发被跳过或排队（按顺序执行一次），不并发写多个备份。
- 启动时清扫 `db/*.tmp` 残留临时文件。

### 10.2 保留策略（按用户指定顺序）

上限 `maxCount` 来自设置（默认与边界见第 8 节）。每次成功生成备份后（以及启动扫描时）执行，整个流程在串行队列中：

1. 枚举 `db/` 下匹配 `jmcache-*.db` 的最终备份文件（排除 `.tmp`、`-wal`、`-shm`），按文件名时间戳（同时间按 mtime）升序排列。
2. 若数量 `> maxCount`：**先对每个备份逐个在只读连接上执行 `PRAGMA integrity_check`**，返回非 `ok`、打开失败、空文件的视为无效并**先全部删除**（用户要求的“先删除无效备份”）。
3. 删除无效备份后若数量仍 `> maxCount`：从最旧的有效备份开始删除，直到数量等于 `maxCount`，始终保留最新的有效备份（本次刚生成的已在步骤前校验为有效）。不能因为全部损坏而删空后没有最新有效备份：若全部损坏，先保留本次新生成的备份，再按时间清理到 `maxCount`（此时 `maxCount` 至少为 1）。
4. 校验/删除失败的文件记录错误并保留现场，不重试无上限；下一次备份时再次处理。
5. 启动时的数量超限检查也执行相同策略（先校验无效再按新旧删除）。

性能：约 1 万行数据量级下，单次备份 + `integrity_check` 在后台执行，预计为几十到几百毫秒级；校验用临时只读连接，不阻塞主连接写入。`integrity_check` 对每个超额备份都实际执行，不做只读抽样（与用户要求一致）。

> 文档约定例外：`README-FK.md`/`intro-扩展代码.md` 中“固化缓存不自动清理”指业务缓存数据；备份是用户主动配置的副本，按上限自动删除是用户明确要求的例外，必须在两处文档写明。

### 10.3 定时器

- `FkDbBackup.instance.onAppStarted()` 幂等：取消旧定时器 → 执行一次启动备份 → 按“距上次成功备份是否达到间隔”启动 `Timer.periodic`（检查周期可取 1 分钟或间隔的约数，仿照 `FkCacheRootMonitor` 的定时检查模式）。
- 触发条件不满足时直接跳过：DB 未打开/不可写、`inFlight` 为真、根目录不可写（`FkCacheRootMonitor.writableNotifier` 为 false）、应用已切后台（后台暂停定时，回前台时按到期补一次）。
- 备份失败记录 `runtime_log`/`FkCacheAlerts`（节流，避免每周期重复弹窗）；成功更新 `lastBackupAt` 内存值（下次启动通过最新备份文件时间推断）。
- 修改间隔设置后重启定时器并重新计算下次到期时间。

### 10.4 备份列表界面

- 新建 `lib/screens/db_backup_list_screen.dart`：列出 `db/` 最终备份（按时间倒序），每项显示文件名时间、大小，以及可选的校验状态（列表打开时不做全量 integrity_check，避免卡顿；点击恢复时再校验）。空列表显示“暂无备份”；读取失败通过 `FkCacheAlerts`/页面错误态提示。
- 点击任一项弹出 `showDialog<bool>` + `AlertDialog`（写法参考 `cache_management_screen.dart:455` 附近），标题/内容为“是否恢复此备份？”，说明会覆盖当前数据库；取消不做事。确认后进入恢复流程（显示进度并禁用重复点击）。
- 列表页在恢复成功后刷新（安全备份可能新增一项）并提示结果。

---

## 11. 恢复与损坏处理

### 11.1 启动时主库损坏

1. `FkDb.init()` 打开失败或 `PRAGMA quick_check`/`integrity_check` 不通过：不覆盖损坏库、不静默换目录。
2. 扫描 `db/jmcache-*.db`，按时间从新到旧在只读连接上 `PRAGMA integrity_check`，取第一个有效的备份。
3. 找到有效备份：将损坏主库改名为 `db/jmcache-broken-<time>.db`（连同清理旧 `-wal/-shm`），复制有效备份为 `jmcache.db` 并重新打开校验；成功后用 `FkCacheAlerts` 提示“已从备份恢复（时间）”，再执行正常装载和备份服务启动。
4. 没有有效备份：报告明确错误；主库不可用时应用可进入，但缓存相关操作显式失败并提示用户到设置页“初始化”；损坏文件保留不删，由用户决定初始化（会先自动备份损坏库或改名保留）。

### 11.2 手动恢复流程（`fk_db_restore.dart`）

1. 用户确认“是否恢复此备份”后，先对所选备份独立执行 `PRAGMA integrity_check`；无效则提示“备份已损坏，无法恢复”并终止（不自动删除该备份，下一次备份保留策略会按规则处理，或允许用户在列表中手动删除）。
2. 对当前主库自动生成安全备份 `jmcache-pre-restore-<time>.db`（同样先校验后落盘），纳入 `db/` 与数量上限；无法生成安全备份时中止恢复并提示（避免恢复失败后无可回退）。
3. 停止备份服务并等待 `inFlight` 结束；恢复操作占用 DB 串行队列期间，其他 store 的写事务排队等待。
4. 关闭主连接并清理当前 `jmcache.db-wal/-shm`；将所选备份复制为 `jmcache.db`（可先写 `.restore.tmp` 再原子替换）。
5. 重新打开并执行 `PRAGMA integrity_check`；失败时用步骤 2 的安全备份回滚并提示，保留原损坏现场。
6. 成功后执行全量重载：`FkCacheRootMonitor.instance.reconfigure()`（或专用全量 reload 方法），刷新 `FkDataCache` 会话快照、`FkListStore` 槽位、`FkLocalFavorites`/`FkBlockList`/`FkViewLog`/`FkMyTags`/`FkSearchHistory`/`FkDownloadOrder`/`FkImageCacheIndex` 内存镜像与 `revision` 通知；重启备份定时器；`defaultToast` 提示恢复成功。
7. 恢复不删除任何备份文件；被恢复备份仍在列表中供再次使用，由保留策略或用户手动处理。
8. 恢复过程与初始化、切换主目录、导入数据互斥，界面显示进度并禁止重复触发。

---

## 12. 设置页 UI 与本地化

在 `lib/screens/preload_settings_screen.dart` 现有分组（缓存目录、存储/导入导出、应用锁、列表预加载、图片、首页标签）后新增“数据库”分组，沿用现有 `Section`/`ListTile` 样式：

| 设置项 | 交互 | 说明 |
| --- | --- | --- |
| 定时备份间隔 | 选择列表（`chooseListDialog`）/步进输入，选项来自 `fk_db_settings.dart` | 显示当前值；修改后写属性并重启定时器 |
| 备份数量上限 | 同上 | 边界 1–30；修改后下一次备份/清理按新上限执行 |
| 立即备份 | `ListTile`/按钮，执行中显示进度并禁用 | 成功后 `defaultToast`（含备份文件名/大小），失败提示真实错误 |
| 数据库备份列表 | 打开 `DbBackupListScreen` | 新页面；点击条目确认“是否恢复此备份？” |
| 初始化 | 按钮 + 确认对话框（明确覆盖当前库、旧文件不删除、先自动安全备份） | 执行 `FkDbInit`，完成后提示“导入 N 条，跳过 M 条”并触发重载 |

- 常规设置页 `lib/screens/settings_screen.dart` 可选加入“数据库备份”入口（建议仅一个主入口+设置页二级入口，避免重复维护）。
- 所有文案加到 `lib/l10n/app_localizations.dart`，使用 `context.l10n.tr('中文', en: 'English')`：
  - 分组/条目名：数据库、数据库备份、定时备份间隔、备份数量上限、立即备份、初始化数据库、恢复备份；
  - 确认框：是否恢复此备份？、恢复将覆盖当前数据库，是否继续？、初始化会从当前缓存文件重建数据库并覆盖现有数据，是否继续？；
  - 结果/错误：备份成功、备份失败、备份已损坏无法恢复、已恢复备份、恢复失败已回滚、初始化完成、暂无备份、主目录不可写等。
- UI 规范沿用 Material（`package:material_ui/material_ui.dart`）；错误提示走 `FkCacheAlerts.instance.report` / `defaultToast(context, ...)`；页面加载与空态参考 `cache_management_screen.dart`。

---

## 13. 逐文件修改清单

### 新增

- `lib/fk_ext/db/fk_db.dart`
- `lib/fk_ext/db/fk_db_executor.dart`
- `lib/fk_ext/db/fk_db_schema.dart`
- `lib/fk_ext/db/fk_comic_repository.dart`
- `lib/fk_ext/db/fk_local_dao.dart`
- `lib/fk_ext/db/fk_list_dao.dart`
- `lib/fk_ext/db/fk_api_cache_dao.dart`
- `lib/fk_ext/db/fk_db_init.dart`
- `lib/fk_ext/db/fk_db_backup.dart`
- `lib/fk_ext/db/fk_db_restore.dart`
- `lib/fk_ext/db/fk_db_settings.dart`
- `lib/screens/db_backup_list_screen.dart`
- 对应测试（第 15 节）

### 修改

- `pubspec.yaml`、`pubspec.lock`；Windows/Android 构建与 CMake/脚本（第 14 节）
- `lib/configs/configs.dart`：在 `migrateLegacyCacheLayout()` 后插入 `await FkDb.instance.init()`、`initFkDbBackupSettings()`，所有 store 初始化完成后触发 `FkDbBackup.instance.onAppStarted()`（第 7.1 节）
- `lib/configs/fk_cache_root_setting.dart`、`lib/fk_ext/fk_cache_root_monitor.dart`：换根时停备份、关闭旧 DB、按新根重开/恢复/备份，再重载 stores（第 7.2 节）
- `lib/fk_ext/data/fk_data_cache.dart`：`_read/_write/removeWithPrefix/statWithPrefix` 改走 `api_cache` + `applyAlbum/applyChapter` 事务；保留 `_memory` 会话快照、`stats`、`FkDataStat` 全部字段；`_legacyFiles` 兼容读取保留
- `lib/fk_ext/list_cache/fk_list_disk.dart`：读写改 `fk_list_dao`/`writeListPage` 事务；`fileSize` 用字节列；保留旧 `.bin` 读取兼容（只读，供初始化）
- `lib/fk_ext/list_cache/fk_list_store.dart`：`_restoreIndex` 从 `list_slot` 装载；不再 `saveProperty('fkListCacheIndex')`；`_flushDirty` 写 DB
- `lib/fk_ext/local/fk_local_favorites.dart`：文件读写改 repository 事务；保留 `toggle/updateComic/remove/move/createFolder/deleteFolder/renameFolder/page/folders/allComics` 接口和 `revision`；内存改为 `Set<int>` 收藏 id + 轻量元数据或继续保留对象但不再从文件解析
- `lib/fk_ext/local/fk_view_log.dart`：改 `view_log` 表事务；`all` 从 SQL 过滤 `is_blocked` 排序（或内存镜像）；保留 500 上限
- `lib/fk_ext/local/fk_block_list.dart`：改 `block_list` + `comic.is_blocked` 事务
- `lib/fk_ext/local/fk_my_tags.dart`、`lib/fk_ext/search/fk_search_history.dart`：改对应表
- `lib/fk_ext/local/fk_download_cache.dart`、`lib/fk_ext/local/fk_download_order.dart`：改 `downloads_snapshot`/`download_order`
- `lib/fk_ext/images/fk_image_cache_index.dart`：改 `comic`/`comic_chapter` 列；`buildList` 用 SQL 列；`removeComics` 事务清缓存计数与缓存记录但保留业务行；`_persist` 文件写入删除
- `lib/fk_ext/images/fk_comic_image_counts.dart`：`totalOf` 读内存镜像（由 `comic.image_total` 装载）；`remember` 走事务；`hydrateFromDetailCache` 直接读列或不再需要时保留兼容空实现
- `lib/fk_ext/images/fk_idle_backfill.dart`：保持调用接口，依赖的 `preloadedOf/totalOf/remember/rememberChapterPreloaded` 语义改为读列/事务写
- `lib/fk_ext/fk_cache_transfer.dart`：导入导出的 DB 快照/关闭/校验流程（第 7.3 节）
- `lib/fk_ext/fk_migrate.dart`：保留旧目录搬移；增加调用/触发 DB 初始化的时机说明或注释（实际初始化在 `FkDb.init` 中统一处理）
- `lib/fk_ext/fk_ext.dart`：导出新模块
- `lib/screens/preload_settings_screen.dart`：数据库设置分组 + 5 个入口
- `lib/screens/settings_screen.dart`：可选“数据库备份”入口
- `lib/l10n/app_localizations.dart`：新增文案
- `lib/screens/favorites_screen.dart`、`lib/screens/view_log_screen.dart`：可移除逐条 hydrate `imageCount` 的补丁，改用 `ComicSimple.imageCount` 查询列（保留兜底不影响正确性）
- `lib/screens/components/comic_list.dart`、`lib/screens/components/comic_info_card.dart`：继续以 `ComicSimple.imageCount`/`FkComicImageCounts.totalOf` 展示，无需结构性改动；若 `ComicSimple.imageCount` 已由 DAO 填充，`--P` 延迟会自然消失
- `lib/screens/cache_management_screen.dart`、`lib/screens/data_cache_screen.dart`、`lib/screens/comic_info_screen.dart`、`lib/basic/methods.dart`：调用方 API 不变；`comic_info_screen.dart` 可在详情加载后统一调用一次 repository 的 `onAlbumLoaded`（或依赖现有 `updateComic/registerComic/recordAlbum` 各自事务，均在 `album` 返回后执行；建议合并为一个事务入口减少重复写）
- `lib/fk_ext/list_cache/fk_list_debug.dart`：若存在直接读写 `fkListCacheIndex` 属性/调试 JSON 的代码，改为 DAO/列查询

### 停用/删除的写入路径

- `api_*/*.bin`、`api_legacy/*.bin|*.json`、`data/*.json` 的写入；`lists/*.bin` 写入；`favorites.bin/.json`、`block.bin`、`my_tags.bin`、`search_history.bin/.json`、`view_log.bin/.json`、`downloads.bin/.json`、`download_order.bin/.json`、`data/fkImageCacheIndex.bin/.json` 的写入。
- `FkListStore` 对 `methods.saveProperty('fkListCacheIndex')` 的写入。
- 旧文件不物理删除（固化缓存约定），仅不再作为运行期存储。

### 不修改的边界

- 图片 `.jmc` 字节文件及 `FkImageCache` 目录布局、下载目录内的后端文件、`lib/basic/runtime_log.dart`、`loadProperty/saveProperty` 偏好机制、Rust 后端、`MethodChannel('methods')` 的后端方法、`android/app/src/main/kotlin/com/jmcomic3/yee/MainActivity.kt` 与 `windows/runner/methods_plugin.cpp`（除 SQLite 插件注入所需构建改动外）。

---

## 14. 依赖与构建前置

| 文件 | 修改 |
| --- | --- |
| `pubspec.yaml` | 新增 `sqlite3`、`sqlite3_flutter_libs`（或 `sqlite3_native_assets`），确认兼容 Flutter 3.50.1（`.fvmrc`） |
| `pubspec.lock` | 同步锁定；`flutter pub get --enforce-lockfile` 位于 `scripts/build_windows.ps1:12`、`scripts/run_windows_local.ps1:69`、`scripts/build_android_release_split.ps1:151`，lock 不同步会直接失败 |
| `windows/CMakeLists.txt`、`windows/runner/CMakeLists.txt` | 确认插件原生库链接；本地运行脚本 `scripts/run_windows_local.ps1` 使用官方发行包 `dist/windows-local/jmcomic3.exe` + 自编 `app.so`，需要确认 `sqlite3.dll` 是否随插件 DLL 进入 `dist/windows-local`，必要时在脚本中复制（当前目录只有 `flutter_windows.dll`、插件 DLL 和 `jmcomic3.exe`） |
| `android/app/build.gradle`（Groovy） | 确认插件 ABI 过滤生效；`arm64-v8a`、`armeabi-v7a`、`x86_64` 均包含 `libsqlite3.so`（目前 `jniLibs` 只有 `librust.so`） |
| `scripts/build_android_release_split.ps1` | 拆分 APK 时确认不丢失 `libsqlite3.so` |
| `scripts/verify_release_archive.ps1:22` | 现有 `*.db/*.sqlite*` 排除规则保持不变，发布归档不携带运行时 DB/备份；文档注明这是有意设计。用户主动导出数据走 `FkCacheTransfer`，不受该规则影响 |
| `scripts/test_packaging_helpers.ps1:155` | 现有 `data/history.sqlite` 排除用例保持通过 |

离线环境风险：`_cache/pub-cache/hosted/pub.dev` 当前只有 `archive`、`ffi`、`ffi_leak_tracker` 等，没有 SQLite 包；如无法拉取依赖，只能另评估 Android 系统 SQLite + Windows 随仓 `sqlite3.dll` 的双实现备选，成本更高。依赖落实前不应开始编码。

---

## 15. 测试与验证

新增测试（`test/` 及必要的 `integration_test/`）：

1. Schema/迁移：空库创建、`user_version` 升级、重复 `init()` 幂等。
2. 列表列化读取：浏览/搜索页、收藏（含文件夹与 `mp` 排序）、浏览记录、下载列表、图片/详情缓存列表的 SQL 查询返回 `image_total/cached_images/is_favorite/detail_updated_at` 正确；`list_entry` 不经过 JSON 解析即可还原 `ComicSimple`。
3. 详情事务一致性：`applyAlbum` 后断言 `api_cache`、`comic`、`comic_chapter`、`list_entry`、`favorite_item`、`view_log` 的封面/标题/分类/图片数全部同步；`applyChapter` 更新章节计数与 `comic.image_total`；收藏 toggle/move/deleteFolder 与 `comic.is_favorite` 同步；中途制造异常（如触发器/约束失败）验证整事务回滚。
4. 合并优先级：列表/收藏短快照不覆盖高优先级详情字段；`album.is_favorite` 不覆盖本地收藏状态。
5. 图片计数：`recountChapter` 后 `comic.cached_images` 等于章节求和；`removeComics` 后业务行仍在但缓存计数/详情时间清零，收藏/浏览记录仍能显示该作品。
6. `FkDataCache` 会话快照语义：后台刷新写库不改变内存快照，`forceRefresh/replaceMemory` 例外，`stats` 字段与 `removeWithPrefix/statWithPrefix` 正常。
7. `FkListStore`/`FkListDisk`：槽位与条目持久化、segments 重建、LRU/TTL、`fileSize`、`delete` 与旧版行为一致；不再写 `fkListCacheIndex` 属性。
8. 本地 store：收藏（含 `nextFid`）、浏览记录（500 条截断、去重、进度保留）、屏蔽、标签顺序、搜索历史、下载快照/顺序读写与旧 `.bin/.json` 初始化导入；解析失败跳过计数。
9. 初始化：覆盖确认、自动 `pre-init` 备份、混合旧文件导入、无旧文件建空库、成功后 store 重载。
10. 备份：生成后 `integrity_check=ok`；保留策略断言——生成 3 个有效 + 1 个损坏备份、`maxCount=2` 时，损坏备份先被删除，再删除最旧有效备份，最终恰好保留最新 2 个有效备份；全损坏极端场景；`inFlight` 下连续点击“立即备份”不并发。
11. 恢复：损坏备份被拒绝、确认框文案、恢复成功（`-wal/-shm` 清理、store 全部重载、数据与备份一致）、安全备份生成、打开失败回滚。
12. 损坏启动：主库损坏 + 有有效备份自动恢复；全部备份无效时明确报错且不删损坏库、不静默换目录。
13. 导入导出：导出 DB 快照一致（不含 `-wal/-shm`）、导入后 DB 可打开且 store 重载；发布归档不包含 `.db`。
14. 设置与 UI：间隔/上限边界校验与持久化；立即备份进度与结果 toast；备份列表空态、点击确认“是否恢复此备份？”；初始化确认框；主目录不可写时显式报错。
15. 性能手工验证：1 万行量级下启动、列表翻页、详情写入事务、备份与 `integrity_check` 无明显卡顿；Windows 本地运行脚本与 Android 多 ABI 构建可用。

---

## 16. 风险与待确认

1. **最高优先级：SQLite 依赖与原生库离线不可用**。无缓存包、无 `sqlite3.dll/libsqlite3.so`；需确认能联网拉包或提供包与原生库后再实施（第 14 节）。
2. **备份自动删除与“固化缓存不自动清理”约定**：用户要求备份超限时删除，包括先删无效备份；需在 README/扩展文档明确这是用户配置的备份策略例外。
3. **初始化时 `api_cache` 是否清空、旧接口缓存是否全量回填**：`api_*.bin` 文件名为 `md5(key)`，无法反查全部 key；建议接口缓存按访问懒导入、业务数据全量导入；初始化默认不清空 `api_cache`（固化缓存），需用户确认。
4. **初始化是否删除旧文件**：建议不删除（固化数据约定），仅不再写入；如需清理要单独提供手动入口。
5. **恢复前安全备份是否计入上限**：建议统一计入 `db/jmcache-*.db` 上限，避免目录无限增长；`maxCount=1` 时恢复后可能只剩安全备份/最新备份，需要确认或强制 `maxCount` 下限更合理（例如 2）。
6. **导出是否包含 `db/` 历史备份**：建议包含，会增大导出体积；如只导出当前库需明确。
7. **备份/校验线程模型**：首版采用主连接串行队列 + 临时只读连接校验；若 1 万行以上数据库造成 UI 卡顿，再评估把 `integrity_check` 迁到 worker isolate（需确保不跨 isolate 共享连接）。
8. **`comic` 主表的字段覆盖优先级**：`source_rank`（详情 3 > 收藏/浏览 2 > 列表 1）与“非空才覆盖”规则需要在实现和测试中严格固化；`ComicSimple.imageCount` 在旧列表快照中可能落后于最新 `comic.image_total`，以主表为准。
9. **恢复后图片 `.jmc` 文件不回滚**：数据库恢复只恢复索引/记录，已删除或新增的图片文件不会随 DB 回滚，需在恢复确认框中明示。
10. **数据库未加密**：当前使用明文 SQLite（应用私有目录）；如需加密需另行评估 SQLCipher 及额外原生依赖。

---

## 17. 文档更新

- `README-FK.md`：术语表新增“数据库（`jmcache.db`）”“备份服务”“初始化”；说明旧 `.bin/.json` 降级为初始化/懒导入来源，运行期不再写入；补充“备份保留策略”作为固化缓存不自动清理的例外。
- `intro-扩展代码.md`：第 2 节目录结构增加 `lib/fk_ext/db/` 与 `<root>/db/`，说明旧文件仅兼容读取；第 4.10 本地数据与 4.11 访问路径更新为表/列读取；设置项章节增加“数据库”分组；已知边界更新备份删除例外。
- 本文 `intro-数据库.md` 作为数据库设计的单一详细说明，后续表结构变更同步更新。
- 构建说明同步第 14 节 SQLite 原生库要求与 Windows 本地运行 DLL 复制步骤。
