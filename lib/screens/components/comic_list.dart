import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/fk_ext/images/fk_comic_image_counts.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache_index.dart';
import 'package:jmcomic3/fk_ext/local/fk_local_favorites.dart';
import 'package:jmcomic3/configs/pager_column_number.dart';
import 'package:jmcomic3/configs/pager_cover_rate.dart';
import 'package:jmcomic3/configs/pager_view_mode.dart';
import 'package:jmcomic3/screens/comic_info_screen.dart';
import 'package:jmcomic3/screens/components/types.dart';

import 'comic_info_card.dart';
import 'images.dart';

/// One page block of a list: a header line (page number + source tag) followed
/// by that page's comics.
///
/// The pager builds these per fetched page so the list shows where each page
/// starts and whether its data came from the cache or from the preload engine.
class ComicListSection {
  const ComicListSection({
    required this.page,
    this.tag,
    required this.items,
    this.anchorKey,
  });

  final int page;

  /// Short source label such as `缓存` / `预加载`, or null to hide the badge.
  final String? tag;

  final List<ComicBasic> items;

  /// Attached to this page's header so the pager can scroll to it.
  final Key? anchorKey;
}

class ComicList extends StatefulWidget {
  final bool inScroll;
  final List<ComicBasic> data;

  /// Page blocks to render with a header each; when set, [data] is ignored for
  /// layout (the pager still keeps it for its counters).
  final List<ComicListSection>? sections;
  final List<Widget>? appendList;
  final ScrollController? controller;
  final Function? onScroll;
  final List<ComicLongPressMenuItem>? longPressMenuItems;

  /// Favorites list: replace the bookmark marker with the album's image count.
  final bool showImageCount;

  /// Reports the scroll offset of each page header (grid mode) after layout, so
  /// the pager can jump straight to a page instead of guessing.
  final void Function(Map<int, double> offsets)? onSectionOffsets;

  const ComicList({
    Key? key,
    required this.data,
    this.sections,
    this.appendList,
    this.controller,
    this.inScroll = false,
    this.onScroll,
    this.longPressMenuItems,
    this.onSectionOffsets,
    this.showImageCount = false,
  }) : super(key: key);

  @override
  State<StatefulWidget> createState() => _ComicListState();
}

class _ComicListState extends State<ComicList> {
  @override
  void initState() {
    currentPagerViewModeEvent.subscribe(_setState);
    pageColumnEvent.subscribe(_setState);
    favoritesColumnEvent.subscribe(_setState);
    pagerCoverRateEvent.subscribe(_setState);
    FkLocalFavorites.instance.revision.addListener(_onFavoritesChanged);
    if (widget.showImageCount) {
      _attachImageCountListeners();
    }
    unawaited(FkLocalFavorites.instance.init());
    super.initState();
  }

