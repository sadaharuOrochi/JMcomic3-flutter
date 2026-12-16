/// Tunables for the preload/cache layer, kept in one place so the throttling
/// contract is easy to audit.
library;

/// How many pages a single preload run walks. The upstream `comic_pager`
/// refuses pages beyond ten without Pro, but the preload is a background fill
/// that never renders a page bar, so it is allowed to go further.
const int fkPreloadPageCount = 20;

/// Waiting time after a **successful** page request before the next one.
const Duration fkSuccessDelay = Duration(seconds: 10);

/// A failed request is retried almost immediately: the network hiccup is
/// usually gone and the user is still looking at an empty list.
const Duration fkErrorRetryDelay = Duration(seconds: 1);

/// Single request budget.
const Duration fkRequestTimeout = Duration(seconds: 15);

/// Retries for one page before it is skipped and the run moves on.
const int fkMaxRetries = 3;

/// Segments kept per list. Beyond this the highest-ranked (deepest, least
/// useful) segment is dropped.
const int fkMaxSegments = 8;

/// Lists kept in memory and on disk bookkeeping.
const int fkMaxSlots = 12;

/// A list untouched for this long is dropped when the cache is opened again.
const Duration fkSlotTtl = Duration(hours: 12);

/// How long a caller waits for a page that the preload has not delivered yet.
///
/// This is deliberately short: it covers the first page of a run (one request)
/// and any page that is already in flight, but not the pages still queued
/// behind the 10 second throttle. Past that the pager shows the preload status
/// instead of a spinner, and the user can tap to retry.
const Duration fkCacheWaitTimeout = Duration(seconds: 8);

/// Entries written per flush when persisting a slot.
const int fkDiskEntryLimit = 3000;

/// Sort modes whose backend order is `addtime` descending.
///
/// Only these are checked (and repaired locally) against the `addtime` rule:
/// `默认` (`''`) and `最新` (`mr`) both come back newest first. `心` (`tf`),
/// `查看` (`mv`) and the day/week/month boards are ordered by their own metric,
/// so applying an `addtime` rule there would flag every page and, worse, sort a
/// "most liked" page by date.
const Set<String> fkAddtimeDescSorts = {'', 'mr'};

/// True when [sort] (a [SortBy.value]) is expected to be `addtime` descending.
bool fkEnforcesAddtimeOrder(String sort) =>
    fkAddtimeDescSorts.contains(sort.trim());

/// One recorded request, shown in the debug dialog.
class FkRequestLogEntry {
  const FkRequestLogEntry({
    required this.at,
    required this.page,
    required this.elapsedMs,
    required this.ok,
    required this.detail,
    this.attempt = 1,
  });

  final DateTime at;
  final int page;
  final int elapsedMs;
  final bool ok;
  final String detail;
  final int attempt;

  String describe() {
    final clock =
        '${at.hour.toString().padLeft(2, '0')}:'
        '${at.minute.toString().padLeft(2, '0')}:'
        '${at.second.toString().padLeft(2, '0')}';
    final state = ok ? '成功' : '失败';
    final retry = attempt > 1 ? ' 第$attempt次' : '';
    return '$clock 第$page页$retry $state ${elapsedMs}ms'
        '${detail.isEmpty ? '' : ' · $detail'}';
  }
}

/// Live progress of the background preload for one list.
class FkPreloadState {
  bool running = false;
  int currentPage = 0;
  int targetPage = fkPreloadPageCount;
  int succeeded = 0;
  int failed = 0;
  String stopReason = '';
  DateTime? nextRequestAt;

  final List<FkRequestLogEntry> recent = [];

  void addLog(FkRequestLogEntry entry) {
    recent.insert(0, entry);
    if (recent.length > 10) {
      recent.removeRange(10, recent.length);
    }
  }

  /// Human readable countdown for the debug dialog.
  String get nextRequestLabel {
    final at = nextRequestAt;
    if (!running || at == null) {
      return '—';
    }
    final left = at.difference(DateTime.now()).inMilliseconds;
    if (left <= 0) {
      return '即将开始';
    }
    return '${(left / 1000).ceil()} 秒后';
  }

  void reset() {
    running = false;
    currentPage = 0;
    targetPage = fkPreloadPageCount;
    succeeded = 0;
    failed = 0;
    stopReason = '';
    nextRequestAt = null;
  }
}
