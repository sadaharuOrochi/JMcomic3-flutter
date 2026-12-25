# 扩展代码说明 —— 离线优先 / 固化缓存 / FK 分支

在 VIVO 的 originOS7 / Android 17 上运行
任务完成后, 要同步更新此文件, 并提交 git


本文记录当前分支（包名 `act.fk.jmc`，应用名 `Termux FK`）的缓存架构、交互约定和修改指引，供后续 AI/开发者继续修改。项目整体结构见根目录 `intro.md`；术语表与变更清单见 `README-FK.md`。

- 适用范围：浏览页、搜索页、详情页、阅读页、下载列表、个人中心、设置、应用锁。
- 约束：
  - 所有网络请求仍只走 `MethodChannel('methods')`（经 `lib/basic/methods.dart`）。
  - UI 一律 `package:material_ui/material_ui.dart`（`legacy_material_boundary.dart` 除外）。
  - 缓存是**固化用户数据**：不自动清理，只能手动删除。
  - 当前为游客模式：不登录、不走登录接口；收藏/浏览记录等本地实现。书架页保留游客模式/登录区，仅顶栏不再显示发电/Pro 图标。

---

## 1. 核心概念

| 术语 | 含义 | 入口 |
| --- | --- | --- |
| 主目录 / 缓存主目录 | 全部缓存的根，可在设置项「缓存主目录」中选择目录或恢复默认（`fkCacheRoot`）。默认：Android 为应用私有数据目录 `getFilesDir()`（`/data/user/0/act.fk.jmc/files`，运行时由原生 `androidAppCacheRoot` 解析），Windows 为 `d:/script/data/JMC`。**严格使用配置目录，不静默回退**到默认/临时目录；路径为空或不可写时显式失败并上报真实错误。 | `configs/fk_cache_root.dart`、`configs/fk_cache_root_setting.dart` |
| 下载目录 | 后端下载/导出/备份目录，由“下载目录”设置控制，不决定缓存位置。 | `configs/download_and_export_to.dart` |
| 列表缓存 | 浏览/搜索/MY_TAG 的分页数据：`list_entry` 是按 `comic_id` 的成员集合，本地按 `update_at DESC, id DESC` 排序；`list_slot` 记录总数、服务端页游标与是否到末尾。 | `fk_ext/list_cache/fk_list_cache.dart` |
| 列表接口预加载 | 只服务当前列表：从服务端页游标顺序调用 `comics` / `comic_search` 并按 id upsert；已收集行不重抓。进入新列表/详情会停止旧任务。**未到服务端末尾时持续执行**：失败页原地重试，直到列表末尾或任务被暂停/停止。 | `fk_ext/list_cache/fk_list_cache.dart` `_run` |
| 更新检查 | 每次启动每个列表首次打开时拉第 1 页，发现新 id 或总数变化就按 id upsert 到成员表并提示「列表有新数据」，导航栏出现刷新图标；**不重排/不清空当前界面**。任务管理「检查更新」可手动强制刷新第 1 页。 | 同上 `_checkListUpdates` |
| 列表图片预加载 | 只处理当前列表：扫描全部已缓存条目的缺失 3x4 封面，加上新页/更新页封面，带并发/重试/失败重试/重新扫描。 | 同上 `scanListCovers/_enqueueCovers/_pumpCovers` |
| 任务管理 | 列表页/详情页/收藏列表/书架顶栏入口：查看预加载任务（数据/图片进度、继续/暂停预加载、刷新列表）与空闲任务（收藏列表、需要/本次/失败、刷新、已激活/未激活保活、进度条）。详情任务把「详情数据 + 详情图片」合并成一张卡，按行列出作品/章节、图片进度（含已缓存图片总大小）、本次新增（含本次平均网速）、详情接口与章节接口各自的来源+耗时、磁盘实际数量校准结果、接口耗时与任务状态。列表「数据预加载 / 图片预加载」标题行有圆形状态灯 + 连续成功/失败计数（最新一次请求成功为绿、失败为红）；图片预加载的统计条目按两列排布。详情「数据来源」标注接口/缓存/后台刷新/失败回退与接口耗时。列表数据预加载不再提供“重试数据预加载”，未完成会持续执行；可手动暂停，暂停后不再请求或写入文件。 | `fk_ext/tasks/fk_task_manager*.dart` |
| 空闲任务 | 只预加载收藏的详情图片；没有预加载任务在执行或应用切后台时自动运行；列表只显示需要加载和本次启动后加载完成的收藏。计算/统计用设置里的「空闲任务计算并发数」并行扫描（默认 3）：DB 已标记完成（`image_total>0 && cached_images>=image_total`）的收藏在进入列表时同步确认并隐藏，其余未确认完成的收藏立即以「待统计」上屏，每本扫完再更新该行，因此计算中也能看到进度。DB 已标记完成或整章已标记完成的收藏跳过网络与逐张检查。每本的“需要数量”首次进入列表时固定；本次加载量 = 当前缓存量 − 首次进入时缓存量（含详情页等其他来源）；进度条按固定需要数量计算。「刷新」只更新当前缓存/剩余量，不改需要数量。任务管理里可切「已激活/未激活」保活：激活后立即用前台通知保活（前台也显示），没有空闲任务或全部完成时自动关闭。任务管理按「执行记录」显示本次启动后的空闲下载统计：当前所有空闲任务完成即结束一轮，再有新任务产生则开始下一轮；每轮记录空闲任务写入缓存 A 的图片数、总大小、实时/平均网速与耗时。轮次同时写入数据库 `idle_round` 表作为日志（创建时插入，运行中每分钟更新，结束/应用停止时更新），设置页「空闲任务日志」可查看历史轮次的开始/结束时间与统计；日志不影响空闲任务逻辑。 | `fk_ext/images/fk_idle_backfill.dart`、`configs/idle_keep_alive.dart`、`screens/idle_round_log_screen.dart` |
| 屏蔽 | 列表长按封面永久屏蔽，写入 `block_list` 表并同步 `comic.is_blocked`；列表/浏览记录/详情缓存均过滤。 | `fk_ext/local/fk_block_list.dart` |
| 数据库（`jmcache.db`） | `<缓存主目录>/jmcache.db`：作品、章节、列表快照、收藏、浏览记录、接口缓存、图片计数、下载快照、标签、搜索历史、屏蔽、空闲任务轮次日志与元数据。运行期唯一数据源；旧 `.bin/.json` 只读兼容。 | `fk_ext/db/` |
| 接口缓存 / 数据缓存 | 只读数据接口 JSON 存入 `api_cache` 表（`api_list`/`api_detail`/`api_other` 分桶列），先返回缓存，过期后后台刷新。 | `fk_ext/data/fk_data_cache.dart` |
| 固化缓存 | **所有数据缓存与图片缓存都是重要的固化用户数据**：不自动淘汰、不因刷新统计/重试而删除；会话内保持快照，后台刷新只写数据库，下次启动生效（强制刷新例外）。只能由用户在缓存管理或图片缓存页手动删除。备份自动删除是用户配置的例外。 | 同上 `_refresh` |
| 图片缓存 A | 统一图片缓存，存解码前字节，后缀 `.jmc`，带 `.nomedia`；`data/list` 列表封面、`data/detail` 页图、`data/avatar` 头像。 | `fk_ext/images/fk_image_cache.dart` |
| 缓存列表 / 详情缓存 | 按漫画统计图片/详情缓存并批量删除；索引与计数落在 `comic`/`comic_chapter` 表。 | `fk_ext/images/fk_image_cache_index.dart` |
| 浏览记录 | 本地历史，打开详情即记录，阅读器更新页码；存 `view_log` 表。浏览记录页与收藏列表同一网格布局，封面显示收藏角标；长按条目只弹出「删除记录」，顶栏提供批量删除；条目数据携带 `image_count` 图片数量字段。 | `fk_ext/local/fk_view_log.dart` |
| 本地收藏 | 游客收藏夹，`favorite_folder`/`favorite_item` 表。 | `fk_ext/local/fk_local_favorites.dart` |
| MY_TAG | 自定义标签，默认插在系统分类前，位置可配；点击走搜索接口；`my_tags` 表。 | `fk_ext/local/fk_my_tags.dart`、`configs/my_tag_insert_index.dart` |
| 搜索历史 | 本地历史，离线可用；“板块”仍来自 `categories` 的 `blocks`。 | `fk_ext/search/fk_search_history.dart` |
| 下载快照 / 顺序 | 下载列表先读快照，再后台刷新；顺序按首次入库时间倒序。 | `fk_ext/local/fk_download_cache.dart`、`fk_download_order.dart` |
| 镜像 | 把后端下载目录里的图片复制进 A 的 `data/detail`（后端原文件保留）。 | `FkImageCache.mirrorDownloadedAlbums/mirrorChapterPages` |
| 应用锁 | 网络异常样式遮罩；固定开启、固定“切后台立即锁定”，设置入口已移除。离开前台（`inactive`）就盖上遮罩并强制出一帧，因此回前台和最近任务截图都不再先露出原界面。双击 Wi-Fi 解锁。 | `screens/components/app_lock_gate.dart`、`configs/app_lock.dart` |

---

## 2. 目录结构

