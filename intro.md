# JMcomic3 Flutter 前端 —— 代码结构与开发指引

本文面向后续开发者，说明这个仓库**做了什么、代码放在哪、改哪里最合适**。它是 `README.md` / `docs/CODE_STRUCTURE.md` 的补充，重点是可操作的结构说明，而不是功能宣传。

- 版本：`v1.8.26+155`（`pubspec.yaml`、`lib/assets/version.txt`、`ci/version.info.txt` 三处需要一致）
- 平台：Android（arm64-v8a / armeabi-v7a）+ Windows x64
- 语言：Dart SDK `>=3.14.0`，Flutter `>=3.50.1`（`.fvmrc` 锁定 `3.50.1`）

---

## 1. 项目定位与技术栈

一个 Flutter 编写的漫画浏览/阅读客户端。**前端不含任何 HTTP 服务或业务协议实现**：所有网络请求、解密、下载、缓存落盘都在一个私有的 Rust 后端里，前端只负责 UI、交互、本地设置与平台能力。

技术栈要点：

| 关注点 | 选型 | 说明 |
| --- | --- | --- |
| UI 框架 | Flutter + `material_ui`（Material 分支） | App 主题/Widget/本地化委托来自 `package:material_ui/material_ui.dart`；核心渲染与手势仍来自 Flutter SDK |
| 后端调用 | `MethodChannel('methods')` | 单一通道、单一方法 `invoke`，JSON 信封传参 |
| Android 后端 | JNI → `librust.so` | `android/app/src/main/java/opensource/jenny/Jni.java` 加载 `rust` 库 |
| Windows 后端 | C ABI → `rust.dll` | `windows/rust.h` 暴露 `init_ffi` / `invoke_ffi` / `free_str_ffi` |
| 状态通知 | `event` 包 | 全局 `Event` 实例 + 屏幕 `subscribe`，没有引入 Provider/Riverpod/Bloc |
| 图片 | `photo_view` + 本地 vendored `zoomable_positioned_list` | 阅读器缩放/连续滚动的基础 |
| 持久化 | Rust 后端 `loadProperty` / `saveProperty` | 键值对存储由后端实现，前端只按 key 读写 |

**重要前提**：Rust 后端源码不在本仓库（私有仓库 `jmcomic3-rust-backend`，SHA 由 `ci/backend.commit.txt` 锁定）。Android 的 `jniLibs/*/librust.so` 是预编译产物，因此**修改后端行为无法在本仓库内验证**，只能通过接口契约（`lib/basic/methods.dart` 里的方法名与 `lib/basic/entities.dart` 里的字段）对齐。

---

## 2. 运行时架构与启动流程

```
main.dart (Jenny)
  └─ MaterialApp(theme/darkTheme/l10n/routeObserver/scrollBehavior/legacyMaterialBoundary)
       └─ InitScreen            → 3 阶段启动
            ├─ methods.init()          (后端初始化，失败→ NetworkSettingScreen)
            ├─ initConfigs(context)    (并行加载全部本地配置)
            ├─ firstPassed 检查
            ├─ webDavSyncAuto()        (自动 WebDAV 同步)
            └─ 路由分流
                 ├─ Authentication 开启 → AuthScreen
                 ├─ 未登录              → FirstLoginScreen
                 └─ 正常                → AppScreen
                       └─ NavigationBar：BrowserScreenWrapper（浏览） / UserScreen（书架）
```

启动阶段有几个容易踩的点：

- `initConfigs()` 内部按**有序阶段**分组，同一阶段内的独立配置用 `Future.wait` 并行加载，有依赖的必须放在后一阶段。
- 启动失败不是白屏，会落到 `NetworkSettingScreen`，让用户改线路。
- `InitScreen` 同时负责 WebDAV 自动同步与版本检查的触发，不要在这条路径上加重活。

### 一次数据请求的完整链路

