import 'dart:convert';
import 'dart:io';

import 'download_notifications.dart';

import 'android_display_mode.dart';
import 'image_cache_stats.dart';
import 'cdn_host_options.dart';
import 'bridge/method_channel_transport.dart';
import 'bridge/response_cache.dart';

import 'package:flutter/services.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/fk_ext/data/fk_data_cache.dart';
import 'package:jmcomic3/fk_ext/fk_flags.dart';
import 'package:jmcomic3/fk_ext/local/fk_local_favorites.dart';
import 'package:jmcomic3/fk_ext/local/fk_view_log.dart';

import 'method_response_decoder.dart';
import 'entities.dart';
import 'tag_block.dart';

export 'entities.dart';

const methods = Methods._();

class Methods {
  const Methods._();

  static const _transport = MethodChannelTransport();
  static final _categoriesCache = ResponseCache(
    ttl: const Duration(minutes: 10),
  );
  static final _comicsCache = ResponseCache(ttl: const Duration(minutes: 5));
  static final _albumCache = ResponseCache(ttl: const Duration(minutes: 10));
  static final _coverCache = ResponseCache(ttl: const Duration(minutes: 30));
  static const _defaultCategoriesCacheKey = '__default__';
  static const _downloadThreadMin = 1;

  Future<String> _invoke(String method, dynamic params) =>
      _transport.invoke(method, params);

  Future<T> _entity<T>(
    String method,
    Object params,
    T Function(Map<String, dynamic>) mapper,
  ) async =>
      decodeEntityResponse(await _invoke(method, params), method, mapper);

  Future<List<T>> _entities<T>(
    String method,
    Object params,
    T Function(Map<String, dynamic>) mapper,
  ) async =>
      decodeEntityListResponse(await _invoke(method, params), method, mapper);

  Future<T?> _nullableEntity<T>(
    String method,
    Object params,
    T Function(Map<String, dynamic>) mapper,
  ) async => decodeNullableEntityResponse(
    await _invoke(method, params),
    method,
    mapper,
  );

  Future<T> _cachedEntity<T extends Object>(
    ResponseCache cache,
    String key,
    String method,
    Object params,
    T Function(Map<String, dynamic>) mapper, {
    String label = '',
    bool forceRefresh = false,
    FkDataLoadInfoCallback? onLoadInfo,
  }) async {
    final raw = await FkDataCache.instance.load(
      '$method|$key',
      ttl: cache.ttl,
      label: label.isEmpty ? method : label,
      forceRefresh: forceRefresh,
      onLoadInfo: onLoadInfo,
      fetch: () => _invoke(method, params),
    );
    return decodeEntityResponse(raw, method, mapper);
  }

  Future<String> _changeRoute(String method, String value) async {
    _clearResponseCaches();
    try {
      return await _invoke(method, value);
    } finally {
      _clearResponseCaches();
    }
  }

  void _clearResponseCaches() {
    _categoriesCache.clear();
    _comicsCache.clear();
    _albumCache.clear();
    _coverCache.clear();
  }

  void _evictAlbumCache(int comicId) =>
      _albumCache.removeWhere((key) => key.startsWith('$comicId|'));

  Future init() {
    return _invoke("init_dart", "");
  }

  Future<Map<String, String>> configLinks() async {
    return decodeStringMapResponse(
      await _invoke("config_links", ""),
      "config_links",
    );
  }

  Future<String> loadProperty(String propertyKey) {
    return _invoke("load_property", propertyKey);
  }

  Future<TagBlockState> tagBlock() => _cachedEntity(
    _categoriesCache,
    'tag_block',
    'tag_block',
    '',
    TagBlockState.fromJson,
    label: '标签屏蔽',
  );

  Future<void> setTagBlock(
    Set<String> tags, {
    required String accountGeneration,
  }) async {
    final response = await _entity('set_tag_block', {
      'tags': tags.toList(),
      'confirmed': true,
      'expected_account_generation': accountGeneration,
    }, (json) => json);
    if (response['status'] != 'ok') {
      throw const FormatException('Unconfirmed tag-block save');
    }
    // Existing category/search results may now contain blocked content.
    _clearResponseCaches();
  }

