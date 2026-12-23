import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../db/fk_list_dao.dart';
import 'fk_list_disk.dart';
import 'fk_list_entry.dart';
import 'fk_list_identity.dart';
import 'fk_list_policy.dart';

/// Everything cached for one list identity.
///
/// The cache is a **membership set keyed by comic id**, not a positional
/// snapshot: [entries] are ordered locally by publish/update time. Adding a new
/// comic at the server head therefore never shifts or invalidates the rows that
/// are already cached.
class FkSlot {
  FkSlot(this.identity);

  final FkListIdentity identity;

  /// Locally sorted by `update_at DESC, addtime DESC, id DESC`.
  List<FkListEntry> entries = [];

  int total = 0;
  int pageSize = browseComicPageSize;
  int? redirectAid;
  int? controlPage;

  /// Highest server page fetched so far; 0 means none.
  int nextServerPage = 0;

  /// True once the sequential fetch reached the server end.
  bool complete = false;

  DateTime updatedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// When this slot first became visible in the current installation.
  DateTime createdAt = DateTime.now();

  bool loaded = false;
  bool loading = false;
  bool dirty = false;

  /// Bumped on every mutation of [entries]. A flush only clears [dirty] when
  /// the version it wrote is still current, so a page that arrives while the
  /// previous write is in flight is never marked as saved.
  int dirtyVersion = 0;

  int hits = 0;
  int misses = 0;

  /// Where each local page's data came from, used for the list's page header
  /// tag. The tag is advisory only; the rows themselves are always id-keyed.
  final Map<int, FkPageOrigin> pageOrigins = {};

  final FkPreloadState preload = FkPreloadState();

  int get entryCount => entries.length;

  bool get isEmpty => entries.isEmpty;

  /// Origin of [page]; unknown pages are treated as freshly preloaded.
  FkPageOrigin originOf(int page) => pageOrigins[page] ?? FkPageOrigin.preload;

  /// Every cached entry, already in local order.
  List<FkListEntry> flatEntries() => entries;

  /// Kept for the debug dialog: the membership set is one dense local range.
  List<List<int>> segmentRanges() =>
      entries.isEmpty ? const [] : [
        [0, entries.length - 1],
      ];

  /// How many rows a local page is expected to show.
  ///
  /// The server total clips the last page. When the sequential fetch has not
  /// reached the end yet, a partially filled local page is not considered
  /// complete: another server page may still add rows above it.
  int expectedCount(int page) {
    final offset = (page - 1) * pageSize;
    var wanted = pageSize;
    if (total > 0) {
      final left = total - offset;
      if (left < wanted) {
        wanted = left < 0 ? 0 : left;
      }
    }
    if (complete) {
      final localLeft = entries.length - offset;
      if (localLeft < wanted) {
        wanted = localLeft < 0 ? 0 : localLeft;
      }
    }
    return wanted;
  }
}

/// Multi-list store: LRU slots, segment-free membership rows and disk sync.
///
/// Reads are synchronous once a slot is loaded, because the pager asks for a
/// page during build. Persistence is fire-and-forget so a slow disk can never
/// delay a list.
class FkListStore {
  FkListStore({FkListDisk? disk}) : disk = disk ?? FkListDisk();

  final FkListDisk disk;

  final Map<String, FkSlot> _slots = {};

  /// Bumped on every visible change so debug dialogs can repaint.
  final ValueNotifier<int> revision = ValueNotifier(0);

  bool _initialized = false;
  Future<void>? _initializing;
  Timer? _saveTimer;
  Timer? _indexTimer;
  Timer? _retryTimer;
  bool _flushing = false;
  bool _flushQueued = false;

  Future<void> init() {
    if (_initialized) {
      return Future<void>.value();
    }
    return _initializing ??= _restoreIndex();
  }