```
<主目录>/
  jmcache.db                  SQLite 主库（运行期所有业务数据/接口缓存）
  jmcache.db-wal / -shm       WAL 伴随文件
  db/                         数据库备份：jmcache-yyyyMMdd-HHmmss.db
                              jmcache-pre-restore-*.db、jmcache-pre-init-*.db
  lists/                      旧列表分页：<md5>.bin（只读兼容）
  api_list/                   旧列表类接口：<md5>.bin（只读兼容）
  api_detail/                 旧详情类接口：<md5>.bin（只读兼容）
  api_other/                  旧其他接口：<md5>.bin（只读兼容）
  api_legacy/                 旧接口缓存迁移兼容（只读）
  data/                       图片缓存 A
    list/<漫画id>/3x4.jmc
    list/<漫画id>/square.jmc
    detail/<章节id>/<sha1(图片名)>.jmc
    avatar/<sha1(头像名)>.jmc
    other/<sha1(key)>.jmc
    fkImageCacheIndex.bin     旧索引（首次建库导入，只读）
  favorites.bin               旧收藏（首次建库导入，只读）
  block.bin                   旧屏蔽（首次建库导入，只读）
  my_tags.bin                 旧标签（首次建库导入，只读）
  search_history.bin          旧搜索历史（首次建库导入，只读）
  view_log.bin                旧浏览记录（首次建库导入，只读）
  downloads.bin               旧下载快照（首次建库导入，只读）
  download_order.bin          旧下载顺序（首次建库导入，只读）
```

- 运行期业务数据只写 `jmcache.db`；旧 `.bin/.json` 不再写入，只作为首次建库/访问懒导入来源，不删除。
- 图片 `.jmc` 仍按文件系统管理；数据库只保存索引、计数、快照与接口 JSON。
- 旧布局（`/JMC/<包名>/`、`/JMC/tmp`、`/JMC/images`、`.json/.jsonl`）启动时迁移；迁移只移动不删除。
- 主目录不可写：**不降级**，空路径/不可写显式失败。所有 store 只经由 `configs/fk_cache_root.dart` 唯一的全局「解析 + 写入探测」结果（`.fk_write_probe`，串行门禁，`resolveFkCacheRoot` / `resolveFkCacheSubdirectory` / `probeFkCacheRootCandidate`），不再各自探测；`FkListDisk`、`FkImageCache`、`FkDataCache` 按子目录共享该结果。收藏/浏览记录/标签/搜索历史/下载快照/列表/接口/图片缓存全部只写该主目录。
- 启动自动建目录：`initConfigs` 里 `initFkCacheRoot()`（加载 `fkCacheRoot` 并解析默认目录）→ `initFkCacheDebugSettings()`（调试弹窗开关）→ `ensureFkCacheRootDirectory()`（mkdir + 真实写入探针）。失败时保留**完整异常（含 errno）与代码定位/堆栈**；`FkCacheRootMonitor` 首次检查即上报该真实失败（只报一次，不吞、不静默降级）。
- 失败上报：统一走 `FkCacheAlerts.instance.report` / `reportFkCacheRootFailure` / `reportFkCacheStoreFailure`（附带 path、error、location、stack）。`AppScreen` 监听告警流：默认顶层 toast；开启调试开关后错误改为**可复制诊断弹窗**（`screens/components/fk_cache_alert_dialog.dart`，点击复制路径、代码定位、错误明细、堆栈）。在 `configs/fk_cache_debug.dart` 中有设置开关「缓存目录异常调试弹窗」（属性 `fkCacheDebugDialog`，默认关）。各 store 的 `_persist` / 读写失败也都带真实异常与代码定位上报。
- 目录解析失败不永久缓存：失败结果仅缓存 1s；`resetAll` / `invalidateFkCacheRoot` 会清空全局结果。权限/目录恢复后无需重启即可继续；读操作不弹系统授权页。
- 导入/导出：`preload_settings_screen.dart` 的“导入数据 / 导出数据”通过 `importFkCacheFrom` / `exportFkCacheTo` 整树复制并**覆盖同名文件**（`fk_ext/fk_cache_transfer.dart`），导入后 `FkCacheRootMonitor.instance.reconfigure()`。
- 权限监控：`fk_ext/fk_cache_root_monitor.dart` 每 10s 检查一次主目录可写性，并在应用回前台时检查；不可写时 2 分钟节流上报（真实 path/error/location/stack）。调试开关开时错误以可复制弹窗展示（`AppScreen._onCacheAlert`），关时顶层 toast；弹窗打开期间仅保留最新待显示错误。状态通过 `revision` 与 `writableNotifier` 通知 UI；恢复或切换根后 `reconfigure()` 重置 `FkListDisk`/`FkImageCache`/`FkDataCache`/`FkListCache`、重载本地数据并通知列表分页器自动重试，不再停留在 “Error, tap to retry”。
- 设置项「缓存主目录」：位于书架「设置」页（`screens/preload_settings_screen.dart`，打开即见「缓存目录」分组）顶部（`configs/fk_cache_root_setting.dart`）。显示当前生效目录（自定义/默认说明、不可写时红色 `folder_off` 图标）；点击弹出列表选择「选择新的缓存目录…」或（已有自定义时）「恢复默认缓存目录（应用目录）」。选择新目录后先用 `probeFkCacheRootCandidate` 真实写入探测；不可写则**不保存、不提示成功**，通过告警上报真实错误；可写才 `setFkCacheRoot`（保存失败回滚并 rethrow），再 `FkCacheRootMonitor.reconfigure()`，成功 toast「缓存主目录已更新」。恢复默认走 `clearFkCacheRoot`。旧目录内容不迁移、不删除。
- 导航栏状态按钮：缓存主目录不可写时，浏览/搜索/详情顶栏显示 `FkCachePermissionButton`（红色 `folder_off_outlined`）。点击不再申请任何存储权限：调试开关开启时先显示可复制诊断弹窗，再进入设置同款的选目录流程（`chooseCacheRoot`）；关闭时直接进入选目录流程。已移除 `fk_storage.dart`、`requestAndroidStoragePermissions`、`openAppSettings`、“所有文件访问”提示及虚假的“缓存目录已更新”流程。
- Android 选目录走原生 SAF（`androidPickDirectory`）：返回 tree URI 前 `takePersistableUriPermission`，再 `androidDirectoryPath` 解析为文件路径；`file_picker` 插件仅作为异常回退。应用以 `dart:io` 访问所选路径，`AndroidManifest.xml` 中 `MANAGE_EXTERNAL_STORAGE` 保留但前端不再主动申请。

---

## 3. 文件职责（`lib/fk_ext/`）