  Future<ComicsResponse> comics(String slug, SortBy sortBy, int page) async {
    final normalizedSlug = slug.trim();
    final cacheKey = "$normalizedSlug|${sortBy.value}|$page";
    return _cachedEntity(
      _comicsCache,
      cacheKey,
      'comics',
      {
        "categories_slug": normalizedSlug,
        "sort_by": sortBy.value,
        "page": page,
      },
      ComicsResponse.fromJson,
      label: '浏览列表 $normalizedSlug 第$page页',
    );
  }

  Future<ComicsResponse> comicSearch(
    String searchQuery,
    SortBy sortBy,
    int page,
  ) async {
    final key = "$searchQuery|${sortBy.value}|$page";
    return _cachedEntity(
      _comicsCache,
      key,
      'comic_search',
      {"search_query": searchQuery, "sort_by": sortBy.value, "page": page},
      ComicsResponse.fromJson,
      label: '搜索 "$searchQuery" 第$page页',
    );
  }

  /// Network-only list read used by the update check (bypasses all caches).
  Future<ComicsResponse> comicsFresh(
    String slug,
    SortBy sortBy,
    int page,
  ) async {
    return decodeEntityResponse(
      await _invoke('comics', {
        'categories_slug': slug.trim(),
        'sort_by': sortBy.value,
        'page': page,
      }),
      'comics',
      ComicsResponse.fromJson,
    );
  }

  /// Network-only search read used by the update check.
  Future<ComicsResponse> comicSearchFresh(
    String searchQuery,
    SortBy sortBy,
    int page,
  ) async {
    return decodeEntityResponse(
      await _invoke('comic_search', {
        'search_query': searchQuery,
        'sort_by': sortBy.value,
        'page': page,
      }),
      'comic_search',
      ComicsResponse.fromJson,
    );
  }

  Future<ComicsResponse> pageViewLog(int page) async {
    await FkViewLog.instance.init();
    const pageSize = 60;
    final all = FkViewLog.instance.all;
    final from = (page - 1) * pageSize;
    final List<FkViewLogEntry> slice = from >= all.length
        ? const <FkViewLogEntry>[]
        : all.sublist(from, (from + pageSize).clamp(0, all.length));
    return ComicsResponse.fromJson({
      'search_query': '',
      'total': all.length,
      'page_size': pageSize,
      'content': [for (final entry in slice) entry.comic.toJson()],
    });
  }

  Future<dynamic> deleteViewLogByComicId(int comicId) async {
    await FkViewLog.instance.remove(comicId);
    try {
      return await _invoke("delete_view_log_by_comic_id", comicId);
    } catch (_) {
      return null;
    }
  }

  Future<CategoriesResponse> categories() async {
    return _cachedEntity(
      _categoriesCache,
      _defaultCategoriesCacheKey,
      'categories',
      '',
      CategoriesResponse.fromJson,
      label: '分类',
    );
  }

  Future saveImageFileToGallery(String path) {
    return _transport.invokePlatform("saveImageFileToGallery", path);
  }

  Future saveProperty(String key, String v) {
    return _invoke("save_property", {"k": key, "v": v});
  }

  Future<AlbumResponse> album(
    int id, {
    bool ignoreViewLog = false,
    bool includeListingDate = true,
    bool forceRefresh = false,
    FkDataLoadInfoCallback? onLoadInfo,
  }) async {
    final cacheKey = "$id|$ignoreViewLog|$includeListingDate";
    final params = {
      "id": id,
      "ignore_view_log": ignoreViewLog,
      if (!includeListingDate) "include_listing_date": false,
      if (forceRefresh) "force_refresh": true,
    };
    if (forceRefresh) {
      _evictAlbumCache(id);
    }
    // A real visit updates backend history and clears deletion tombstones;
    // the backend caches the album payload while still recording visits.
    if (ignoreViewLog) {
      return _cachedEntity(
        _albumCache,
        cacheKey,
        'album',
        params,
        AlbumResponse.fromJson,
        label: '详情 $id',
        onLoadInfo: onLoadInfo,
      );
    }
    return _cachedEntity(
      _albumCache,
      cacheKey,
      'album',
      params,
      AlbumResponse.fromJson,
      label: '详情 $id',
      forceRefresh: forceRefresh,
      onLoadInfo: onLoadInfo,
    );
  }

