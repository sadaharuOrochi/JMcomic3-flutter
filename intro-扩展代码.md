# 扩展代码说明 —— 首页 / 搜索列表缓存（`lib/fk_ext`）

本文记录这次"列表缓存 + 预加载"扩展的**需求约定、代码结构、改造点和修改指引**，供后续 AI/开发者继续修改。
项目整体结构见根目录 `intro.md`。

- 适用范围：浏览页（`lib/screens/browser_screen.dart`）、搜索页（`lib/screens/comic_search_screen.dart`）的漫画列表。
- 约束：不引入新依赖；UI 一律 `package:material_ui/material_ui.dart`（除 `legacy_material_boundary.dart` 外不得 `import 'package:flutter/material.dart'`）；所有网络请求仍然只能走 `MethodChannel('methods')`（经 `lib/basic/methods.dart`）。

---

## 1. 需求约定（改代码前必须遵守）

1. **只有预加载引擎可以调用接口**：`methods.comics()` / `methods.comicSearch()` 在整个仓库中只允许 `fk_list_cache.dart` 的预加载引擎调用；页面（browser / search）只向缓存要页，绝不直接发请求。
2. **没有缓存时只显示加载/预加载状态**，用户不点也能自动出现：`page()` 会等预加载交付该页，分页器显示"正在加载"卡片，数据到货后自动展示。
3. **一次只加载一页**：分页器 `_joining` 期间不接受第二次加载；预加载引擎逐页串行。
4. **节流**：某页**成功后等 10 秒**再发下一页；**网络错误后间隔 1 秒**立即重试**同一页**，最多 3 次，仍失败则停止本次预加载（避免段中间出现空洞）。
5. **排序**：完全接受接口返回顺序。**不做本地重排、不做 `addtime` 降序断言、不弹排序异常窗**（历史上曾按 `addtime` 校验并弹窗，已按用户要求整体移除，勿恢复）。
6. **落盘**：Windows 用 `d:/script/data/JMC`；Android 先试 `/storage/emulated/0/-/JMC`，写失败**降级**到 `getHomeDir()/JMC`（`FkListDisk.degraded = true`）。后端没有通用读写文件方法，因此用 `dart:io` 直接读写。
7. 缓存列表命中/未命中、段、预加载进度、最近请求、落盘目录等全部可在调试弹窗里看到（见第 4 节）。

---

## 2. 文件与职责

新增目录 `lib/fk_ext/`（`analysis_options.yaml` 未排除，**必须通过 flutter_lints**）：

| 文件 | 职责 |
| --- | --- |
| `fk_ext.dart` | barrel，导出全部 `list_cache/*.dart`（`fk_list_sort.dart` 已删除） |
| `list_cache/fk_list_identity.dart` | 列表身份 `FkListIdentity`：`browse(slug, sort)` / `search(query, sort)`；`key` = `kind\|slug\|query\|sort`（`%` 与 `\|` 做转义）；`fileName` = `md5(key).jsonl`；`label` 用于 UI |
| `list_cache/fk_list_entry.dart` | `FkListEntry{rank, json}`：rank = 绝对位置 `(page-1)*pageSize + index`；`toComicSimple()` 回读完整 `ComicSimple` |
| `list_cache/fk_list_segment.dart` | `FkSegment`：连续 rank 段；`fromPage` / `fromStored` / `merge`（重叠/相邻才合并，按 rank 填，新批次覆盖同 rank），**不重排** |
| `list_cache/fk_list_policy.dart` | 全部常量与状态：`fkPreloadPageCount=20`、`fkSuccessDelay=10s`、`fkErrorRetryDelay=1s`、`fkRequestTimeout=15s`、`fkMaxRetries=3`、`fkMaxSegments=8`、`fkMaxSlots=12`、`fkSlotTtl=12h`、`fkCacheWaitTimeout=30s`、`fkDiskEntryLimit=3000`；`FkPageOrigin{cache,preload}`；`FkPreloadState`（运行状态+倒计时+最近 10 条请求）；`FkRequestLogEntry` |
| `list_cache/fk_list_disk.dart` | `FkListDisk` JSONL 落盘：首行 header `{_seg,_total,_pageSize,_updatedAt}`，之后每行 `{r,c}`；`read/write/delete`；目录解析与降级 |
| `list_cache/fk_list_store.dart` | `FkSlot`（一段列表的全部状态）与 `FkListStore`（多列表槽位：LRU/TTL、段合并、`readRange`、`expectedCount`、`coversFullPage`、`cachedPages`、`pageOrigins`、`controlPage`、索引持久化 800ms debounce） |
| `list_cache/fk_list_cache.dart` | 唯一对外入口 `FkListCache.instance`：`page()`（只读缓存+等待）、`ensurePreload()`、`invalidate()`、`clearAll()`、调试用 `cachedPages()/controlPage()/rememberControlPage()`；内部预加载引擎 `_run/_fetchPage/_call/_sleep/_waitForPage` |
| `list_cache/fk_list_debug.dart` | 调试弹窗（控制/状态两页签）+ 清除确认弹窗；`showFkListCacheDebug(context, identity, onPickPage: ...)` |

