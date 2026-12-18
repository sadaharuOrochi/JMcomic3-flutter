import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

import 'fk_list_disk.dart';
import 'fk_list_entry.dart';
import 'fk_list_identity.dart';
import 'fk_list_policy.dart';
import 'fk_list_segment.dart';

/// Everything cached for one list identity.
class FkSlot {
  FkSlot(this.identity);

  final FkListIdentity identity;

  /// Independent contiguous runs, ascending by [FkSegment.startRank].
  List<FkSegment> segments = [];

  int total = 0;
  int pageSize = browseComicPageSize;
  int? redirectAid;
  DateTime updatedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// When this slot first became visible in the current installation.
  DateTime createdAt = DateTime.now();

  bool loaded = false;
  bool loading = false;
  bool dirty = false;

  int hits = 0;
  int misses = 0;

  /// Pages the backend has answered for this slot, mapped to the number of
  /// comics it returned. A short or empty batch is authoritative: it tells the
  /// pager that this page really ends there instead of waiting forever for a
  /// full page that will never arrive.
  final Map<int, int> pageLengths = {};

  /// Where each page's data came from, used for the list's page header tag.
  final Map<int, FkPageOrigin> pageOrigins = {};

  /// Page last picked from the debug control tab, kept so it stays highlighted.
  int? controlPage;

  final FkPreloadState preload = FkPreloadState();

  int get entryCount =>
      segments.fold(0, (sum, segment) => sum + segment.length);

  int get lowestRank => segments.isEmpty ? 0 : segments.first.startRank;

  bool get isEmpty => segments.isEmpty;

  /// Origin of [page]; unknown pages are treated as freshly preloaded.
  FkPageOrigin originOf(int page) =>
      pageOrigins[page] ?? FkPageOrigin.preload;

  /// Every cached entry in rank order, used when persisting.
  List<FkListEntry> flatEntries() => [
    for (final segment in segments) ...segment.entries,
  ];

  List<List<int>> segmentRanges() => [
    for (final segment in segments) [segment.startRank, segment.endRank],
  ];

  /// How many comics rank `(page - 1) * pageSize` onwards must hold before the
  /// page can be served.
  ///
  /// Three sources, most trustworthy first:
  /// * an already answered page: the backend said how many it returns, and the
  ///   last page of a list is legitimately short;
  /// * the reported total, which clips the tail;
  /// * a full [pageSize] while nothing is known yet.
  int expectedCount(int page) {
    final known = pageLengths[page];
    if (known != null) {
      return known;
    }
    if (total <= 0) {
      return pageSize;
    }
    final left = total - (page - 1) * pageSize;
    if (left < pageSize) {
      return left < 0 ? 0 : left;
    }
    return pageSize;
  }
}

/// Multi-list store: LRU slots, TTL expiry, segment merging and disk sync.
///
/// Reads are synchronous once a slot is loaded, because the pager asks for a
/// page during build. Persistence is fire-and-forget so a slow disk can never
/// delay a list.
class FkListStore {
  FkListStore({FkListDisk? disk}) : disk = disk ?? FkListDisk();

  static const _indexKey = 'fkListCacheIndex';

  final FkListDisk disk;

  final Map<String, FkSlot> _slots = {};

  /// Bumped on every visible change so debug dialogs can repaint.
  final ValueNotifier<int> revision = ValueNotifier(0);

  bool _initialized = false;
  Future<void>? _initializing;
  Timer? _saveTimer;

  Future<void> init() {
    if (_initialized) {
      return Future<void>.value();
    }
    return _initializing ??= _restoreIndex();
  }