| 文件 | 职责 |
| --- | --- |
| `fk_flags.dart` | `fkGuestOnly = true`，游客模式开关。 |
| `fk_cache_alerts.dart` | 缓存目录/存储失败告警流（`FkCacheAlerts.instance.stream`，`report` / `reportFkCacheRootFailure` / `reportFkCacheStoreFailure`，带 path/error/location/stack）；`FkCacheAlert.diagnosticText()` 生成可复制诊断文本。 |
| `fk_cache_root_monitor.dart` | 定时（10s）/回前台检查全局缓存主目录；不可写时 2 分钟节流上报；`revision` + `writableNotifier` 通知 UI；`reconfigure` 切换根后重置 store、重载数据并重试列表。 |
| `fk_cache_root_access.dart` | 探测封装：`probeFkCacheRoot`（空路径走全局 `resolveFkCacheRoot`，否则走 `probeFkCacheRootCandidate`）、`currentFkCacheRootWritable`；与各 store 共享同一全局写入探针。 |
| `fk_cache_transfer.dart` | 设置页/预加载设置“导入数据 / 导出数据”：整树复制并覆盖同名文件，开始/每秒进度/结束 toast；失败报真实 path/error/location/stack。导入/导出前后关闭/重开数据库并跳过 `-wal/-shm/*.tmp`。 |
| `db/fk_db.dart` | SQLite 单例：打开 `<root>/jmcache.db`、PRAGMA、`user_version`、事务、根目录切换、首次建库导入。 |
| `db/fk_db_schema.dart` | 全部建表/索引 DDL（comic、章节、列表、收藏、浏览记录、接口缓存、下载、屏蔽、标签、搜索历史、空闲任务轮次日志、元数据）。 |
| `db/fk_comic_repository.dart` | 作品一致性事务中心：album/chapter 落库、列表/收藏/浏览记录快照联动、图片计数、缓存列表查询。 |
| `db/fk_local_dao.dart` | 收藏、浏览记录、屏蔽、标签、搜索历史、下载快照/顺序、空闲任务轮次日志（`idle_round` 增删改查）、app_meta 的 SQL 读写。 |
| `db/fk_list_dao.dart` | `list_slot`/`list_entry` 读写、列表卡片 JOIN comic、`fileSize`。 |
| `db/fk_db_init.dart` | 首次建库与设置页“初始化”：从旧缓存文件导入，执行前自动 `pre-init` 备份。 |
| `db/fk_db_backup.dart` | 启动/定时/立即备份、`VACUUM INTO`、`integrity_check`、保留策略、恢复与安全备份。 |
| `db/fk_db_restore.dart` | 备份列表/校验/恢复门面。 |
| `db/fk_db_settings.dart` | 定时备份间隔、备份数量上限属性。 |
| `fk_migrate.dart` | 旧布局 / 旧下载根 / home 回退目录迁移；使用全局 `resolveFkCacheRoot()` 结果，不可写则跳过并记日志。 |
| `list_cache/fk_list_identity.dart` | 列表身份（browse/search + slug/query + sort）、key、文件名、label。 |
| `list_cache/fk_list_entry.dart` | 成员行（`comic_id` 唯一）+ `ComicSimple` json；按 `update_at/addtime/id` 本地排序。 |
| `list_cache/fk_list_segment.dart` | 旧版位置段实现，仅保留兼容/导出，当前列表缓存不再使用。 |
| `list_cache/fk_list_policy.dart` | 常量、`FkPreloadState`（含请求开始时间/当前请求页）、`FkRequestLogEntry`。 |
| `list_cache/fk_list_disk.dart` | `list_slot`/`list_entry`（经 `FkListDao`）读写、旧 `lists/*.bin` 兼容、`fileSize`；`_resolve` 走全局 `probeFkCacheRootCandidate`（override）/ `resolveFkCacheRoot`，失败走 `reportFkCacheRootFailure`，`resetAll` 先 `invalidateFkCacheRoot` 再逐个 `resetResolution`。 |
| `list_cache/fk_list_store.dart` | 槽位、段合并、`readRange`、`cachedPages`、`pages`、索引持久化。 |
| `list_cache/fk_list_cache.dart` | 唯一入口：`page/ensurePreload/retryPreload/continuePreload/invalidate/clearAll`；当前列表的更新检查、数据预加载、缺失/新增封面预加载与统计；切换列表 `startForeground/stopForeground`；`hasPendingUpdate/clearPendingUpdate`（发现更新到刷新前的导航栏刷新图标）、`dataRequestStreak/coverRequestStreak`（任务管理状态灯的连续成功/失败计数）。 |
| `list_cache/fk_list_debug.dart` | 🐞 调试弹窗（控制/状态/数据）。 |
| `list_cache/fk_list_debug_button.dart` | 显示当前页码 + 预加载旋转边框；列表页入口已移到顶部导航栏。 |
| `list_cache/fk_list_refresh_button.dart` | 导航栏刷新图标：列表有未查看的新数据时出现，点击刷新第一页后隐藏。 |
| `tasks/fk_task_manager.dart` | 预加载任务协调：列表/详情互斥、详情章节图片预加载、详情数据/图片进度与失败重试；`FkDetailDataLoad` 记录 album/chapter 数据来源（接口/缓存）、接口耗时与后台刷新/失败回退状态；详情统计累计已缓存图片字节数（`cachedBytes`）与本次下载字节/下载窗口耗时（`loadedBytes`、`averageSpeed`）；`noteDetailRecountStart/noteDetailRecountDone` 记录磁盘实际图片数量校准结果。 |
| `tasks/fk_task_manager_dialog.dart` | 任务管理弹窗：预加载任务进度/继续/暂停 + 空闲任务收藏列表/开始暂停/优先执行/刷新/已激活-未激活保活；列表「数据预加载 / 图片预加载」与详情任务都按行列出各项指标（图片预加载统计两列排布），标题行显示状态灯与连续成功/失败计数；详情合并为一张「详情任务」卡（作品/章节、图片进度含已缓存总大小、本次新增含平均网速、详情接口、章节接口、磁盘数量校准、接口耗时、任务状态）。 |
| `tasks/fk_task_manager_button.dart` | 列表页/详情页/收藏列表/书架顶栏任务管理图标（运行中显示圆点）。 |
| `data/fk_data_cache.dart` | 接口缓存（`api_cache` 表，分 `api_list`/`api_detail`/`api_other` 桶）、会话快照、前缀删除、统计；旧 `api_*` 文件只读懒导入。`load(..., onLoadInfo:)` 通过 `FkDataLoadInfo` 回报本次是缓存命中还是接口调用、接口耗时、是否失败回退及是否有后台刷新。 |
| `images/fk_image_cache.dart` | A 缓存、分目录、`.nomedia`、下载镜像、失败重试；根走 `resolveFkCacheSubdirectory('data')` / `probeFkCacheRootCandidate(override)`，不再自行写 `.fk_image_probe`。 |
| `images/fk_image_activity.dart` | 前台页图/详情图下载计数，供空闲任务判断“是否空闲”。 |
| `images/fk_idle_backfill.dart` | 空闲任务：只补收藏的详情图片；没有预加载任务或切后台时运行，支持暂停/开始/优先、逐收藏统计；省电模式封网时暂停不记失败；按「已激活/未激活」在有待办时挂前台保活通知；按轮统计本次启动的空闲下载（图片数/字节数/实时与平均速度/耗时，`FkIdleRoundStats`），每轮写入 `idle_round` 日志并每分钟/结束时更新。 |
| `images/fk_image_cache_index.dart` | 按漫画缓存索引与批量删除；数据来自 `comic`/`comic_chapter` 表。 |
| `images/fk_comic_image_counts.dart` | 图片总数内存镜像：`totalOf/remember/hydrateFromDetailCache`，写入 `comic.image_total`。 |
| `local/fk_local_favorites.dart` | 本地收藏文件夹/条目。 |
| `local/fk_block_list.dart` | 永久屏蔽列表（`block_list` 表），过滤列表/浏览记录/详情缓存。 |
| `local/fk_my_tags.dart` | MY_TAG。 |
| `local/fk_view_log.dart` | 本地浏览记录。 |
| `local/fk_download_cache.dart` | 下载列表快照；详情页用它预热「是否已下载」，避免为上架章节先等下载接口。 |
| `local/fk_download_order.dart` | 下载首次入库时间排序。 |
| `search/fk_search_history.dart` | 搜索历史本地化。 |

关键 UI/配置：

- `screens/app_screen.dart`：主框架；系统返回键不退出应用（非首页 Tab 先回首页，首页不再弹任何提示），子页面返回键正常返回。
- `screens/browser_screen.dart`：首页，MY_TAG 优先、排序固定最新。
- `screens/comic_search_screen.dart`：搜索，排序固定最新。
- `screens/comic_info_screen.dart`：统一详情页（搜索/下载记录共用）。进入时先用本地 album/章节缓存渲染（`methods.cachedAlbumOnly` 覆盖全部 album key 变体），`download_album_by_id`、收藏初始化、浏览记录、上架日期等放到后台补全；已下载状态先用 `FkDownloadCache.read()` 本地快照预热，再异步刷新。
- `screens/detail_image_viewer_screen.dart`：详情图片全屏查看（与详情页同键取图）；点击页面左/右三分之一纵向区域翻到上一/下一页（到章节边界继续跨章节），翻到本章首/尾页后继续外滑可跨章节，并同步详情页选中章节；放大后点击不翻页。
- `screens/components/comic_pager.dart`：流式分页器、跳页、连续补页、顶部状态两行。
- `screens/components/comic_detail_header.dart`：标签全展开、简介限高+展开。
- 列表收藏标记：网格模式封面右上角红色书签；信息模式卡片标题下红色「已收藏」；收藏变化即时刷新。**收藏列表**例外：网格右上角改为显示图片数量（`19P`/`--P`），信息模式改为图片数量行；数量写入列表数据的 `ComicSimple.image_count` 字段，列表直接读取该值，不再逐卡片异步查询/水合。浏览记录仍显示收藏角标，但数据同样携带 `image_count`。
- `screens/cache_management_screen.dart`：缓存管理三标签页。
- `screens/db_backup_list_screen.dart`：数据库备份列表；点击条目确认“是否恢复此备份？”后调用恢复流程。
- `screens/idle_round_log_screen.dart`：设置页「空闲任务日志」；读取 `idle_round` 表按开始时间倒序列出历史轮次（编号、图片数、大小、开始/结束时间、耗时、平均网速），只读日志。
- `screens/preload_settings_screen.dart`：书架「设置」页（导入数据/导出数据、缓存主目录、缓存目录调试弹窗、**后台运行（忽略电池优化、保活通知标题/详情、空闲任务日志入口）**、预加载、图片并发等）；详情图片大小选项已从该页隐藏。切换目录走全局写入探测，失败不保存。
- `configs/idle_keep_alive.dart`：空闲任务后台保活开关 `fkIdleKeepAlive` 与通知标题 `fkIdleKeepAliveTitle`（默认 `Testing...`），变更时广播 `idleKeepAliveEvent`。
- `configs/battery_optimization.dart`：`FkBatteryStatus`（`powerSaveMode` / `ignoringOptimizations` / `blocksBackgroundNetwork`）、`fkBatteryStatus` 通知器、`refreshFkBatteryStatus()` 与 `requestIgnoreBatteryOptimizations()`。
- 原生：`android/app/src/main/kotlin/com/jmcomic3/yee/IdleKeepAliveService.kt`（`dataSync` 前台服务，低优先级常驻通知）；`MainActivity` 暴露 `androidPowerStatus`、`androidRequestIgnoreBatteryOptimizations`、`androidStartIdleKeepAlive`、`androidStopIdleKeepAlive`。
- `screens/settings_screen.dart`：设置页（顶栏齿轮）；缓存主目录与缓存目录调试弹窗已迁到书架「设置」页。
- `screens/components/fk_cache_permission_button.dart`：缓存目录不可写时的顶栏状态按钮（红色 `folder_off_outlined`）；不再申请系统权限，调试开时先弹诊断框再进入 `chooseCacheRoot`。
- `screens/components/fk_cache_alert_dialog.dart`：可复制诊断弹窗（路径/代码定位/错误明细/堆栈），点击弹窗内容或按钮复制。
- `configs/fk_cache_root.dart`：全局唯一缓存根解析 + 写入探测（`resolveFkCacheRoot`、`resolveFkCacheSubdirectory`、`probeFkCacheRootCandidate`、`setFkCacheRoot`、`clearFkCacheRoot`、`invalidateFkCacheRoot`）。
- `configs/fk_cache_root_setting.dart`：设置项「缓存主目录」（显示当前目录/来源/不可写状态；选择新目录/恢复默认并 reconfigure）。
- `configs/fk_cache_debug.dart`：设置开关「缓存目录异常调试弹窗」（`fkCacheDebugDialog`）。
- `screens/components/app_lock_gate.dart`：应用锁遮罩。
- `configs/fk_preload_settings.dart`：列表预加载页数、成功间隔、失败重试间隔、图片并发/重试。
- `configs/detail_image_columns.dart`：详情图片模式（大/中/小）、中图/小图每行数量。
- `configs/my_tag_insert_index.dart`：MY_TAG 插入到第几个系统分类之前。

---

## 4. 数据流与关键行为

### 4.1 列表缓存 / 预加载

```
Browser/Search ComicPager
  → FkListCache.page(identity, page)
     ├─ 命中：store.readRange(本地排序) → InnerComicPage(sourceTag 缓存/预加载)
     └─ 未命中：ensurePreload → _waitForPage
          _run：从 list_slot.nextServerPage + 1 开始顺序拉服务端页
                （成功间隔 fkPreloadIntervalSeconds 默认 10s，失败原地重试）
              → store.ingest（按 comic_id upsert）→ 封面预取 → 睡眠
```