```
UI (screen/widget)
  → methods.xxx()                       lib/basic/methods.dart        ← 唯一样例常量 `methods`
    → ResponseCache 命中?                lib/basic/bridge/response_cache.dart
       （TTL + 容量上限 + 请求合并 + 失败时允许陈旧数据）
    → MethodChannelTransport.invoke()    lib/basic/bridge/method_channel_transport.dart
       channel='methods', method='invoke', 参数 {method, params}
    → 原生 (Kotlin Jni.invoke / C++ invoke_ffi)
    → Rust 后端返回 {error_message, response_data}
    → decodeInvokeResponse()              （去 BOM、错误串→StateError）
    → 实体解析 (.fromJson)                lib/basic/entities.dart
  → widget 渲染
```

设计约定（改动时必须遵守）：

1. **缓存里存的是序列化字符串**，每个调用方各自 decode，避免多个 widget 共享可变对象。
2. **坏数据不入缓存**：信封或结构解析失败直接抛错，不写缓存、不刷新陈旧数据；真正的网络失败才走"容忍陈旧"。
3. **账号/线路切换必须在异步变更的两侧都失效缓存**，否则会把旧账号数据发给新会话。
4. **路由变化统一清缓存**（`methods._changeRoute`），`ResponseCache` 的 TTL 分类：分类 10 分钟、漫画列表 5 分钟、详情 10 分钟、封面 30 分钟，容量 500 条。

---

## 3. 目录结构与职责

规模参考（仅 `.dart` 文件）：

| 目录 | 文件数 | 行数 | 职责 |
| --- | --- | --- | --- |
| `lib/basic/` | 30 | ~4.6k | 后端调用、实体、缓存、图片、会话、同步、平台抽象。**不含 UI** |
| `lib/basic/bridge/` | 2 | ~130 | MethodChannel 传输层与响应缓存 |
| `lib/configs/` | 54 | ~4.8k | 持久化设置，每项一个文件（init + getter + 修改入口） |
| `lib/l10n/` | 1 | ~330 | 手写中英文本地化 |
| `lib/screens/` | 32 | ~9.8k | 页面 |
| `lib/screens/components/` | 43 | ~8.3k | 可复用 widget |
| `lib/screens/reader/` | 6 | ~1.1k | 阅读器 `part` 文件（viewers / panels / position 等） |

### `lib/basic/` 关键文件

- `methods.dart`（690 行）：**唯一后端入口**。const 单例 `methods`，约 64 个业务方法，另有 `invokePlatform` 走平台方法。新增后端调用只在这里加。
- `entities.dart`（1751 行，46 个类/枚举）：`ComicSimple`、`ComicBasic`、`AlbumResponse`、`ChapterResponse`、`Series`、`Comment`、`SelfInfo`、`Favorite`、`DownloadAlbum`、`DlImage`、`WeekData`、`ProInfoAll` 等。整数/标量兼容解析集中在这里。
- `json_response.dart`：结构校验工具 `jsonValue/jsonList/jsonObjectList/jsonScalarText`。报错只带字段路径，不打印内容。
- `bridge/method_channel_transport.dart`：通道封装 + 计时记录（写入 `runtime_log`）。
- `bridge/response_cache.dart`：TTL/容量/合并/陈旧容忍。
- `method_response_decoder.dart`：信封解码，兼容 BOM、旧版标量返回、多种列表键名。
- `page_image_provider.dart`：`ImageProvider`，把后端给的解密页文件转成可显示图像，支持 `cacheWidth/cacheHeight`、`localOnly`。
- `image_files.dart` / `reader_image_session.dart` / `reader_image_queue.dart`：页面文件路径缓存、按 token 隔离的临时会话（关闭时等待未完成）、限并发（默认 4）。
- `reader_pages.dart` / `page_pairing.dart`：页面描述归一化（重复文件名不丢页）与双页配对（含 RTL、封面单独成页、`primaryPage` 保证进度语义与视觉左右无关）。
- `offline_availability.dart`：**本地可用性独立于下载元数据**。`metadataCompleted` 不能把缺失文件"升级"为可读，判断能否离线打开必须用 `localReadable`。
- `trusted_updates.dart`：`AppVersion` 解析比较、GitHub Release 校验、SHA-256 摘要校验。
- `background_update.dart`：Android 后台更新下载状态机（downloading/verifying/ready/failed…）。
- `android_update_installer.dart`：`jmcomic3/update_installer` 通道，申请安装权限 + 校验后安装。
- `web_dav_sync.dart`：WebDAV 合并/上传/下载。
- `runtime_log.dart`：环形缓冲 300 条，**只记操作名、成败、耗时**，绝不记请求/响应内容、路径、账号。
- `desktop.dart`：Windows 窗口尺寸读写（`get_window_size` / `set_window_size` / 回传 `window_resized`）。
- `platform.dart`：`normalPlatform` 等平台判断。
- `log.dart`：`debugPrient()`，仅 debug 生效（名字是历史拼写，不是笔误）。

