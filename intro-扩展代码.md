# 扩展代码说明 —— 离线优先 / 固化缓存 / FK 分支

本文记录当前分支（包名 `com.fk.jmcomic3`，应用名 `JMcomic3 FK`）的缓存架构、交互约定和修改指引，供后续 AI/开发者继续修改。项目整体结构见根目录 `intro.md`；术语表与变更清单见 `README-FK.md`。

- 适用范围：浏览页、搜索页、详情页、阅读页、下载列表、个人中心、设置、应用锁。
- 约束：
  - 所有网络请求仍只走 `MethodChannel('methods')`（经 `lib/basic/methods.dart`）。
  - UI 一律 `package:material_ui/material_ui.dart`（`legacy_material_boundary.dart` 除外）。
  - 缓存是**固化用户数据**：不自动清理，只能手动删除。
  - 当前为游客模式：不登录、不走登录接口；收藏/浏览记录等本地实现。

---

## 1. 核心概念

| 术语 | 含义 | 入口 |
| --- | --- | --- |
| 主目录 / 缓存主目录 | 全部缓存的根。默认 Android `/storage/emulated/0/-/JMC`，Windows `d:/script/data/JMC`。设置里可选路径，**与下载目录解耦**。 | `configs/fk_cache_root.dart`、`fk_ext/list_cache/fk_list_disk.dart` |
| 下载目录 | 后端下载/导出/备份目录，由“下载目录”设置控制，不决定缓存位置。 | `configs/download_and_export_to.dart` |
| 列表缓存 | 浏览/搜索/MY_TAG 的分页数据，按列表身份分文件保存。 | `fk_ext/list_cache/fk_list_cache.dart` |
| 列表接口预加载 | 后台逐页调用 `comics` / `comic_search` 补齐分页；已缓存页不重抓。 | 同上 `_run` |
| 更新检查 | 每次启动每个列表首次打开时，仅走网络拉第 1 页，比较旧缓存；有更新则提醒并向后补齐到与旧缓存重叠。 | 同上 `_checkListUpdates` |
| 列表图片预加载 | 页数据到货后后台缓存 3x4 封面，带并发/重试/失败重试按钮。 | 同上 `_enqueueCovers/_pumpCovers` |
| 接口缓存 / 数据缓存 | 只读数据接口 JSON 落盘缓存，分 `api_list` / `api_detail` / `api_other`。 | `fk_ext/data/fk_data_cache.dart` |
| 固化缓存 | 不自动淘汰；会话内保持快照，后台刷新只写磁盘，下次启动生效（强制刷新例外）。 | 同上 `_refresh` |
| 图片缓存 A | 统一图片缓存，存解码前字节，后缀 `.jmc`，带 `.nomedia`；`data/list` 列表封面、`data/detail` 页图、`data/avatar` 头像。 | `fk_ext/images/fk_image_cache.dart` |
| 缓存列表 / 详情缓存 | 按漫画统计图片/详情缓存并批量删除；索引 `data/fkImageCacheIndex.bin`。 | `fk_ext/images/fk_image_cache_index.dart` |
| 浏览记录 | 本地历史，打开详情即记录，阅读器更新页码；`view_log.bin`。 | `fk_ext/local/fk_view_log.dart` |
| 本地收藏 | 游客收藏夹，`favorites.bin`。 | `fk_ext/local/fk_local_favorites.dart` |
| MY_TAG | 自定义标签，首页排在最前，点击走搜索接口；`my_tags.bin`。 | `fk_ext/local/fk_my_tags.dart` |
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
  my_tags.bin
  search_history.bin
  view_log.bin
  downloads.bin
  download_order.bin