  Future<void> _restoreIndex() async {
    try {
      final raw = await methods.loadProperty(_indexKey);
      final decoded = raw.isEmpty ? null : jsonDecode(raw);
      if (decoded is Map && decoded['slots'] is List) {
        for (final item in decoded['slots'] as List) {
          if (item is! Map) {
            continue;
          }
          final key = '${item['k'] ?? ''}';
          final identity = FkListIdentity.fromKey(key);
          if (identity == null) {
            continue;
          }
          final pageSize = _int(item['p']);
          final redirectAid = _int(item['ra']);
          final controlPage = _int(item['c']);
          _slots[key] = FkSlot(identity)
            ..total = _int(item['t'])
            ..pageSize = pageSize > 0 ? pageSize : browseComicPageSize
            ..redirectAid = redirectAid > 0 ? redirectAid : null
            ..controlPage = controlPage > 0 ? controlPage : null
            ..updatedAt = DateTime.fromMillisecondsSinceEpoch(_int(item['u']))
            ..createdAt = DateTime.fromMillisecondsSinceEpoch(
              _int(item['u']),
            );
        }
        _expireOldSlots();
      }
    } catch (e) {
      debugPrient('FkListStore index restore failed: $e');
    }
    _initialized = true;
    _initializing = null;
    _notify();
  }