### `lib/configs/` 约定

每个设置项一个文件，固定三段式：

```dart
const _propertyName = 'xxx';
late T _xxx;

Future<void> initXxx() async {          // 启动期调用，注册进 configs.dart
  _xxx = parseTProperty(await methods.loadProperty(_propertyName), fallback: ...);
}
T currentXxx() => _xxx;                  // 或 get currentXxx => _xxx

Future<void> chooseXxx(BuildContext context) async { ... }   // UI 入口
```

属性解析必须容忍脏值：`bool_property.dart`、`int_property.dart`、`string_property.dart`、`enum_property.dart`、`property_json.dart`。历史值、WebDAV 快照值可能被 JSON 包了一两层（`property_json.dart` 做形态预判，最多解 2 层），解析失败一律回退默认值，**不能让坏配置把启动卡死**。

值得单独注意的模块：

- `theme.dart`（668 行）：`0xFF1F7A8C` 种子色，`AppSemanticColors` ThemeExtension（亮/暗两套），标签配色。改配色改这里，不要在页面里硬编码。
- `login.dart`（512 行）：`LoginStatus{notSet, logging, loginField, loginSuccess, guest}` 状态机；`_sessionGeneration` 递增序号用于**丢弃过期异步结果**（登出、切账号时非常关键）；游客模式；错误分类映射成中英文案（账号错误/网络错误/其他）。
- `versions.dart`：版本检查 + 对"无来源"的旧镜像缓存**主动清理且不迁移**，只接受受信任缓存。
- `is_pro.dart`：当前实现在本地恒为 Pro（`isPro = true`，到期时间 2100），后端 `is_pro` 仅作参考。
- `app_locale.dart`：`system`/`zh`/`en` 三值归一化，未知值回退跟随系统。
- `Authentication.dart`：Android 29+ / iOS 走原生生物识别；桌面走密码页；低版本 Android 直接关闭。
- 阅读器相关：`reader_type`（webtoon / gallery / webToonFreeZoom / twoPageGallery）、方向、预加载、控制器、滑块位置、静音模式。
- 网络相关：`network_api_host.dart`、CDN host、代理。API 分流只接受 `host[:port]`，设置页可能传完整 URL，统一走 `normalizeNetworkHostCandidate` 归一化后再保存。

### `lib/l10n/app_localizations.dart`

手写实现，没有用 `flutter gen-l10n`。用法：

```dart
Text(context.l10n.tr("重命名收藏夹", en: "Rename favorites folder"))
```

只支持 `zh` / `en`。**新增任何 UI 文案都必须同时给中英两份**，否则英文环境会退化成中文。

### `lib/screens/`

