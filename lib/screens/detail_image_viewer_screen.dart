import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'components/images.dart';

/// Full-screen viewer for a detail chapter's images.
///
/// It only reads downloaded files and cache A. Missing pages are downloaded by
/// the detail preload task, never by this screen; the viewer refreshes its
/// placeholders when that task reports progress.
class DetailImageViewerScreen extends StatefulWidget {
  const DetailImageViewerScreen({
    super.key,
    required this.chapterId,
    required this.images,
    required this.localPaths,
    this.title = '',
    this.initialIndex = 0,
  });

  final int chapterId;
  final List<String> images;

  /// Downloaded/offline paths keyed by image name, exactly like the grid.
  final Map<String, String> localPaths;
  final String title;
  final int initialIndex;

  @override
  State<DetailImageViewerScreen> createState() =>
      _DetailImageViewerScreenState();
}

class _DetailImageViewerScreenState extends State<DetailImageViewerScreen> {
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex.clamp(
      0,
      widget.images.isEmpty ? 0 : widget.images.length - 1,
    ),
  );
  late int _index = _controller.initialPage;
  int _cacheRevision = 0;

  @override
  void initState() {
    super.initState();
    FkTaskManager.instance.revision.addListener(_onTaskChanged);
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
    final name = widget.images[index];
    return _ZoomablePage(
      chapterId: widget.chapterId,
      imageName: name,
      localPath: widget.localPaths[name],
      cacheRevision: _cacheRevision,
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.images.length;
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
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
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
              child: PageView.builder(
                controller: _controller,
                itemCount: total,
                onPageChanged: (index) => setState(() => _index = index),
                itemBuilder: (context, index) => _page(index),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One zoomable, cache-only page.
///
/// `SizedBox.expand` gives the image a tight, full-viewport box and
/// `BoxFit.contain` scales it to fill the width or height. Panning is enabled
/// only after zooming so a horizontal drag at 1x still changes the page.
class _ZoomablePage extends StatefulWidget {
  const _ZoomablePage({
    required this.chapterId,
    required this.imageName,
    required this.localPath,
    required this.cacheRevision,
  });

  final int chapterId;
  final String imageName;
  final String? localPath;
  final int cacheRevision;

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

  @override
  Widget build(BuildContext context) {
    return InteractiveViewer(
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
    );
  }
}