- **列表是成员集合，不是位置快照**：每行按 `comic_id` 唯一；头部新增/删除只是 upsert/保留旧行，不会让旧行整体位移，也不存在“裁尾”。
- 本地顺序由 `update_at DESC, addtime DESC, id DESC` 计算，不要求与服务端逐项一致；同 `update_at` 的并列项用 id 兜底。
- 服务端页码与本地页码无关：预加载按服务端页游标顺序推进；本地页超出已收集行数时，`page()` 等待后续页面写入。收齐前列表可能短于 `total`，但不会出现错位/重复。
- 已收集的行不删除；不提供全量扫描。服务端下架项会保留在缓存中（接受的最终一致性取舍）。
- 主目录未授权时：不再出现 “Error, tap to retry” 卡片；分页器每秒检查一次缓存目录权限并自动重试第 1 页，恢复后自动加载。
- 收藏列表图片数量：构建列表页时把已知总数写入 `ComicSimple.imageCount`（后备读取 `FkComicImageCounts.totalOf`）；未知时后台批量水合详情缓存。
- 当前列表的预加载会持续执行：失败页原地重试，直到服务端末尾或任务被暂停/停止；任务管理可手动「暂停预加载」：暂停会取消在途请求，之后不再自动补页或写入数据文件。
- 本地顺序可能因新数据/更新时间变化而改变；分页器已加载的块不受影响，只有点击导航栏刷新图标或任务管理「刷新列表」才重新展示最新第一页。
- 「继续预加载」从下一个未拉取的服务端页继续，不清除已有行；「刷新列表」先强制拉一次第 1 页并 upsert，再让分页器重新加载第 1 页；无确认弹窗。
- 首页分类标签（MY_TAG 与系统分类）支持在列表区域左右滑动切换：左滑下一个、右滑上一个，到头不循环；点击标签行为不变。

### 4.2 更新检查

- 每个列表每启动首次打开触发一次（`FkListCache._updateChecked`）；任务管理「检查更新」强制刷新第 1 页（`checkUpdatesNow`）。
- 自动模式：`methods.comicsFresh` / `comicSearchFresh` 取第 1 页；判断是否有本地不存在的 id，以及总数是否变化。
- 发现新数据：按 id upsert 第 1 页（已存在的 id 更新、缺失的 id 新增），**不删除任何旧行**；发出 `updateNotice`，首页/搜索页显示「列表有新数据，点顶部刷新图标查看最新第一页」的提示，**不自动重排或滚动**；同时该列表进入「待刷新」状态，导航栏出现刷新图标（`FkListRefreshButton`），点击即刷新列表并隐藏图标，不需要再进任务管理点「刷新列表」。
- 总数减少或“总数未增但出现新 id”时，重置服务端页游标并从第 1 页重新顺序扫描（旧行保留，靠 id 去重），避免下架导致的位置前移造成漏项。
- 总数增加时，保留游标并继续向后拉新页；已在本地但更新了 `update_at` 的条目会在下次被拉到时按新时间重新排序。
- 不提供深度全量扫描（数据量过大）；未访问/未重扫到的服务端变更按最终一致性处理。
- 状态在 `FkUpdateCheckState`：阶段、起止时间、已处理页数、是否更新、错误。

### 4.3 列表封面预取（当前列表）

- 进入列表即调用 `FkListCache.startForeground(identity)`：取消其他列表的页任务与封面队列，扫描当前列表**全部**已缓存条目，只把缺失的 3x4 封面入队（封面队列不再设 1200 条积压上限）。
- 每页 ingest（数据预加载/更新检查补齐）后把该页封面加入队列；`page()` 每次返回可视页时也补齐该页未缓存的封面；已屏蔽条目不入队。
- 按“图片预加载并发数”消费；失败按“重试次数”重试，最终失败计入当前列表的失败集合。切换列表时正在下载的封面会自然结束，但不会再取旧列表的新任务。
- 任务管理弹窗显示当前列表的：条目数、已缓存、缺失、本次新增、失败、待处理、进行中、是否扫描中；提供“重试失败图片”和“重新扫描缺失”。
- 调试弹窗“状态”保留同样的当前列表图片统计与重试入口。

### 4.3.1 任务管理（预加载 / 空闲）

- 预加载任务同一时间只有一个：当前列表或当前详情。进入新列表 `startListTask`、进入详情 `enterDetailTask`、切章节 `prepareDetailChapter` 都会停止旧任务。
- 列表预加载包含：更新检查、分页数据、当前列表缺失封面、新页/更新页封面。详情预加载包含：章节数据状态 + 该章节全部图片。
- 详情图片预加载由 `FkTaskManager` 串行执行：先扫描 cache A/本地下载文件，只下载缺失图片；失败可重试。详情网格和查看器只读缓存/本地文件，**不会自动下载**。
- 空闲任务只处理收藏的详情图片。三种模式（顶栏按钮循环切换）：**自动**（原逻辑：没有预加载任务在执行或应用在后台时运行）、**常驻**（不再检查空闲状态，只要缓存目录可写就运行）、**暂停**。当前模式持久化在 `fkIdleMode`，重启后保持；从暂停恢复时会重新完整计算任务列表，未确认完成的收藏会先以「待统计」上屏，再逐本更新。切换模式时不会隐藏空闲任务列表。
- 空闲任务弹窗：**只显示需要加载的收藏和本次启动后加载完成的收藏**；数据库已标记完成的收藏同步确认后不显示。每行标题前是 3x4 封面缩略图和 `[19P]` 总图片数（未知时 `[--P]`），随后是标题、总数/需要/本次/失败统计。每本收藏的“需要数量”在首次进入列表时固定，之后「刷新」不会改它；本次加载量 = 当前已缓存量 − 首次进入列表时的已缓存量，因此详情页或其他方式加载的图片也会计入。进度条宽度按**固定的待加载数量**计算，本次已加载绿色、失败红色、剩余灰色。点击文字进入对应详情页；每行“开始”只在空闲任务未运行/计算时显示（行正在扫描或下载、或任务整体运行中都会隐藏），点击后立即优先执行且不改变列表顺序，**不会把本次已加载/失败数量清零**，复用详情接口缓存。
- 空闲任务按顺序跑完一轮后，若仍有未完成或加载失败的条目，会等待约 5 秒后重新开始，直到所有收藏的图片全部加载完成。全部完成（所有行 `done`）后不再定时重扫，直到收藏列表变化或手动「刷新」。
- 空闲下载执行记录（`FkIdleRoundStats`）：任务管理里按轮列出**本次启动后**每轮空闲任务的下载数据，标题为「执行记录」。轮的定义：当前所有空闲任务全部完成即结束一轮；之后再有新任务产生（新收藏、详情校验回队等）则自动开始下一轮。每轮统计空闲任务实际写入缓存 A 的图片数、总大小（写入文件字节数）、实时网速（最近约 5 秒写入量）、平均网速（总大小 ÷ 轮耗时）和耗时（轮开始到全部完成；进行中的轮实时增长）。每行左侧为 `#N · 11P · 大小 · 实时速度 · 1m10s`（所有数字不显示小数），平均速度右对齐显示在行末；不再显示「收藏 x 本 / 本次图片 / 失败」汇总行。没有写入任何图片的空轮不记录，轮编号保持连续。内存中的轮次统计应用重启后从第 1 轮重新开始；行内“开始”不会重置当前轮统计。每轮同时写入数据库 `idle_round` 表作为纯日志：创建轮时插入，运行中每分钟及结束/应用停止时更新；设置页「空闲任务日志」可查看历史轮次（编号、图片数、大小、开始/结束时间、耗时、平均网速）。日志失败不影响空闲任务。
- 后台保活（`fkIdleKeepAlive`，默认关；标题 `fkIdleKeepAliveTitle`，默认 `Testing...`）：任务管理里「已激活/未激活」按钮切换。激活后**立即**用前台服务 `IdleKeepAliveService`（`FOREGROUND_SERVICE_TYPE_DATA_SYNC` + 低优先级常驻通知）保活，因此**前台也会显示通知**；只要还有空闲任务就保持，没有空闲任务或全部完成、切到暂停、或点回「未激活」时停止服务并移除通知。激活即启动也避免了 Android 12+ 禁止后台启动前台服务的限制。修改通知标题时会在服务运行中重新下发以刷新通知文本。
- 省电模式（Battery Saver）会禁止未列入电池白名单的应用后台联网：此时后台请求会以“error sending request”整批失败。设置页「后台运行 → 忽略电池优化」跳系统白名单授权；未授权且省电模式开启时，空闲任务不发起请求、只显示等待原因，不会把失败计入统计。
- 空闲任务计算时，数据库已标记完成（`image_total > 0 && cached_images >= image_total`）的收藏在进入列表时同步确认并**直接排除**，不拉 album/chapter、不逐张 lookup；未完成/未知的收藏先上屏（待统计）再完整扫描，扫描进度可见。扫描前会先用详情接口缓存（不发请求）尝试补全 `image_total`，并且只写完整统计（章节有加载失败时不落库，避免把部分和当成总数）。章节若已满足 `comic_chapter.cached_images >= image_total`，整章跳过章节请求与逐张检查。逐张检查用同步 `lookupSync`（不再逐张 await），每 100 张让出一次事件循环。并发数取设置「空闲任务计算并发数」（默认 3），每本扫完立即上屏（计算中也能看到已完成的行）。首次成功扫描/进入列表时记录 `initialCached` 并冻结 `required = total - initialCached`；后续「刷新」只重算 current cached 与 `loaded = current - initialCached`（含详情页和其他方式加载），不修改 `required`。进入详情页时执行一次 `recountComic`，若 `cached < total` 则调用 `recheckComic` 清空基线并把收藏放回空闲队列。章节集合固定包含 `album.id` + `series[].id`；已下载漫画会读 `dlImageByChapterId` 的本地路径，优先从本地文件镜像到 A。常驻模式下如果前台详情/阅读器正在下载图片，会短暂让出请求。
- 详情任务的数据来源会显示在任务管理「详情任务」卡（`FkDetailPreloadStats.albumLoad/chapterLoad`，由 `FkTaskManager.noteDetailDataLoad` 写入），该卡把详情数据和详情图片合并、逐行列出：作品、章节、图片进度（已缓存/总数/剩余 + 已缓存图片总大小 `cachedBytes`）、本次新增与失败及本次平均网速（`loadedBytes` ÷ 本次下载窗口耗时）、「详情接口」「章节接口」分别是调用了接口（附接口耗时）、读取缓存、缓存后台刷新中，还是接口失败后回退缓存；「数量校准」在详情任务停止后由详情页测量磁盘实际张数（`FkTaskManager.noteDetailRecountStart/noteDetailRecountDone`）并与界面计数对比；另有接口耗时合计与任务状态。「详情任务耗时」只统计 album/chapter 接口的真实请求耗时，缓存命中记为 0ms，不再使用进入页面的停留时间；`FkDataLoadInfo` 由 `FkDataCache.load(..., onLoadInfo:)` 产生，`methods.album/chapter` 透传。
- 列表「数据预加载 / 图片预加载」标题行带圆形状态灯与计数：最新一次请求成功为绿、失败为红，数字为当前连续成功或连续失败次数（`FkListCache.dataRequestStreak/coverRequestStreak`，页面请求与封面请求分别统计）。
- 详情页图片预加载完成后若仍有失败图片，会自动每隔约 5 秒重新预加载，直到本章图片全部缓存；任务管理不再显示“重试失败图片”按钮。
- 列表页/详情页/收藏列表/书架（个人中心）顶栏任务管理图标：运行中显示小圆点；列表页调试按钮也移到顶栏，尺寸与其他图标一致。
- 任务管理·列表页：
  - 数据预加载：标题行状态灯 + 连续成功/失败计数；进度条（已处理页/目标页，红色为失败页），按钮顺序「检查更新 / 继续预加载 / 暂停预加载 / 刷新列表」；「检查更新」强制拉一次第 1 页并按 id upsert（不删旧行、不自动重排界面）；「刷新列表」在检查后重新加载第 1 页。未完成会持续执行，不再提供“重试数据预加载”。
  - 收藏列表、书架顶栏也提供任务管理图标（无列表预加载身份时展示空闲任务）。
  - 书架（个人中心）顶栏已移除发电/Pro 图标；游客模式/登录区保留。
  - 图片预加载：标题行状态灯 + 连续成功/失败计数；统计条目（列表条目/已缓存、缺失/本次需要、已完成/失败、待处理/进行中）按两列排布，扫描提示独占一行；进度条（分母是**本次需要加载的图片数** = 已完成+失败+待处理+进行中），按钮「失败重试 / 重新加载」（重新加载即重新扫描缺失）。
