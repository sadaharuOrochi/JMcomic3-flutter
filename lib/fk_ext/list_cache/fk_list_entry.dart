import 'package:jmcomic3/basic/entities.dart';

/// One cached comic plus the absolute rank it occupies in its list.
///
/// [rank] is `(page - 1) * pageSize + indexInPage`, so ranks stay stable even
/// when the backend returns a different page size for a single request.
/// The full JSON payload is kept so [toComicSimple] can rebuild the exact
/// object the pager expects; a trimmed model would break the list tiles.
class FkListEntry {
  const FkListEntry({required this.rank, required this.json});

  factory FkListEntry.fromComic(
    ComicSimple comic, {
    required int rank,
  }) => FkListEntry(rank: rank, json: comic.toJson());

  factory FkListEntry.fromJson(Map<String, dynamic> json) {
    final raw = json['c'];
    return FkListEntry(
      rank: _asInt(json['r']),
      json: raw is Map
          ? Map<String, dynamic>.from(raw)
          : const <String, dynamic>{},
    );
  }

  final int rank;
  final Map<String, dynamic> json;

  int get id => _asInt(json['id']);

  int get addtime => _asInt(json['addtime']);

  String get name => '${json['name'] ?? ''}';

  ComicSimple toComicSimple() => ComicSimple.fromJson(json);

  /// Compact on-disk form: `r` for rank, `c` for the comic payload.
  Map<String, dynamic> toJson() => {'r': rank, 'c': json};

  /// Newer copy wins when the same comic id appears twice.
  FkListEntry mergeFrom(FkListEntry other) =>
      other.addtime > addtime ? other : this;

  @override
  String toString() => 'rank=$rank id=$id addtime=$addtime name=$name';
}

int _asInt(dynamic value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim()) ?? 0;
  }
  return 0;
}