  /// Any cached album payload for [id], without issuing a request.
  ///
  /// Different entry points store the same snapshot under different
  /// `ignore_view_log` / `include_listing_date` keys (the idle task uses the
  /// defaults), so the detail page checks every variant before waiting for the
  /// interface. Returns null when nothing has been cached yet.
  Future<AlbumResponse?> cachedAlbumOnly(int id) async {
    for (final ignore in [false, true]) {
      for (final listing in [false, true]) {
        final raw = await FkDataCache.instance.peek(
          'album|$id|$ignore|$listing',
        );
        if (raw == null) {
          continue;
        }
        AlbumResponse? decoded;
        try {
          decoded = decodeEntityResponse(raw, 'album', AlbumResponse.fromJson);
        } catch (_) {
          // Ignore malformed legacy payloads and keep looking.
          decoded = null;
        }
        if (decoded != null) {
          return decoded;
        }
      }
    }
    return null;
  }

  /// API publication date, separate from the core album request.
  Future<int?> albumListingDate(int id, {String? name}) async {
    final raw = await FkDataCache.instance.load(
      'album_listing_date|$id',
      ttl: const Duration(hours: 24),
      label: '上架日期 $id',
      fetch: () => _invoke('album_listing_date', {
        'id': id,
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      }),
    );
    final value = jsonDecode(raw);
    if (value == null) return null;
    if (value is int && value > 0) return value;
    throw const FormatException('Invalid album listing date');
  }

  Future<ChapterResponse> chapter(
    int id, {
    FkDataLoadInfoCallback? onLoadInfo,
  }) => _cachedEntity(
    _albumCache,
    'chapter|$id',
    'chapter',
    id,
    ChapterResponse.fromJson,
    label: '章节 $id',
    onLoadInfo: onLoadInfo,
  );

  Future<CommentPage> forum(String? mode, int? aid, int? uid, int page) async {
    final key = "$mode|$aid|$uid|$page";
    return _cachedEntity(
      _albumCache,
      'forum|$key',
      'forum',
      {"mode": mode, "aid": aid, "uid": uid, "page": page},
      CommentPage.fromJson,
      label: '评论 $aid 第$page页',
    );
  }

  Future<Favorite> favorites(int folderId, int page, String o) async {
    if (fkGuestOnly) {
      await FkLocalFavorites.instance.init();
      return FkLocalFavorites.instance.page(folderId, page, o);
    }
    return _entity('favorites', {
      'folder_id': folderId,
      'page': page,
      'o': o,
    }, Favorite.fromJson);
  }

  Future<Favorite> favorite() async {
    if (fkGuestOnly) {
      await FkLocalFavorites.instance.init();
      return FkLocalFavorites.instance.page(0, 1, 'mr');
    }
    return _entity('favorite', '', Favorite.fromJson);
  }

  /// Toggles the local favorite flag for [aid].
  ///
  /// [comic] carries the metadata the local store needs to list the entry.
  Future<ActionResponse> setFavorite(int aid, {ComicSimple? comic}) async {
    if (fkGuestOnly) {
      var now = FkLocalFavorites.instance.isFavorite(aid);
      if (comic != null) {
        now = FkLocalFavorites.instance.toggle(comic);
      } else if (now) {
        FkLocalFavorites.instance.remove(aid);
        now = false;
      }
      return ActionResponse(
        status: 'ok',
        msg: '',
        type: now ? 'add' : 'remove',
      );
    }
    final rsp = await _invoke("set_favorite", aid);
    _evictAlbumCache(aid);
    return decodeEntityResponse(rsp, "set_favorite", ActionResponse.fromJson);
  }