```

- 数据文件一律 `.bin`（内容 JSON），图片 `.jmc`。
- 旧布局（`/JMC/<包名>/`、`/JMC/tmp`、`/JMC/images`、`.json/.jsonl`）启动时迁移；迁移只移动不删除。
- 主目录不可写：先申请存储权限，仍失败才回退应用私有 `/JMC`。
- 设置切换主目录：保存 `fkCacheRoot` 后调用 `FkListDisk.resetAll()`、`FkImageCache.resetRoot()`、`FkDataCache.resetRoot()`，立即生效；旧目录内容不迁移、不删除。

---

## 3. 文件职责（`lib/fk_ext/`）

| 文件 | 职责 |
| --- | --- |
| `fk_flags.dart` | `fkGuestOnly = true`，游客模式开关。 |
| `fk_storage.dart` | Android 存储权限申请。 |
| `fk_migrate.dart` | 旧布局 / 旧下载根 / home 回退目录迁移。 |
| `list_cache/fk_list_identity.dart` | 列表身份（browse/search + slug/query + sort）、key、文件名、label。 |
| `list_cache/fk_list_entry.dart` | `rank + ComicSimple json`。 |
| `list_cache/fk_list_segment.dart` | 连续 rank 段、merge。 |
| `list_cache/fk_list_policy.dart` | 常量、`FkPreloadState`（含请求开始时间/当前请求页）、`FkRequestLogEntry`。 |
| `list_cache/fk_list_disk.dart` | `lists/<md5>.bin` 读写、旧文件兼容、`fileSize`、主目录解析。 |
| `list_cache/fk_list_store.dart` | 槽位、段合并、`readRange`、`cachedPages`、`pages`、索引持久化。 |
| `list_cache/fk_list_cache.dart` | 唯一入口：`page/ensurePreload/continuePreload/invalidate/clearAll`；更新检查、封面预取、状态。 |
| `list_cache/fk_list_debug.dart` | 🐞 调试弹窗（控制/状态/数据）。 |
| `list_cache/fk_list_debug_button.dart` | 显示当前页码 + 预加载旋转边框。 |
| `data/fk_data_cache.dart` | 接口缓存（`api_*`）、会话快照、前缀删除、统计。 |
| `images/fk_image_cache.dart` | A 缓存、分目录、`.nomedia`、下载镜像、失败重试。 |
| `images/fk_image_cache_index.dart` | 按漫画缓存索引与批量删除。 |
| `local/fk_local_favorites.dart` | 本地收藏文件夹/条目。 |
| `local/fk_my_tags.dart` | MY_TAG。 |
| `local/fk_view_log.dart` | 本地浏览记录。 |
| `local/fk_download_cache.dart` | 下载列表快照。 |
| `local/fk_download_order.dart` | 下载首次入库时间排序。 |
| `search/fk_search_history.dart` | 搜索历史本地化。 |

关键 UI/配置：

- `screens/browser_screen.dart`：首页，MY_TAG 优先、排序固定最新。
- `screens/comic_search_screen.dart`：搜索，排序固定最新。
- `screens/comic_info_screen.dart`：统一详情页（搜索/下载记录共用）。
- `screens/components/comic_pager.dart`：流式分页器、跳页、连续补页、顶部状态两行。
- `screens/components/comic_detail_header.dart`：标签全展开、简介限高+展开。
- `screens/cache_management_screen.dart`：缓存管理三标签页。
- `screens/preload_settings_screen.dart`：设置（缓存目录/应用锁/预加载/图片大小）。
- `screens/components/app_lock_gate.dart`：应用锁遮罩。

---

## 4. 数据流与关键行为

### 4.1 列表缓存 / 预加载

```
Browser/Search ComicPager
  → FkListCache.page(identity, page)
     ├─ 命中：readRange → InnerComicPage(sourceTag 缓存/预加载)
     └─ 未命中：ensurePreload(fromPage: page) → _waitForPage
          _run：从 fromPage 或第一个缺失页开始，逐页 _fetchPage（10s 间隔可配）
              → store.ingest → 封面预取 → 睡眠