- 任务管理·空闲任务：只列出需要加载、正在扫描/加载或本次启动后完成加载的收藏；启动前已完整缓存的收藏不显示，计算中未确认完成的收藏立即以「待统计」上屏。切换自动/常驻/暂停时不会改变筛选规则；每行显示进度与状态，正在执行的行以及空闲任务整体运行/计算期间都不显示「开始」按钮。顶部按钮顺序「自动/常驻/暂停 · 刷新 · 已激活/未激活」：「刷新」重测缓存数量（不改需要数量）；「已激活」立即起前台保活通知，任务为空或全部完成时自动关。未加入电池白名单时，空闲任务区显示红色提示（省电模式下后台无法联网），可直接跳系统授权。「执行记录」按轮显示本次启动后的空闲下载统计：左侧 `#N · 11P · 大小 · 实时速度 · 1m10s`（不显示轮状态、不显示小数；实时速度只在进行中的轮显示），平均速度右对齐在同一行末尾；不显示「收藏/本次图片/失败」汇总行。

- “已加载 x/y 页 · 已加载 x/y 项”右侧有展开/收起按钮，状态持久化 `fkPagerStatusExpanded`，所有流式列表生效。
- 展开后两行：
  - 更新检查：请求中/补齐中/无更新/已重叠/失败 + 耗时 + 页数；
  - 预加载：请求页+耗时、休眠倒计时、成功/失败/剩余、停止原因。
- 展开时每秒刷新。

### 4.5 接口缓存

- 所有只读接口通过 `FkDataCache.load`：有缓存立即返回；过期后台刷新**只写磁盘**，当前会话不替换（`forceRefresh` 例外）。
- `load(..., onLoadInfo:)` 可回报本次缓存/接口来源、接口耗时、是否失败回退和是否有后台刷新（`FkDataLoadInfo`），只服务任务管理展示，不改变缓存语义。
- 分桶：`album/chapter/forum/album_listing_date/find_view_log` → `api_detail`；列表/分类/周表等 → `api_list`；其余 `api_other`。
- 不再自动清理；`cleanAllCache` 只清内存 ResponseCache，不动固化文件。

### 4.6 图片缓存 A 与镜像

- 在线页图、封面、头像均写入 A；读图链路 A 优先。
- 阅读器/详情页的“顺带缓存”：`PageImageProvider` 解码时把在线页图写入 A；非用户本地路径（`localPath == null`）会在写入后延迟约 15 秒删除后端临时原文件，并把路径缓存改写为 A，磁盘只保留 A 一份。用户下载/导入的本地原图（`localPath != null`）只镜像进 A、不删除，下载目录仍保留原图。
- 封面/头像同理：`cachedJm3x4CoverPath` / `cachedJmSquareCoverPath` / `cachedPhotoPath` 统一经 `_storeAndConsume`，写入 `data/list`、`data/avatar` 后删除后端临时原文件，只保留 A 一份。
- 下载完成/导入完成/阅读下载页时，镜像到 `data/detail/<章节id>/<sha>.jmc`。
- 后端下载目录的 `<id>/*.png` 仍保留（下载/导出/备份需要）；前端无法安全搬移。
- A 不自动淘汰；缓存管理/图片缓存页手动删除。

### 4.7 详情页

- 搜索列表与下载记录都进入 `ComicInfoScreen`。
- 进入详情先读本地固化数据：任意缓存 key 的 album 数据（空闲预加载默认存的是另一组 key）+ 章节接口缓存命中时，立即按本地缓存渲染标题/章节网格和已预下载图片；不等待 `download_album_by_id`、收藏元数据、浏览记录等接口/本地写入，它们在后台补全。只有本地完全没有 album 数据时才等待 `album` 接口。
- 本地渲染链路（不阻塞图片）：
  - `methods.cachedAlbumOnly(comicId)` 依次 peek `album|id|false|false`、`false|true`、`true|false`、`true|true`（只读接口缓存，不发请求）；命中后立即作为 `_displayedAlbum` 渲染。随后 `methods.album`（cache-first）到货只替换同一快照；它未完成或失败时 FutureBuilder 继续显示缓存快照。
  - 章节走 `methods.chapter`（cache-first）；命中缓存不发请求。章节到货即 `updateDetailChapter`，网格用 `JMPageImage(cacheOnly: true)` 读 A/本地文件。
  - `download_album_by_id`、`FkLocalFavorites.init/updateComic`、`FkViewLog.recordAlbum`、`album_listing_date` 都在后台 `_afterAlbumResolved` 执行；失败只记日志，不阻塞网格。
  - 已下载漫画：先用 `FkDownloadCache.read()` 本地快照置 `_isDownloaded`，章节优先 `dlImageByChapterId` 的本地路径；稍后用下载接口校正状态，本地路径变化在后台增量合并（`_mergeDownloadLocals`），不重置已显示的网格。
  - 数据来源可视化：任务管理「详情任务」卡逐行显示作品/章节、图片进度（含已缓存总大小）、本次新增（含本次平均网速）、详情接口与章节接口的来源（接口 Xms / 缓存 / 缓存后台接口刷新中 / 接口失败已回退缓存）、磁盘实际数量校准结果、接口耗时合计与任务状态；缓存命中不计接口耗时。
- 顶部：已下载隐藏下载图标；收藏红色高亮。
- 标签全部展开；简介 3 行 + 展开。
- 无评论/推荐 Tab；移除旧章节列表块。
- 多章节显示横向章节选择，下方显示所选章节图片网格；下载过的章节优先本地文件。详情页正文支持左右滑动切换上一/下一章节（与点击章节按钮同一套切章逻辑，会切换预加载任务）。
- 点击网格图片进入 `DetailImageViewerScreen` 全屏查看：`SafeArea + PageView + InteractiveViewer`，`SizedBox.expand + BoxFit.contain` 按比例占满可视区域，避开系统导航栏；点击页面左/右三分之一纵向区域翻到上一/下一页（章节边界继续跨章节），左右滑动、双指缩放（放大后可平移；放大状态点击不翻页），按详情页同键（章节 id + 图片名 + 本地路径）取图。翻到本章第一/最后一页后继续向外滑动会跨到上一/下一章节（加载新章节后跳到其最后一/第一页），并通知详情页同步选中该章节，使详情预加载任务继续补图。
- 大图模式（每行 1 张）：按图片真实宽高比满宽显示，`BoxFit.contain` 不裁切；通过 `onTrueSize` 记录尺寸。
- **详情页图片只能由预加载任务下载**：`JMPageImage(cacheOnly: true)` 与查看器只查 cache A / 本地下载文件；缺失时显示“等待预加载”占位，任务进度变化后自动重试查缓存。禁止网格/查看器自行请求图片接口。
- 进入详情由 `FkTaskManager.enterDetailTask` 接管；章节数据到货后调用 `updateDetailChapter`，先统计已缓存，再串行下载剩余图片并写入 A `data/detail/<章节id>/<sha>.jmc`。切章/离开详情会取消旧任务。
- 底部：图片大小切换（大1 / 中图每行数 / 小图每行数）、开始/继续阅读。详情预加载进度移到顶栏，统一显示“已缓存数量/总数量”；失败图片由任务管理器自动重新预加载直到加载完成，因此顶栏和任务管理都不显示重试按钮。
- 顶栏任务管理图标可查看详情任务（数据来源、接口耗时、图片进度、磁盘数量校准）；详情页顶部不再有「刷新预加载数量」按钮，数量校准在每次详情图片预加载停止后自动测量并写入 `comic_chapter`/`comic` 计数。
- 详情页数据缓存额外记录“已预加载图片数量”：`comic_chapter.cached_images` 保存每章已缓存张数、`comic.cached_images` 为汇总，详情章节加载完成/预加载结束后自动按磁盘实际文件重算；测量结果同步到任务管理「详情任务 → 数量校准」行（磁盘实际 vs 界面计数、时间）。
- 收藏按钮不再等待 album 接口：本地 guest 收藏可直接用 `simple`/最小 payload 写入，album 返回后再补全元数据。
- 阅读器批量预加载也使用章节 id（与详情页一致），避免写入错误的 A 缓存键；阅读器不受详情页“禁止自动下载”限制。

