# README-FK：离线优先分支变更与术语约定

本文档记录本分支（`act.fk.jmc`，应用名 `Termux FK`）到目前为止的功能变更、缓存目录约定和术语叫法，供后续开发和需求沟通对齐使用。

基础工程结构见根目录 `intro.md`；列表缓存扩展见 `intro-扩展代码.md`。本文是这两者的补充，重点在“离线优先/固化缓存”相关的行为与命名。

---

## 1. 术语表（表达对齐）

| 术语 | 含义 | 代码入口 |
| --- | --- | --- |
| **主目录 / 缓存主目录（CacheRoot）** | 所有缓存数据的根目录。Android 固定为应用私有数据目录 `getFilesDir()`（如 `/data/user/0/act.fk.jmc/files`），无需任何存储权限，也不可修改；Windows 为 `d:/script/data/JMC`。设置页已移除目录选择，改为「导入数据 / 导出数据」。 | `lib/configs/fk_cache_root.dart`、`lib/fk_ext/list_cache/fk_list_disk.dart` |
| **下载目录（DownloadDir）** | 后端下载/导出/备份使用的目录，由“下载目录”设置控制。缓存主目录不再跟随它。 | `lib/configs/download_and_export_to.dart`、后端 |
| **列表缓存** | 浏览/搜索/自定义标签列表的成员数据：`list_entry` 按 `comic_id` 唯一，本地按 `update_at/id` 排序；按列表身份（分类/关键词 + 排序）保存在 `list_slot`/`list_entry`。 | `lib/fk_ext/list_cache/fk_list_cache.dart`、`fk_list_store.dart`、`fk_list_disk.dart` |
| **列表接口预加载（Page preload）** | 从服务端页游标顺序调用 `comics` / `comic_search`，按 comic id upsert；已收集行不重抓。 | `fk_list_cache.dart::_run/_fetchPage` |
| **列表图片预加载（Cover prefetch）** | 列表页数据到货后，后台把该页漫画的 3x4 封面抓进图片缓存 A；有并发上限、失败重试和失败重试按钮。 | `fk_list_cache.dart::_enqueueCovers/_pumpCovers` |
| **接口缓存 / 数据缓存** | 所有只读数据接口的 JSON 缓存（分类、列表接口、详情、章节、评论、周表等），存入 `jmcache.db` 的 `api_cache` 表。先返回缓存，过期后后台刷新。 | `lib/fk_ext/data/fk_data_cache.dart`、`lib/fk_ext/db/` |
| **固化缓存（Solidified）** | 缓存是用户的长期数据，**不会自动清理**；只有手动入口（缓存列表、数据缓存、图片缓存、标签管理等）才能删除。数据库备份按数量上限自动删除是用户配置的例外。 | 全局约定 |
| **会话快照（Session snapshot）** | 后台刷新只写数据库，本次运行的界面继续使用启动时的缓存快照；新数据下次启动才生效（显式强制刷新例外）。 | `fk_data_cache.dart::_refresh` |
| **图片缓存 A（Cache A）** | 前端维护的统一图片缓存，存解码前的原始图片字节，文件后缀 `.jmc`，带 `.nomedia`，系统相册不索引。 | `lib/fk_ext/images/fk_image_cache.dart` |
| **列表图片 / 详情图片** | A 缓存的子类：`data/list/` 放列表封面，`data/detail/` 放阅读页/详情相关页图。页图按**章节 id** 分目录。 | `FkImageCache._relativePathForKey` |
| **头像图片** | A 缓存中的 `data/avatar/`，按头像名称哈希命名。 | 同上 |
| **详情主数据（Album）** | 详情页主接口 `album` 的返回：简介、作者、标签、章节目录（`series`）、关联推荐等。详情页现在只展示简介/标签/章节。 | `lib/basic/methods.dart::album`、`comic_info_screen.dart` |
| **详情接口缓存** | `album`、`chapter`、`album_listing_date`、`find_view_log`（评论接口仍缓存但详情页不再调用）。写入 `api_cache` 时同一事务联动作品/章节/收藏/浏览记录快照。 | `methods.dart` 中 `_cachedEntity` / `FkDataCache` |
| **缓存列表（Cached comics）** | 个人中心里按漫画查看图片缓存与详情缓存、批量删除的页面；数据来自 `comic`/`comic_chapter` 表（旧 `data/fkImageCacheIndex.bin` 仅首次建库导入）。 | `lib/screens/cached_comics_screen.dart`、`fk_image_cache_index.dart` |
| **数据缓存页面** | 个人中心里查看/批量删除接口缓存和列表缓存的页面。 | `lib/screens/data_cache_screen.dart` |
| **浏览记录（View log）** | 本地记录“打开过详情页/读到哪一章哪一页”的数据；打开详情即记录，阅读器更新进度。存 `view_log` 表。 | `lib/fk_ext/local/fk_view_log.dart` |
| **本地收藏（Favorites）** | 游客模式下的本地收藏夹，存 `favorite_folder`/`favorite_item` 表，支持本地文件夹增删改。 | `lib/fk_ext/local/fk_local_favorites.dart` |
| **MY_TAG / 自定义标签** | 用户维护的搜索标签，首页排在原分类之前；点击走搜索接口。存 `my_tags` 表。 | `lib/fk_ext/local/fk_my_tags.dart`、`lib/screens/my_tag_screen.dart` |
| **搜索历史** | 本地持久化搜索记录，离线可见、可单条删除；存 `search_history` 表。 | `lib/fk_ext/search/fk_search_history.dart` |
| **下载快照** | 下载列表的本地快照，打开下载页先显示快照，再后台刷新；存 `downloads_snapshot` 表。 | `lib/fk_ext/local/fk_download_cache.dart` |
| **下载顺序** | 下载记录首次被看到的时间，用于列表按“入库时间倒序”稳定排序；存 `download_order` 表。 | `lib/fk_ext/local/fk_download_order.dart` |
| **数据库 / 备份** | `<主目录>/jmcache.db` 是运行期唯一数据源；`db/` 下保存 `jmcache-yyyyMMdd-HHmmss.db` 备份，启动时备份一次并按设置的间隔/上限滚动。 | `lib/fk_ext/db/fk_db.dart`、`fk_db_backup.dart` |
| **镜像（Mirror）** | 把后端下载目录里的图片复制进图片缓存 A（`data/detail/...jmc`），用于统一管理和离线读取；后端原文件仍保留。 | `FkImageCache.mirrorDownloadedAlbums/mirrorChapterPages` |
| **应用锁** | 网络异常样式的全屏遮罩；冷启动和后台超时后显示，双击 Wi-Fi 图标解锁。 | `lib/screens/components/app_lock_gate.dart`、`lib/configs/app_lock.dart` |
| **强制刷新** | 显式绕过缓存重新请求（下拉刷新、详情刷新等）；只有这种情况会立即替换本次会话内的数据。 | `FkDataCache.load(forceRefresh: true)` |

