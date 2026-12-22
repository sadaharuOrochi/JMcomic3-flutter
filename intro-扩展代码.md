# 扩展代码说明 —— 离线优先 / 固化缓存 / FK 分支

在 VIVO 的 originOS7 / Android 17 上运行

本文记录当前分支（包名 `act.fk.jmc`，应用名 `JMcomic3 FK`）的缓存架构、交互约定和修改指引，供后续 AI/开发者继续修改。项目整体结构见根目录 `intro.md`；术语表与变更清单见 `README-FK.md`。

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
| 列表缓存 | 浏览/搜索/MY_TAG 的分页数据，按列表身份分文件保存。 | `fk_ext/list_cache/fk_list_cache.dart` |
| 列表接口预加载 | 只服务当前列表：逐页调用 `comics` / `comic_search` 补齐分页；已缓存页不重抓。进入新列表/详情会停止旧任务。**当前列表未加载完成时会持续执行**：失败页原地重试，跑完一个窗口自动接着下一页，直到列表末尾或任务被暂停/停止。 | `fk_ext/list_cache/fk_list_cache.dart` `_run` |
| 更新检查 | 每次启动每个列表首次打开时，仅走网络拉第 1 页，比较旧缓存；有更新则提醒并向后补齐到与旧缓存重叠；新增条目的封面同时入队。 | 同上 `_checkListUpdates` |
| 列表图片预加载 | 只处理当前列表：扫描全部已缓存条目的缺失 3x4 封面，加上新页/更新页封面，带并发/重试/失败重试/重新扫描。 | 同上 `scanListCovers/_enqueueCovers/_pumpCovers` |
| 任务管理 | 列表页/详情页顶栏入口：查看预加载任务（数据/图片进度、继续/暂停预加载、刷新列表）与空闲任务（收藏列表、需要/本次/失败、开始/暂停、进度条）。列表数据预加载不再提供“重试数据预加载”，未完成会持续执行；可手动暂停，暂停后不再请求或写入文件。 | `fk_ext/tasks/fk_task_manager*.dart` |
| 空闲任务 | 只预加载收藏的详情图片；没有预加载任务在执行或应用切后台时自动运行；每本收藏显示需要/本次加载/失败 + 绿/红进度条，支持开始、暂停；开始不改变列表顺序。「刷新统计」只重新测量磁盘上已缓存的图片数量并原地更新统计，不清除详情接口缓存、不重扫详情数据。 | `fk_ext/images/fk_idle_backfill.dart` |
| 屏蔽 | 列表长按封面永久屏蔽，写入 `block.bin`；列表/浏览记录/详情缓存均过滤。 | `fk_ext/local/fk_block_list.dart` |
| 接口缓存 / 数据缓存 | 只读数据接口 JSON 落盘缓存，分 `api_list` / `api_detail` / `api_other`。 | `fk_ext/data/fk_data_cache.dart` |
| 固化缓存 | **所有数据缓存与图片缓存都是重要的固化用户数据**：不自动淘汰、不因刷新统计/重试而删除；会话内保持快照，后台刷新只写磁盘，下次启动生效（强制刷新例外）。只能由用户在缓存管理或图片缓存页手动删除。 | 同上 `_refresh` |
| 图片缓存 A | 统一图片缓存，存解码前字节，后缀 `.jmc`，带 `.nomedia`；`data/list` 列表封面、`data/detail` 页图、`data/avatar` 头像。 | `fk_ext/images/fk_image_cache.dart` |
| 缓存列表 / 详情缓存 | 按漫画统计图片/详情缓存并批量删除；索引 `data/fkImageCacheIndex.bin`。 | `fk_ext/images/fk_image_cache_index.dart` |
| 浏览记录 | 本地历史，打开详情即记录，阅读器更新页码；`view_log.bin`。浏览记录页与收藏列表同一网格布局，封面显示收藏角标；长按条目只弹出「删除记录」，顶栏提供批量删除；条目数据携带 `image_count` 图片数量字段。 | `fk_ext/local/fk_view_log.dart` |
| 本地收藏 | 游客收藏夹，`favorites.bin`。 | `fk_ext/local/fk_local_favorites.dart` |
| MY_TAG | 自定义标签，默认插在系统分类前，位置可配；点击走搜索接口；`my_tags.bin`。 | `fk_ext/local/fk_my_tags.dart`、`configs/my_tag_insert_index.dart` |
| 搜索历史 | 本地历史，离线可用；“板块”仍来自 `categories` 的 `blocks`。 | `fk_ext/search/fk_search_history.dart` |
| 下载快照 / 顺序 | 下载列表先读快照，再后台刷新；顺序按首次入库时间倒序。 | `fk_ext/local/fk_download_cache.dart`、`fk_download_order.dart` |
| 镜像 | 把后端下载目录里的图片复制进 A 的 `data/detail`（后端原文件保留）。 | `FkImageCache.mirrorDownloadedAlbums/mirrorChapterPages` |
| 应用锁 | 网络异常样式遮罩；支持“激活时检查”和“切后台立即锁定”两种模式，双击 Wi-Fi 解锁。 | `screens/components/app_lock_gate.dart`、`configs/app_lock.dart` |