  @override
  void didUpdateWidget(covariant ComicList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showImageCount != widget.showImageCount) {
      if (widget.showImageCount) {
        _attachImageCountListeners();
      } else {
        _detachImageCountListeners();
      }
    }
  }

  @override
  void dispose() {
    currentPagerViewModeEvent.unsubscribe(_setState);
    pageColumnEvent.unsubscribe(_setState);
    favoritesColumnEvent.unsubscribe(_setState);
    pagerCoverRateEvent.unsubscribe(_setState);
    FkLocalFavorites.instance.revision.removeListener(_onFavoritesChanged);
    _detachImageCountListeners();
    super.dispose();
  }

  void _attachImageCountListeners() {
    FkComicImageCounts.instance.revision.addListener(_onImageCountsChanged);
    FkImageCacheIndex.instance.revision.addListener(_onImageCountsChanged);
  }

  void _detachImageCountListeners() {
    FkComicImageCounts.instance.revision.removeListener(_onImageCountsChanged);
    FkImageCacheIndex.instance.revision.removeListener(_onImageCountsChanged);
  }

  void _onImageCountsChanged() {
    if (mounted) setState(() {});
  }

  void _onFavoritesChanged() {
    if (mounted) setState(() {});
  }

  _setState(_) {
    setState(() {});
  }

  static const double _desktopSpacing = 12;
  static const double _compactSpacing = 6;

  bool get _compact => MediaQuery.sizeOf(context).width < 840;

  @override
  Widget build(BuildContext context) {
    if (currentPagerViewMode == PagerViewMode.info) {
      return _buildInfoMode();
    }
    return _buildGridMode();
  }

  int get _itemCount => widget.data.length + (widget.appendList?.length ?? 0);

  double get _coverAspectRatio =>
      currentPagerCoverRate == PagerCoverRate.rate3x4 ? 3 / 4 : 1;

  /// Height of a page header row: 1.5x one text line at the active text scale.
  double get _sectionHeaderHeight =>
      MediaQuery.textScalerOf(context).scale(14) * 1.35 * 1.5;

  Widget _buildGridMode() {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth <= 0) return const SizedBox.shrink();
        final compact = _compact;
        final caption = currentPagerViewMode == PagerViewMode.titleAndCover;
        final basePadding = compact ? 6.0 : 12.0;
        final horizontalPadding = math.min(
          basePadding,
          constraints.maxWidth / 4,
        );
        final contentWidth = constraints.maxWidth - horizontalPadding * 2;
        final preferredColumns = widget.showImageCount
            ? favoritesColumnNumber
            : pagerColumnNumber;
        final columnCount = !compact && constraints.maxWidth < 600
            ? math.min(preferredColumns, 2)
            : preferredColumns;
        final targetSpacing = compact ? _compactSpacing : _desktopSpacing;
        // Shrink gutters on ultra-narrow or high-column layouts so covers keep width.
        final spacing = math.min(
          targetSpacing,
          contentWidth / (columnCount * 3),
        );
        final rowSpacing = compact ? 6.0 : _desktopSpacing;
        final padding = EdgeInsets.symmetric(
          horizontal: horizontalPadding,
          vertical: basePadding,
        );
        final columnWidth =
            (contentWidth - spacing * (columnCount - 1)) / columnCount;
        final coverHeight = columnWidth / _coverAspectRatio;
        final titleStyle = Theme.of(context).textTheme.bodyMedium!.copyWith(
          fontSize: compact ? 12.5 : 13.5,
          height: 1.3,
          fontWeight: FontWeight.w400,
        );
        // Reserve two complete lines at the active text scale, including fonts
        // whose ascent/descent is larger than their nominal font size.
        final titlePainter = TextPainter(
          text: TextSpan(text: 'Ag国\nAg国', style: titleStyle),
          textDirection: Directionality.of(context),
          locale: Localizations.maybeLocaleOf(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 2,
        )..layout();
        final titleHeight = titlePainter.height.ceilToDouble();
        titlePainter.dispose();
        final captionGap = compact ? 4.0 : 8.0;
        final itemHeight =
            coverHeight + (caption ? titleHeight + captionGap : 0);

        Widget itemBuilder(BuildContext context, int index) {
          if (index >= widget.data.length) {
            return widget.appendList![index - widget.data.length];
          }
          return _buildGridItem(
            widget.data[index],
            coverHeight,
            titleHeight,
            captionGap,
            titleStyle,
            compact: compact,
          );
        }

        final sections = widget.sections;
        if (sections != null) {
          final reportOffsets = widget.onSectionOffsets;
          if (reportOffsets != null) {
            final headerHeight = _sectionHeaderHeight;
            final offsets = <int, double>{};
            var cursor = 0.0;
            for (final section in sections) {
              offsets[section.page] = cursor + basePadding;
              cursor += basePadding + headerHeight + 6;
              final rows = (section.items.length / columnCount).ceil();
              if (rows > 0) {
                cursor += rows * itemHeight + (rows - 1) * rowSpacing;
              }
            }
            reportOffsets(offsets);
          }
          return _wrapWithScrollListener(
            CustomScrollView(
              controller: widget.controller,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                for (final section in sections) ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      basePadding,
                      horizontalPadding,
                      6,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: KeyedSubtree(
                        key: section.anchorKey,
                        child: _buildSectionHeader(section),
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: horizontalPadding,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columnCount,
                        mainAxisSpacing: rowSpacing,
                        crossAxisSpacing: spacing,
                        mainAxisExtent: itemHeight,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _buildGridItem(
                          section.items[index],
                          coverHeight,
                          titleHeight,
                          captionGap,
                          titleStyle,
                          compact: compact,
                        ),
                        childCount: section.items.length,
                      ),
                    ),
                  ),
                ],
                if (widget.appendList != null && widget.appendList!.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      rowSpacing,
                      horizontalPadding,
                      basePadding,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Column(children: widget.appendList!),
                    ),
                  ),
              ],
            ),
          );
        }

        if (widget.inScroll) {
          return Padding(
            padding: padding,
            child: Wrap(
              spacing: spacing,
              runSpacing: rowSpacing,
              children: List.generate(
                _itemCount,
                (index) => SizedBox(
                  width: columnWidth,
                  height: itemHeight,
                  child: itemBuilder(context, index),
                ),
              ),
            ),
          );
        }
        return _wrapWithScrollListener(
          GridView.builder(
            controller: widget.controller,
            padding: padding,
            physics: const AlwaysScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columnCount,
              mainAxisSpacing: rowSpacing,
              crossAxisSpacing: spacing,
              mainAxisExtent: itemHeight,
            ),
            itemCount: _itemCount,
            itemBuilder: itemBuilder,
          ),
        );
      },
    );
  }

  Widget _buildGridItem(
    ComicBasic comic,
    double coverHeight,
    double titleHeight,
    double captionGap,
    TextStyle titleStyle, {
    required bool compact,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final cover = SizedBox(
      height: coverHeight,
      child: Material(
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(compact ? 6 : 12),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: .45),
            width: .6,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final image = _buildCover(comic, constraints);
            final favorite = FkLocalFavorites.instance.isFavorite(comic.id);
            return Stack(
              fit: StackFit.expand,
              children: [
                image,
                if (currentPagerViewMode == PagerViewMode.titleInCover)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      width: double.infinity,
                      padding: EdgeInsets.fromLTRB(
                        compact ? 6 : 8,
                        compact ? 16 : 22,
                        compact ? 6 : 8,
                        compact ? 6 : 8,
                      ),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xD9000000)],
                        ),
                      ),
                      child: Text(
                        comic.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle.copyWith(color: Colors.white),
                      ),
                    ),
                  ),
                if (widget.showImageCount)
                  Positioned(
                    top: compact ? 4 : 6,
                    right: compact ? 4 : 6,
                    child: _imageCountBadge(comic, compact: compact),
                  )
                else if (favorite)
                  Positioned(
                    top: compact ? 4 : 6,
                    right: compact ? 4 : 6,
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.bookmark,
                        color: Colors.red,
                        size: 16,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _pushToComicInfo(comic),
      onLongPress: _longPressCallback(comic),
      child: currentPagerViewMode == PagerViewMode.titleAndCover
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                cover,
                SizedBox(height: captionGap),
                SizedBox(
                  height: titleHeight,
                  child: Text(
                    comic.name,
                    textAlign: TextAlign.start,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                ),
              ],
            )
          : cover,
    );
  }

  Widget _imageCountBadge(ComicBasic comic, {required bool compact}) {
    // Prefer the count carried by the list payload; fall back to the local
    // count index synchronously. Never kick off per-tile async lookups here:
    // that was the source of the visible count delay in favorites.
    var total = comic is ComicSimple ? comic.imageCount : 0;
    if (total <= 0) {
      total = FkComicImageCounts.instance.totalOf(comic.id);
    }
    final label = total > 0 ? '${total}P' : '--P';
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 5 : 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .62),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: Colors.white.withValues(alpha: .35),
          width: .6,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: Colors.white,
          fontSize: compact ? 10 : 11,
          fontWeight: FontWeight.w600,
          height: 1.1,
        ),
      ),
    );
  }

  Widget _buildCover(ComicBasic comic, BoxConstraints constraints) {
    switch (currentPagerCoverRate) {
      case PagerCoverRate.rate3x4:
        return JM3x4Cover(
          comicId: comic.id,
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          longPressMenuItems: _longPressImageCallback(comic),
        );
      case PagerCoverRate.rateSquare:
        return JMSquareCover(
          comicId: comic.id,
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          longPressMenuItems: _longPressImageCallback(comic),
        );
    }
  }

  /// Page header line: page number first, then the cache/preload badge.
  ///
  /// The row is 1.5x a normal text line and carries a tinted background plus a
  /// border so the boundary between two pages is obvious while scrolling.
  Widget _buildSectionHeader(ComicListSection section) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tag = section.tag;
    final height = _sectionHeaderHeight;
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: scheme.primary.withValues(alpha: .35),
          width: .8,
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.photo_library_outlined,
            size: 17,
            color: scheme.onPrimaryContainer,
          ),
          const SizedBox(width: 6),
          Text(
            '第 ${section.page} 页',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 10),
          if (tag != null && tag.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                tag,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          const Spacer(),
          Text(
            '${section.items.length} 条',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onPrimaryContainer.withValues(alpha: .8),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoMode() {
    final padding = _compact
        ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
        : const EdgeInsets.all(14);
    final spacing = _compact ? 10.0 : _desktopSpacing;
    final sections = widget.sections;
    if (sections != null) {
      // Info mode has no fixed item height, so no offsets are reported and the
      // pager falls back to revealing the header anchor.
      widget.onSectionOffsets?.call(const {});
      final children = <Widget>[];
      for (final section in sections) {
        children.add(
          KeyedSubtree(
            key: section.anchorKey,
            child: _buildSectionHeader(section),
          ),
        );
        children.add(SizedBox(height: spacing));
        for (final comic in section.items) {
          children.add(
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _pushToComicInfo(comic),
              onLongPress: _longPressCallback(comic),
              child: ComicInfoCard(
                comic,
                showImageCount: widget.showImageCount,
              ),
            ),
          );
          children.add(SizedBox(height: spacing));
        }
      }
      if (widget.appendList != null) {
        children.addAll(widget.appendList!);
      }
      return _wrapWithScrollListener(
        ListView(
          controller: widget.controller,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: padding,
          children: children,
        ),
      );
    }
    Widget itemBuilder(BuildContext context, int index) {
      if (index >= widget.data.length) {
        return widget.appendList![index - widget.data.length];
      }
      final comic = widget.data[index];
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _pushToComicInfo(comic),
        onLongPress: _longPressCallback(comic),
        child: ComicInfoCard(comic),
      );
    }

    if (widget.inScroll) {
      return Padding(
        padding: padding,
        child: Column(
          children: [
            for (var index = 0; index < _itemCount; index++) ...[
              if (index > 0) SizedBox(height: spacing),
              itemBuilder(context, index),
            ],
          ],
        ),
      );
    }
    return _wrapWithScrollListener(
      ListView.separated(
        controller: widget.controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: padding,
        itemCount: _itemCount,
        separatorBuilder: (context, index) => SizedBox(height: spacing),
        itemBuilder: itemBuilder,
      ),
    );
  }

  void _pushToComicInfo(ComicBasic data) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (BuildContext context) {
          return ComicInfoScreen(data.id, data);
        },
      ),
    );
  }

  Widget _wrapWithScrollListener(Widget child) {
    if (widget.onScroll == null) {
      return child;
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (scrollNotification) {
        widget.onScroll?.call();
        return false;
      },
      child: child,
    );
  }

  GestureLongPressCallback? _longPressCallback(ComicBasic comic) {
    if (widget.longPressMenuItems != null &&
        widget.longPressMenuItems!.isNotEmpty) {
      return () {
        showMenu(
          context: context,
          position: const RelativeRect.fromLTRB(0, 0, 0, 0),
          items: widget.longPressMenuItems!
              .map((e) => PopupMenuItem(child: Text(e.title), value: e))
              .toList(),
        ).then((value) {
          if (value != null) {
            value.onChoose.call(comic);
          }
        });
      };
    }
    return null;
  }

  List<LongPressMenuItem>? _longPressImageCallback(ComicBasic comic) {
    if (widget.longPressMenuItems != null &&
        widget.longPressMenuItems!.isNotEmpty) {
      return widget.longPressMenuItems!
          .map(
            (e) => LongPressMenuItem(e.title, () {
              e.onChoose(comic);
            }),
          )
          .toList();
    }
    return null;
  }
}