  Future createFavoriteFolder(String name) async {
    if (fkGuestOnly) {
      FkLocalFavorites.instance.createFolder(name);
      return 'ok';
    }
    return _invoke("create_favorite_folder", name);
  }

  Future deleteFavoriteFolder(int folderId) async {
    if (fkGuestOnly) {
      FkLocalFavorites.instance.deleteFolder(folderId);
      return 'ok';
    }
    return _invoke("delete_favorite_folder", folderId);
  }

  Future comicFavoriteFolderMove(int comicId, int folderId) async {
    if (fkGuestOnly) {
      FkLocalFavorites.instance.move(comicId, folderId);
      return 'ok';
    }
    return _invoke("comic_favorite_folder_move", [comicId, folderId]);
  }

  Future renameFavoriteFolder(int folderId, String name) async {
    if (fkGuestOnly) {
      FkLocalFavorites.instance.renameFolder(folderId, name);
      return 'ok';
    }
    return _invoke("rename_favorite_folder", ["$folderId", name]);
  }

  Future<GamePage> games(int page) => _cachedEntity(
    _categoriesCache,
    'games|$page',
    'games',
    page,
    GamePage.fromJson,
    label: '游戏 第$page页',
  );

  Future updateViewLog(
    int id,
    int lastViewChapterId,
    int lastViewPage, {
    ComicBasic? comic,
  }) async {
    if (comic != null) {
      await FkViewLog.instance.recordProgress(
        comic,
        lastViewChapterId,
        lastViewPage,
      );
    }
    try {
      return await _invoke("update_view_log", {
        "id": id,
        "last_view_chapter_id": lastViewChapterId,
        "last_view_page": lastViewPage,
      });
    } catch (_) {
      // Local history is authoritative; the backend copy is best-effort.
      return null;
    }
  }

  Future<ViewLog?> findViewLog(int id) async {
    await FkViewLog.instance.init();
    final local = FkViewLog.instance.find(id);
    if (local != null) {
      return local;
    }
    final raw = await FkDataCache.instance.load(
      'find_view_log|$id',
      ttl: const Duration(minutes: 1),
      label: '阅读进度 $id',
      fetch: () => _invoke('find_view_log', id),
    );
    return decodeNullableEntityResponse(raw, 'find_view_log', ViewLog.fromJson);
  }

  Future cleanAllCache() async {
    final rsp = await _invoke("clean_all_cache", "params");
    // Stored caches are solidified user data; only in-memory response caches
    // are dropped here. Deleting stored lists/detail payloads is explicit,
    // from the cache list screens.
    _clearResponseCaches();
    return rsp;
  }

  Future<List<ImageCacheDay>> imageCacheStats() =>
      _entities('image_cache_stats', '', ImageCacheDay.fromJson);

  Future<void> cleanImageCacheDates(List<String> dates) async {
    if (dates.isEmpty) return;
    await _invoke('clean_image_cache_dates', {'dates': dates});
    _clearResponseCaches();
  }

  Future<String> jm3x4Cover(int comicId, {bool forceRefresh = false}) {
    if (forceRefresh) {
      _coverCache.removeWhere((key) => key == '3x4|$comicId');
    }
    return _coverCache.load(
      "3x4|$comicId",
      () => _invoke("jm_3x4_cover", comicId),
      allowStaleOnError: true,
    );
  }

  Future<String> jmSquareCover(int comicId, {bool forceRefresh = false}) {
    if (forceRefresh) {
      _coverCache.removeWhere((key) => key == 'square|$comicId');
    }
    return _coverCache.load(
      "square|$comicId",
      () => _invoke("jm_square_cover", comicId),
      allowStaleOnError: true,
    );
  }

  Future<String> beginReaderSession() => _invoke('begin_reader_session', '');

  Future<void> endReaderSession(String token) async {
    await _invoke('end_reader_session', token);
  }