---

## 2. 目录结构

```
<主目录>/
  lists/                      列表分页：<md5>.bin（内容 JSONL）
  api_list/                   列表类接口：<md5>.bin
  api_detail/                 详情类接口：<md5>.bin
  api_other/                  其他接口：<md5>.bin
  api_legacy/                 旧接口缓存迁移兼容
  data/                       图片缓存 A
    list/<漫画id>/3x4.jmc
    list/<漫画id>/square.jmc
    detail/<章节id>/<sha1(图片名)>.jmc
    avatar/<sha1(头像名)>.jmc
    other/<sha1(key)>.jmc
    fkImageCacheIndex.bin
  favorites.bin
  block.bin                  永久屏蔽的漫画 id（每行一个）
  my_tags.bin
  search_history.bin
  view_log.bin
  downloads.bin
  download_order.bin
```

- 数据文件一律 `.bin`（内容 JSON），图片 `.jmc`。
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
| `fk_cache_transfer.dart` | 设置页/预加载设置“导入数据 / 导出数据”：整树复制并覆盖同名文件，开始/每秒进度/结束 toast；失败报真实 path/error/location/stack。 |
| `fk_migrate.dart` | 旧布局 / 旧下载根 / home 回退目录迁移；使用全局 `resolveFkCacheRoot()` 结果，不可写则跳过并记日志。 |
| `list_cache/fk_list_identity.dart` | 列表身份（browse/search + slug/query + sort）、key、文件名、label。 |
| `list_cache/fk_list_entry.dart` | `rank + ComicSimple json`。 |
| `list_cache/fk_list_segment.dart` | 连续 rank 段、merge。 |
| `list_cache/fk_list_policy.dart` | 常量、`FkPreloadState`（含请求开始时间/当前请求页）、`FkRequestLogEntry`。 |
| `list_cache/fk_list_disk.dart` | `lists/<md5>.bin` 读写、旧文件兼容、`fileSize`；`_resolve` 走全局 `probeFkCacheRootCandidate`（override）/ `resolveFkCacheRoot`，失败走 `reportFkCacheRootFailure`，`resetAll` 先 `invalidateFkCacheRoot` 再逐个 `resetResolution`。 |
| `list_cache/fk_list_store.dart` | 槽位、段合并、`readRange`、`cachedPages`、`pages`、索引持久化。 |
| `list_cache/fk_list_cache.dart` | 唯一入口：`page/ensurePreload/retryPreload/continuePreload/invalidate/clearAll`；当前列表的更新检查、数据预加载、缺失/新增封面预加载与统计；切换列表 `startForeground/stopForeground`。 |
| `list_cache/fk_list_debug.dart` | 🐞 调试弹窗（控制/状态/数据）。 |
| `list_cache/fk_list_debug_button.dart` | 显示当前页码 + 预加载旋转边框；列表页入口已移到顶部导航栏。 |
| `tasks/fk_task_manager.dart` | 预加载任务协调：列表/详情互斥、详情章节图片预加载、详情数据/图片进度与失败重试。 |
| `tasks/fk_task_manager_dialog.dart` | 任务管理弹窗：预加载任务进度/继续/暂停 + 空闲任务收藏列表/开始暂停/优先执行。 |
| `tasks/fk_task_manager_button.dart` | 列表页/详情页顶栏任务管理图标（运行中显示圆点）。 |
| `data/fk_data_cache.dart` | 接口缓存（`api_*`）、会话快照、前缀删除、统计；目录走 `resolveFkCacheSubdirectory('data')`，写入/建目录失败上报真实原因。 |
| `images/fk_image_cache.dart` | A 缓存、分目录、`.nomedia`、下载镜像、失败重试；根走 `resolveFkCacheSubdirectory('data')` / `probeFkCacheRootCandidate(override)`，不再自行写 `.fk_image_probe`。 |
| `images/fk_image_activity.dart` | 前台页图/详情图下载计数，供空闲任务判断“是否空闲”。 |
| `images/fk_idle_backfill.dart` | 空闲任务：只补收藏的详情图片；没有预加载任务或切后台时运行，支持暂停/开始/优先、逐收藏统计。 |
| `images/fk_image_cache_index.dart` | 按漫画缓存索引与批量删除。 |
| `local/fk_local_favorites.dart` | 本地收藏文件夹/条目。 |
| `local/fk_block_list.dart` | 永久屏蔽列表（`block.bin`，每行一个 id），过滤列表/浏览记录/详情缓存。 |
| `local/fk_my_tags.dart` | MY_TAG。 |
| `local/fk_view_log.dart` | 本地浏览记录。 |
| `local/fk_download_cache.dart` | 下载列表快照。 |
| `local/fk_download_order.dart` | 下载首次入库时间排序。 |
| `search/fk_search_history.dart` | 搜索历史本地化。 |