### 4.8 阅读页

- 进入即顺序预加载本章全部图片；右上悬浮窗显示剩余/失败重试；离开停止。
- 章节数据优先命中 `api_detail` 缓存；详情页会预热初始章节。

### 4.9 下载 / 导入

- 下载列表先显示 `downloads_snapshot` 表快照，再后台 `all_downloads` 刷新并回写；排序按 `download_order` 表首次入库时间倒序。
- 轮询只在页面可见且前台运行；下载服务本身在后台继续。
- 导入 `.jm.zip/.jmi/文件夹` 后自动镜像到 A；直接下载完成的章节也会镜像。

### 4.10 本地数据

- 收藏、浏览记录：变更立即写入 `<主目录>/jmcache.db` 的 `favorite_item`/`view_log` 表（无防抖），同时更新内存镜像。浏览记录页使用与收藏列表相同的网格布局并显示收藏角标；长按图片只显示「删除记录」一个菜单，确认后删除该条历史；顶栏提供批量删除（多选后一次性删除）。
- 屏蔽：列表长按封面 → 确认 → 写入 `block_list` 并同步 `comic.is_blocked=1`，立即从当前列表移除；之后列表 `FkListCache.page`、浏览记录 `FkViewLog.all`、详情缓存 `FkImageCacheIndex.buildList` 都过滤该 id，应用内不提供屏蔽管理入口。
- 标签、搜索历史、下载快照/顺序同样写入数据库对应表；首次建库会从旧 `.bin/.json` 导入，运行期不再写旧文件。
- 数据库备份：启动时备份一次，之后按“定时备份间隔”检查；保留数量超限时先删除 `integrity_check` 失败的备份，再删除最旧的有效备份。恢复只回滚数据库，不回滚图片 `.jmc` 文件。
- 初始化自愈：收藏通过 `methods.favorites` 开页时 `await init()`；浏览记录页打开即 `init()` 并显示加载态（避免依赖启动时那一次读取）；标签在首页/标签管理打开时重试 `init()`；权限监控在根可写时自动 reload 尚未加载的 store。标签读取/写入失败只提示，不清空已有数据。
- 搜索历史：本地优先展示，后台合并后端历史；长按单条删除。
- MY_TAG：默认在系统分类前；`fkMyTagInsertIndex` 可指定插在第几个系统分类之前（0=第一个前，1=第二个前），点击走 `comic_search`；标签管理可增删改。
- 启动迁移会从旧下载根 / home 回退根恢复这些文件。

### 4.11 应用锁

- 固定行为：应用锁恒为开启，方式恒为“切后台立即锁定”；设置里的「应用锁」开关与「锁定方式」入口已移除，只保留「后台锁定间隔（秒）」（`fkLockBackgroundSeconds`，默认 60）。旧属性 `fkAppLockEnabled`/`fkLockMode` 不再读取（`currentAppLockEnabled()`/`lockImmediatelyOnBackground()` 恒为 true）。
- 遮罩时机：`inactive` 就 `setState` 盖上遮罩并 `scheduleForcedFrame()` 强制出一帧，使保留的 Surface 和系统最近任务截图拿到的是锁屏而不是原界面；`hidden/paused` 再兜一次。`_pausedAt` 只从 `hidden/paused` 起算，下拉通知栏/系统弹窗（仅 `inactive`）不计入后台时长。
- `resumed` 在同一帧决定：后台时长 < 间隔 → 清遮罩直接回内容；≥ 间隔 → 直接显示锁屏。冷启动首次显示。
- 双击 Wi-Fi 图标解锁；仅 UI 遮罩，不影响预加载/下载。

### 4.12 缓存管理

- 个人中心“缓存管理”三页签：
  - 列表缓存：显示全部搜索列表缓存（含 MY_TAG 同名的搜索），打开时补齐落盘条目数，默认整行进入搜索页；“清理”进入多选；
  - 详情缓存：按漫画显示，默认整行进入详情页；“清理”多选删除；另有「清理未收藏」一键删除所有未收藏漫画的图片缓存与详情缓存（收藏的保留）；
  - 其他缓存：首页分类/MY_TAG 列表 + 其他接口缓存，可多选删除。

---

## 5. 设置项与属性

| 设置 | 属性键 | 默认 |
| --- | --- | --- |
| 缓存主目录 | `fkCacheRoot` | 空 = 平台默认 |
| 缓存目录异常调试弹窗 | `fkCacheDebugDialog` | false |
| 后台锁定间隔（秒） | `fkLockBackgroundSeconds` | 60 |
| 列表预加载页数 | `fkPreloadPages` | 20 |
| 接口预加载间隔（秒） | `fkPreloadIntervalSeconds` | 10 |
| 失败重试间隔（秒） | `fkPreloadRetryIntervalSeconds` | 3 |
| 图片预加载并发 | `fkPreloadImageConcurrency` | 4 |
| 图片预加载重试 | `fkPreloadImageRetries` | 1 |
| 详情图片模式 | `fkDetailImageMode`（0大/1中/2小） | 1 |
| 详情中图每行数量 | `fkDetailMediumColumns` | 3 |
| 详情小图每行数量 | `fkDetailSmallColumns` | 5 |
| 顶部状态展开 | `fkPagerStatusExpanded` | true |
| 自定义标签插入位置 | `fkMyTagInsertIndex` | 0（0=第一个系统分类前，1=第二个前） |
| 空闲任务模式 | `fkIdleMode` | `auto`（auto/resident/paused） |
| 空闲任务计算并发数 | `fkIdleScanConcurrency` | 3（1–16） |
| 空闲任务后台保活 | `fkIdleKeepAlive` | false |
| 保活通知标题 | `fkIdleKeepAliveTitle` | `Testing...` |
| 保活通知详情文字 | `fkIdleKeepAliveContent` | `…` |
| 定时备份间隔（分钟） | `fkDbBackupIntervalMinutes` | 60（5–1440） |
| 备份数量上限 | `fkDbBackupMaxCount` | 5（2–30） |

数字项均为手动输入（范围校验）。设置页按分组显示；「缓存主目录」与「缓存目录异常调试弹窗」位于书架「设置」页顶部的「缓存目录」分组（`preload_settings_screen.dart`），顶栏齿轮设置页不再包含这两项。「后台运行」分组含「忽略电池优化」（跳系统白名单）、「通知标题」与「通知详情文字」（默认省略号 `…`）。「图片」分组含「空闲任务计算并发数」。

---

## 6. 调试弹窗（🐞）与任务管理

- 入口：列表页（浏览/搜索）顶部导航栏的页码圆环；详情页顶栏是任务管理图标。调试弹窗不再放在分类栏。
- 控制：缓存页方框跳页；底部只保留「清除缓存」。页码方框中只要该页有已收藏作品就整格红色高亮。“继续预加载 / 刷新列表”已迁移到任务管理弹窗。
- 状态：列表信息、段、预加载、当前列表图片（缺失/已缓存/本次新增/失败/进行中/待处理 + 重试/重新扫描）、空闲任务（收藏完成数、本次图片、失败、当前/最近一轮耗时、等待原因）、存储、最近请求。
- 数据：接口缓存概况（无清空按钮）。
- 任务管理弹窗：预加载任务（列表数据/图片或详情任务的按行进度；列表支持继续/暂停/刷新，标题行带状态灯与连续成功/失败计数；详情把数据与图片合并成一张卡，逐行标注数据来源接口/缓存/后台刷新/失败回退、接口耗时与磁盘数量校准）与空闲任务（收藏列表、需要/本次/失败、绿/红进度条、开始/暂停、刷新、已激活/未激活保活、本次启动按轮下载统计（图片数/大小/平均速度/耗时）、点击文字进详情）。
- 调试弹窗开关（书架·设置「缓存目录异常调试弹窗」）：开 = 缓存目录错误用可复制诊断弹窗（路径 / 代码定位 / 错误明细 / 堆栈）；关（默认）= 顶层 toast。

---

## 7. 已知边界

