import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'components/feedback.dart';
import 'components/images.dart';

/// Full-screen viewer for a detail chapter's images.
///
/// It only reads downloaded files and cache A. Missing pages are downloaded by
/// the detail preload task, never by this screen; the viewer refreshes its
/// placeholders when that task reports progress.
///
/// Swiping past the last/first page continues into the next/previous chapter.
/// The viewer then notifies [onChapterChanged] so the detail page and its
/// preload task follow the chapter being viewed.
class DetailImageViewerScreen extends StatefulWidget {
  const DetailImageViewerScreen({
    super.key,
    required this.chapterId,
    required this.images,
    required this.localPaths,
    this.title = '',
    this.initialIndex = 0,
    this.chapters = const <Series>[],
    this.downloaded = false,
    this.onChapterChanged,
  });

  final int chapterId;
  final List<String> images;

  /// Downloaded/offline paths keyed by image name, exactly like the grid.
  final Map<String, String> localPaths;
  final String title;
  final int initialIndex;

  /// All chapters of the album in display order.
  final List<Series> chapters;

  /// Downloaded albums can resolve per-image local files when crossing into a
  /// chapter that was never opened from the detail page.
  final bool downloaded;

  /// Lets the detail page follow the chapter the viewer is showing, so its
  /// preload task switches chapter and keeps images downloading.
  final ValueChanged<Series>? onChapterChanged;

  @override
  State<DetailImageViewerScreen> createState() =>
      _DetailImageViewerScreenState();
}

class _DetailImageViewerScreenState extends State<DetailImageViewerScreen> {
  late final PageController _controller;
  late List<Series> _chapters;
  late int _chapterIndex;
  late int _chapterId;
  late String _chapterTitle;
  late List<String> _images;
  late Map<String, String> _localPaths;
  late int _index;
  int _cacheRevision = 0;
  bool _switching = false;
  double _overscroll = 0;

  @override
  void initState() {
    super.initState();
    _chapters = _buildChapters();
    _chapterIndex = _findChapterIndex(widget.chapterId);
    _chapterId = widget.chapterId;
    _chapterTitle = widget.title;
    _images = List<String>.of(widget.images);
    _localPaths = Map<String, String>.of(widget.localPaths);
    final initial = widget.initialIndex.clamp(
      0,
      _images.isEmpty ? 0 : _images.length - 1,
    );
    _controller = PageController(initialPage: initial);
    _index = initial;
    FkTaskManager.instance.revision.addListener(_onTaskChanged);
  }

  List<Series> _buildChapters() {
    final chapters = <Series>[
      for (final chapter in widget.chapters)
        if (chapter.id > 0) chapter,
    ];
    if (chapters.isEmpty) {
      return [Series(id: widget.chapterId, name: widget.title, sort: '')];
    }
    if (!chapters.any((chapter) => chapter.id == widget.chapterId)) {
      chapters.insert(
        0,
        Series(id: widget.chapterId, name: widget.title, sort: ''),
      );
    }
    return chapters;
  }

  int _findChapterIndex(int chapterId) {
    final index = _chapters.indexWhere((chapter) => chapter.id == chapterId);
    return index < 0 ? 0 : index;
  }

  void _onTaskChanged() {
    if (mounted) {
      setState(() => _cacheRevision++);
    }
  }

  @override
  void dispose() {
    FkTaskManager.instance.revision.removeListener(_onTaskChanged);
    _controller.dispose();
    super.dispose();
  }

  Widget _page(int index) {
    final name = _images[index];
    return _ZoomablePage(
      key: ValueKey('$_chapterId/$name'),
      chapterId: _chapterId,
      imageName: name,
      localPath: _localPaths[name],
      cacheRevision: _cacheRevision,
      onTapLeft: () => unawaited(_tapPage(-1)),
      onTapRight: () => unawaited(_tapPage(1)),
    );
  }