关键 UI/配置：

- `screens/app_screen.dart`：主框架；系统返回键不退出应用（非首页 Tab 先回首页，首页不再弹任何提示），子页面返回键正常返回。
- `screens/browser_screen.dart`：首页，MY_TAG 优先、排序固定最新。
- `screens/comic_search_screen.dart`：搜索，排序固定最新。
- `screens/comic_info_screen.dart`：统一详情页（搜索/下载记录共用）。
- `screens/detail_image_viewer_screen.dart`：详情图片全屏查看（与详情页同键取图）。
- `screens/components/comic_pager.dart`：流式分页器、跳页、连续补页、顶部状态两行。
- `screens/components/comic_detail_header.dart`：标签全展开、简介限高+展开。
- 列表收藏标记：网格模式封面右上角红色书签；信息模式卡片标题下红色「已收藏」；收藏变化即时刷新。**收藏列表**例外：网格右上角改为显示图片数量（`19P`/`--P`），信息模式改为图片数量行；数量写入列表数据的 `ComicSimple.image_count` 字段，列表直接读取该值，不再逐卡片异步查询/水合。浏览记录仍显示收藏角标，但数据同样携带 `image_count`。
- `screens/cache_management_screen.dart`：缓存管理三标签页。
- `screens/preload_settings_screen.dart`：书架「设置」页（导入数据/导出数据、缓存主目录、缓存目录调试弹窗、预加载、图片并发等）；详情图片大小选项已从该页隐藏。切换目录走全局写入探测，失败不保存。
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
     ├─ 命中：readRange → InnerComicPage(sourceTag 缓存/预加载)
     └─ 未命中：ensurePreload(fromPage: page) → _waitForPage
          _run：从 fromPage 或第一个缺失页开始，逐页 _fetchPage
                （成功间隔 fkPreloadIntervalSeconds 默认 10s，失败重试 fkPreloadRetryIntervalSeconds 默认 3s）
              → store.ingest → 封面预取 → 睡眠
