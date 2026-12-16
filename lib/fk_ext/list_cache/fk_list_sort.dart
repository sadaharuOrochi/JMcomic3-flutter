import 'fk_list_entry.dart';

/// Ordering rule for every cached comic list: newest `addtime` first.
///
/// There is deliberately no fallback field. Falling back to `update_at` would
/// interleave two unrelated orderings and make the list look shuffled, so a
/// missing or zero `addtime` simply sorts last.
int compareByAddtimeDesc(FkListEntry a, FkListEntry b) {
  final byTime = b.addtime.compareTo(a.addtime);
  if (byTime != 0) {
    return byTime;
  }
  // Same timestamp (common for bulk imports): keep a stable, total order.
  return b.id.compareTo(a.id);
}

/// One place where a page broke the descending `addtime` rule.
class FkOrderViolation {
  const FkOrderViolation({
    required this.index,
    required this.previous,
    required this.current,
  });

  /// Zero based index of [current] inside the checked slice.
  final int index;
  final FkListEntry previous;
  final FkListEntry current;

  String describe() {
    return '第 ${index + 1} 条: 前一条 id=${previous.id}'
        ' addtime=${previous.addtime} "${previous.name}"'
        ' -> 本条 id=${current.id} addtime=${current.addtime}'
        ' "${current.name}"';
  }
}

/// Returns every position where `addtime` increases instead of decreasing.
///
/// A single out-of-place entry (backend pagination shifting while new comics
/// are published) is reported once; a fully unsorted page reports many times,
/// which is exactly the detail needed to tell the two apart.
List<FkOrderViolation> findOrderViolations(List<FkListEntry> entries) {
  final violations = <FkOrderViolation>[];
  for (var i = 1; i < entries.length; i++) {
    final previous = entries[i - 1];
    final current = entries[i];
    if (current.addtime > previous.addtime) {
      violations.add(
        FkOrderViolation(
          index: i,
          previous: previous,
          current: current,
        ),
      );
    }
  }
  return violations;
}

/// True when the slice is already in the expected order.
bool isSortedByAddtimeDesc(List<FkListEntry> entries) =>
    findOrderViolations(entries).isEmpty;

/// Returns [entries] in descending `addtime` order, keeping the backend's
/// relative order for equal timestamps.
///
/// Insertion sort on purpose: it is stable without an extra package, and a page
/// holds at most one batch (dozens of entries).
List<FkListEntry> stableSortByAddtimeDesc(List<FkListEntry> entries) {
  final result = List<FkListEntry>.from(entries);
  for (var i = 1; i < result.length; i++) {
    final current = result[i];
    var j = i - 1;
    while (j >= 0 && result[j].addtime < current.addtime) {
      result[j + 1] = result[j];
      j--;
    }
    result[j + 1] = current;
  }
  return result;
}