- `comic_reader_screen.dart`（1129 行）：抽象 `_ComicReaderState`，用 `part` 拆成 `reader/reader_viewers.dart`（连续/缩放列表/图集/双页四种 viewer）与 `reader/reader_panels.dart`（章节选择、设置面板等）。进度只按**实际可见页**保存。
- `comic_info_screen.dart`：详情页，`TabBar` 懒加载（`_visitedTabs`），路由感知（`RouteAware`）。文件顶部有纯函数 `comicDetailReadingTarget`（"继续阅读"目标章节/页码）与 `effectiveComicInfoSimple`（过滤只有 ID 的本地历史条目）——这类逻辑抽成顶层纯函数是为了好测。
- `browser_screen.dart` / `comic_search_screen.dart` / `favorites_screen.dart` / `week_screen.dart` / `view_log_screen.dart` / `comments_screen.dart`：列表类页面，统一用 `ComicPager` + `ContentBuilder`。
- `user_screen.dart`（1056 行）：书架页，`AutomaticKeepAliveClientMixin` 保持状态，订阅 `loginEvent` / `proEvent` / `dailySignEvent`。
- 下载族：`comic_download_screen`（选集下载）、`downloads_screen`（任务列表）、`download_album_screen`（单本详情）、`download_import_screen`、`downloads_exporting_screen`、`download_export_selection_screen`、`incomplete_download_export_screen`。三张会轮询的下载页统一继承 `components/download_polling.dart` 的 `DownloadPollingState`：**只在路由可见且 App 在前台时轮询 2 秒一次**，页面被盖住或切后台立即停。
- 其余：`settings_screen`、`pro_screen`、`tag_block_screen`、`network_setting_screen`、`image_cache_screen`、`runtime_log_screen`、`about_screen`、`first_login_screen`、`access_key_replace_screen`。

### `lib/screens/components/`

模块化程度较高，常用的：

- `comic_pager.dart`（869 行）：无限/流式分页器。页面缓存上限 6，最多自动跳过 2 个空页，Pro 相关能力在此收口。列表页基本都套它。
- `comic_list.dart` / `comic_info_card.dart` / `images.dart`（`JM3x4Cover`、`JMSquareCover`、`JMPhotoImage`、阅读页图片）。
- `content_builder.dart`（Future → loading/error/success 三态）、`content_error.dart`、`content_loading.dart`。
- `feedback.dart`：`defaultToast()`，走 root overlay，会主动顶掉上一个 toast（同一 overlay 只留一个）。
- `dialogs.dart`：各种选择/输入弹窗。文本输入框的 controller 由弹窗路由自己持有和 dispose。
- `download_polling.dart`、`chapter_flow.dart`、`comic_detail_header/chapters`、`login_form.dart`、`update_dialog.dart`、`startup_splash.dart`、`right_click_pop.dart`（桌面右键菜单）、`legacy_material_boundary.dart`、`mouse_and_touch_scroll_behavior.dart`。
- 网络设置三件套：`network_api_host_setting.dart`、`network_cdn_host_setting.dart`、`network_host_dialog.dart` / `network_probe_status.dart`。

### 原生层

`android/app/src/main/kotlin/com/jmcomic3/yee/`：

- `MainActivity.kt`（459 行）：`methods` 通道的 `invoke` → `Jni.invoke`，另含 `saveImageFileToGallery`、`androidGetVersion`、`androidStorageRoot`、`androidDefaultExportsDir`、`androidDirectoryPath`、`androidMkdirs`、`picturesDir`、`verifyAuthentication`；以及 `EventChannel('volume_button')`（音量键翻页）。
- `BackgroundUpdateService/Bridge/Store`：`jmcomic3/background_update` 通道，应用更新后台下载与 SHA-256 校验。
- `ComicDownloadService/Bridge/Summary`：前台下载服务 + 通知；JNI 在 `filesDir` 初始化。
- `UpdateInstaller`（`jmcomic3/update_installer`）、`DownloadNotificationPermission`（`jmcomic3/download_notifications`）、`UpdatePackageTransfer`。

`windows/runner/`：