```

- 已缓存页不再重抓；全部缓存时 `_run` 直接结束（但会把窗口内缓存页的封面补入队列）。
- 主目录未授权时：不再出现 “Error, tap to retry” 卡片；分页器每秒检查一次缓存目录权限并自动重试第 1 页，恢复后自动加载，无需点击。
- 收藏列表图片数量：构建列表页时把已知总数写入 `ComicSimple.imageCount`（后备读取 `FkComicImageCounts.totalOf`），网格/信息模式直接使用；未知时后台批量水合详情缓存，水合完成后刷新，不再在每个卡片 build 中触发异步查询。仍未知才显示 `--P`。
- 收藏列表列数独立（`favorites_column_number`），与浏览/搜索页的 `pager_column_number` 互不影响，收藏页顶栏提供列数选择。
- 滚动到新页时 `page()` 把请求页传给引擎，突破“只预加载 20 页”的限制。
- 当前列表的预加载会持续执行：失败页在原地按“失败重试间隔”重试，完成一个窗口后自动继续下一页，直到列表末尾或任务被暂停/停止；“重试数据预加载”按钮已移除。任务管理可手动「暂停预加载」：暂停会取消在途请求，之后不再自动补页或写入文件，避免强制退出时损坏缓存文件。
- 跳页：目标页不在列表则加载并按页码排序插入；跳转期间暂停自动补页；滚动时优先补“当前可见页+1”的空缺页。
- “继续预加载”与“刷新列表”已从 🐞 调试弹窗迁移到任务管理弹窗的列表数据预加载区域。「继续预加载」从当前最高已缓存页之后开始；「刷新列表」**不清缓存**，只让分页器丢弃当前已显示的图片块，再用现有缓存重新加载第 1 页；无确认弹窗。调试弹窗只保留「清除缓存」。

### 4.2 更新检查

- 每个列表每启动首次打开触发一次（`FkListCache._updateChecked`）。
- 用 `methods.comicsFresh` / `comicSearchFresh` 仅走网络取第 1 页，和旧缓存 ID 比较。
- 无差异：记录 `noUpdate`；有差异：toast「列表有更新，正在补齐缓存…」，从第 1 页继续拉取并写入缓存，直到出现旧缓存首条 ID，再 toast「列表更新已补齐到原缓存」。
- 状态在 `FkUpdateCheckState`：阶段、起止时间、已补页数、是否更新、错误。

### 4.3 列表封面预取（当前列表）

- 进入列表即调用 `FkListCache.startForeground(identity)`：取消其他列表的页任务与封面队列，扫描当前列表最多 3000 条已缓存条目，只把缺失的 3x4 封面入队。
- 每页 ingest（数据预加载/更新检查补齐）后把该页封面加入队列；`page()` 每次返回可视页时也补齐该页未缓存的封面；已屏蔽条目不入队。
- 按“图片预加载并发数”消费；失败按“重试次数”重试，最终失败计入当前列表的失败集合。切换列表时正在下载的封面会自然结束，但不会再取旧列表的新任务。
- 任务管理弹窗显示当前列表的：条目数、已缓存、缺失、本次新增、失败、待处理、进行中、是否扫描中；提供“重试失败图片”和“重新扫描缺失”。
- 调试弹窗“状态”保留同样的当前列表图片统计与重试入口。

### 4.3.1 任务管理（预加载 / 空闲）

- 预加载任务同一时间只有一个：当前列表或当前详情。进入新列表 `startListTask`、进入详情 `enterDetailTask`、切章节 `prepareDetailChapter` 都会停止旧任务。
- 列表预加载包含：更新检查、分页数据、当前列表缺失封面、新页/更新页封面。详情预加载包含：章节数据状态 + 该章节全部图片。
- 详情图片预加载由 `FkTaskManager` 串行执行：先扫描 cache A/本地下载文件，只下载缺失图片；失败可重试。详情网格和查看器只读缓存/本地文件，**不会自动下载**。
- 空闲任务只处理收藏的详情图片。三种模式（顶栏按钮循环切换）：**自动**（原逻辑：没有预加载任务在执行或应用在后台时运行）、**常驻**（不再检查空闲状态，只要缓存目录可写就运行）、**暂停**。当前模式持久化在 `fkIdleMode`，重启后保持；从暂停恢复时会重新完整计算任务列表，算好后再上屏。切换模式时不会隐藏空闲任务列表。
- 空闲任务弹窗：每行标题前是 3x4 封面缩略图和 `[19P]` 总图片数（未知时 `[--P]`），随后是标题、总数/需要/本次/失败统计，以及按总图片数为长度的进度条（已缓存绿色、失败红色、剩余灰色）；点击文字进入对应详情页。每行“开始”立即执行该收藏但**不改变列表顺序**，且只重置任务统计、复用详情接口缓存（不清除 album/chapter 缓存）。失败/中途让出后再次处理会重新统计剩余缺失。
- 空闲任务按顺序跑完一轮后，若仍有未完成或加载失败的条目，会等待约 5 秒后重新开始，直到所有收藏的图片全部加载完成。
- 空闲任务计算加速：若某收藏的已知总数 ≤ `FkImageCacheIndex.preloadedOf`（详情页记录的已预加载张数），直接判定为已完整缓存，跳过 album/chapter 扫描；扫描过程中也会按章节回写已缓存张数。空闲任务弹窗的「刷新统计」只对所有收藏重新按磁盘实际文件计算已预加载数量并原地更新统计，**不清除详情接口缓存、不重扫详情数据**。自动模式正在计算/加载时也可随时切换到常驻或暂停。
- 详情页图片预加载完成后若仍有失败图片，会自动每隔约 5 秒重新预加载，直到本章图片全部缓存；任务管理不再显示“重试失败图片”按钮。
- 列表页/详情页顶栏任务管理图标：运行中显示小圆点；列表页调试按钮也移到顶栏，尺寸与其他图标一致。
- 任务管理·列表页：
  - 数据预加载：进度条（已处理页/目标页，红色为失败页），按钮顺序「检查更新 / 继续预加载 / 暂停预加载 / 刷新列表」；「检查更新」无视“每启动一次”的默认限制重新比较首屏并补齐。未完成会持续执行，不再提供“重试数据预加载”。
  - 收藏列表顶栏也提供任务管理图标（无列表预加载身份时展示空闲任务）。
  - 书架（个人中心）顶栏已移除发电/Pro 图标；游客模式/登录区保留。
  - 图片预加载：进度条（分母是**本次需要加载的图片数** = 已完成+失败+待处理+进行中），按钮「失败重试 / 重新加载」（重新加载即重新扫描缺失）。
- 任务管理·空闲任务：**始终列出全部收藏**（包括启动前就已完整缓存的），切换自动/常驻/暂停时列表不会消失；每行显示进度与状态。

- “已加载 x/y 页 · 已加载 x/y 项”右侧有展开/收起按钮，状态持久化 `fkPagerStatusExpanded`，所有流式列表生效。
- 展开后两行：
  - 更新检查：请求中/补齐中/无更新/已重叠/失败 + 耗时 + 页数；
  - 预加载：请求页+耗时、休眠倒计时、成功/失败/剩余、停止原因。
- 展开时每秒刷新。

### 4.5 接口缓存

- 所有只读接口通过 `FkDataCache.load`：有缓存立即返回；过期后台刷新**只写磁盘**，当前会话不替换（`forceRefresh` 例外）。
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
- 顶部：已下载隐藏下载图标；收藏红色高亮。
- 标签全部展开；简介 3 行 + 展开。
- 无评论/推荐 Tab；移除旧章节列表块。
- 多章节显示横向章节选择，下方显示所选章节图片网格；下载过的章节优先本地文件。
- 点击网格图片进入 `DetailImageViewerScreen` 全屏查看：`SafeArea + PageView + InteractiveViewer`，`SizedBox.expand + BoxFit.contain` 按比例占满可视区域，避开系统导航栏；左右翻页、双指缩放（放大后可平移），按详情页同键（章节 id + 图片名 + 本地路径）取图。
- 大图模式（每行 1 张）：按图片真实宽高比满宽显示，`BoxFit.contain` 不裁切；通过 `onTrueSize` 记录尺寸。
- **详情页图片只能由预加载任务下载**：`JMPageImage(cacheOnly: true)` 与查看器只查 cache A / 本地下载文件；缺失时显示“等待预加载”占位，任务进度变化后自动重试查缓存。禁止网格/查看器自行请求图片接口。
- 进入详情由 `FkTaskManager.enterDetailTask` 接管；章节数据到货后调用 `updateDetailChapter`，先统计已缓存，再串行下载剩余图片并写入 A `data/detail/<章节id>/<sha>.jmc`。切章/离开详情会取消旧任务。
- 底部：图片大小切换（大1 / 中图每行数 / 小图每行数）、开始/继续阅读。详情预加载进度移到顶栏，统一显示“已缓存数量/总数量”；失败图片由任务管理器自动重新预加载直到加载完成，因此顶栏和任务管理都不显示重试按钮。
- 顶栏任务管理图标可查看详情数据/图片进度；失败图片自动重新预加载，不再提供手动重试按钮。
- 详情页数据缓存额外记录“已预加载图片数量”：`FkImageCacheIndex` 按 `chapters[].cached` 保存每章已缓存张数，详情章节加载完成/预加载结束后自动按磁盘实际文件重算；顶栏「刷新预加载数量」按钮（`Icons.cached`）可重新测量本漫画全部章节并提示总数。
- 收藏按钮不再等待 album 接口：本地 guest 收藏可直接用 `simple`/最小 payload 写入，album 返回后再补全元数据。
- 阅读器批量预加载也使用章节 id（与详情页一致），避免写入错误的 A 缓存键；阅读器不受详情页“禁止自动下载”限制。

### 4.8 阅读页

- 进入即顺序预加载本章全部图片；右上悬浮窗显示剩余/失败重试；离开停止。
- 章节数据优先命中 `api_detail` 缓存；详情页会预热初始章节。

### 4.9 下载 / 导入

- 下载列表先显示 `downloads.bin` 快照，再后台 `all_downloads` 刷新并回写；排序按 `download_order.bin` 首次入库时间倒序。
- 轮询只在页面可见且前台运行；下载服务本身在后台继续。
- 导入 `.jm.zip/.jmi/文件夹` 后自动镜像到 A；直接下载完成的章节也会镜像。

### 4.10 本地数据

- 收藏、浏览记录：变更立即落盘，无防抖。浏览记录页使用与收藏列表相同的网格布局并显示收藏角标；长按图片只显示「删除记录」一个菜单，确认后删除该条历史；顶栏提供批量删除（多选后一次性删除）。
- 屏蔽：列表长按封面 → 确认 → 写入 `block.bin`（每行一个 id），立即从当前列表移除；之后列表 `FkListCache.page`、浏览记录 `FkViewLog.all`、详情缓存 `FkImageCacheIndex.buildList` 都过滤该 id，应用内不提供屏蔽管理入口。
- 初始化自愈：收藏通过 `methods.favorites` 开页时 `await init()`；浏览记录页打开即 `init()` 并显示加载态（避免依赖启动时那一次读取）；标签在首页/标签管理打开时重试 `init()`；权限监控在根可写时自动 reload 尚未加载的 store。`my_tags.bin` 读取失败只提示、不覆盖原文件。
- 搜索历史：本地优先展示，后台合并后端历史；长按单条删除。
- MY_TAG：默认在系统分类前；`fkMyTagInsertIndex` 可指定插在第几个系统分类之前（0=第一个前，1=第二个前），点击走 `comic_search`；标签管理可增删改。
- 启动迁移会从旧下载根 / home 回退根恢复这些文件。

### 4.11 应用锁

- 设置：开关（`fkAppLockEnabled`，默认开）、方式（`fkLockMode`: `resume` / `background`）、后台间隔秒（`fkLockBackgroundSeconds`，默认 60）。
- `resume`：回前台时后台时长 ≥ 间隔才锁。
- `background`：切后台立即锁；间隔内回来自动解锁，超过保持锁定。
- 冷启动首次显示；双击 Wi-Fi 图标解锁；仅 UI 遮罩，不影响预加载/下载。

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
| 应用锁 | `fkAppLockEnabled` | true |
| 锁定方式 | `fkLockMode` | `resume` |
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

数字项均为手动输入（范围校验）。设置页按分组显示；「缓存主目录」与「缓存目录异常调试弹窗」位于书架「设置」页顶部的「缓存目录」分组（`preload_settings_screen.dart`），顶栏齿轮设置页不再包含这两项。

---

## 6. 调试弹窗（🐞）与任务管理

- 入口：列表页（浏览/搜索）顶部导航栏的页码圆环；详情页顶栏是任务管理图标。调试弹窗不再放在分类栏。
- 控制：缓存页方框跳页；底部只保留「清除缓存」。页码方框中只要该页有已收藏作品就整格红色高亮。“继续预加载 / 刷新列表”已迁移到任务管理弹窗。
- 状态：列表信息、段、预加载、当前列表图片（缺失/已缓存/本次新增/失败/进行中/待处理 + 重试/重新扫描）、空闲任务（收藏完成数、本次图片、失败、耗时、等待原因）、存储、最近请求。
- 数据：接口缓存概况（无清空按钮）。
- 任务管理弹窗：预加载任务（列表数据/图片或详情数据/图片的进度；列表支持继续/暂停/刷新）与空闲任务（收藏列表、需要/本次/失败、绿/红进度条、开始/暂停、点击文字进详情）。
- 调试弹窗开关（书架·设置「缓存目录异常调试弹窗」）：开 = 缓存目录错误用可复制诊断弹窗（路径 / 代码定位 / 错误明细 / 堆栈）；关（默认）= 顶层 toast。

---

## 7. 已知边界

- 更新检查仅比较第 1 页；旧缓存首条被删除时可能找不到重叠页，最多补 20 页后标记失败。
- 后端下载目录仍保留原图；`.jm.zip` 前端不解压（格式由 Rust 私有后端定义）。
- 纯在线漫画的“图片总数”在缓存管理中未知时只显示已缓存数量。
- 游客模式不支持登录/评论发布/Pro 服务；评论与推荐在详情页已移除。
- 应用版本更新检查已全局禁用，关于页不再显示更新入口（列表“更新检查”仍正常工作）。
- 缓存固化：不会自动清理，长期使用需手动清理。屏蔽 `block.bin` 也没有应用内管理入口，需要手动编辑文件删除 id。
- SAF 持久授权只保证 `content://` tree URI 可用；应用实际用 `dart:io` 访问文件路径，`MANAGE_EXTERNAL_STORAGE` 仍保留在 `AndroidManifest.xml` 但前端不再主动申请。所选目录不可写时由真实写入探针拦截并上报真实错误，不再误报“缓存目录已更新”；`AndroidManifest.xml` 未改动。
- 预加载任务只覆盖当前列表/当前详情：离开列表或详情立即停止旧任务；其他列表不会再被后台补封面（之前空闲任务的全列表封面补全已移除）。
- 空闲任务只补收藏的详情图片，且没有生命周期暂停：应用切后台后只要进程还活着就继续；系统杀死进程后停止，下次启动重新扫描（已有图片会跳过）。
- 空闲任务统计的“本次加载”在收藏被中断后重新处理时会从本轮重新计数；已下载图片不会重复下载。

---

## 8. 校验与构建

```powershell
# 静态检查（有 Flutter SDK 时）
flutter analyze --no-pub --no-fatal-infos lib

# Windows
.\scripts\run_windows_local.ps1 -NoRun

# Android（无 Rust 源码，使用预编译 jniLibs；正式签名）
.\scripts\build_android_local.ps1 -NoDebugSign
```

产物：

- Windows：`dist/windows-local/jmcomic3.exe`
- Android：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`，常用副本 `dist/android-local/JMcomic3FK-arm64-v8a-release.apk`
- 包名 `act.fk.jmc`（Kotlin namespace 仍是 `com.jmcomic3.yee`），签名材料 `android/jmcomic3-fk-release.jks` + `android/key.properties`（自行备份，勿提交）。