---

## 2. 缓存目录结构（主目录下）

```
<主目录>/
  jmcache.db                  SQLite 主库（运行期唯一数据源）
  jmcache.db-wal / -shm       WAL 伴随文件
  db/                         数据库备份 jmcache-yyyyMMdd-HHmmss.db
  lists/                      旧列表分页缓存（只读兼容）
  api_list/ api_detail/ api_other/   旧接口缓存（只读兼容）
  api_legacy/                 旧版接口缓存迁移目录（只读兼容）
  data/                       图片缓存 A 根目录（含 .nomedia）
    list/<漫画id>/3x4.jmc
    list/<漫画id>/square.jmc
    detail/<章节id>/<sha1(图片名)>.jmc
    avatar/<sha1(头像名)>.jmc
    other/<sha1(key)>.jmc
    fkImageCacheIndex.bin     旧缓存索引（首次建库导入，只读）
  favorites.bin               旧本地收藏（只读）
  my_tags.bin                 旧自定义标签（只读）
  search_history.bin          旧搜索历史（只读）
  view_log.bin                旧浏览记录（只读）
  downloads.bin               旧下载列表快照（只读）
  download_order.bin          旧下载入库顺序（只读）
```

约定：

- 运行期业务/接口数据只写 `jmcache.db`；旧 `.bin/.json` 不再写入，只作为首次建库或首次访问的导入来源，不删除。图片仍为 `.jmc`。
- 旧布局（`/JMC/<包名>/`、`/JMC/tmp/`、`/JMC/images/`、`.json/.jsonl`）启动时会一次性迁移到上述结构；迁移只移动、不删除。
- 主目录不可写时显式失败并上报，不静默回退其他目录。
- 主目录可在设置里独立选择；切换后立即生效，旧目录内容不迁移、不删除。

