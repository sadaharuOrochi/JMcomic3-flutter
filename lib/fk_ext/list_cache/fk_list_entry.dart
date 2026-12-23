import 'package:jmcomic3/basic/entities.dart';

/// One cached comic row in a list membership set.
///
/// The membership cache is keyed by [id]; [rank] only exists so legacy
/// payloads still parse and is ignored by the current store. The full JSON
/// payload is kept so [toComicSimple] can rebuild the exact object the pager
/// expects; a trimmed model would break the list tiles.
class FkListEntry {
  const FkListEntry({this.rank = 0, required this.json});

  factory FkListEntry.fromComic(ComicSimple comic) =>
      FkListEntry(json: comic.toJson());

  factory FkListEntry.fromJson(Map<String, dynamic> json) {
    final raw = json['c'];
    return FkListEntry(
      rank: _asInt(json['r']),
      json: raw is Map
          ? Map<String, dynamic>.from(raw)
          : const <String, dynamic>{},
    );
  }

  /// Legacy positional field; the membership store does not use it.
  final int rank;

  final Map<String, dynamic> json;

  int get id => _asInt(json['id']);

  int get addtime => _asInt(json['addtime']);

  int get updateAt => _asInt(json['update_at']);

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

/// Newest first; comic id breaks ties deterministically.
int compareFkListEntries(FkListEntry a, FkListEntry b) {
  final aTime = a.updateAt != 0 ? a.updateAt : a.addtime;
  final bTime = b.updateAt != 0 ? b.updateAt : b.addtime;
  if (aTime != bTime) {
    return bTime.compareTo(aTime);
  }
  return b.id.compareTo(a.id);
}