- `main.cpp`：启动时 `init_ffi(storage_path)`，创建主窗口（`CreateAndShow`）。
- `methods_plugin.cpp`（287 行）：`invoke_ffi`、Win32 窗口尺寸读写（`GetWindowRect`/`SetWindowPos`/`FlutterDesktopGetDpiForHWND`/`WM_SIZE`）、`netlistmgr` 网络状态。

`android/app/build.gradle`：`compileSdkVersion 37`、`ndkVersion 25.2.9519653`、按 ABI 拆分（`arm64-v8a` / `armeabi-v7a`），Rust 产物从 `librust_lib_jasmine.so` 复制/重命名为 `librust.so` 并校验 ELF class/machine。

### 测试与脚本

- `test/`：91 个 Dart 测试文件（纯 Dart + widget）。
- `integration_test/`：11 个设备级回归（Windows / Android），`integration_test/README.md` 逐个说明。
- `test_driver/`：驱动入口。
- `scripts/`（21 个，PowerShell）：
  - 构建：`build_android.ps1`、`build_android_emulator.ps1`、`build_android_release_split.ps1`、`build_windows.ps1`、`build_*_rust.ps1`、`sync_android_jnilibs.ps1`、`android_rust_build.ps1`
  - 环境：`enter_build_env.ps1`、`verify_build_env.ps1`
  - 校验：`verify_android_package.ps1`、`verify_release_archive.ps1`、`verify_repository_files.ps1`
  - 版本：`update_version.ps1`
  - `build_common.ps1`：后端 checkout 解析（`-RustBackendDir` / `RUST_BACKEND_RUST_DIR`，默认找 `rust-backend/rust` 或兄弟目录 `../jmcomic3-rust-backend/rust`，多于一个直接报错）与输出路径校验。

仓库**没有 GitHub Actions**，所有检查都在本地跑。

---

## 4. 开发约定（强约束）

1. **文案必须中英双语**：`tr("中文", en: "English")`，UI 里不要出现单语字符串。
2. **不要重建 `commons.dart`**：历史上的万能工具模块已拆掉，不要以 barrel 或"工具集"形式复活。需要 `BuildContext` / 导航 / toast 的辅助函数属于表现层（`screens/components/`），图片文件/provider 代码不得反过来依赖 screens。
3. **缓存存字符串、各自 decode**；解析失败不入缓存；缓存清除要能作废在途请求。
4. **错误信息脱敏**：日志只记操作名/耗时/成败（`runtime_log`），异常信息不进日志，`json_response.dart` 报错只带字段路径。
5. **过期异步结果必须丢弃**：涉及登录态、下载任务、页面切换的地方用递增序号（参考 `login.dart` 的 `_sessionGeneration`、`comic_download_screen` 的 `_taskGeneration`）。
6. **SDK Material 只在 `legacy_material_boundary.dart` 里出现**：`modal_bottom_sheet` / `filesystem_picker` / `flutter_markdown_plus` 还在用 SDK Material，靠这个兼容桥维持样式；依赖迁移后应移除。
7. **不提交后端源码、密钥、构建产物、日志、截图**；`key.properties` 仅本地。
8. 第三方许可与声明必须保留（`third_party/`、`REFERENCES.md`）。
9. 格式化/静态检查用 `flutter analyze`，不要引入新的 lint 规则集。

---

## 5. 常用命令

```powershell
# 环境（Windows）
.\scripts\enter_build_env.ps1        # 进入固定工具链

# 依赖 + 静态检查 + 单测（CI 等价）
flutter pub get --enforce-lockfile
flutter analyze --no-pub --no-fatal-infos lib test integration_test test_driver
flutter test --no-pub --concurrency=1

# 构建
.\scripts\build_windows.ps1
.\scripts\build_android.ps1
.\scripts\build_android_release_split.ps1        # 按 ABI 拆分
.\scripts\verify_android_package.ps1             # 产物校验
```