- 自动更新检查只验证第 1 页与总数（第 1 页变化或总数变化都会触发修复）；更深的静默换序需要手动「检查更新」做逐页深度校验。列表持久化不再截断条目数，写失败会保留 dirty 并 5 秒后重试。
- 列表缓存是 id 成员集合：更新只 upsert，不删除旧行，也不做全量扫描；本地顺序可能变化，但已加载块不受影响，只有「刷新列表」重新展示第 1 页。收齐前列表可能短于服务端 total。
- 后端下载目录仍保留原图；`.jm.zip` 前端不解压（格式由 Rust 私有后端定义）。
- 详情页「缓存优先」只覆盖本地已有数据：album 没有任何缓存 key 时仍需等 `album` 接口；章节 payload 缺失且未下载时，图片名单只能等 `chapter`/下载元数据接口。`FkDataCache` 过期时仍先返回旧数据并后台刷新，任务管理会标「缓存（后台接口刷新中）」。
- 纯在线漫画的“图片总数”在缓存管理中未知时只显示已缓存数量。
- 游客模式不支持登录/评论发布/Pro 服务；评论与推荐在详情页已移除。
- 应用版本更新检查已全局禁用，关于页不再显示更新入口（列表“更新检查”仍正常工作）。
- 缓存固化：不会自动清理，长期使用需手动清理。**例外**：数据库备份按用户设置的“备份数量上限”自动删除（先删无效备份，再删最旧的有效备份）。
- 数据库恢复只恢复表数据/索引；已删除或新增的图片 `.jmc` 文件不会随备份回滚。`api_*` 旧接口缓存按访问懒导入，未访问过的旧 key 可能仍留在旧文件中。
- SQLite 首版在主 isolate 内同步串行执行（万行量级）；备份校验在临时只读连接执行，未单独起 worker isolate。屏蔽 `block_list` 也没有应用内管理入口。
- SAF 持久授权只保证 `content://` tree URI 可用；应用实际用 `dart:io` 访问文件路径，`MANAGE_EXTERNAL_STORAGE` 仍保留在 `AndroidManifest.xml` 但前端不再主动申请。所选目录不可写时由真实写入探针拦截并上报真实错误，不再误报“缓存目录已更新”；`AndroidManifest.xml` 未改动。
- 预加载任务只覆盖当前列表/当前详情：离开列表或详情立即停止旧任务；其他列表不会再被后台补封面（之前空闲任务的全列表封面补全已移除）。
- 空闲任务只补收藏的详情图片，且没有生命周期暂停：应用切后台后只要进程还活着就继续；系统杀死进程后停止，下次启动重新扫描（已有图片会跳过）。
- 省电模式（Battery Saver）开启且应用不在电池白名单时，Android 会禁止后台联网，空闲任务的请求会整批以 `error sending request` 失败：此时任务只等待、不计失败；要么在设置页「后台运行 → 忽略电池优化」授权，要么在任务管理里把保活切到「已激活」（前台服务 `dataSync` 可绕过该限制，但前台也会显示通知）。最近任务卡片仍可能先显示原界面：系统缩略图抓取早于任何 Dart 回调，需要原生 `setRecentsScreenshotEnabled(false)` 才能彻底避免。
- 空闲任务保活只跟随开关与待办状态，不感知系统回收：前台服务被系统停止时（如 Android 15+ `dataSync` 超时）Dart 侧不会立即得知，需要重新切一次开关或等下次状态变化才会重启。
- 空闲任务统计的“本次加载”在收藏被中断后重新处理时会从本次启动重新计数；已下载图片不会重复下载。按轮下载统计只保存在内存中，重启后从第 1 轮重新开始。

---

## 8. 数据库（SQLite）

> 本节是数据库设计的唯一详细说明（2026-12-23 整合），后续数据库相关变更只维护本文。

### 8.1 落地状态

- 依赖：`sqlite3 2.9.4` + `sqlite3_flutter_libs 0.5.42`；Windows 发行目录需要 `sqlite3.dll`，Android APK 内含 `lib/arm64-v8a/libsqlite3.so`。
- 运行期主库：`<缓存主目录>/jmcache.db`（WAL 伴随文件 `-wal/-shm`）；所有业务数据/接口缓存只写数据库。
- 旧 `.bin/.json` 不再写入，只作为首次建库/访问懒导入来源，不删除。
- 设置页「数据库」分组：定时备份间隔、备份数量上限、立即备份、备份列表、初始化。
- 当前实现为**主 isolate 内同步串行 SQL**（万行量级）；未单独起 worker isolate。备份校验在临时只读连接执行。

### 8.2 位置、PRAGMA 与启动

- 根路径只通过 `lib/configs/fk_cache_root.dart` 的 `resolveFkCacheRoot()` 获取；不可写时显式失败，**不静默回退其他目录**。
- 备份目录：`<缓存主目录>/db/`；恢复前安全备份 `jmcache-pre-restore-*.db`，初始化前 `jmcache-pre-init-*.db`。切换根后主库、`db/`、WAL 全部跟随新根，旧根数据不动。

建立连接后执行：

```sql
PRAGMA journal_mode = WAL;
PRAGMA synchronous = FULL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;
```

启动顺序（`lib/configs/configs.dart`）：

1. `initFkCacheRoot()` → `initFkCacheDebugSettings()` → `ensureFkCacheRootDirectory()` → `migrateLegacyCacheLayout()`。
2. `await FkDb.instance.init()`：打开/创建 `jmcache.db`、PRAGMA、`user_version` 迁移；首启自动由旧文件建库；失败进入损坏恢复。
3. `initFkDbBackupSettings()`。
4. 各 store `init()`（列表/收藏/屏蔽/接口缓存/图片索引/计数/搜索/标签/浏览记录从 DB 装载）。
5. 全部完成后 `FkDbBackup.instance.onAppStarted()`（启动备份 + 定时器，异步不阻塞首屏）。
6. `AppScreen` 回前台触发到期检查；切后台不终止进行中的备份，下次启动/回前台补算。

`FkCacheRootMonitor.reconfigure()` 换根顺序：停备份 → `FkDb.instance.resetRoot()`（关闭旧连接、按新根重开/迁移/恢复）→ 重置 `FkListDisk`/`FkImageCache`/`FkDataCache` 并重载 stores → 在新根重启备份服务。恢复成功后也走同一套全量重载。

导入/导出（`fk_cache_transfer.dart`）：导出前 `wal_checkpoint(TRUNCATE)`，产出与主库一致的 `jmcache.db` 快照，跳过 `-wal/-shm/*.tmp`；导入先校验 DB、清理旧 WAL、替换主库后重开并 `reconfigure()`。禁止直接复制运行中的 `jmcache.db + -wal + -shm`。

### 8.3 模块职责（`lib/fk_ext/db/`）

| 文件 | 职责 |
| --- | --- |
| `fk_db.dart` | 单例 `FkDb.instance`：打开/关闭/重开、PRAGMA、`user_version` 迁移、事务、根目录切换、首次建库/损坏恢复入口。 |
| `fk_db_schema.dart` | 全部建表/索引 DDL 与版本迁移（当前 `user_version = 2`）。 |
| `fk_comic_repository.dart` | 作品一致性事务中心：album/chapter 落库、列表/收藏/浏览记录快照联动、图片计数、缓存列表查询。 |
| `fk_local_dao.dart` | 收藏、浏览记录、屏蔽、标签、搜索历史、下载快照/顺序、`app_meta` 的 SQL。 |
| `fk_list_dao.dart` | `list_slot`/`list_entry` 成员集合读写、列表卡片 JOIN、`fileSize`。 |
| `fk_db_init.dart` | 首次建库与设置页“初始化”：旧文件导入，执行前自动 `pre-init` 备份。 |
| `fk_db_backup.dart` | 启动/定时/立即备份、`VACUUM INTO`、`integrity_check`、保留策略、恢复与安全备份。 |
| `fk_db_restore.dart` | 备份列表/校验/恢复门面。 |
| `fk_db_settings.dart` | 备份间隔、数量上限属性。 |

`FkDataCache`、`FkListDisk` 等旧类保留 public API，内部改调 DAO/repository。任何写入/打开/校验失败都经 `FkCacheAlerts` 上报真实错误与代码位置，不静默吞掉。

### 8.4 表结构总览

**作品主表 `comic`**：列表卡片动态字段的唯一来源；含 `name/author/cover/update_at/addtime/category_*`、`image_total/image_total_source/chapter_count/chapter_totals_known`、`cached_images/cached_bytes`、`detail_updated_at/detail_bytes/detail_listed_at/detail_fetched_at`、`is_favorite/favorite_folder_id`、`is_blocked/index_registered/source_rank`。索引：收藏、更新时间、缓存数、详情时间、屏蔽。

`source_rank` 合并优先级：详情 3 > 收藏/浏览记录 2 > 列表页/下载 1；短快照不得覆盖高优先级详情字段。本地收藏状态只由 `favorite_item` 事务维护，不采用后端 `album.is_favorite`。

**章节表 `comic_chapter`**：`chapter_id` 主键、`comic_id`、`name/sort`、`image_total/cached_images/cached_bytes`、`images_json`（仅阅读页）、`updated_at`；`comic.cached_images` 由章节求和重算。

**列表（v2：id 成员集合）**：

```sql
CREATE TABLE list_slot (
  identity_key TEXT PRIMARY KEY,
  kind TEXT NOT NULL, slug TEXT NOT NULL DEFAULT '',
  query TEXT NOT NULL DEFAULT '', sort TEXT NOT NULL DEFAULT '',
  total INTEGER NOT NULL DEFAULT 0, page_size INTEGER NOT NULL DEFAULT 0,
  redirect_aid INTEGER, control_page INTEGER,
  next_server_page INTEGER NOT NULL DEFAULT 0, complete INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL, created_at INTEGER NOT NULL
);
CREATE TABLE list_entry (
  identity_key TEXT NOT NULL, comic_id INTEGER NOT NULL,
  name TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '', cover TEXT NOT NULL DEFAULT '',
  update_at INTEGER, addtime INTEGER,
  category_id TEXT, category_title TEXT,
  category_sub_id TEXT, category_sub_title TEXT,
  image_count INTEGER NOT NULL DEFAULT 0,
  approx_bytes INTEGER NOT NULL DEFAULT 0,
  snapshot_at INTEGER NOT NULL,
  PRIMARY KEY (identity_key, comic_id),
  FOREIGN KEY (identity_key) REFERENCES list_slot(identity_key) ON DELETE CASCADE
);
CREATE INDEX idx_list_entry_order
  ON list_entry(identity_key, update_at DESC, comic_id DESC);
```