  /// Tapping the left/right third of the page moves one page; at the chapter
  /// edges it continues into the adjacent chapter like a swipe.
  Future<void> _tapPage(int delta) async {
    if (_switching || _images.isEmpty) {
      return;
    }
    final target = _index + delta;
    if (target < 0) {
      await _switchChapter(-1);
      return;
    }
    if (target >= _images.length) {
      await _switchChapter(1);
      return;
    }
    if (!_controller.hasClients) {
      return;
    }
    await _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  /// Pulling past the first/last page (instead of a normal page swipe) moves
  /// to the adjacent chapter. A small accumulated distance avoids accidental
  /// chapter changes at the edges.
  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) {
      return false;
    }
    if (notification is ScrollEndNotification) {
      _overscroll = 0;
      return false;
    }
    if (_switching) {
      return false;
    }
    final metrics = notification.metrics;
    if (metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      // Bouncing physics moves the position past the edge instead of reporting
      // an overscroll; cover both cases.
      if (metrics.pixels - metrics.maxScrollExtent >= 48) {
        _overscroll = 0;
        unawaited(_switchChapter(1));
      } else if (metrics.minScrollExtent - metrics.pixels >= 48) {
        _overscroll = 0;
        unawaited(_switchChapter(-1));
      }
      return false;
    }
    if (notification is! OverscrollNotification) {
      return false;
    }
    final overscroll = notification.overscroll;
    if (metrics.extentAfter <= 0 && overscroll > 0) {
      _overscroll += overscroll;
      if (_overscroll >= 48) {
        _overscroll = 0;
        unawaited(_switchChapter(1));
      }
    } else if (metrics.extentBefore <= 0 && overscroll < 0) {
      _overscroll += -overscroll;
      if (_overscroll >= 48) {
        _overscroll = 0;
        unawaited(_switchChapter(-1));
      }
    } else {
      _overscroll = 0;
    }
    return false;
  }

  Future<void> _switchChapter(int delta) async {
    if (_switching) {
      return;
    }
    final nextIndex = _chapterIndex + delta;
    if (nextIndex < 0 || nextIndex >= _chapters.length) {
      return;
    }
    final chapter = _chapters[nextIndex];
    setState(() => _switching = true);
    try {
      final data = await _loadViewerChapter(chapter);
      if (!mounted) {
        return;
      }
      if (data.images.isEmpty) {
        setState(() => _switching = false);
        defaultToast(
          context,
          context.l10n.tr('本章暂无图片', en: 'No images in this chapter'),
        );
        return;
      }
      // Let the detail page switch too: its preload task then downloads this
      // chapter's missing images while the viewer reads cache A.
      widget.onChapterChanged?.call(chapter);
      setState(() {
        _chapterIndex = nextIndex;
        _chapterId = chapter.id;
        _chapterTitle = chapter.name;
        _images = data.images;
        _localPaths = data.localPaths;
        _index = delta > 0 ? 0 : data.images.length - 1;
      });
      // Keep the loading cover on until the new chapter's page is on screen,
      // so the old page index cannot flash the wrong image for a frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        if (_controller.hasClients && _images.isNotEmpty) {
          _controller.jumpToPage(_index);
        }
        setState(() => _switching = false);
      });
    } catch (error) {
      debugPrient('detail viewer chapter ${chapter.id} failed: $error');
      if (!mounted) {
        return;
      }
      setState(() => _switching = false);
      defaultToast(
        context,
        context.l10n.tr('章节加载失败', en: 'Could not load chapter'),
      );
    }
  }

  Future<_ViewerChapterData> _loadViewerChapter(Series chapter) async {
    final locals = <String, String>{};
    List<String>? names;
    if (widget.downloaded) {
      try {
        final downloads = await methods.dlImageByChapterId(chapter.id);
        if (downloads.isNotEmpty) {
          names = [for (final image in downloads) image.name];
          for (final image in downloads) {
            final path = image.localPath?.trim();
            if (path != null && path.isNotEmpty) {
              locals[image.name] = path;
            }
          }
        }
      } catch (_) {
        // The album reports downloaded but has no per-image listing for this
        // chapter; fall back to the online payload below.
      }
    }
    names ??= (await methods.chapter(chapter.id)).images;
    return _ViewerChapterData(
      images: List<String>.of(names),
      localPaths: locals,
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = _images.length;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  IconButton(
                    tooltip: context.l10n.tr('返回', en: 'Back'),
                    color: Colors.white,
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(Icons.arrow_back),
                  ),
                  Expanded(
                    child: Text(
                      _chapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _switching
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white70,
                            ),
                          )
                        : Text(
                            total == 0 ? '' : '${_index + 1} / $total',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                            ),
                          ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  NotificationListener<ScrollNotification>(
                    onNotification: _onScrollNotification,
                    child: PageView.builder(
                      controller: _controller,
                      itemCount: total,
                      onPageChanged: (index) => setState(() => _index = index),
                      itemBuilder: (context, index) => _page(index),
                    ),
                  ),
                  if (_switching)
                    const Positioned.fill(
                      child: ColoredBox(
                        color: Colors.black45,
                        child: Center(
                          child: CircularProgressIndicator(
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ViewerChapterData {
  const _ViewerChapterData({required this.images, required this.localPaths});

  final List<String> images;
  final Map<String, String> localPaths;
}

/// One zoomable, cache-only page.
///
/// `SizedBox.expand` gives the image a tight, full-viewport box and
/// `BoxFit.contain` scales it to fill the width or height. Panning is enabled
/// only after zooming so a horizontal drag at 1x still changes the page.
class _ZoomablePage extends StatefulWidget {
  const _ZoomablePage({
    super.key,
    required this.chapterId,
    required this.imageName,
    required this.localPath,
    required this.cacheRevision,
    required this.onTapLeft,
    required this.onTapRight,
  });

  final int chapterId;
  final String imageName;
  final String? localPath;
  final int cacheRevision;
  final VoidCallback onTapLeft;
  final VoidCallback onTapRight;

  @override
  State<_ZoomablePage> createState() => _ZoomablePageState();
}

class _ZoomablePageState extends State<_ZoomablePage> {
  final TransformationController _controller = TransformationController();
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTransform);
  }

  void _onTransform() {
    final zoomed = _controller.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed && mounted) {
      setState(() => _zoomed = zoomed);
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onTransform)
      ..dispose();
    super.dispose();
  }

  void _handleTap(TapUpDetails details) {
    // While zoomed, a tap is used for panning/inspecting instead of paging.
    if (_zoomed) {
      return;
    }
    final width = context.size?.width ?? 0;
    if (width <= 0) {
      return;
    }
    final x = details.localPosition.dx;
    if (x < width / 3) {
      widget.onTapLeft();
    } else if (x > width * 2 / 3) {
      widget.onTapRight();
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: _handleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: 1,
        maxScale: 4,
        panEnabled: _zoomed,
        scaleEnabled: true,
        child: SizedBox.expand(
          child: JMPageImage(
            widget.chapterId,
            widget.imageName,
            localPath: widget.localPath,
            localOnly: widget.localPath != null,
            cacheOnly: true,
            cacheRevision: widget.cacheRevision,
            preserveSourceAspectRatio: true,
            fit: BoxFit.contain,
          ),
        ),
      ),
    );
  }
}