工具链版本（`docs/BUILDING.md`）：Flutter 3.50.1、AGP 9.3.1、Kotlin 2.4.20、compileSdk 37、NDK 25.2.9519653、JDK 21、Rust 1.98.0、cargo-ndk 4.1.2、MSVC 14.44。

版本号改动：改 `pubspec.yaml` + `lib/assets/version.txt` + `ci/version.info.txt`，或直接用 `scripts/update_version.ps1`。

---

## 6. 常见改动指引

| 需求 | 落点 |
| --- | --- |
| 新增一个后端接口 | `lib/basic/methods.dart` 加方法（走 `_entity`/`_invoke`），`entities.dart` 加实体与 `fromJson`；如需缓存，指定 TTL 分类 |
| 新增一个设置项 | `lib/configs/xxx.dart`（三段式 + 容错解析），注册进 `configs.dart` 对应阶段；设置页加 `ListTile`；需要联动的地方订阅其 `Event` |
| 新增页面 | `lib/screens/xxx_screen.dart`，列表页优先复用 `ComicPager` + `ContentBuilder`，错误态用 `ContentError`，反馈用 `defaultToast` |
| 新增可复用 widget | `lib/screens/components/`，不要放到 `lib/basic/` |
| 改配色/字号 | `lib/configs/theme.dart`（`AppSemanticColors`），页面里用 `Theme.of(context)` 取，不硬编码 |
| 改阅读器行为 | `comic_reader_screen.dart` + `reader/reader_viewers.dart`；进度语义改 `reader_position.dart`，双页配对改 `lib/basic/page_pairing.dart`（纯 Dart，好测） |
| 改下载/通知 | Dart 侧 `download_polling.dart` / `comic_download_screen.dart`；原生侧 `ComicDownloadService*.kt`、`DownloadNotifications.kt` |
| 改更新流程 | `configs/versions.dart` + `basic/trusted_updates.dart` + `background_update.dart`；**SHA-256 校验不能绕过** |
| 加平台能力 | Android：`MainActivity.kt` 加 case + Dart 侧 `methods.invokePlatform`；Windows：`methods_plugin.cpp` |
| 改窗口尺寸（Windows） | `lib/basic/desktop.dart` + `windows/runner/methods_plugin.cpp`（Win32），不要再引 `window_manager` |

---

## 7. 已知限制与坑

- **后端私有且预编译**：本地无法验证后端改动；`librust.so` 换目录/换 ABI 时会做 ELF 校验，替换产物要走 `sync_android_jnilibs.ps1`。
- **只支持 Android + Windows**：代码里出现的 `Platform.isIOS` / `isLinux` / `isMacOS` 分支是历史兼容残留，不要当作可用目标。
- **`zoomable_positioned_list` 是 vendored 且有本地 patch**（`third_party/zoomable_positioned_list/PATCHES.md`）：`cacheExtent` 被显式设 0，因为预加载由阅读器自己管；改了要跑 `test/reader_regression_test.dart`。
- **阅读器四模式共享状态机**：改一种模式要顺手检查另外三种，尤其是进度保存与 RTL 双页。
- **`is_pro` 本地恒真**：不要用 `hasProAccess` 做权限门禁来隐藏功能，会失效。
- **历史拼写**：`debugPrient`、`jm3` 等命名沿用至今，重命名会产生大面积 diff，不建议顺手改。
- **`material_ui` 与 SDK Material 混用**：新代码 import `package:material_ui/material_ui.dart`，SDK Material 只允许出现在兼容桥。

---

## 8. 参考资料

- `docs/CODE_STRUCTURE.md`：文件级归属表（权威）
- `docs/BUILDING.md`：工具链与构建细节
- `docs/RELEASING.md`：发版流程
- `CONTRIBUTING.md`：提交与检查要求
- `REFERENCES.md`：前端参考来源（ComicSparks/jasmine @ e514be1）、API 协议参考（JMComic-Crawler-Python）、vendored 依赖说明