```

- 已缓存页不再重抓；全部缓存时 `_run` 直接结束。
- 滚动到新页时 `page()` 把请求页传给引擎，突破“只预加载 20 页”的限制。
- “继续预加载”从连续已缓存页之后开始。
- 跳页：目标页不在列表则加载并按页码排序插入；跳转期间暂停自动补页；滚动时优先补“当前可见页+1”的空缺页。

### 4.2 更新检查

- 每个列表每启动首次打开触发一次（`FkListCache._updateChecked`）。
- 用 `methods.comicsFresh` / `comicSearchFresh` 仅走网络取第 1 页，和旧缓存 ID 比较。
- 无差异：记录 `noUpdate`；有差异：toast「列表有更新，正在补齐缓存…」，从第 1 页继续拉取并写入缓存，直到出现旧缓存首条 ID，再 toast「列表更新已补齐到原缓存」。
- 状态在 `FkUpdateCheckState`：阶段、起止时间、已补页数、是否更新、错误。

### 4.3 列表封面预取

- 每页 ingest 后把 3x4 封面加入队列，按“图片预加载并发数”消费；失败按“重试次数”重试，最终失败计入失败集合。
- 调试弹窗“状态”显示成功/失败/进行中/待处理/总数/当前页，并可一键把失败项重新入队头部。

### 4.4 顶部状态区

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
- 下载完成/导入完成/阅读下载页时，镜像到 `data/detail/<章节id>/<sha>.jmc`。
- 后端下载目录的 `<id>/*.png` 仍保留（下载/导出/备份需要）；前端无法安全搬移。
- A 不自动淘汰；缓存管理/图片缓存页手动删除。

### 4.7 详情页

- 搜索列表与下载记录都进入 `ComicInfoScreen`。
- 顶部：已下载隐藏下载图标；收藏红色高亮。
- 标签全部展开；简介 3 行 + 展开。
- 无评论/推荐 Tab；移除旧章节列表块。
- 多章节显示横向章节选择，下方显示所选章节图片网格；下载过的章节优先本地文件。
- 底部：图片大小切换（大1/中3/小5，配置 `fkDetailImageColumns`）、开始/继续阅读、预加载状态（剩余/失败重试/总数）。
- 进入详情即预加载所选章节全部图片；切章/离开取消。

### 4.8 阅读页

- 进入即顺序预加载本章全部图片；右上悬浮窗显示剩余/失败重试；离开停止。
- 章节数据优先命中 `api_detail` 缓存；详情页会预热初始章节。

### 4.9 下载 / 导入

- 下载列表先显示 `downloads.bin` 快照，再后台 `all_downloads` 刷新并回写；排序按 `download_order.bin` 首次入库时间倒序。
- 轮询只在页面可见且前台运行；下载服务本身在后台继续。
- 导入 `.jm.zip/.jmi/文件夹` 后自动镜像到 A；直接下载完成的章节也会镜像。

### 4.10 本地数据

- 收藏、浏览记录：变更立即落盘，无防抖。
- 搜索历史：本地优先展示，后台合并后端历史；长按单条删除。
- MY_TAG：首页优先排列，点击走 `comic_search`；标签管理可增删改。
- 启动迁移会从旧下载根 / home 回退根恢复这些文件。

### 4.11 应用锁

- 设置：开关（`fkAppLockEnabled`，默认开）、方式（`fkLockMode`: `resume` / `background`）、后台间隔秒（`fkLockBackgroundSeconds`，默认 60）。
- `resume`：回前台时后台时长 ≥ 间隔才锁。
- `background`：切后台立即锁；间隔内回来自动解锁，超过保持锁定。
- 冷启动首次显示；双击 Wi-Fi 图标解锁；仅 UI 遮罩，不影响预加载/下载。

### 4.12 缓存管理

- 个人中心“缓存管理”三页签：
  - 列表缓存：只显示搜索缓存（排除 MY_TAG），默认整行进入搜索页；“清理”进入多选；
  - 详情缓存：按漫画显示，默认整行进入详情页；“清理”多选删除；
  - 其他缓存：首页分类/MY_TAG 列表 + 其他接口缓存，可多选删除。

---

## 5. 设置项与属性

| 设置 | 属性键 | 默认 |
| --- | --- | --- |
| 缓存主目录 | `fkCacheRoot` | 空 = 平台默认 |
| 应用锁 | `fkAppLockEnabled` | true |
| 锁定方式 | `fkLockMode` | `resume` |
| 后台锁定间隔（秒） | `fkLockBackgroundSeconds` | 60 |
| 列表预加载页数 | `fkPreloadPages` | 20 |
| 接口预加载间隔（秒） | `fkPreloadIntervalSeconds` | 10 |
| 图片预加载并发 | `fkPreloadImageConcurrency` | 4 |
| 图片预加载重试 | `fkPreloadImageRetries` | 1 |
| 详情图片大小 | `fkDetailImageColumns` | 3 |
| 顶部状态展开 | `fkPagerStatusExpanded` | true |

数字项均为手动输入（范围校验）。

---

## 6. 调试弹窗（🐞）

- 控制：缓存页方框跳页；清空本列表缓存；继续预加载。
- 状态：列表信息、段、预加载、列表图片预加载（含失败重试按钮）、存储、最近请求。
- 数据：接口缓存概况（无清空按钮）。

---

## 7. 已知边界

- 更新检查仅比较第 1 页；旧缓存首条被删除时可能找不到重叠页，最多补 20 页后标记失败。
- 后端下载目录仍保留原图；`.jm.zip` 前端不解压（格式由 Rust 私有后端定义）。
- 纯在线漫画的“图片总数”在缓存管理中未知时只显示已缓存数量。
- 游客模式不支持登录/评论发布/Pro 服务；评论与推荐在详情页已移除。
- 更新检查已全局禁用，关于页不再显示更新入口。
- 缓存固化：不会自动清理，长期使用需手动清理。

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
- 包名 `com.fk.jmcomic3`，签名材料 `android/jmcomic3-fk-release.jks` + `android/key.properties`（自行备份，勿提交）。
