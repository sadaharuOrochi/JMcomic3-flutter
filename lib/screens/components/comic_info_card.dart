import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/theme.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/publication_date.dart';
import 'package:jmcomic3/fk_ext/images/fk_comic_image_counts.dart';
import 'package:jmcomic3/fk_ext/local/fk_local_favorites.dart';
import 'package:jmcomic3/screens/comic_search_screen.dart';

import '../../configs/display_jmcode.dart';
import '../../configs/search_title_words.dart';
import 'images.dart';

class ComicInfoCard extends StatelessWidget {
  final bool link;
  final ComicBasic comic;

  /// Favorites list: show the album's image count instead of the bookmark.
  final bool showImageCount;

  const ComicInfoCard(
    this.comic, {
    this.link = false,
    this.showImageCount = false,
    Key? key,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final cardSurface = theme.brightness == Brightness.dark
        ? scheme.surfaceContainerLow
        : scheme.surfaceContainerLowest;
    final titleStyle = theme.textTheme.titleSmall!.copyWith(
      fontWeight: FontWeight.w500,
      height: 1.4,
    );
    final authorStyle = theme.textTheme.bodySmall!.copyWith(
      color: scheme.primary,
      height: 1.4,
    );
    final imageTotal = showImageCount
        ? FkComicImageCounts.instance.totalOf(comic.id)
        : 0;
    if (showImageCount && imageTotal <= 0) {
      unawaited(
        FkComicImageCounts.instance.hydrateFromDetailCache(comic.id),
      );
    }
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: .75)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: JM3x4Cover(
              comicId: comic.id,
              width: 100 * 3 / 4,
              height: 100,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ...link
                    ? [
                        Text.rich(
                          TextSpan(
                            children: [
                              currentSearchTitleWords()
                                  ? TextSpan(
                                      style: titleStyle,
                                      children: titleProcess(
                                        comic.name,
                                        context,
                                      ),
                                      recognizer: LongPressGestureRecognizer()
                                        ..onLongPress = () {
                                          confirmCopy(context, comic.name);
                                        },
                                    )
                                  : TextSpan(
                                      text: comic.name,
                                      style: titleStyle,
                                      children: const [],
                                      recognizer: LongPressGestureRecognizer()
                                        ..onLongPress = () {
                                          confirmCopy(context, comic.name);
                                        },
                                    ),
                              ...currentDisplayJmcode()
                                  ? [
                                      TextSpan(
                                        text: "  (JM${comic.id})",
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: semantic.warning,
                                          fontWeight: FontWeight.w500,
                                        ),
                                        recognizer: LongPressGestureRecognizer()
                                          ..onLongPress = () {
                                            confirmCopy(
                                              context,
                                              "JM${comic.id}",
                                            );
                                          },
                                      ),
                                    ]
                                  : [],
                            ],
                          ),
                        ),
                      ]
                    : [
                        Text(
                          comic.name,
                          style: titleStyle,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                if (showImageCount) ...[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.photo_library_outlined,
                        color: scheme.primary,
                        size: 16,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${imageTotal > 0 ? imageTotal : '--'}P',
                        style: TextStyle(color: scheme.primary, fontSize: 12),
                      ),
                    ],
                  ),
                ] else if (FkLocalFavorites.instance.isFavorite(comic.id)) ...[
                  const SizedBox(height: 4),
                  const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.bookmark, color: Colors.red, size: 16),
                      SizedBox(width: 4),
                      Text(
                        '已收藏',
                        style: TextStyle(color: Colors.red, fontSize: 12),
                      ),
                    ],
                  ),
                ],
                if (comic.author.trim().isNotEmpty) ...[
                  const SizedBox(height: 6),
                  link
                      ? GestureDetector(
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (BuildContext context) {
                                  return ComicSearchScreen(
                                    initKeywords: comic.author,
                                  );
                                },
                              ),
                            );
                          },
                          onLongPress: () {
                            confirmCopy(context, comic.author);
                          },
                          child: Text(comic.author, style: authorStyle),
                        )
                      : Text(comic.author, style: authorStyle),
                ],
                const SizedBox(height: 6),
                _buildCategoryRow(context),
                ..._buildDateMetaRow(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryRow(BuildContext context) {
    if (comic is ComicSimple) {
      final simple = comic as ComicSimple;
      return Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          ..._category(context, simple.category),
          ..._category(context, simple.categorySub),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  List<Widget> _buildDateMetaRow(BuildContext context) {
    final published = formatPublicationDate(comic.addtime);
    final updated = _formatUnixSeconds(comic.updateAt);
    if (published == null && updated == null) {
      return const [];
    }
    final style = Theme.of(context).textTheme.bodySmall;
    return [
      const SizedBox(height: 6),
      Wrap(
        spacing: 12,
        runSpacing: 4,
        children: [
          if (published != null)
            Text(
              context.l10n.tr("发布: $published", en: "Published: $published"),
              style: style,
            ),
          if (updated != null)
            Text(
              context.l10n.tr("更新: $updated", en: "Updated: $updated"),
              style: style,
            ),
        ],
      ),
    ];
  }

  String? _formatUnixSeconds(int? ts) {
    if (ts == null || ts <= 0) {
      return null;
    }
    try {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000).toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      return "${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}";
    } catch (_) {
      return null;
    }
  }

  List<Widget> _category(BuildContext context, ComicSimpleCategory category) {
    if (category.title == null) {
      return [];
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: .65),
          ),
        ),
        child: Text(
          category.title!,
          style: theme.textTheme.labelSmall!.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    ];
  }

  List<TextSpan> titleProcess(String name, BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final regExp = RegExp(r"\[[^\]]+\]");
    int start = 0;
    final List<TextSpan> result = [];
    for (final match in regExp.allMatches(name)) {
      if (match.start > start) {
        result.add(TextSpan(text: name.substring(start, match.start + 1)));
      }
      result.add(
        TextSpan(
          text: name.substring(match.start + 1, match.end - 1),
          style: TextStyle(color: primary),
          recognizer: TapGestureRecognizer()
            ..onTap = () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (BuildContext context) {
                    return ComicSearchScreen(
                      initKeywords: name.substring(
                        match.start + 1,
                        match.end - 1,
                      ),
                    );
                  },
                ),
              );
            },
        ),
      );
      if (match.start > start) {
        result.add(TextSpan(text: name.substring(match.end - 1, match.end)));
      }
      start = match.end;
    }
    if (start < name.length) {
      result.add(TextSpan(text: name.substring(start)));
    }
    return result;
  }
}
