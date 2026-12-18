import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/theme.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'components/feedback.dart';
import 'components/chapter_flow.dart';
import 'components/comic_download_card.dart' show downloadFailureText;
import 'components/download_polling.dart';
import 'components/right_click_pop.dart';
import 'comic_download_shared.dart';
import 'downloads_screen.dart';

class ComicDownloadScreen extends StatefulWidget {
  final AlbumResponse album;

  const ComicDownloadScreen(this.album, {super.key});

  @override
  State<ComicDownloadScreen> createState() => _ComicDownloadScreenState();
}

class _ComicDownloadScreenState
    extends DownloadPollingState<ComicDownloadScreen> {
  late final List<Series> _series = downloadSeriesForAlbum(widget.album);
  final Map<int, DownloadCreateChapter> _existing = {};
  final Set<int> _selected = {};
  final _selectionBarKey = GlobalKey();
  bool _loading = false;
  bool _loaded = false;
  bool _loadFailed = false;
  bool _submitting = false;
  bool _submitFailed = false;
  bool _refreshing = false;
  bool _refreshAfterPending = false;
  int _taskGeneration = 0;
  DownloadFailure? _lastError;

  bool get _busy => _loading || _submitting;
  Set<int> get _available =>
      selectableDownloadChapterIds(_series, _existing.keys.toSet());

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void refreshDownloadStatus() {
    if (_loadFailed) return;
    if (_refreshing) {
      // Downloads may have changed while this route/app was hidden. Discard a
      // read started before returning and follow it with one current snapshot.
      _taskGeneration++;
      _refreshAfterPending = true;
    } else {
      _refresh(silent: true);
    }
  }

  void _scheduleProgressRefresh() {
    scheduleDownloadPolling(
      !_loadFailed &&
          !_busy &&
          _existing.values.any(
            (chapter) =>
                chapter.dlStatus == null ||
                chapter.dlStatus == 0 ||
                chapter.dlStatus == 3,
          ),
    );
  }

  void _applyTask(DownloadCreate? task) {
    _lastError = task?.lastError;
    _existing
      ..clear()
      ..addEntries(
        (task?.chapters ?? const <DownloadCreateChapter>[]).map(
          (chapter) => MapEntry(chapter.id, chapter),
        ),
      );
    _selected.removeAll(_existing.keys);
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_busy || _refreshing) return;
    stopDownloadPolling();
    _refreshing = true;
    final generation = _taskGeneration;
    setState(() {
      _loading = !silent || !_loaded;
      _loadFailed = false;
    });
    try {
      final task = await methods.downloadById(widget.album.id);
      if (!mounted) return;
      // A pending background read must not overwrite a newer create response.
      if (generation != _taskGeneration) return;
      setState(() {
        _applyTask(task);
        _loaded = true;
      });
      // Mirror completed chapters into the unified detail cache
      // (`data/detail/<chapter>/<sha>.jmc`), same store as detail images.
      for (final chapter in _series) {
        if (_existing[chapter.id]?.dlStatus == 1) {
          unawaited(FkImageCache.instance.mirrorChapterPages(chapter.id));
        }
      }
    } catch (_) {
      if (mounted && generation == _taskGeneration) {
        setState(() => _loadFailed = true);
      }
    } finally {
      _refreshing = false;
      final refreshAgain = _refreshAfterPending;
      _refreshAfterPending = false;
      if (mounted) {
        setState(() => _loading = false);
        if (refreshAgain && downloadScreenVisible && !_submitting) {
          _refresh(silent: true);
        } else {
          _scheduleProgressRefresh();
        }
      }
    }
  }

  Future<void> _submit() async {
    if (_busy || !_loaded || _loadFailed || _selected.isEmpty) return;
    _taskGeneration++;
    stopDownloadPolling();
    setState(() {
      _submitting = true;
      _submitFailed = false;
    });
    try {
      // Another page or sync may have added chapters since this screen opened.
      // Reconcile before creating, without losing the remaining selection.
      final latest = await methods.downloadById(widget.album.id);
      if (!mounted) return;
      setState(() => _applyTask(latest));
      final chapters = selectedDownloadChapters(_series, _selected);
      if (chapters.isEmpty) {
        _notify(
          context.l10n.tr(
            '所选章节已在下载列表中',
            en: 'The selected chapters are already in Downloads.',
          ),
        );
        return;
      }
      final album = widget.album;
      await methods.createDownload(
        DownloadCreate(
          album: DownloadCreateAlbum(
            id: album.id,
            name: album.name,
            author: album.author,
            tags: album.tags,
            works: album.works,
            description: album.description,
          ),
          chapters: chapters,
        ),
        locale: Localizations.localeOf(context).languageCode,
      );
      if (!mounted) return;
      setState(() {
        for (final chapter in chapters) {
          _existing[chapter.id] = DownloadCreateChapter(
            id: chapter.id,
            name: chapter.name,
            sort: chapter.sort,
            dlStatus: 0,
          );
          _selected.remove(chapter.id);
        }
      });
      _notify(
        context.l10n.tr(
          '下载已开始，已添加 ${chapters.length} 个章节',
          en: 'Download started · ${chapters.length} ${chapters.length == 1 ? 'chapter' : 'chapters'} added',
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitFailed = true);
      _notify(
        context.l10n.tr(
          '未能开始下载，请重试',
          en: 'Could not start the download. Please retry.',
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
        _scheduleProgressRefresh();
      }
    }
  }

  void _notify(String message) {
    // Measure after selection/error text updates so feedback clears the fixed
    // controls even with large text or a taller retry message.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bar =
          _selectionBarKey.currentContext?.findRenderObject() as RenderBox?;
      defaultToast(context, message, bottomInset: bar?.size.height ?? 0);
    });
  }

  Future<void> _openDownloads() async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return rightClickPop(
      context: context,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.tr('选择下载章节', en: 'Select chapters')),
          actions: [
            IconButton(
              onPressed: _busy ? null : _refresh,
              tooltip: l10n.tr('刷新下载状态', en: 'Refresh download status'),
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              onPressed: _busy ? null : _openDownloads,
              tooltip: l10n.downloads,
              icon: const Icon(Icons.download_done_outlined),
            ),
          ],
        ),
        bottomNavigationBar: _selectionBar(context),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1040),
              child: Column(
                children: [
                  if (_loading) const LinearProgressIndicator(),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final compact = constraints.maxWidth < 600;
                        final horizontal = compact ? 12.0 : 16.0;
                        return CustomScrollView(
                          key: const PageStorageKey('download-chapters'),
                          slivers: [
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                horizontal,
                                compact ? 8 : 16,
                                horizontal,
                                4,
                              ),
                              sliver: SliverToBoxAdapter(
                                child: _summary(context, compact: compact),
                              ),
                            ),
                            if (_loadFailed)
                              SliverToBoxAdapter(child: _loadError(context)),
                            if (_loaded) ...[
                              SliverPadding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: horizontal,
                                ),
                                sliver: SliverToBoxAdapter(
                                  child: _selectionHeading(context),
                                ),
                              ),
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  horizontal,
                                  2,
                                  horizontal,
                                  compact ? 12 : 24,
                                ),
                                sliver: ChapterFlow(
                                  sliver: true,
                                  labels: [
                                    for (final chapter in _series)
                                      (
                                        title: _chapterTitle(context, chapter),
                                        subtitle: _chapterWidthLabel(
                                          context,
                                          _existing[chapter.id],
                                        ),
                                        trailingWidth:
                                            _existing.containsKey(chapter.id)
                                            ? 38
                                            : 0,
                                      ),
                                  ],
                                  itemBuilder: (context, index) =>
                                      _chapterRow(context, _series[index]),
                                ),
                              ),
                            ] else if (_loading)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Text(
                                    l10n.tr(
                                      '正在读取下载状态…',
                                      en: 'Checking download status…',
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Color _downloadGreen(BuildContext context) =>
      AppSemanticColors.of(context).success;

  Widget _summary(BuildContext context, {required bool compact}) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final completed = _series
        .where((chapter) => _existing[chapter.id]?.dlStatus == 1)
        .length;
    final added = _series
        .where((chapter) => _existing.containsKey(chapter.id))
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.album.name,
          style: compact
              ? theme.textTheme.titleMedium
              : theme.textTheme.titleLarge,
        ),
        if (widget.album.author.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            widget.album.author.join(' · '),
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (_loaded && added > 0) ...[
          SizedBox(height: compact ? 6 : 10),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              if (completed > 0)
                _summaryStat(
                  context,
                  Icons.check_rounded,
                  l10n.tr('$completed 已下载', en: '$completed downloaded'),
                  color: _downloadGreen(context),
                ),
              if (added > completed)
                _summaryStat(
                  context,
                  Icons.arrow_downward_rounded,
                  l10n.tr(
                    '${added - completed} 已添加',
                    en: '${added - completed} added',
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _summaryStat(
    BuildContext context,
    IconData icon,
    String label, {
    Color? color,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        icon,
        size: 15,
        color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      const SizedBox(width: 4),
      Flexible(
        child: Text(label, style: Theme.of(context).textTheme.bodySmall),
      ),
    ],
  );

  Widget _loadError(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.tr(
            '无法读取下载状态，请重试',
            en: 'Could not check download status. Please retry.',
          ),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        TextButton.icon(
          onPressed: _busy ? null : _refresh,
          icon: const Icon(Icons.refresh),
          label: Text(context.l10n.tr('重试', en: 'Retry')),
        ),
      ],
    ),
  );

  Widget _selectionHeading(BuildContext context) {
    final available = _available;
    final allSelected =
        available.isNotEmpty && _selected.containsAll(available);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      children: [
        Text(
          available.isEmpty
              ? context.l10n.tr('全部章节已添加', en: 'All chapters added')
              : context.l10n.tr(
                  '${available.length} 个章节可下载',
                  en: '${available.length} available',
                ),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        TextButton(
          onPressed: _busy || _loadFailed || available.isEmpty
              ? null
              : () => setState(() {
                  _selected.clear();
                  if (!allSelected) _selected.addAll(available);
                }),
          child: Text(
            allSelected
                ? context.l10n.tr('取消全选', en: 'Clear selection')
                : context.l10n.tr('全选可下载', en: 'Select available'),
          ),
        ),
      ],
    );
  }

  String _chapterTitle(BuildContext context, Series chapter) {
    final sort = chapter.sort.trim();
    final name = chapter.name.trim();
    if (sort.isEmpty) return name;
    return name.isEmpty || name == sort
        ? context.l10n.tr('第 $sort 章', en: 'Chapter $sort')
        : '$sort · $name';
  }

  String? _chapterLabel(BuildContext context, DownloadCreateChapter? detail) {
    if (detail == null) return null;
    final progress = detail.dlProgress;
    final failure = _lastError?.chapterId == detail.id ? _lastError : null;
    return switch (detail.dlStatus) {
      1 => context.l10n.tr('已下载', en: 'Downloaded'),
      0 =>
        progress == null
            ? context.l10n.tr('排队中', en: 'Queued')
            : context.l10n.tr(
                '下载中 · ${(progress * 100).floor()}%',
                en: 'Downloading · ${(progress * 100).floor()}%',
              ),
      2 =>
        downloadFailureText(context, failure) ??
            context.l10n.tr('下载失败', en: 'Failed'),
      3 => context.l10n.tr('正在删除', en: 'Deleting'),
      4 => context.l10n.tr('已暂停', en: 'Paused'),
      _ => context.l10n.tr('已添加到下载列表', en: 'Already in Downloads'),
    };
  }

  String? _chapterWidthLabel(
    BuildContext context,
    DownloadCreateChapter? detail,
  ) {
    // Reserve the widest percentage so polling only repaints progress instead
    // of moving chapters between rows as the number of digits changes.
    if (detail?.dlStatus == 0 && detail?.dlProgress != null) {
      return context.l10n.tr('下载中 · 100%', en: 'Downloading · 100%');
    }
    return _chapterLabel(context, detail);
  }

  Widget _chapterRow(BuildContext context, Series chapter) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final existing = _existing.containsKey(chapter.id);
    final selected = _selected.contains(chapter.id);
    final detail = _existing[chapter.id];
    final status = detail?.dlStatus;
    final progress = detail?.dlProgress;
    final enabled = !existing && !_busy && !_loadFailed;
    final label = _chapterLabel(context, detail);
    final foreground = status == 2
        ? colors.error
        : status == 1
        ? _downloadGreen(context)
        : colors.onSurfaceVariant;
    return Semantics(
      selected: selected,
      enabled: enabled,
      button: true,
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: dark ? .14 : .07)
            : existing
            ? colors.surfaceContainerLow
            : colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected
                ? colors.primary.withValues(alpha: .3)
                : colors.onSurface.withValues(alpha: dark ? .12 : .08),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('download-chapter-${chapter.id}'),
          onTap: !enabled
              ? null
              : () => setState(() {
                  toggleSelectedDownloadChapterId(
                    _selected,
                    _existing.keys.toSet(),
                    chapter.id,
                  );
                  _submitFailed = false;
                }),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: chapterHorizontalPadding,
                vertical: 10,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          _chapterTitle(context, chapter),
                          textAlign: TextAlign.center,
                          style: chapterTitleStyle(context).copyWith(
                            color: selected ? colors.primary : colors.onSurface,
                          ),
                        ),
                        if (label != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            label,
                            textAlign: TextAlign.center,
                            style: chapterSubtitleStyle.copyWith(
                              color: foreground,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (existing) ...[
                    const SizedBox(width: 8),
                    ExcludeSemantics(
                      child: SizedBox.square(
                        dimension: 30,
                        child: Center(
                          child: _chapterStatusIcon(
                            context,
                            chapter.id,
                            status,
                            progress,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chapterStatusIcon(
    BuildContext context,
    int id,
    int? status,
    double? progress,
  ) {
    final colors = Theme.of(context).colorScheme;
    if (status == 1) {
      return Icon(
        Icons.check_rounded,
        color: _downloadGreen(context),
        size: 26,
      );
    }
    if (status == 2 || status == 3 || status == 4) {
      return Icon(
        switch (status) {
          2 => Icons.error_outline_rounded,
          3 => Icons.delete_outline_rounded,
          _ => Icons.pause_rounded,
        },
        color: status == 2 ? colors.error : colors.onSurfaceVariant,
        size: 24,
      );
    }
    return SizedBox.square(
      dimension: 30,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox.expand(
            child: CircularProgressIndicator(
              key: ValueKey('download-progress-$id'),
              // An unknown image list is queued, not indeterminate progress.
              value: progress ?? 0,
              strokeWidth: 2.5,
              strokeCap: StrokeCap.round,
              color: _downloadGreen(context),
              backgroundColor: colors.outlineVariant,
            ),
          ),
          Icon(Icons.arrow_downward_rounded, color: colors.primary, size: 19),
        ],
      ),
    );
  }

  Widget _selectionBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      key: _selectionBarKey,
      color: colors.surface,
      child: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: colors.outlineVariant)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Align(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1008),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final expanded =
                      constraints.maxWidth >= 600 &&
                      MediaQuery.textScalerOf(context).scale(14) < 21;
                  final action = _downloadButton(context, expanded: expanded);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_submitFailed) ...[
                        Text(
                          context.l10n.tr(
                            '未能开始下载，已保留选择。请重试。',
                            en: 'Could not start. Your selection is kept; please retry.',
                          ),
                          style: TextStyle(color: colors.error),
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (expanded)
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                context.l10n.tr(
                                  '已选择 ${_selected.length} 个章节',
                                  en: '${_selected.length} ${_selected.length == 1 ? 'chapter' : 'chapters'} selected',
                                ),
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            ),
                            const SizedBox(width: 24),
                            SizedBox(width: 260, child: action),
                          ],
                        )
                      else
                        action,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _downloadButton(BuildContext context, {required bool expanded}) {
    final colors = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final label = _submitting
        ? l10n.tr('正在添加…', en: 'Adding chapters…')
        : !expanded && _selected.isNotEmpty
        ? l10n.tr(
            '下载 ${_selected.length} 个章节',
            en: 'Download ${_selected.length} ${_selected.length == 1 ? 'chapter' : 'chapters'}',
          )
        : expanded
        ? l10n.tr('下载所选章节', en: 'Download selected')
        : _loaded && _available.isEmpty
        ? l10n.tr('全部章节已添加', en: 'All chapters added')
        : l10n.tr('选择章节后下载', en: 'Select chapters to download');
    return FilledButton.icon(
      key: const ValueKey('start-download'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        disabledBackgroundColor: colors.onSurface.withValues(alpha: .12),
        disabledForegroundColor: colors.onSurface.withValues(alpha: .38),
      ),
      onPressed: _busy || !_loaded || _loadFailed || _selected.isEmpty
          ? null
          : _submit,
      icon: _submitting
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.download_outlined),
      label: Text(label, textAlign: TextAlign.center),
    );
  }
}