  Future<String> jmPageImage(
    int id,
    String imageName, {
    String? readerSession,
  }) {
    return _invoke("jm_page_image", {
      "id": id,
      "image_name": imageName,
      if (readerSession != null) "reader_session": readerSession,
    });
  }

  Future<String> jmPhotoImage(String imageName) {
    return _invoke("jm_photo_image", imageName);
  }

  Future<ImageSize> imageSize(String path) =>
      _entity('image_size', path, ImageSize.fromJson);

  Future<String> loadApiHost() {
    return _invoke("load_api_host", "");
  }

  Future<List<String>> loadApiHostList() async {
    return decodeStringListResponse(
      await _invoke("load_api_host_list", ""),
      "load_api_host_list",
      dedupe: true,
    );
  }

  Future<List<String>> refreshApiHostList() async {
    return decodeStringListResponse(
      await _invoke("refresh_api_host_list", ""),
      "refresh_api_host_list",
      dedupe: true,
    );
  }

  Future<String> loadCdnHost() {
    return _invoke("load_cdn_host", "");
  }

  Future<CdnHostOptions> loadCdnHostOptions() =>
      _entity('load_cdn_host_options', '', CdnHostOptions.fromJson);

  Future<String> saveApiHost(String choose) =>
      _changeRoute('save_api_host', choose);

  Future<String> saveCdnHost(String choose) =>
      _changeRoute('save_cdn_host', choose);

  Future<PreLoginResponse> preLogin() =>
      _entity('pre_login', '', PreLoginResponse.fromJson);

  Future<SelfInfo> login(String username, String password) async {
    final rsp = await _invoke("login", {
      "username": username,
      "password": password,
    });
    _clearResponseCaches();
    return decodeEntityResponse(rsp, "login", SelfInfo.fromJson);
  }

  Future logout() async {
    await _invoke("logout", {});
    _clearResponseCaches();
  }

  Future<CommentResponse> comment(int aid, String comment) => _entity(
    'comment',
    {'aid': aid, 'comment': comment},
    CommentResponse.fromJson,
  );

  Future<CommentResponse> childComment(
    int aid,
    String comment,
    int? commentId,
  ) async {
    return _entity('child_comment', {
      "aid": aid,
      "comment": comment,
      "comment_id": commentId,
    }, CommentResponse.fromJson);
  }

  Future<String> loadUsername() {
    return _invoke("load_username", "");
  }

  Future<String> loadLastLoginUsername() {
    return _invoke("loadLastLoginUsername", "");
  }

  Future<String> loadPassword() {
    return _invoke("load_password", "");
  }

  Future clearViewLog() async {
    await FkViewLog.instance.clear();
    try {
      return await _invoke("clear_view_log", "");
    } catch (_) {
      return null;
    }
  }

  Future<List<SearchHistory>> lastSearchHistories(int count) async {
    if (count <= 0) {
      // 调用方用 0 表示不展示搜索历史；直接在 Dart 侧短路，避免一次无意义桥接调用。
      return const <SearchHistory>[];
    }
    final raw = await FkDataCache.instance.load(
      'last_search_histories|$count',
      ttl: const Duration(hours: 12),
      label: '搜索历史',
      fetch: () => _invoke('last_search_histories', '$count'),
    );
    return decodeEntityListResponse(
      raw,
      'last_search_histories',
      SearchHistory.fromJson,
    );
  }

  /// Download list
  Future<List<DownloadAlbum>> allDownloads() =>
      _entities('all_downloads', '', DownloadAlbum.fromJson);

  Future<void> pauseDownload(int id) async {
    await _invoke('pause_download', id);
  }

  Future<void> resumeDownload(int id, {String? locale}) async {
    await DownloadNotifications.request(locale: locale);
    await _invoke('resume_download', id);
  }

  Future<DownloadAlbum?> downloadAlbumById(int id) async {
    // 下载详情页轮询只需要摘要字段；后端单项接口复用 all_downloads 的 wire 形状。
    return _nullableEntity(
      'download_album_by_id',
      '$id',
      DownloadAlbum.fromJson,
    );
  }