修改过的既有文件：

| 文件 | 改动 |
| --- | --- |
| `lib/basic/methods.dart` | `_clearResponseCaches()` 末尾加 `FkListCache.instance.clearAll()`（账号/线路/清缓存时同步清列表缓存）；import `fk_ext/list_cache/fk_list_cache.dart` |
| `lib/configs/configs.dart` | `initConfigs()` 的 `Future.wait` 里加 `FkListCache.instance.init()` |
| `lib/basic/entities.dart` | `InnerComicPage` 新增可选 `String? sourceTag`（页头徽标：`缓存` / `预加载`） |
| `lib/screens/components/comic_list.dart` | 新增 `ComicListSection{page, tag, items, anchorKey}` 与 `sections` / `onSectionOffsets` 参数；分页标题行绘制；网格与信息两种视图都支持分段 |
| `lib/screens/components/comic_pager.dart` | 新增 `ComicPagerController`（外部跳页）与 `controller` 参数；流式分页器按页记录 `_sections`、上报段偏移、`_join({requestedPage})` 可加载指定页并滚动到该页；翻页分页器也显示页头；加载卡片文案改为"正在加载" |
| `lib/screens/browser_screen.dart` | `onPage` 改走 `FkListCache.instance.page(...)`；持有 `ComicPagerController`；分类栏加 🐞 调试按钮 |
| `lib/screens/comic_search_screen.dart` | 同上（AppBar 加 🐞 调试按钮） |

`lib/screens/components/comic_pager.dart` 之外，其它列表（收藏、观看记录、周表等）**没有**接入这套缓存，仍走原来的 `methods` 路径。

---

## 3. 数据流（要改行为先看这里）

```
BrowserScreen / ComicSearchScreen
   └─ ComicPager(onPage: page => FkListCache.instance.page(identity, p))
        ├─ 命中：FkListCache.page() → store.readRange() → InnerComicPage(sourceTag: 缓存|预加载)
        └─ 未命中：ensurePreload() 启动引擎 → await _waitForPage()（等待，不抛错）
              引擎 _run：1..N 页串行
                  _fetchPage → methods.comics / comicSearch（唯一出口）
                     ├─ 成功 → store.ingest()（写槽位+段合并+pageOrigins[page]=preload）→ _sleep(10s)
                     └─ 失败 → _sleep(1s) 重试同页（≤3 次）→ 仍失败则停止本次运行
```

关键点：

- `page()` 在未命中时**永远等待**（`_waitForPage`），只在以下情况抛 `StateError`（分页器显示错误卡片+状态文案）：
  - `_active` 中已无该列表的运行（预加载停止/失败/被取消）；
  - 连续 `fkCacheWaitTimeout`（30 秒）**没有任何页交付**（停滞看门狗，每交付一页重置计时）。
- `_run` 的起始页：若第 1 页已完整缓存，则从**第一个不完整的页**开始（不会为了刷新而重发已缓存的页）；若 1..N 都完整，则从第 1 页重取一次（刷新新上架）。`endPage = startPage + pages - 1`。
- `FkPageOrigin`：磁盘恢复的页标记为 `cache`（页头显示"缓存"），本次会话预加载抓到的页标记为 `preload`（"预加载"）。
- 令牌 `_active[key] = token` 用于取消：切分类/排序、清缓存、删除列表都会让旧运行在下一个检查点退出。

---

## 4. 界面行为

### 4.1 列表页头（`comic_list.dart::_buildSectionHeader`）
- 每页一块：先一行页头，再渲染该页封面网格。
- 页头内容：图标 + `第 N 页` + 来源徽标（`缓存` / `预加载`）+ 右侧 `x 条`。
- 高度 = `MediaQuery.textScalerOf(context).scale(14) * 1.35 * 1.5`（普通文字行的 1.5 倍，随字体缩放），带主题色浅底+描边+圆角，便于滚动时辨认分页边界。改高度只改 `_sectionHeaderHeight` 一处即可（偏移计算复用同一 getter）。

### 4.2 调试弹窗（🐞 按钮，`fk_list_debug.dart`）
两个页签，**默认打开"控制"**：

