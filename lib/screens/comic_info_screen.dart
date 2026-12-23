import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/basic/navigator.dart';
import 'package:jmcomic3/configs/detail_image_columns.dart';
import 'package:jmcomic3/configs/ignore_view_log.dart';
import 'package:jmcomic3/configs/login.dart';
import 'package:jmcomic3/fk_ext/images/fk_idle_backfill.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache_index.dart';
import 'package:jmcomic3/fk_ext/local/fk_local_favorites.dart';
import 'package:jmcomic3/fk_ext/local/fk_view_log.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager_button.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager_dialog.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'comic_download_screen.dart';
import 'comic_reader_screen.dart';
import 'detail_image_viewer_screen.dart';
import 'comic_search_screen.dart';
import 'components/comic_detail_header.dart';
import 'components/fk_cache_permission_button.dart';
import 'components/images.dart';
import 'components/right_click_pop.dart';

ComicBasic? effectiveComicInfoSimple(ComicBasic? simple, int comicId) {
  if (simple == null || simple.id != comicId || simple.name.trim().isEmpty) {
    return null;
  }
  final normalized = simple.name.trim().toUpperCase().replaceAll(
    RegExp(r'[\s#]+'),
    '',
  );
  // A local ID-only history entry must not hide the album's real metadata.
  if (normalized == comicId.toString() || normalized == 'JM$comicId') {
    return null;
  }
  return simple;
}

({int chapterId, int page, bool continuing}) comicDetailReadingTarget(
  AlbumResponse album,
  ViewLog? viewLog,
) {
  final canResume =
      viewLog != null &&
      viewLog.id == album.id &&
      viewLog.lastViewChapterId > 0 &&
      (album.series.isEmpty
          ? viewLog.lastViewChapterId == album.id
          : album.series.any(
              (chapter) => chapter.id == viewLog.lastViewChapterId,
            ));
  if (canResume) {
    return (
      chapterId: viewLog.lastViewChapterId,
      page: viewLog.lastViewPage < 0 ? 0 : viewLog.lastViewPage,
      continuing: true,
    );
  }
  return (
    chapterId: album.initialReadableChapterId,
    page: 0,
    continuing: false,
  );
}

class ComicInfoScreen extends StatefulWidget {
  final int comicId;
  final ComicBasic? simple;

  const ComicInfoScreen(this.comicId, this.simple, {super.key});

  @override
  State<ComicInfoScreen> createState() => _ComicInfoScreenState();
}

class _ComicInfoScreenState extends State<ComicInfoScreen> with RouteAware {
  static const _contentWidth = 800.0;
  bool _favouriteLoading = false;
  bool _refreshing = false;
  bool _refreshingPreloaded = false;
  String _preloadSignature = '';
  bool _isDownloaded = false;
  int _selectedChapterId = 0;
  Future<ChapterResponse>? _chapterFuture;
  final Map<String, String> _detailLocalPaths = {};
  final Map<String, Size> _detailImageSizes = {};
  bool _favorite = false;
  int _imageRevision = 0;
  ModalRoute<void>? _route;
  late Future<AlbumResponse> _albumFuture = _loadAlbum();
  Future<int?>? _listingDateFuture;
  int _albumGeneration = 0;
  late Future<ViewLog?> _viewFuture = methods.findViewLog(widget.comicId);