  /// Find download item
  Future<DownloadCreate?> downloadById(int id) =>
      _nullableEntity('download_by_id', '$id', DownloadCreate.fromJson);

  /// Create download task
  Future<dynamic> createDownload(
    DownloadCreate create, {
    String? locale,
  }) async {
    await DownloadNotifications.request(locale: locale);
    return _invoke("create_download", create);
  }

  /// Download image list
  Future<List<DlImage>> dlImageByChapterId(int id) =>
      _entities('dl_image_by_chapter_id', '$id', DlImage.fromJson);

  /// Optional, read-only local availability probe. Older backends may not
  /// implement it; callers must treat errors/unknown payloads as unavailable.
  Future<List<DlImage>> dlImageLocalAvailability(int id) async {
    try {
      return await _entities(
        'dl_image_local_availability',
        '$id',
        DlImage.fromJson,
      );
    } catch (_) {
      return const <DlImage>[];
    }
  }

  Future<dynamic> deleteDownload(int id) async {
    return _invoke("delete_download", id);
  }

  Future<dynamic> renewAllDownloads({String? locale}) async {
    await DownloadNotifications.request(locale: locale);
    return _invoke("renew_all_downloads", "");
  }

  /// Get Android refresh modes
  Future<List<AndroidDisplayMode>> loadAndroidModes() async {
    try {
      final raw = await _transport.invokePlatform("androidGetModes");
      return AndroidDisplayMode.decode(raw);
    } on PlatformException catch (e, s) {
      // 刷新率模式只影响设置页展示；通道异常时降级为空列表，避免应用初始化被阻断。
      debugPrient(
        "androidGetModes fallback []: ${e.runtimeType}/${s.runtimeType}",
      );
      return const <AndroidDisplayMode>[];
    }
  }

  /// Set Android refresh mode
  Future<void> setAndroidMode(int modeId) async {
    await _transport.invokePlatform('androidSetMode', {'modeId': modeId});
  }

  /// Get Android SDK version
  Future<int> androidGetVersion() async {
    if (Platform.isAndroid) {
      return await _transport.invokePlatform("androidGetVersion", {});
    }
    return 0;
  }