---

## 3. 行为变更总览

### 3.1 离线优先与缓存

- 所有只读接口走 `FkDataCache`：命中立即返回；过期后后台刷新**只写数据库**，本次会话保持快照，下次启动使用新数据（强制刷新例外）。
- 列表引擎只补缺失页，已缓存页不再重抓；全部缓存时不发请求。
- 列表页数据到货后自动预取封面到 `data/list`，并发数/重试次数可配置；调试弹窗展示成功/失败/进行中/待处理/总数/当前页，并可一键把失败项重新放入队列头部。
- 取消自动清理：启动不再执行 `runAutoCleanIfNeeded`；`cleanAllCache` 不再删除 `lists/`、`api_*`、`data/` 等固化数据。只有手动入口能删除。
- 图片缓存 A 不做容量/时间自动淘汰。

### 3.2 首页与搜索

- 排序固定为“最新”（后端 `sort_by=mr`），首页和搜索页都移除了排序按钮。
- 首页筛选顺序：MY_TAG 自定义标签在前，原分类在后；默认选中第一个 MY_TAG（没有则第一个分类）。MY_TAG 点击走 `comic_search`。
- 搜索历史本地保存并显示在搜索面板上方，可单条删除/清空；板块（`blocks`）建议保留。
- 搜索面板打开不再等待网络历史请求。

### 3.3 详情页

- 详情页只保留简介/标签/章节/阅读入口；**评论 Tab、推荐 Tab 已移除**，不再调用评论接口。
- `album`、`chapter`、`album_listing_date`、`find_view_log` 走详情接口缓存；`album` 主数据缓存 10 分钟，过期后台刷新。
- 打开详情页即写入本地浏览记录，并刷新“继续阅读”目标。

### 3.4 列表缓存弹窗（🐞）

- 控制页：按缓存页跳转；“状态”页展示列表、段、预加载、列表图片预加载进度、存储、最近请求。
- 数据页：接口缓存概况（已移除“清空数据缓存”按钮）。
- 支持“清除本列表缓存”“重新预加载”。

### 3.5 个人中心（书架）

- 菜单：收藏、观看记录、下载、缓存列表、标签管理、数据缓存、设置（预加载设置改名）、评论菜单已移除。
- **缓存列表**：按漫画显示封面/名称/ID、详情缓存时间与大小、已缓存图片数/总数、占用空间；点击进入详情，右上角进入清理模式，可全选/批量删除。
- **数据缓存**：列出接口缓存与列表缓存，显示名称、key、创建/更新时间、条目数、大小；支持全选/批量删除。
- **浏览记录**：本地数据；页面支持全选/批量删除，不再有“清除全部”按钮；右侧箭头进入详情。

### 3.6 下载与导入

- 下载列表先读 `downloads_snapshot` 表快照立即显示，再后台调用本地桥接接口 `all_downloads` 刷新；排序按 `download_order` 表首次入库时间倒序。
- 下载页轮询只在页面可见且 App 前台时进行；下载本身由 Android 前台服务/Rust 后端继续执行。
- 导入 `.jm.zip` / `.jmi` / 文件夹完成后，自动把导入图片镜像到 `data/detail/<章节id>/<sha>.jmc`。
- 直接下载完成的章节同样镜像到 A；阅读下载页时也会写入 A。
- 后端下载目录中的 `<id>/*.png` 仍保留，用于下载/导出/备份；A 是统一管理副本。

### 3.7 应用锁与设置

- 应用锁固定开启且固定“切后台立即锁定”：冷启动显示遮罩；离开前台（`inactive`）即盖上遮罩并强制出一帧，回前台超过设定秒数（默认 60 秒）保持锁定、间隔内回来自动解锁；双击 Wi-Fi 图标解锁；仅 UI 遮罩，不影响后台预加载/下载。
- “设置”包含：缓存主目录选择、后台锁定间隔（秒）、列表预加载页数、接口预加载间隔（秒）、图片预加载并发数、图片预加载重试次数；书架「设置」页新增“数据库”分组（定时备份间隔、备份数量上限、立即备份、备份列表、初始化）。应用锁开关与锁定方式入口已移除。
- 所有数字均为手动输入（带范围校验），没有下拉框。