  Future<AlbumResponse> _loadAlbum({bool forceRefresh = false}) async {
    final generation = ++_albumGeneration;
    final comicId = widget.comicId;
    final album = await methods.album(
      comicId,
      ignoreViewLog: currentIgnoreVewLog(),
      includeListingDate: false,
      forceRefresh: forceRefresh,
    );
    if (mounted &&
        widget.comicId == comicId &&
        generation == _albumGeneration) {
      // The favorite flag is local: the backend snapshot may be stale.
      await FkLocalFavorites.instance.init();
      _favorite = FkLocalFavorites.instance.isFavorite(comicId);
      album.isFavorite = _favorite;
      if (_favorite) {
        // Refresh the local entry with the album's real metadata (a favorite
        // added before the album API resolved may only have the comic id).
        await FkLocalFavorites.instance.updateComic(_favoriteEntry(album));
      }
      // Remember which chapters belong to this comic so the cache list can
      // attribute chapter page folders to it.
      FkImageCacheIndex.instance.registerComic(
        id: album.id,
        name: album.name,
        chapters: [album.id, for (final series in album.series) series.id],
      );
      // The idle task trusts the database's "complete" marker to skip already
      // finished favorites. Verify that marker when this detail is opened: if
      // the measured cache no longer matches the recorded total, put the comic
      // back into the idle queue instead of leaving it skipped forever.
      unawaited(_verifyPreloadedCount(album.id));
      FkTaskManager.instance.updateDetailComicName(album.name);
      // Opening the detail page is itself a history entry; refresh the
      // continue-reading target from the local record.
      await FkViewLog.instance.recordAlbum(album);
      _viewFuture = Future<ViewLog?>.value(FkViewLog.instance.find(comicId));
      try {
        final download = await methods.downloadAlbumById(comicId);
        _isDownloaded = download?.isDownloaded ?? false;
      } catch (_) {
        _isDownloaded = false;
      }
      _selectedChapterId = album.initialReadableChapterId;
      _chapterFuture = _loadDetailChapter(album, _selectedChapterId);
      // An uncached API publication date must not delay reading controls.
      _listingDateFuture = album.addtime != null
          ? null
          : methods
                .albumListingDate(comicId, name: album.name)
                .onError((error, stack) => null);
    }
    return album;
  }

  Future<void> _verifyPreloadedCount(int comicId) async {
    try {
      final cached = await FkImageCacheIndex.instance.recountComic(comicId);
      final total = FkImageCacheIndex.instance.imageTotalOf(comicId);
      if (total <= 0 || cached < total) {
        FkIdleBackfill.instance.recheckComic(comicId);
      }
    } catch (error) {
      debugPrient('detail preload verify $comicId failed: $error');
    }
  }

  Future<ChapterResponse> _loadDetailChapter(
    AlbumResponse album,
    int chapterId,
  ) async {
    ChapterResponse? chapter;
    final locals = <String, String>{};
    if (_isDownloaded) {
      try {
        final images = await methods.dlImageByChapterId(chapterId);
        if (images.isNotEmpty) {
          final series = album.series.where((item) => item.id == chapterId);
          final name = series.isEmpty ? album.name : series.first.name;
          for (final image in images) {
            final path = image.localPath?.trim();
            if (path != null && path.isNotEmpty) {
              locals[image.name] = path;
            }
          }
          chapter = ChapterResponse(
            id: chapterId,
            series: album.series,
            tags: album.tags.join(' / '),
            name: name,
            images: [for (final image in images) image.name],
            seriesId: album.id,
            isFavorite: album.isFavorite,
            liked: false,
            offlineImages: images,
          );
        }
      } catch (_) {}
    }
    chapter ??= await methods.chapter(chapterId);
    if (mounted && chapterId == _selectedChapterId) {
      _detailLocalPaths
        ..clear()
        ..addAll(locals);
      FkTaskManager.instance.updateDetailChapter(
        chapterId: chapter.id,
        chapterName: chapter.name,
        images: chapter.images,
        localPaths: Map<String, String>.from(locals),
      );
      // Record how many of this chapter's images are already preloaded into
      // cache A; the idle task reuses this count to skip full scans.
      unawaited(
        FkImageCacheIndex.instance.recountChapter(widget.comicId, chapter.id),
      );
    }
    return chapter;
  }

