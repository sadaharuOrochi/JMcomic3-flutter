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

/// Lists kept in memory and on disk bookkeeping. Cached lists are solidified
/// user data, so this is generous rather than a short-lived session window.
const int fkMaxSlots = 128;

/// A list untouched for this long is dropped when the cache is opened again.
const Duration fkSlotTtl = Duration(hours: 12);

/// How long a waiting caller tolerates **no progress** before giving up.
///
/// A missing page is now waited for rather than reported immediately, so this
/// is a stall watchdog, not a per-page budget: while the preload keeps
/// delivering pages the timer is reset. With the 10 second throttle one page
/// takes at most ~10s plus the request, so 30s without any delivered page means
/// the run is stuck and the pager shows an error instead of spinning forever.
const Duration fkCacheWaitTimeout = Duration(seconds: 30);

/// Entries written per flush when persisting a slot.
const int fkDiskEntryLimit = 3000;

/// Where one cached page came from, shown on the list's page header.
enum FkPageOrigin {
  /// Restored from the persisted payload: the page was already on disk.
  cache,

  /// Fetched by the preload engine during this session.
  preload;

  String get label => this == FkPageOrigin.cache ? '缓存' : '预加载';
}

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
  DateTime? requestStartedAt;
  int requestingPage = 0;

  final List<FkRequestLogEntry> recent = [];

  void addLog(FkRequestLogEntry entry) {
    recent.insert(0, entry);
    if (recent.length > 10) {
      recent.removeRange(10, recent.length);
    }
  }

  /// Result of the most recent request, or null before the first one.
  bool? get lastRequestOk => recent.isEmpty ? null : recent.first.ok;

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
    requestStartedAt = null;
    requestingPage = 0;
  }
}
