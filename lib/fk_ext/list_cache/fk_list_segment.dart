import 'fk_list_entry.dart';

/// A contiguous run of cached comics: ranks `[startRank, endRank]` with no
/// holes, in the order the backend returned them.
///
/// Ranks are absolute positions in the remote list (`(page - 1) * pageSize +
/// index`), so a freshly fetched page can be matched against existing runs by
/// comparing ranges instead of page numbers. Runs never span a gap: a page that
/// overlaps nothing becomes a second, independent run instead of pretending the
/// missing comics exist.
///
/// Order inside a run is preserved verbatim. Cached positions are what the
/// pager bar reports ("已加载 3 / 20 页"), so re-sorting a merged window would
/// silently move comics between pages.
class FkSegment {
  FkSegment({required this.startRank, required List<FkListEntry> entries})
    : entries = List<FkListEntry>.unmodifiable(entries);

  /// Wraps a freshly fetched batch, numbering it from [startRank].
  factory FkSegment.fromPage(
    List<FkListEntry> batch, {
    int startRank = 0,
  }) => FkSegment(
    startRank: startRank,
    entries: [
      for (var i = 0; i < batch.length; i++)
        batch[i].rank == startRank + i
            ? batch[i]
            : FkListEntry(rank: startRank + i, json: batch[i].json),
    ],
  );

  /// Rebuilds a run from persisted entries that already carry their ranks.
  factory FkSegment.fromStored(List<FkListEntry> stored) {
    final ordered = List<FkListEntry>.from(stored)
      ..sort((a, b) => a.rank.compareTo(b.rank));
    return FkSegment(startRank: ordered.first.rank, entries: ordered);
  }

  factory FkSegment.fromJson(Map<String, dynamic> json) {
    final raw = json['e'];
    final list = <FkListEntry>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          list.add(FkListEntry.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    if (list.isEmpty) {
      return FkSegment(startRank: _asInt(json['s']), entries: const []);
    }
    return FkSegment.fromStored(list);
  }

  final int startRank;

  /// Entries in rank order; `entries[i].rank == startRank + i`.
  final List<FkListEntry> entries;

  bool get isEmpty => entries.isEmpty;

  int get endRank => startRank + entries.length - 1;

  int get length => entries.length;

  bool containsRank(int rank) => rank >= startRank && rank <= endRank;

  /// True when [other] covers at least one rank of this segment.
  bool overlaps(FkSegment other) =>
      startRank <= other.endRank && other.startRank <= endRank;

  /// True when [other] begins exactly where this segment ends (or vice versa).
  bool touches(FkSegment other) =>
      other.startRank == endRank + 1 || startRank == other.endRank + 1;

  /// Union of two overlapping or touching runs.
  ///
  /// Every rank keeps its position; where both runs know a rank, [other] (the
  /// batch that just arrived) wins. Order is never re-derived, so merging a
  /// page into an existing run cannot shuffle already visible comics.
  FkSegment merge(FkSegment other) {
    final from = startRank < other.startRank ? startRank : other.startRank;
    final to = endRank > other.endRank ? endRank : other.endRank;
    final byRank = <int, FkListEntry>{};
    for (final entry in entries) {
      byRank[entry.rank] = entry;
    }
    for (final entry in other.entries) {
      byRank[entry.rank] = entry;
    }
    final result = <FkListEntry>[];
    for (var rank = from; rank <= to; rank++) {
      final entry = byRank[rank];
      if (entry != null) {
        result.add(entry);
      }
    }
    return FkSegment(startRank: from, entries: result);
  }

  Map<String, dynamic> toJson() => {
    's': startRank,
    'e': [for (final entry in entries) entry.toJson()],
  };

  @override
  String toString() => '[$startRank..$endRank] x$length';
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