  Future<void> _restoreIndex() async {
    try {
      final rows = FkListDao.instance.slots();
      for (final row in rows) {
        final identity = row.identity;
        _slots[identity.key] = FkSlot(identity)
          ..total = row.total
          ..pageSize = row.pageSize > 0 ? row.pageSize : browseComicPageSize
          ..redirectAid = row.redirectAid != null && row.redirectAid! > 0
              ? row.redirectAid
              : null
          ..controlPage = row.controlPage != null && row.controlPage! > 0
              ? row.controlPage
              : null
          ..nextServerPage = row.nextServerPage
          ..complete = row.complete
          ..updatedAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt)
          ..createdAt = DateTime.fromMillisecondsSinceEpoch(row.updatedAt);
      }
    } catch (e) {
      debugPrient('FkListStore index restore failed: $e');
    }
    _initialized = true;
    _initializing = null;
    _notify();
  }

  /// Slot for [identity], created on demand. Does not touch the disk.
  FkSlot slot(FkListIdentity identity) {
    final existing = _slots[identity.key];
    if (existing != null) {
      return existing;
    }
    final created = FkSlot(identity);
    _slots[identity.key] = created;
    _trimSlots();
    return created;
  }

  FkSlot? peek(FkListIdentity identity) => _slots[identity.key];

  FkSlot? peekByIdentityKey(String key) => _slots[key];

  /// All live list slots, used by the data-cache management screen.
  List<FkSlot> get slots => List.unmodifiable(_slots.values);

  /// Local page numbers the cache can serve completely right now, ascending.
  List<int> cachedPages(FkSlot slot) {
    if (slot.entries.isEmpty || slot.pageSize <= 0) {
      return const [];
    }
    var maxPage = slot.entries.length ~/ slot.pageSize;
    if (slot.entries.length % slot.pageSize != 0 && slot.complete) {
      maxPage += 1;
    }
    return [for (var page = 1; page <= maxPage; page++) page];
  }

  /// Remembers the page last picked in the debug control tab.
  void markControlPage(FkSlot slot, int page) {
    slot.controlPage = page;
    _notify();
    _scheduleIndexSave();
  }

  /// Drops the slot for [identity] and rewrites the bookkeeping index.
  Future<void> forget(FkListIdentity identity) async {
    _slots.remove(identity.key);
    _notify();
    await _persistIndex();
  }

  /// Loads the payload from disk once per slot.
  Future<void> ensureLoaded(FkSlot slot) async {
    if (slot.loaded || slot.loading) {
      return;
    }
    slot.loading = true;
    try {
      final payload = await disk.read(slot.identity);
      if (payload != null && slot.entries.isEmpty) {
        slot.entries = List<FkListEntry>.from(payload.entries)
          ..sort(compareFkListEntries);
        if (slot.total == 0) {
          slot.total = payload.total;
        }
        if (payload.pageSize > 0) {
          slot.pageSize = payload.pageSize;
        }
        if (payload.updatedAt > 0) {
          slot.updatedAt = DateTime.fromMillisecondsSinceEpoch(
            payload.updatedAt,
          );
        }
        _markDiskOrigins(slot);
      }
    } catch (e) {
      debugPrient('FkListStore load failed for ${slot.identity.key}: $e');
    } finally {
      slot.loading = false;
      // A missing root means the payload was never readable; keep the slot
      // unloaded so the next attempt (after the permission is granted) reads
      // the real file instead of serving an empty list.
      if (disk.rootPath != null) {
        slot.loaded = true;
      }
      _notify();
    }
  }

  /// Marks the local pages covered by the persisted payload as [cache].
  void _markDiskOrigins(FkSlot slot) {
    for (final page in cachedPages(slot)) {
      slot.pageOrigins[page] = FkPageOrigin.cache;
    }
  }

  /// Merges one fetched server page into the membership set.
  ///
  /// Rows are keyed by comic id: a duplicate replaces the previous row, and no
  /// existing row is ever removed. The list is re-sorted locally afterwards.
  void ingest(FkSlot slot, ComicsResponse response) {
    if (response.total > 0) {
      slot.total = response.total;
    }
    final reported = response.pageSize ?? 0;
    if (reported > 0 && slot.nextServerPage == 0 && slot.entries.isEmpty) {
      slot.pageSize = reported;
    }
    final byId = <int, FkListEntry>{
      for (final entry in slot.entries) entry.id: entry,
    };
    for (final comic in response.content) {
      final id = comic.id;
      if (id <= 0) {
        continue;
      }
      byId[id] = FkListEntry.fromComic(comic);
    }
    final merged = byId.values.toList()..sort(compareFkListEntries);
    slot.entries = merged;
    slot.updatedAt = DateTime.now();
    slot.dirty = true;
    slot.dirtyVersion += 1;
    _notify();
    _scheduleSave();
  }

  /// Records sequential server-fetch progress.
  void markServerPage(FkSlot slot, int page, {required bool complete}) {
    if (page > slot.nextServerPage) {
      slot.nextServerPage = page;
    }
    if (complete) {
      slot.complete = true;
    }
    slot.updatedAt = DateTime.now();
    _notify();
    _scheduleIndexSave();
  }

  /// Reopens the sequential fetch after the server list grew or shifted.
  void markIncomplete(FkSlot slot, {bool resetCursor = false}) {
    slot.complete = false;
    if (resetCursor) {
      slot.nextServerPage = 0;
    }
    _notify();
    _scheduleIndexSave();
  }

  /// Entries for local ranks `[from, from + count)`.
  List<FkListEntry> readRange(FkSlot slot, int from, int count) {
    if (count <= 0 || from < 0 || from >= slot.entries.length) {
      return const [];
    }
    final end = (from + count).clamp(0, slot.entries.length);
    return slot.entries.sublist(from, end);
  }

  void clearAll() {
    _slots.clear();
    _saveTimer?.cancel();
    _saveTimer = null;
    _indexTimer?.cancel();
    _indexTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _flushQueued = false;
    _notify();
    unawaited(_persistIndex());
  }

  void _trimSlots() {
    while (_slots.length > fkMaxSlots) {
      String? oldestKey;
      DateTime? oldest;
      for (final entry in _slots.entries) {
        // Never evict a slot with unwritten rows: losing it would silently
        // drop data that was already counted as cached. Clean slots can be
        // reloaded from SQLite on demand.
        if (entry.value.dirty) {
          continue;
        }
        final at = entry.value.updatedAt;
        if (oldest == null || at.isBefore(oldest)) {
          oldest = at;
          oldestKey = entry.key;
        }
      }
      if (oldestKey == null) {
        return;
      }
      _slots.remove(oldestKey);
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_flushDirty());
    });
  }

  void _scheduleIndexSave() {
    _indexTimer?.cancel();
    _indexTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_persistIndex());
    });
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 5), () {
      unawaited(_flushDirty());
    });
  }

  /// Persists dirty slots now and waits for the write to finish.
  Future<void> flushNow() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    await _flushDirty();
  }

  Future<void> _flushDirty() async {
    if (_flushing) {
      _flushQueued = true;
      return;
    }
    _flushing = true;
    var failed = false;
    try {
      final dirty = [
        for (final slot in _slots.values)
          if (slot.dirty) slot,
      ];
      for (final slot in dirty) {
        final version = slot.dirtyVersion;
        final entries = List<FkListEntry>.from(slot.entries);
        final ok = await disk.write(
          slot.identity,
          entries,
          total: slot.total,
          pageSize: slot.pageSize,
          nextServerPage: slot.nextServerPage,
          complete: slot.complete,
          updatedAt: slot.updatedAt.millisecondsSinceEpoch,
        );
        if (ok) {
          // A page may have landed while the write was in flight; only clear
          // dirty when the persisted snapshot is still the newest one.
          if (slot.dirtyVersion == version) {
            slot.dirty = false;
          }
        } else {
          failed = true;
        }
      }
      await _persistIndex();
    } finally {
      _flushing = false;
      if (failed) {
        _scheduleRetry();
      }
      if (_flushQueued) {
        _flushQueued = false;
        _scheduleSave();
      }
    }
  }

  Future<void> _persistIndex() async {
    try {
      for (final slot in _slots.values) {
        FkListDao.instance.updateSlotMeta(
          slot.identity,
          total: slot.total,
          pageSize: slot.pageSize,
          redirectAid: slot.redirectAid,
          controlPage: slot.controlPage,
          nextServerPage: slot.nextServerPage,
          complete: slot.complete,
          updatedAt: slot.updatedAt.millisecondsSinceEpoch,
        );
      }
    } catch (e) {
      debugPrient('FkListStore index save failed: $e');
    }
  }

  void _notify() => revision.value = revision.value + 1;
}