  Future export_jm_jpegs(List<int> idList, String path, bool deleteExported) {
    return _invoke("export_jm_jpegs", {
      "comic_id": idList,
      "dir": path,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_zip(List<int> idList, String path, bool deleteExported) {
    return _invoke("export_jm_zip", {
      "comic_id": idList,
      "dir": path,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_zip_single(
    int id,
    String folder,
    String? rename,
    bool deleteExported,
  ) {
    return _invoke("export_jm_zip_single", {
      "id": id,
      "folder": folder,
      "rename": rename,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_jpegs_zip_single(
    int id,
    String folder,
    String? rename,
    bool deleteExported,
  ) {
    return _invoke("export_jm_jpegs_zip_single", {
      "id": id,
      "folder": folder,
      "rename": rename,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_jmi(List<int> idList, String path, bool deleteExported) {
    return _invoke("export_jm_jmi", {
      "comic_id": idList,
      "dir": path,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_jmi_single(
    int id,
    String folder,
    String? rename,
    bool deleteExported,
  ) {
    return _invoke("export_jm_jmi_single", {
      "id": id,
      "folder": folder,
      "rename": rename,
      "delete_exported": deleteExported,
    });
  }

  Future export_cbzs_zip_single(
    int id,
    String folder,
    String? rename,
    bool deleteExported,
  ) {
    return _invoke("export_cbzs_zip_single", {
      "id": id,
      "folder": folder,
      "rename": rename,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_pdf(int id, String folder, bool deleteExported) {
    return _invoke("export_jm_pdf", {
      "comic_id": [id],
      "dir": folder,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_pdf2(int id, String folder, bool deleteExported) {
    return _invoke("export_jm_pdf2", {
      "comic_id": [id],
      "dir": folder,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_epub(List<int> idList, String path, bool deleteExported) {
    return _invoke("export_jm_epub", {
      "comic_id": idList,
      "dir": path,
      "delete_exported": deleteExported,
    });
  }

  Future export_jm_epub_single(
    int id,
    String folder,
    String? rename,
    bool deleteExported,
  ) {
    return _invoke("export_jm_epub_single", {
      "id": id,
      "folder": folder,
      "rename": rename,
      "delete_exported": deleteExported,
    });
  }

  Future import_jm_zip(String path) {
    debugPrient('[import] type=zip pathProvided=${path.isNotEmpty}');
    return _invoke("import_jm_zip", path);
  }

  Future import_jm_jmi(String path) {
    debugPrient('[import] type=jmi pathProvided=${path.isNotEmpty}');
    return _invoke("import_jm_jmi", path);
  }

  Future import_jm_dir(String path) {
    debugPrient('[import] type=dir pathProvided=${path.isNotEmpty}');
    return _invoke("import_jm_dir", path);
  }

  Future<IsPro> isPro() => _entity('is_pro', '', IsPro.fromJson);

  Future<ProInfoAll> proInfoAll() => _cachedEntity(
    _albumCache,
    'pro_info_all',
    'pro_info_all',
    '',
    ProInfoAll.fromJson,
    label: 'Pro 信息',
  );

  Future reloadPro() {
    return _invoke("reload_pro", "");
  }

  Future inputCdKey(String cdKey) {
    return _invoke("input_cd_key", cdKey);
  }

  Future checkPat(String accessKey) {
    return _invoke("check_pat", accessKey);
  }

  Future bindPatAccount(String accessKey, String username) {
    return _invoke(
      "bind_pat",
      jsonEncode({"access_key": accessKey, "username": username}),
    );
  }

  Future reloadPatAccount() {
    return _invoke("reload_pat_account", "");
  }

  Future clearPat() {
    return _invoke("clear_pat", "");
  }

  Future<int> load_download_thread() async {
    // 线程上下限由后端统一维护；前端只解析稳定的标量响应并提供桥接故障回退值。
    return decodeBackendInt(
      await _invoke("load_download_thread", ""),
      fallback: _downloadThreadMin,
    );
  }

  Future set_download_thread(int count) {
    // 线程范围只在后端归一化，避免前后端维护两套容易漂移的边界常量。
    return _invoke("set_download_thread", "$count");
  }

  Future clearAllSearchLog() {
    return _invoke("clear_all_search_log", "");
  }

  Future clearASearchLog(String log) {
    return _invoke("clear_a_search_log", log);
  }

  Future<String> setProxy(String url) => _changeRoute('set_proxy', url);

  Future<String> getProxy() {
    return _invoke("get_proxy", "");
  }

  Future webDavSync(dynamic params) {
    return _invoke("sync_webdav", params);
  }

  Future<String> iosGetDocumentDir() async {
    return await _transport.invokePlatform("iosGetDocumentDir");
  }

  Future<String> androidDefaultExportsDir() async {
    return await _transport.invokePlatform("androidDefaultExportsDir");
  }

  /// The app's own external package directory
  /// (`/storage/emulated/<user>/Android/data/act.fk.jmc`). Reading and writing
  /// this path needs no storage permission.
  Future<String> androidAppCacheRoot() async {
    final path = await _transport.invokePlatform('androidAppCacheRoot');
    if (path is! String || path.isEmpty) {
      throw const FormatException('Missing Android app cache root');
    }
    return path;
  }

  Future<String> androidDirectoryPath(Uri directory) async {
    final path = await _transport.invokePlatform(
      'androidDirectoryPath',
      directory.toString(),
    );
    if (path is! String || path.isEmpty) {
      throw const FormatException('Missing Android directory path');
    }
    return path;
  }

  /// Opens the Android SAF directory picker at [initialPath] (when it is on
  /// primary shared storage) and returns the resolved file path, or null when
  /// the user cancels.
  Future<String?> androidPickDirectory(String initialPath) async {
    final raw = await _transport.invokePlatform(
      'androidPickDirectory',
      initialPath,
    );
    if (raw is! String || raw.isEmpty) {
      return null;
    }
    return androidDirectoryPath(Uri.parse(raw));
  }

  Future<String> getDownloadAndExportTo() async {
    return await _invoke("get_download_and_export_to", "");
  }

  /// Android power state: whether Battery Saver is on and whether this app is
  /// exempt from battery optimizations (the power-save allowlist that also
  /// decides whether a background app may use the network).
  Future<Map<String, bool>> androidPowerStatus() async {
    final raw = await _transport.invokePlatform('androidPowerStatus');
    if (raw is! Map) {
      throw const FormatException('Missing Android power status');
    }
    return <String, bool>{
      'powerSaveMode': raw['powerSaveMode'] == true,
      'ignoringBatteryOptimizations':
          raw['ignoringBatteryOptimizations'] == true,
    };
  }

  /// Opens the system prompt that adds this app to the power-save allowlist.
  Future<void> androidRequestIgnoreBatteryOptimizations() async {
    await _transport.invokePlatform('androidRequestIgnoreBatteryOptimizations');
  }

  /// Holds a foreground notification while the idle task downloads in the
  /// background, so Android keeps background network available.
  Future<void> androidStartIdleKeepAlive(String title, String content) async {
    await _transport.invokePlatform('androidStartIdleKeepAlive', {
      'title': title,
      'content': content,
    });
  }

  Future<void> androidStopIdleKeepAlive() async {
    await _transport.invokePlatform('androidStopIdleKeepAlive');
  }

  Future<String> getEffectiveDownloadDir() =>
      _invoke('get_effective_download_dir', '');

  Future<String> getHomeDir() async {
    return await _invoke("getHomeDir", "");
  }

  Future setDownloadAndExportTo(String path) async {
    return await _invoke("set_download_and_export_to", path);
  }

  Future<int> ping(String idx) async {
    debugPrient("PING API $idx");
    return decodeBackendInt(await _invoke("ping_server", idx), fallback: 0);
  }

  Future<int> pingCdn(String idx) async {
    debugPrient("PING CDN $idx");
    return decodeBackendInt(await _invoke("ping_cdn", idx), fallback: 0);
  }

  Future mkdirs(String path) {
    return _invoke("mkdirs", path);
  }

  Future androidMkdirs(String path) async {
    return await _transport.invokePlatform("androidMkdirs", path);
  }

  Future<String> picturesDir() async {
    return await _transport.invokePlatform("picturesDir");
  }

  Future<String> copyPictureToFolder(String folder, String path) async {
    return await _invoke("copyPictureToFolder", {
      "folder": folder,
      "path": path,
    });
  }

  Future<String> getProServerName() async {
    final name = await _invoke("get_pro_server_name", "");
    return name.isEmpty ? "HK" : name;
  }

  Future setProServerName(String serverName) {
    return _invoke("set_pro_server_name", serverName);
  }

  Future<bool> verifyAuthentication({
    String title = 'Verify identity',
    String description = 'Please verify your identity',
    String cancelLabel = 'Cancel',
  }) async {
    return await _transport.invokePlatform("verifyAuthentication", {
      'title': title,
      'description': description,
      'cancelLabel': cancelLabel,
    });
  }

  Future<String> daily(int uid) {
    return _invoke("daily", uid);
  }

  Future<WeekData> week(int page) => _cachedEntity(
    _categoriesCache,
    'week|$page',
    'week',
    {'page': page},
    WeekData.fromJson,
    label: '周表 第$page页',
  );

  Future<WeekFilterResponse> weekFilter(
    String categoryId,
    String typeId,
    int page,
  ) async {
    return _cachedEntity(
      _categoriesCache,
      '$categoryId|$typeId|$page',
      'week_filter',
      {"category_id": categoryId, "type_id": typeId, "page": page},
      WeekFilterResponse.fromJson,
      label: '周表筛选 第$page页',
    );
  }
}