  void _openDetailImage(ChapterResponse chapter, int index) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DetailImageViewerScreen(
          chapterId: chapter.id,
          images: chapter.images,
          localPaths: Map<String, String>.from(_detailLocalPaths),
          title: chapter.name,
          initialIndex: index,
        ),
      ),
    );
  }

  Future<void> _cycleDetailImageSize() async {
    await cycleDetailImageColumns();
    if (mounted) setState(() {});
  }

  /// Minimal local-favorite payload built from the album snapshot.
  ComicSimple _favoriteEntry(AlbumResponse album) {
    return ComicSimple(
      id: album.id,
      author: album.author.join('/'),
      description: album.description,
      name: album.name,
      image: album.images.isEmpty ? '' : album.images.first,
      updateAt: album.updateAt,
      addtime: album.addtime,
      category: ComicSimpleCategory(),
      categorySub: ComicSimpleCategory(),
    );
  }

  /// Minimal local-favorite payload available before the album API resolves.
  ComicSimple _favoriteEntryFromSimple() {
    final simple = effectiveComicInfoSimple(widget.simple, widget.comicId);
    return ComicSimple(
      id: widget.comicId,
      author: simple?.author ?? '',
      description: simple?.description ?? '',
      name: simple?.name ?? '',
      image: simple?.image ?? '',
      updateAt: simple?.updateAt,
      addtime: simple?.addtime,
      category: ComicSimpleCategory(),
      categorySub: ComicSimpleCategory(),
    );
  }

  @override
  void initState() {
    super.initState();
    _favorite = FkLocalFavorites.instance.isFavorite(widget.comicId);
    FkTaskManager.instance.enterDetailTask(
      comicId: widget.comicId,
      comicName:
          effectiveComicInfoSimple(widget.simple, widget.comicId)?.name ??
          'ID ${widget.comicId}',
    );
    FkTaskManager.instance.revision.addListener(_onTaskChanged);
    unawaited(_initFavorite());
  }

  void _onTaskChanged() {
    if (!mounted) {
      return;
    }
    final detail = FkTaskManager.instance.detail;
    if (!detail.running && detail.dataLoaded && detail.chapterId > 0) {
      final signature = '${detail.chapterId}:${detail.cached}';
      if (signature != _preloadSignature) {
        _preloadSignature = signature;
        unawaited(
          FkImageCacheIndex.instance.recountChapter(
            widget.comicId,
            detail.chapterId,
          ),
        );
      }
    }
    setState(() => _imageRevision++);
  }

  Future<void> _refreshPreloadedCounts() async {
    if (_refreshingPreloaded) {
      return;
    }
    setState(() => _refreshingPreloaded = true);
    try {
      await FkImageCacheIndex.instance.init();
      await FkImageCacheIndex.instance.recountComic(widget.comicId);
      final preloaded = FkImageCacheIndex.instance.preloadedOf(widget.comicId);
      if (mounted) {
        defaultToast(
          context,
          context.l10n.tr(
            '已更新预加载图片：$preloaded 张',
            en: 'Preloaded images updated: $preloaded',
          ),
        );
      }
    } catch (error) {
      if (mounted) defaultToast(context, '$error');
    } finally {
      if (mounted) setState(() => _refreshingPreloaded = false);
    }
  }

  Future<void> _initFavorite() async {
    await FkLocalFavorites.instance.init();
    if (!mounted) return;
    setState(() {
      _favorite = FkLocalFavorites.instance.isFavorite(widget.comicId);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _route) {
      routeObserver.unsubscribe(this);
      _route = route;
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void didUpdateWidget(covariant ComicInfoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comicId != widget.comicId) {
      FkTaskManager.instance.exitDetailTask(oldWidget.comicId);
      FkTaskManager.instance.enterDetailTask(
        comicId: widget.comicId,
        comicName:
            effectiveComicInfoSimple(widget.simple, widget.comicId)?.name ??
            'ID ${widget.comicId}',
      );
      _listingDateFuture = null;
      _albumFuture = _loadAlbum();
      _viewFuture = methods.findViewLog(widget.comicId);
      _detailLocalPaths.clear();
      _detailImageSizes.clear();
      _imageRevision++;
      _favorite = FkLocalFavorites.instance.isFavorite(widget.comicId);
      unawaited(_initFavorite());
    }
  }

  @override
  void didPopNext() {
    setState(() {
      _viewFuture = methods.findViewLog(widget.comicId);
    });
  }

  @override
  void dispose() {
    FkTaskManager.instance.revision.removeListener(_onTaskChanged);
    FkTaskManager.instance.exitDetailTask(widget.comicId);
    routeObserver.unsubscribe(this);
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_favouriteLoading || _refreshing) return;
    final future = _loadAlbum(forceRefresh: true);
    setState(() {
      _refreshing = true;
      _listingDateFuture = null;
      _albumFuture = future;
      _viewFuture = methods.findViewLog(widget.comicId);
    });
    try {
      await future;
    } catch (_) {
      // The album FutureBuilder owns the retry state.
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _search(String keyword) => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => ComicSearchScreen(initKeywords: keyword)),
  );

  Future<void> _download(AlbumResponse album) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => ComicDownloadScreen(album)));
    if (!mounted) return;
    try {
      final download = await methods.downloadAlbumById(album.id);
      if (mounted) {
        setState(() => _isDownloaded = download?.isDownloaded ?? false);
      }
    } catch (_) {}
  }

  void _read(AlbumResponse album, int chapterId, int page) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ComicReaderScreen(
          comic: albumToSimple(album),
          series: album.series,
          chapterId: chapterId,
          initRank: page,
          loadChapter: methods.chapter,
        ),
      ),
    );
  }

  Future<void> _changeFavourite(AlbumResponse? album) async {
    if (_favouriteLoading) return;
    if (!mounted) {
      return;
    }
    setState(() => _favouriteLoading = true);
    try {
      // Guest favorites are local, so this works before the album API returns.
      await FkLocalFavorites.instance.init();
      final response = await methods.setFavorite(
        widget.comicId,
        comic: album == null
            ? _favoriteEntryFromSimple()
            : _favoriteEntry(album),
      );
      if (!mounted) return;
      if (const {
        '0',
        'false',
        'error',
        'fail',
        'failed',
      }.contains(response.status.trim().toLowerCase())) {
        throw StateError(
          response.msg.isEmpty
              ? context.l10n.tr('收藏操作失败', en: 'Could not update favorites')
              : response.msg,
        );
      }
      final favorite = switch (response.type.toLowerCase()) {
        'add' => true,
        'remove' => false,
        _ => !_favorite,
      };
      setState(() {
        _favorite = favorite;
        album?.isFavorite = favorite;
      });
      defaultToast(
        context,
        favorite
            ? context.l10n.tr('收藏成功', en: 'Favorited')
            : context.l10n.tr('已取消收藏', en: 'Removed from favorites'),
      );
      if (favorite) {
        if (album != null) {
          // Persist real metadata once it is available.
          await FkLocalFavorites.instance.updateComic(_favoriteEntry(album));
        }
        if (!await fav(context) || !mounted || favData.isEmpty) return;
        final folder = await chooseMapDialog<int>(
          context,
          title: context.l10n.tr('移动到资料夹', en: 'Move to folder'),
          values: {
            for (final item in favData) item.name: item.fid,
            context.l10n.tr('默认 / 不移动', en: 'Default / Keep'): 0,
          },
        );
        if (!mounted) return;
        if (folder != null && folder != 0) {
          await methods.comicFavoriteFolderMove(widget.comicId, folder);
          if (mounted) {
            defaultToast(
              context,
              context.l10n.tr('移动成功', en: 'Moved successfully'),
            );
          }
        }
      }
    } catch (error) {
      if (mounted) defaultToast(context, '$error');
    } finally {
      if (mounted) setState(() => _favouriteLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = Theme.of(context).scaffoldBackgroundColor;
    return rightClickPop(
      context: context,
      child: FutureBuilder<AlbumResponse>(
        future: _albumFuture,
        builder: (context, snapshot) {
          final album =
              snapshot.connectionState == ConnectionState.done &&
                  !snapshot.hasError
              ? snapshot.data
              : null;
          return Scaffold(
            backgroundColor: background,
            appBar: AppBar(
              backgroundColor: background,
              leading: _navButton(
                Icons.chevron_left,
                () => Navigator.maybePop(context),
                context.l10n.tr('返回', en: 'Back'),
              ),
              actions: [
                const FkCachePermissionButton(),
                _preloadCountBadge(),
                _navButton(
                  Icons.cached,
                  _refreshingPreloaded ? null : _refreshPreloadedCounts,
                  context.l10n.tr(
                    '刷新预加载图片数量',
                    en: 'Refresh preloaded image count',
                  ),
                ),
                FkTaskManagerButton(
                  onPressed: () => showFkTaskManagerDialog(context),
                ),
                if (!_isDownloaded)
                  _navButton(
                    Icons.file_download_outlined,
                    album == null ? null : () => _download(album),
                    context.l10n.tr('下载', en: 'Download'),
                  ),
                _navButton(
                  _favorite ? Icons.bookmark : Icons.bookmark_border,
                  _favouriteLoading ? null : () => _changeFavourite(album),
                  context.l10n.tr('收藏', en: 'Favorites'),
                  color: _favorite ? Colors.red : null,
                ),
                const SizedBox(width: 8),
              ],
            ),
            body: album != null
                ? _body(album)
                : _loadingOrError(
                    snapshot.connectionState == ConnectionState.done &&
                        snapshot.hasError,
                  ),
            bottomNavigationBar: _bottomBar(album, background),
          );
        },
      ),
    );
  }

  Widget _navButton(
    IconData icon,
    VoidCallback? onPressed,
    String tooltip, {
    Color? color,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      iconSize: 24,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      icon: Icon(icon, color: color),
    );
  }

  Widget _loadingOrError(bool error) {
    final simple = effectiveComicInfoSimple(widget.simple, widget.comicId);
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _contentWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final compact =
                      constraints.maxWidth <= 360 ||
                      MediaQuery.textScalerOf(context).scale(16) > 20;
                  final coverWidth = compact ? 104.0 : 120.0;
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: JM3x4Cover(
                            key: const Key('comic-detail-cover'),
                            comicId: widget.comicId,
                            width: coverWidth,
                            height: coverWidth * 4 / 3,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  simple?.name ??
                                      context.l10n.tr(
                                        '漫画详情',
                                        en: 'Comic details',
                                      ),
                                  key: const Key('comic-detail-title'),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w500,
                                    height: 1.35,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                if (simple?.author.trim().isNotEmpty ==
                                    true) ...[
                                  const SizedBox(height: 10),
                                  Text(
                                    '${context.l10n.tr('作者', en: 'Author')}: ${simple!.author}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
                child: Center(
                  child: error
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.cloud_off_outlined, size: 32),
                            const SizedBox(height: 12),
                            Text(
                              context.l10n.tr(
                                '漫画详情加载失败',
                                en: 'Could not load comic',
                              ),
                            ),
                            TextButton.icon(
                              key: const ValueKey('comic-detail-retry'),
                              onPressed: _refresh,
                              icon: const Icon(Icons.refresh),
                              label: Text(context.l10n.tr('重试', en: 'Retry')),
                            ),
                          ],
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(strokeWidth: 2),
                            const SizedBox(height: 12),
                            Text(context.l10n.loading),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(AlbumResponse album) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final indicatorSurface = theme.brightness == Brightness.dark
        ? scheme.surfaceContainerHigh
        : scheme.surfaceContainerLowest;
    return RefreshIndicator(
      onRefresh: _refresh,
      displacement: 56,
      strokeWidth: 2.2,
      color: scheme.primary,
      backgroundColor: indicatorSurface,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: SingleChildScrollView(
          key: const ValueKey('comic-detail-scroll'),
          physics: _refreshing
              ? const NeverScrollableScrollPhysics()
              : const _DampedPullScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _contentWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ComicDetailHeader(
                    key: ValueKey(album.id),
                    album: album,
                    listingDateFuture: _listingDateFuture,
                    simple: effectiveComicInfoSimple(
                      widget.simple,
                      widget.comicId,
                    ),
                    onSearch: _search,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                    child: _chapterSection(album),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chapterSection(AlbumResponse album) {
    final series = album.series;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (series.length > 1) ...[
          SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: series.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final chapter = series[index];
                return ChoiceChip(
                  label: Text(chapter.name),
                  selected: chapter.id == _selectedChapterId,
                  showCheckmark: false,
                  onSelected: (selected) {
                    if (!selected || chapter.id == _selectedChapterId) return;
                    FkTaskManager.instance.prepareDetailChapter(
                      chapterId: chapter.id,
                      chapterName: chapter.name,
                    );
                    setState(() {
                      _selectedChapterId = chapter.id;
                      _detailLocalPaths.clear();
                      _detailImageSizes.clear();
                      _chapterFuture = _loadDetailChapter(album, chapter.id);
                    });
                  },
                );
              },
            ),
          ),
          const SizedBox(height: 12),
        ],
        FutureBuilder<ChapterResponse>(
          future: _chapterFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              );
            }
            if (snapshot.hasError || snapshot.data == null) {
              return Center(
                child: TextButton.icon(
                  onPressed: () => setState(() {
                    _chapterFuture = _loadDetailChapter(
                      album,
                      _selectedChapterId,
                    );
                  }),
                  icon: const Icon(Icons.refresh),
                  label: Text(
                    context.l10n.tr('加载章节失败，重试', en: 'Retry chapter'),
                  ),
                ),
              );
            }
            final chapter = snapshot.data!;
            if (chapter.images.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    context.l10n.tr('本章暂无图片', en: 'No images in this chapter'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              );
            }
            final columns = currentDetailImageColumns();
            if (columns <= 1) {
              // Large mode: full width, natural aspect ratio, never cropped.
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var index = 0; index < chapter.images.length; index++)
                    _largeDetailImage(chapter, index),
                ],
              );
            }
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: 6,
                mainAxisSpacing: 6,
                childAspectRatio: 3 / 4,
              ),
              itemCount: chapter.images.length,
              itemBuilder: (context, index) {
                final name = chapter.images[index];
                final localPath = _detailLocalPaths[name];
                return GestureDetector(
                  onTap: () => _openDetailImage(chapter, index),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox.expand(
                      child: JMPageImage(
                        chapter.id,
                        name,
                        localPath: localPath,
                        localOnly: localPath != null,
                        cacheOnly: true,
                        cacheRevision: _imageRevision,
                        preserveSourceAspectRatio: true,
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ],
    );
  }

  /// Large mode draws one page per row at its real aspect ratio. The image
  /// keeps its full width and `BoxFit.contain` prevents any cropping.
  Widget _largeDetailImage(ChapterResponse chapter, int index) {
    final name = chapter.images[index];
    final localPath = _detailLocalPaths[name];
    final size = _detailImageSizes[name];
    final ratio = size != null && size.width > 0 && size.height > 0
        ? size.width / size.height
        : 3 / 4;
    return Padding(
      padding: EdgeInsets.only(
        bottom: index == chapter.images.length - 1 ? 0 : 6,
      ),
      child: GestureDetector(
        onTap: () => _openDetailImage(chapter, index),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: AspectRatio(
            aspectRatio: ratio,
            child: JMPageImage(
              chapter.id,
              name,
              localPath: localPath,
              localOnly: localPath != null,
              cacheOnly: true,
              cacheRevision: _imageRevision,
              preserveSourceAspectRatio: true,
              fit: BoxFit.contain,
              onTrueSize: (measured) {
                if (!mounted || measured.width <= 0 || measured.height <= 0) {
                  return;
                }
                final previous = _detailImageSizes[name];
                if (previous != null &&
                    (previous.width - measured.width).abs() < .5 &&
                    (previous.height - measured.height).abs() < .5) {
                  return;
                }
                setState(() => _detailImageSizes[name] = measured);
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Cached / total images of the selected chapter, shown in the top bar.
  ///
  /// The detail preload keeps retrying failed images automatically, so no
  /// failure count or manual retry is surfaced here.
  Widget _preloadCountBadge() {
    final stats = FkTaskManager.instance.detail;
    if (stats.comicId != widget.comicId ||
        stats.chapterId != _selectedChapterId ||
        stats.total <= 0) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Text(
        '${stats.cached}/${stats.total}',
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _bottomBar(AlbumResponse? album, Color background) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [background.withValues(alpha: 0), background, background],
          stops: const [0, .3, 1],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _contentWidth - 32),
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('comic-detail-image-size'),
                    tooltip: context.l10n.tr('图片大小', en: 'Image size'),
                    onPressed: _cycleDetailImageSize,
                    icon: Icon(
                      currentDetailImageMode() == detailImageModeLarge
                          ? Icons.filter_1
                          : currentDetailImageMode() == detailImageModeSmall
                          ? Icons.grid_view
                          : Icons.view_module,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: FutureBuilder<ViewLog?>(
                      future: _viewFuture,
                      builder: (context, snapshot) {
                        final target = album == null
                            ? null
                            : comicDetailReadingTarget(album, snapshot.data);
                        return FilledButton.icon(
                          onPressed: album == null || target == null
                              ? null
                              : () =>
                                    _read(album, target.chapterId, target.page),
                          icon: const Icon(Icons.menu_book),
                          label: Text(
                            target?.continuing == true
                                ? context.l10n.tr(
                                    '继续阅读',
                                    en: 'Continue reading',
                                  )
                                : context.l10n.tr('开始阅读', en: 'Start reading'),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Adds deliberate resistance to downward pull-to-refresh at the top edge so
/// refreshes do not trigger from accidental micro-drags while keeping normal
/// in-page scrolling crisp and native.
class _DampedPullScrollPhysics extends ScrollPhysics {
  const _DampedPullScrollPhysics({super.parent});

  @override
  _DampedPullScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _DampedPullScrollPhysics(parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (offset > 0 && position.pixels <= position.minScrollExtent) {
      return offset * 0.42;
    }
    return super.applyPhysicsToUserOffset(position, offset);
  }
}
