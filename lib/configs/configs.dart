import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/platform.dart';
import 'package:jmcomic3/configs/Authentication.dart';
import 'package:jmcomic3/configs/android_display_mode.dart';
import 'package:jmcomic3/configs/android_version.dart';
import 'package:jmcomic3/configs/app_font_size.dart';
import 'package:jmcomic3/configs/app_locale.dart';
import 'package:jmcomic3/configs/app_orientation.dart';
import 'package:jmcomic3/configs/display_jmcode.dart';
import 'package:jmcomic3/configs/download_thread_count.dart';
import 'package:jmcomic3/configs/idle_keep_alive.dart';
import 'package:jmcomic3/configs/no_animation.dart';
import 'package:jmcomic3/configs/pager_column_number.dart';
import 'package:jmcomic3/configs/pager_cover_rate.dart';
import 'package:jmcomic3/configs/passed.dart';
import 'package:jmcomic3/configs/proxy.dart';
import 'package:jmcomic3/configs/recommend_links.dart';
import 'package:jmcomic3/configs/search_title_words.dart';
import 'package:jmcomic3/configs/theme.dart';
import 'package:jmcomic3/configs/two_page_direction.dart';
import 'package:jmcomic3/configs/using_right_click_pop.dart';
import 'package:jmcomic3/configs/volume_key_control.dart';
import 'package:jmcomic3/configs/web_dav_password.dart';
import 'package:jmcomic3/configs/web_dav_sync_switch.dart';
import 'package:jmcomic3/configs/web_dav_url.dart';
import 'package:jmcomic3/configs/web_dav_username.dart';
import 'package:jmcomic3/fk_ext/data/fk_data_cache.dart';
import 'package:jmcomic3/fk_ext/db/fk_db.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_backup.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_settings.dart';
import 'package:jmcomic3/fk_ext/fk_migrate.dart';
import 'package:jmcomic3/fk_ext/images/fk_comic_image_counts.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache_index.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_cache.dart';
import 'package:jmcomic3/fk_ext/local/fk_block_list.dart';
import 'package:jmcomic3/fk_ext/local/fk_local_favorites.dart';
import 'package:jmcomic3/fk_ext/local/fk_my_tags.dart';
import 'package:jmcomic3/fk_ext/local/fk_view_log.dart';
import 'package:jmcomic3/fk_ext/search/fk_search_history.dart';

import 'auto_clean.dart';
import 'app_lock.dart';
import 'categories_sort.dart';
import 'detail_image_columns.dart';
import 'fk_cache_debug.dart';
import 'fk_cache_root.dart';
import 'pager_status_expanded.dart';
import 'fk_preload_settings.dart';
import 'my_tag_insert_index.dart';
import 'download_and_export_to.dart';
import 'export_path.dart';
import 'export_rename.dart';
import 'disable_recommend_content.dart';
import 'ignore_upgrade_pop.dart';
import 'ignore_view_log.dart';
import 'is_pro.dart';
import 'network_api_host.dart';
import 'network_cdn_host.dart';
import 'reader_controller_type.dart';
import 'reader_direction.dart';
import 'reader_preload.dart';
import 'reader_slider_position.dart';
import 'quiet_reading_mode.dart';
import 'reader_type.dart';
import 'versions.dart';
import 'login.dart';
import 'pager_controller_mode.dart';
import 'pager_view_mode.dart';

Future initConfigs(BuildContext context) async {
  // The cache root must be known before any store resolves its directory.
  await initFkCacheRoot();
  // UI-only switch: show cache directory failures as a copyable dialog.
  await initFkCacheDebugSettings();
  // Create the root up front. A failure is logged with the full error and
  // reported to the UI instead of degrading to another directory.
  await ensureFkCacheRootDirectory();
  await migrateLegacyCacheLayout();
  await initPassed();
  await initAndroidVersion();
  await initAndroidDisplayMode();
  await initVersion();
  await initApiHost();
  await initCdnHost();
  // The bridge is ready now: open the local database (importing legacy files
  // on first launch) before any store reads its data.
  await FkDb.instance.init();
  await initFkDbBackupSettings();
  // These independent local preferences have no ordering or platform effects.
  await Future.wait([
    initPagerControllerMode(),
    initPagerViewMode(),
    initReaderType(),
    initTwoPageDirection(),
    initReaderDirection(),
    initReaderPreload(),
    initReaderControllerType(),
    initReaderSliderPosition(),
    initQuietReadingMode(),
    initPagerColumnCount(),
    initPagerCoverRate(),
    initAutoClean(),
    FkListCache.instance.init(),
    FkLocalFavorites.instance.init(),
    FkBlockList.instance.init(),
    FkDataCache.instance.init(),
    FkImageCacheIndex.instance.init(),
    FkComicImageCounts.instance.init(),
    FkSearchHistory.instance.init(),
    FkMyTags.instance.init(),
    FkViewLog.instance.init(),
    initFkPreloadSettings(),
    initAppLock(),
    initIdleKeepAlive(),
    initDetailImageColumns(),
    initPagerStatusExpanded(),
    initMyTagInsertIndex(),
  ]);
  // Backups run in the background; they never block entering the app.
  unawaited(FkDbBackup.instance.onAppStarted());
  // Caches under the shared JMC directory are solidified: never run an
  // automatic cleanup. Manual deletion lives in the cache list / image cache
  // screens only.
  await initTheme();
  await initAppLocale();
  await reloadIsPro();
  await Future.wait([
    initDisableRecommendContent(),
    initRecommendLinks(),
    initExportPath(),
    initDownloadThreadCount(),
    initProxy(),
    initUsingRightClickPop(),
    initWebDavSyncSwitch(),
    initWebDavUrl(),
    initWebDavUserName(),
    initWebDavPassword(),
    initVolumeKeyControl(),
    initNoAnimation(),
    initDownloadAndExportTo(),
    initExportRename(),
  ]);
  await initLogin(context);
  await initDisplayJmcode();
  await initSearchTitleWords();
  await initCategoriesSort();
  await initAuthentication();
  await initFontSizeAdjust();
  await initAppOrientation();
  await initIgnoreVewLog();
  await initIgnoreUpgradePop();
  if (normalPlatform) autoCheckNewVersion();
}