  void _expireOldSlots() {
    final now = DateTime.now();
    _slots.removeWhere(
      (_, slot) =>
          slot.updatedAt.millisecondsSinceEpoch > 0 &&
          now.difference(slot.updatedAt) > fkSlotTtl,
    );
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

  /// Page numbers the cache can serve completely right now, ascending.
  ///
  /// Driven by the segment ranges, so the debug control tab shows exactly the
  /// pages that can be opened without waiting for the preload engine.
  List<int> cachedPages(FkSlot slot) {
    if (slot.segments.isEmpty || slot.pageSize <= 0) {
      return const [];
    }
    var highestRank = 0;
    for (final segment in slot.segments) {
      if (segment.endRank > highestRank) {
        highestRank = segment.endRank;
      }
    }
    final maxPage = highestRank ~/ slot.pageSize + 1;
    final pages = <int>[];
    for (var page = 1; page <= maxPage; page++) {
      if (coversFullPage(slot, page)) {
        pages.add(page);
      }
    }
    return pages;
  }

  /// Remembers the page last picked in the debug control tab.
  void markControlPage(FkSlot slot, int page) {
    slot.controlPage = page;
    _notify();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_persistIndex());
    });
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
      if (payload != null && slot.segments.isEmpty) {
        slot.segments = _rebuildSegments(payload);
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
        _sortSegments(slot);
        _markDiskOrigins(slot);
      }
    } catch (e) {
      debugPrient('FkListStore load failed for ${slot.identity.key}: $e');
    } finally {
      slot.loading = false;
      slot.loaded = true;
      _notify();
    }
  }

  /// Marks the pages that the persisted payload already covered as [cache].
  ///
  /// Anything the preload engine fetches later overwrites the mark, so the list
  /// header tells "restored from disk" and "fetched this session" apart.
  void _markDiskOrigins(FkSlot slot) {
    for (final page in cachedPages(slot)) {
      slot.pageOrigins[page] = FkPageOrigin.cache;
    }
  }

  List<FkSegment> _rebuildSegments(FkDiskPayload payload) {
    final result = <FkSegment>[];
    if (payload.segmentRanges.isEmpty) {
      final stored = payload.entries;
      return stored.isEmpty ? const [] : [FkSegment.fromStored(stored)];
    }
    for (final range in payload.segmentRanges) {
      final from = range[0];
      final to = range.length > 1 ? range[1] : from;
      final slice = [
        for (final entry in payload.entries)
          if (entry.rank >= from && entry.rank <= to) entry,
      ];
      if (slice.isNotEmpty) {
        result.add(FkSegment.fromStored(slice));
      }
    }
    if (result.isEmpty && payload.entries.isNotEmpty) {
      result.add(FkSegment.fromStored(payload.entries));
    }
    return result;
  }

  /// Merges one fetched page into the slot.
  void ingest(FkSlot slot, int page, ComicsResponse response) {
    if (response.total > 0) {
      slot.total = response.total;
    }
    // The first page defines the page size for the whole list; adopting a
    // later value would shift every already cached rank.
    final reported = response.pageSize ?? 0;
    if (reported > 0 && slot.entryCount == 0) {
      slot.pageSize = reported;
    }
    final offset = (page - 1) * slot.pageSize;
    final batch = <FkListEntry>[
      for (var i = 0; i < response.content.length; i++)
        FkListEntry.fromComic(response.content[i], rank: offset + i),
    ];
    slot.updatedAt = DateTime.now();
    slot.pageLengths[page] = batch.length;
    slot.pageOrigins[page] = FkPageOrigin.preload;
    if (batch.isEmpty) {
      // End of the list: remember it so preloading stops instead of re-asking.
      if (slot.total == 0 && page > 1) {
        slot.total = offset;
      }
      _notify();
      return;
    }

    final fresh = FkSegment.fromPage(batch, startRank: offset);
    final kept = <FkSegment>[];
    var merged = fresh;
    for (final segment in slot.segments) {
      if (segment.overlaps(merged) || segment.touches(merged)) {
        // The batch that just arrived is newer, so it wins on shared ranks.
        merged = segment.merge(merged);
      } else {
        kept.add(segment);
      }
    }
    kept.add(merged);
    kept.sort((a, b) => a.startRank.compareTo(b.startRank));
    // Deepest runs are the least useful: drop those first.
    while (kept.length > fkMaxSegments) {
      kept.removeLast();
    }
    slot.segments = kept;
    slot.dirty = true;
    _notify();
    _scheduleSave();
  }

  /// Entries for ranks `[from, from + count)`, filling across segment gaps.
  ///
  /// Returns fewer than [count] entries when the cache does not have them yet;
  /// an empty result means the page is a total miss.
  List<FkListEntry> readRange(FkSlot slot, int from, int count) {
    if (count <= 0 || slot.segments.isEmpty) {
      return const [];
    }
    final to = from + count - 1;
    final result = <FkListEntry>[];
    for (final segment in slot.segments) {
      if (segment.endRank < from) {
        continue;
      }
      if (segment.startRank > to) {
        break;
      }
      for (final entry in segment.entries) {
        if (entry.rank >= from && entry.rank <= to) {
          result.add(entry);
          if (result.length >= count) {
            return result;
          }
        }
      }
    }
    return result;
  }

  /// True when the cache holds every entry [page] can ever have.
  ///
  /// Uses [FkSlot.expectedCount], so a page the backend already answered with a
  /// short batch counts as complete instead of being re-requested forever.
  bool coversFullPage(FkSlot slot, int page) {
    final offset = (page - 1) * slot.pageSize;
    final wanted = slot.expectedCount(page);
    if (wanted == 0) {
      return true;
    }
    final present = <int>{
      for (final entry in readRange(slot, offset, wanted)) entry.rank,
    };
    for (var i = 0; i < wanted; i++) {
      if (!present.contains(offset + i)) {
        return false;
      }
    }
    return true;
  }

  void clearAll() {
    _slots.clear();
    _saveTimer?.cancel();
    _saveTimer = null;
    _notify();
    unawaited(_persistIndex());
  }

  void _sortSegments(FkSlot slot) {
    slot.segments = List<FkSegment>.from(slot.segments)
      ..sort((a, b) => a.startRank.compareTo(b.startRank));
  }

  void _trimSlots() {
    while (_slots.length > fkMaxSlots) {
      String? oldestKey;
      DateTime? oldest;
      for (final entry in _slots.entries) {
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

  Future<void> _flushDirty() async {
    final dirty = [
      for (final slot in _slots.values)
        if (slot.dirty) slot,
    ];
    for (final slot in dirty) {
      slot.dirty = false;
      await disk.write(
        slot.identity,
        slot.flatEntries(),
        segmentRanges: slot.segmentRanges(),
        total: slot.total,
        pageSize: slot.pageSize,
        updatedAt: slot.updatedAt.millisecondsSinceEpoch,
      );
    }
    await _persistIndex();
  }

  Future<void> _persistIndex() async {
    try {
      final payload = {
        'v': 1,
        'slots': [
          for (final slot in _slots.values)
            {
              'k': slot.identity.key,
              't': slot.total,
              'p': slot.pageSize,
              'ra': slot.redirectAid ?? 0,
              'c': slot.controlPage ?? 0,
              'u': slot.updatedAt.millisecondsSinceEpoch,
            },
        ],
      };
      await methods.saveProperty(_indexKey, jsonEncode(payload));
    } catch (e) {
      debugPrient('FkListStore index save failed: $e');
    }
  }

  void _notify() => revision.value = revision.value + 1;
}

int _int(dynamic value) {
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