### 3.8 更新检查

- 已禁用：启动自动检查、关于页手动检查、版本弹窗全部关闭；关于页只保留当前版本信息。
- 后台更新服务如已有已校验安装包仍可手动触发安装，但不会主动检查新版本。

### 3.9 构建与签名

- 包名 `act.fk.jmc`，应用名 `Termux FK`（图标为 Termux 风格），可与官方 `com.jmcomic3.yee` 及旧 FK `com.fk.jmcomic3` 共存。
- 正式签名文件：`android/jmcomic3-fk-release.jks` + `android/key.properties`（均已被 gitignore，务必自行备份）。
- 本地构建命令：
  - Android：`.\scripts\build_android_local.ps1 -NoDebugSign`
  - Windows：`.\scripts\run_windows_local.ps1 -NoRun`

---

## 4. 关键文件索引

| 功能 | 文件 |
| --- | --- |
| 缓存根解析/权限 | `lib/configs/fk_cache_root.dart`、`lib/fk_ext/fk_cache_root_monitor.dart`、`lib/fk_ext/fk_cache_root_access.dart` |
| 列表缓存/预加载 | `lib/fk_ext/list_cache/fk_list_cache.dart`、`fk_list_store.dart`、`fk_list_policy.dart` |
| 接口缓存 | `lib/fk_ext/data/fk_data_cache.dart`、`lib/fk_ext/db/fk_comic_repository.dart` |
| 数据库/备份/恢复/初始化 | `lib/fk_ext/db/fk_db.dart`、`fk_db_schema.dart`、`fk_db_backup.dart`、`fk_db_restore.dart`、`fk_db_init.dart`、`fk_db_settings.dart` |
| 图片缓存 A / 索引 | `lib/fk_ext/images/fk_image_cache.dart`、`fk_image_cache_index.dart` |
| 本地收藏/标签/浏览记录 | `lib/fk_ext/local/fk_local_favorites.dart`、`fk_my_tags.dart`、`fk_view_log.dart` |
| 搜索历史 | `lib/fk_ext/search/fk_search_history.dart` |
| 下载快照/顺序 | `lib/fk_ext/local/fk_download_cache.dart`、`fk_download_order.dart` |
| 缓存管理页面 | `lib/screens/cached_comics_screen.dart`、`data_cache_screen.dart`、`image_cache_screen.dart` |
| 设置 | `lib/screens/preload_settings_screen.dart`、`lib/configs/fk_preload_settings.dart`、`lib/configs/app_lock.dart` |
| 应用锁 | `lib/screens/components/app_lock_gate.dart` |
| 首页/搜索 | `lib/screens/browser_screen.dart`、`comic_search_screen.dart` |
| 详情 | `lib/screens/comic_info_screen.dart` |
| 迁移 | `lib/fk_ext/fk_migrate.dart` |

---

## 5. 已知限制与未完成项

1. **`.jm.zip` 前端解压**：zip 格式与条目命名由私有 Rust 后端定义，前端没有格式说明和 zip 解析依赖；当前只做“导入完成后镜像到 A”，无法在前端把 zip 条目直接解压成 A 文件。
2. **后端下载目录格式**：下载/导入图片仍会在下载目录生成 `<id>/*.png`；彻底改为 `data/detail` 单一副本需要后端配合。
3. **缓存主目录切换**：新目录从切换后立即生效，但旧目录的固化缓存不会自动迁移或删除。
4. **游客模式**：登录、评论发布、Pro 服务等依赖登录/网络的功能不可用或不受支持；收藏与浏览记录为本地实现。
5. **不自动清理**：长时间使用后缓存会持续增长，需要用户通过“缓存列表 / 数据缓存 / 图片缓存”手动清理。**例外**：数据库备份按设置的“备份数量上限”自动删除（先删无效备份，再删最旧有效备份）。
6. **更新检查关闭**：关于页不再显示最新版本/下载更新入口。