- **控制**：把 `cachedPages`（缓存内可完整服务的页码）排成小方框。
  - 点击→ `rememberControlPage()` 记录页码（写入索引持久化，重开弹窗仍高亮）→ 调 `onPickPage(page)` → 关闭弹窗。
  - 屏幕侧把 `onPickPage` 接到 `ComicPagerController.jumpToPage`：分页器若列表中还没有该页则先 `_join(requestedPage)` 追加，随后把 `_currentPage/_nextPage` 设到该页并**滚动到该页页头**（网格模式用 `ComicList.onSectionOffsets` 上报的精确偏移，`animateTo`；信息视图模式退回 `Scrollable.ensureVisible`）。
  - 翻页模式（`PagerControllerMode.pager`）一次只显示一页，点击即 `_openPage(page)`。
- **状态**：键、页容量、总条数、缓存条数、命中/未命中、可服务页、段列表、预加载状态/目标/下次请求/停止原因、落盘目录与降级状态、文件名、最近 10 条请求。
- 按钮："清除本列表缓存"（**先弹确认对话框**，确认后才 `invalidate()`：移除槽位+删盘文件+关弹窗）、"重新预加载"（`ensurePreload`）。

### 4.3 滑到底部
- 缓存里已完整有下一页 → 立刻展示；
- 否则分页器显示"正在加载"卡片并等待预加载交付该页，到货后自动插入列表（`_joining` 保证一次只请求一页）。

---

## 5. 常见修改指引

| 想改什么 | 改哪里 |
| --- | --- |
| 预加载页数、10 秒/1 秒间隔、重试次数、超时时长、槽位数、保留时长、落盘条数上限 | `fk_list_policy.dart` 顶部的常量 |
| 落盘路径 / 降级逻辑 / 文件格式 | `fk_list_disk.dart`（`_resolve`、`read`、`write`） |
| 缓存键规则（如大小写、字段归一化） | `fk_list_identity.dart`（`key` / `_escape` / `_collapse`），改动会让旧文件失效 |
| 分页等待策略、看门狗、运行起始页选择 | `fk_list_cache.dart` 的 `page` / `_waitForPage` / `_run` |
| 页头文字/样式/高度 | `comic_list.dart::_buildSectionHeader` 与 `_sectionHeaderHeight`（偏移计算同样依赖后者，务必一致） |
| 页头徽标来源（缓存/预加载） | `fk_list_store.dart` 的 `pageOrigins`、`_markDiskOrigins`、`ingest`、`originOf` |
| 调试弹窗布局/页签/按钮 | `fk_list_debug.dart`（`_FkListCacheDebugDialogState`、`_ControlTab`、`_StatusTab`） |
| 控制页"跳页"的滚动方式 | `comic_pager.dart::_StreamPagerState._jumpToPage` + `comic_list.dart` 的 `onSectionOffsets` |
| 想给别的列表（收藏/观看记录/周表）接这套缓存 | 新建 `FkListIdentity` 工厂 + 该页面 `onPage` 改调 `FkListCache.instance.page`，并在 `_call` 里加对应 `methods` 分发；同时确认 `_clearResponseCaches` 的清理语义 |

---

## 6. 已知边界与坑

- **10 秒节流**：快速滑到尚未预加载到的页会停在"正在加载"，直到预加载轮到该页；属于预期行为，别把 `fkSuccessDelay` 当 bug 改。
- **错误/停滞**：`_waitForPage` 抛错后分页器显示可点击重试的错误卡片（文案含预加载状态）。
- **翻页模式**：仍受原有"未开通发电时第 10 页以上不可跳"限制（`_openPage` 内的提示），流式模式不受限。
- **删除列表**没做，只有"清除本列表缓存"；清空后 `page()` 会重新触发预加载。
- **单页并发**：控制页点击在分页器 `_joining`（正在加载某页）时会被忽略，不会排队。
- **索引持久化**：槽位的 `total/pageSize/redirectAid/controlPage/updatedAt` 存在属性键 `fkListCacheIndex`（JSON），页数据在该目录下的 `<md5>.jsonl`；`invalidate()` 会同时删槽位与文件。
- **测试**：`test/browse_pagination_test.dart` 等用 `find.byType(GridView)` 取滚动控制器，接入分段后列表改为 `CustomScrollView`，这类断言可能失败（编译不受影响）。本次改动未运行 `flutter analyze` / `flutter test`（开发机缺 Flutter SDK）。

---

## 7. 校验命令（有 Flutter SDK 时）

```powershell
flutter analyze --no-pub --no-fatal-infos lib test integration_test test_driver
flutter test --no-pub --concurrency=1 test/browse_pagination_test.dart
```

手动验证建议：
1. 进入浏览页，观察前几页页头为"预加载"；重启应用后同一列表页头应为"缓存"。
2. 点 🐞 → 控制页签 → 点某个页码：列表跳到该页页头，分页器页码跟随，重开弹窗该方框高亮。
3. 点"清除本列表缓存"应出现确认对话框，取消不生效，确认后槽位清空、磁盘文件删除。
4. 项目设置里的"清理缓存/切换线路/登录登出"会清空列表缓存（`_clearResponseCaches`）。