- 读取 `ORDER BY COALESCE(NULLIF(update_at,0), addtime,0) DESC, comic_id DESC`，不做逐行 JSON decode。
- 写入按 `comic_id` upsert，不删除旧行；服务端页码与本页页码无关，预加载按 `next_server_page` 顺序推进，`complete` 表示已到服务端末尾。
- v1（rank 位置快照）→ v2 迁移：按 `(identity_key, comic_id)` 去重重建 `list_entry`，并给 `list_slot` 补 `next_server_page/complete`。

**其余表**：

| 表 | 要点 |
| --- | --- |
| `favorite_folder` / `favorite_item` | `comic_id` 主键、`folder_id`（0=未分组）、`added_at`、快照列；`_nextFid` 存 `app_meta('favorite_next_fid')`。 |
| `view_log` | `comic_id` 主键、章节/页码、`last_view_time`、快照列；超过 500 条按时间删最旧。 |
| `api_cache` | `cache_key` 主键、`bucket(api_list/api_detail/api_other)`、`method/subject_id`、原始 `payload`、字节数；列表卡片不读 payload。 |
| `downloads_snapshot` / `download_order` | 下载列表快照列 + 首次入库时间排序。 |
| `block_list` / `my_tags` / `search_history` | 屏蔽、标签顺序、搜索历史（截断 50）。 |
| `app_meta` | 单例元数据（自增 id、revision 等）。 |

列表卡片统一 SELECT 显式列，动态字段 JOIN `comic`；`ComicSimple.imageCount` 直接取 `image_total`，取不到才回退 `FkComicImageCounts.totalOf`。

### 8.5 详情更新事务与一致性

所有会改变作品展示/关联状态的写操作统一走 `FkComicRepository`，不允许调用方分多次写导致跨表不同步：

- `applyAlbum`：同一事务 upsert `api_cache` → 按 `source_rank` 更新 `comic` → 同步 `comic_chapter`（含首章 `album.id`）→ 汇总 `image_total` → 联动 `list_entry/favorite_item/view_log` 快照 → 提交。失败整体回滚。
- `applyChapter`：写 `api_cache`，更新章节 `name/sort/image_total/images_json`，重算 `comic.chapter_totals_known/image_total`；不更新作品标题/封面。
- 收藏：`comic.is_favorite` 与 `favorite_item` 同一事务；`move/deleteFolder/createFolder` 同步 `favorite_folder_id`，自增 id 与插入同事务。
- 浏览记录：upsert `view_log` 保留进度、同步 `comic` 快照、500 条截断同一事务。
- 图片计数：`rememberImageTotal` 按来源优先级更新；`recountChapter/rememberChapterPreloaded` 更新章节后同事务重算 `comic.cached_images`。
- 列表写入：`list_slot` upsert + `list_entry` 按 `comic_id` upsert，不删除旧行；同时维护 `comic(source_rank=1)`。
- `removeCachedComics`：清章节缓存计数、`comic` 缓存/详情列、相关 `api_cache` 行；**不删除** `comic/favorite_item/view_log`。图片 `.jmc` 删除在事务提交后执行，失败只记录，下次 `recount` 纠正。

`PRAGMA foreign_key_check`/手动诊断仅用于启动自检或初始化，不平时自动删数据。

### 8.6 旧文件迁移

原则：旧文件只读、不删除；运行期不再写入。首次建库/初始化时：

| 旧内容 | 新位置 |
| --- | --- |
| `favorites.bin` | `favorite_folder` / `favorite_item` / `comic` / `app_meta` |
| `view_log.bin` | `view_log` |
| `block.bin` | `block_list` + `comic.is_blocked` |
| `my_tags.bin` | `my_tags` |
| `search_history.bin` | `search_history` |
| `downloads.bin` / `download_order.bin` | `downloads_snapshot` / `download_order` |
| `data/fkImageCacheIndex.bin` | `comic` + `comic_chapter` 计数/索引 |
| `lists/*.bin` + `fkListCacheIndex` | `list_slot` + `list_entry`（旧位置快照按 id 去重迁移） |
| `api_*/*.bin`、`api_legacy/*`、`data/*.json` | `api_cache`（旧文件名是 `md5(key)`，只能按访问懒导入；未被访问的旧 key 可能留在旧文件） |
| 图片 `.jmc`/下载目录/`runtime_log`/普通属性 | 不迁移 |

`/JMC/<包名>/`、`/JMC/tmp`、`/JMC/images`、`.json/.jsonl` 的旧布局搬移仍由 `fk_migrate.dart` 完成，归位后才由 DB 初始化/懒导入解析。

### 8.7 初始化（从旧文件建库）

设置页「数据库 → 初始化」：

1. 确认框说明会扫描 `<root>` 旧文件并覆盖当前业务数据；执行前自动生成 `jmcache-pre-init-*.db`（先校验）。
2. 损坏库先关闭并重建空库，旧库改名 `jmcache-broken-*.db` 保留。
3. 单事务清空收藏/浏览记录/屏蔽/标签/搜索/下载/列表等业务表；`comic` 缓存/计数清零；`api_cache` **默认不清空**（固化缓存）。
4. 按 8.6 逐文件解析，失败记录跳过并累计；旧文件不删除。
5. 写回 `favorite_next_fid`，输出“导入 N 条，跳过 M 条”。
6. 完成后重载全部 store 并重启备份定时器；与备份/恢复互斥。

首次启动无 DB 且有旧文件时自动执行同样导入（不弹确认、不生成 pre-init 备份）；无旧文件则建空库。

### 8.8 备份子系统

- 生成：`<root>/db/jmcache-yyyyMMdd-HHmmss.db`；`wal_checkpoint(PASSIVE)` 后 `VACUUM INTO` 临时文件，临时只读连接 `PRAGMA integrity_check` 通过后原子重命名；失败删临时文件、不替换主库。
- 只备份 `jmcache.db`，不复制图片/下载文件；恢复不会回滚 `.jmc`。
- 互斥：启动/定时/立即备份共用 `inFlight`，不并发写多个备份；启动时清理 `db/*.tmp`。
- 保留策略（用户指定）：数量 `> maxCount` 时先逐个 `integrity_check`，**先删除无效/空/打不开的备份**，再从最旧的有效备份删到上限；全部损坏时至少保留本次新备份。
- 定时器由 `FkDbBackup.instance.onAppStarted()` 幂等启动；触发前检查 DB 可打开、根可写、无进行中任务。失败记录/节流上报。**当前定时器未随前后台切换暂停**。
- 备份列表 `screens/db_backup_list_screen.dart`：按时间倒序显示文件名/大小；点击确认“是否恢复此备份？”后再校验恢复；打开列表不做全量校验。
- 例外：备份按上限自动删除是“固化缓存不自动清理”的唯一用户配置例外。

### 8.9 恢复与损坏处理

**启动损坏**：`init()` 打开/`quick_check`/`integrity_check` 失败 → 不覆盖损坏库、不换目录 → 从新到旧扫描 `db/jmcache-*.db`，取第一个有效备份 → 损坏库改名 `jmcache-broken-*.db`，清理 WAL/SHM，复制备份为 `jmcache.db` 并重新校验 → 成功后提示恢复时间并正常装载。无有效备份：应用可进入但缓存操作显式失败，提示到设置页“初始化”，损坏文件保留。

**手动恢复**（`fk_db_restore.dart`）：

1. 校验所选备份，无效则提示“备份已损坏，无法恢复”并终止。
2. 为当前主库生成 `jmcache-pre-restore-*.db` 安全备份（先校验）；无法生成则中止。
3. 停备份 → 等 `inFlight` → 关闭连接、清 WAL/SHM → 备份复制/原子替换主库 → 重开校验；失败用安全备份回滚。
4. 成功执行全量重载（`FkCacheRootMonitor.reconfigure()` 或等价流程），刷新所有 store/revision，重启备份，toast 提示。
5. 不删除任何备份文件；恢复与初始化/换根/导入互斥，界面禁重复触发。

### 8.10 数据库测试与已知风险

- 已有测试：`test/list_schema_migration_test.dart`（v1 rank → v2 成员集合迁移）、`test/list_cache_continuity_test.dart`（列表 upsert/排序/去重）、分页/构建回归。
- 已知：主 isolate 同步 SQL；备份校验临时只读连接；数据库未加密；恢复只恢复表数据，不恢复图片 `.jmc`；`api_*` 旧缓存按访问懒导入；备份定时器未随前后台暂停。
- 备份自动删除与固化缓存约定的关系见 7/8.8；`README-FK.md` 中亦需保持同一表述。

---

## 9. 校验与构建

```powershell
# 静态检查（有 Flutter SDK 时）
flutter analyze --no-pub --no-fatal-infos lib

# Windows
.\scripts\run_windows_local.ps1 -NoRun

# Android（无 Rust 源码，使用预编译 jniLibs；正式签名）
.\scripts\build_android_local.ps1 -NoDebugSign
```

产物：

- Windows：`dist/windows-local/jmcomic3.exe`（同目录必须有 `sqlite3.dll` 与 `sqlite3_flutter_libs_plugin.dll`；`run_windows_local.ps1` 会自动从构建输出复制）
- Android：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`，常用副本 `dist/android-local/TermuxFK-arm64-v8a-release.apk`（APK 内含 `lib/arm64-v8a/libsqlite3.so`）
- 包名 `act.fk.jmc`（Kotlin namespace 仍是 `com.jmcomic3.yee`），签名材料 `android/jmcomic3-fk-release.jks` + `android/key.properties`（自行备份，勿提交）。
