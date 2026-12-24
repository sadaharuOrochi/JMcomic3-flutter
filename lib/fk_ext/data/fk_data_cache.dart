import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';

import '../db/fk_comic_repository.dart';
import '../db/fk_db.dart';
import '../fk_cache_alerts.dart';

/// Where a payload served by [FkDataCache.load] came from.
enum FkDataLoadSource { cache, network }

/// Describes one [FkDataCache.load] result so task UI can tell whether the
/// detail payload came from the interface or from the solidified cache.
class FkDataLoadInfo {
  const FkDataLoadInfo({
    required this.source,
    this.networkElapsed = Duration.zero,
    this.networkOk = true,
    this.refreshPending = false,
  });

  final FkDataLoadSource source;

  /// Time spent in the backend request (zero for a cache-only hit).
  final Duration networkElapsed;

  /// False when the interface failed and a cached payload was used instead.
  final bool networkOk;

  /// True when stale cached data was served and a background refresh started.
  final bool refreshPending;
}

typedef FkDataLoadInfoCallback = void Function(FkDataLoadInfo info);

/// One cached data request, shown in the debug dialog.
class FkDataStat {
  FkDataStat({required this.key, required this.label});

  final String key;
  final String label;

  bool loaded = false;
  bool running = false;
  bool? lastOk;
  DateTime? updatedAt;
  DateTime? lastAttemptAt;
  String error = '';

  /// Size of the cached JSON payload, when known.
  int bytes = 0;

  /// First time this payload was stored.
  DateTime? createdAt;

  /// Number of list entries inside the payload (0 for scalars/objects).
  int entryCount = 0;

  String get keyLabel => label.isEmpty ? key : label;
}

class _FkDataEntry {
  const _FkDataEntry(this.raw, this.updatedAt, this.createdAt, this.entryCount);

  final String raw;
  final int updatedAt;
  final int createdAt;
  final int entryCount;

  bool isOlderThan(Duration ttl) =>
      DateTime.now().millisecondsSinceEpoch - updatedAt > ttl.inMilliseconds;
}

/// Generic stale-while-revalidate store for backend JSON payloads.
///
/// Everything is persisted as a JSON file under the same directory as the list
/// cache (`<root>/data/<md5(key)>.json`), so a restart shows the previous
/// payload immediately and only refreshes it with one background request per
/// key. Nothing here blocks a build: a cached value is always returned first.
class FkDataCache {
  FkDataCache();

  static final FkDataCache instance = FkDataCache();
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final List<FkDataStat> stats = [];

  final Map<String, _FkDataEntry> _memory = {};
  final Map<String, Future<void>> _refreshing = {};
  Future<String?>? _dirFuture;
  DateTime _lastDirAttempt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> init() async {
    await FkDb.instance.init();
    await _dir();
  }

  /// Forces the next operation to resolve the (possibly changed) cache root.
  void resetRoot() {
    _dirFuture = null;
  }

  FkDataStat statOf(String key, [String label = '']) {
    for (final stat in stats) {
      if (stat.key == key) {
        return stat;
      }
    }
    final created = FkDataStat(key: key, label: label);
    stats.insert(0, created);
    return created;
  }

  Future<String?> _dir() async {
    final pending = _dirFuture;
    if (pending != null) {
      return pending;
    }
    if (DateTime.now().difference(_lastDirAttempt) <
        const Duration(seconds: 1)) {
      return null;
    }
    _lastDirAttempt = DateTime.now();
    final future = () async {
      final result = await resolveFkCacheSubdirectory('data');
      if (!result.writable || result.root.isEmpty) {
        debugPrient(
          'FkDataCache directory failed (${result.location}): ${result.error}',
        );
        return null;
      }
      final root = result.root;
      try {
        for (final bucket in _buckets) {
          final dir = Directory('$root/$bucket');
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
        }
        return root;
      } catch (e, stack) {
        debugPrient('FkDataCache directory failed ($root): $e\n$stack');
        FkCacheAlerts.instance.report(
          '接口缓存保存失败：缓存目录不可写（$root）',
          path: root,
          error: '$e',
          location: 'lib/fk_ext/data/fk_data_cache.dart:FkDataCache._dir',
          stack: stack.toString(),
        );
        return null;
      }
    }();
    _dirFuture = future;
    final result = await future;
    if (result == null) {
      // Permission may be granted later; do not cache the failed resolution.
      _dirFuture = null;
    }
    return result;
  }

  static const _buckets = ['api_list', 'api_detail', 'api_other'];

  String _bucketForKey(String key) {
    for (final prefix in const [
      'album|',
      'chapter|',
      'forum|',
      'album_listing_date|',
      'find_view_log|',
    ]) {
      if (key.startsWith(prefix)) {
        return 'api_detail';
      }
    }
    for (final prefix in const [
      'comics|',
      'comic_search|',
      'page_view_log|',
      'categories|',
      'week|',
      'week_filter|',
      'games|',
      'tag_block|',
      'last_search_histories|',
    ]) {
      if (key.startsWith(prefix)) {
        return 'api_list';
      }
    }
    return 'api_other';
  }

  File _file(String root, String key) {
    final name = md5.convert(utf8.encode(key)).toString();
    return File('$root/${_bucketForKey(key)}/$name.bin');
  }

  List<File> _legacyFiles(String root, String key) {
    final name = md5.convert(utf8.encode(key)).toString();
    return [
      File('$root/api_legacy/$name.bin'),
      File('$root/api_legacy/$name.json'),
      File('$root/data/$name.json'),
    ];
  }

  /// Returns the cached payload for [key], starting a refresh when it is older
  /// than [ttl]. The first call for a key waits for the backend once.
  ///
  /// [forceRefresh] makes the refresh await instead of serving the old payload,
  /// but a failed refresh still falls back to whatever is on disk.
  Future<String> load(
    String key, {
    required Duration ttl,
    required Future<String> Function() fetch,
    String label = '',
    bool forceRefresh = false,
    FkDataLoadInfoCallback? onLoadInfo,
  }) async {
    final stat = statOf(key, label);
    final cached = await _read(key, stat);
    if (cached == null) {
      final startedAt = DateTime.now();
      try {
        final raw = await _fetchNow(key, stat, fetch);
        onLoadInfo?.call(
          FkDataLoadInfo(
            source: FkDataLoadSource.network,
            networkElapsed: DateTime.now().difference(startedAt),
          ),
        );
        return raw;
      } catch (error) {
        onLoadInfo?.call(
          FkDataLoadInfo(
            source: FkDataLoadSource.network,
            networkElapsed: DateTime.now().difference(startedAt),
            networkOk: false,
          ),
        );
        rethrow;
      }
    }
    if (forceRefresh) {
      final startedAt = DateTime.now();
      final started = _refresh(key, stat, fetch, replaceMemory: true);
      await started;
      final refreshed = await _read(key, stat);
      onLoadInfo?.call(
        FkDataLoadInfo(
          source: FkDataLoadSource.network,
          networkElapsed: DateTime.now().difference(startedAt),
          networkOk: stat.lastOk ?? false,
        ),
      );
      if (refreshed != null) {
        return refreshed.raw;
      }
      return cached.raw;
    }
    final stale = cached.isOlderThan(ttl);
    if (stale) {
      unawaited(_refresh(key, stat, fetch));
    }
    onLoadInfo?.call(
      FkDataLoadInfo(source: FkDataLoadSource.cache, refreshPending: stale),
    );
    return cached.raw;
  }

  /// Returns the cached payload for [key] without issuing any request.
  ///
  /// Used as a read-only data source (for example the image counts stored in
  /// detail payloads) where a network refresh would be wasteful.
  Future<String?> peek(String key) async {
    final stat = statOf(key);
    final entry = await _read(key, stat);
    return entry?.raw;
  }

  /// Drops in-memory API snapshots without deleting files. Used when the
  /// cache root changes so album/chapter data is re-read from the new root.
  void resetSession() {
    _memory.clear();
    _refreshing.clear();
    for (final stat in stats) {
      stat
        ..loaded = false
        ..running = false
        ..lastOk = null
        ..updatedAt = null
        ..lastAttemptAt = null
        ..bytes = 0
        ..createdAt = null
        ..entryCount = 0
        ..error = '';
    }
    _bump();
  }

  Future<void> clear() async {
    _memory.clear();
    _refreshing.clear();
    for (final stat in stats) {
      stat
        ..loaded = false
        ..running = false
        ..lastOk = null
        ..updatedAt = null
        ..lastAttemptAt = null
        ..bytes = 0
        ..createdAt = null
        ..entryCount = 0
        ..error = '';
    }
    final dir = await _dir();
    if (dir != null) {
      try {
        for (final bucket in [..._buckets, 'data', 'api_legacy']) {
          final bucketDir = Directory('$dir/$bucket');
          if (await bucketDir.exists()) {
            await bucketDir.delete(recursive: true);
          }
        }
        for (final bucket in _buckets) {
          await Directory('$dir/$bucket').create(recursive: true);
        }
      } catch (e) {
        debugPrient('FkDataCache clear failed: $e');
      }
    }
    FkComicRepository.instance.clearApiCache();
    _bump();
  }

  /// Newest cached entry whose key starts with [prefix], if any.
  FkDataStat? statWithPrefix(String prefix) {
    FkDataStat? best;
    for (final stat in stats) {
      if (!stat.key.startsWith(prefix)) {
        continue;
      }
      if (best == null ||
          (stat.updatedAt?.isAfter(
                best.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
              ) ??
              false)) {
        best = stat;
      }
    }
    return best;
  }

  /// Drops every cached entry whose key starts with [prefix].
  Future<void> removeWithPrefix(String prefix) async {
    final keys = <String>{
      for (final key in _memory.keys)
        if (key.startsWith(prefix)) key,
      for (final stat in stats)
        if (stat.key.startsWith(prefix)) stat.key,
    };
    FkComicRepository.instance.removeApiWithPrefix(prefix);
    if (keys.isEmpty) {
      _bump();
      return;
    }
    final dir = await _dir();
    for (final key in keys) {
      _memory.remove(key);
      if (dir != null) {
        try {
          for (final file in [_file(dir, key), ..._legacyFiles(dir, key)]) {
            if (await file.exists()) {
              await file.delete();
            }
          }
        } catch (_) {}
      }
    }
    stats.removeWhere((stat) => keys.contains(stat.key));
    _bump();
  }

  Future<String> _fetchNow(
    String key,
    FkDataStat stat,
    Future<String> Function() fetch,
  ) {
    final pending = _refreshing[key];
    if (pending != null) {
      return pending.then((_) async {
        final entry = await _read(key, stat);
        if (entry == null) {
          throw StateError('数据请求失败：${stat.error}');
        }
        return entry.raw;
      });
    }
    final started = _refresh(key, stat, fetch, replaceMemory: true);
    return started.then((_) async {
      final entry = await _read(key, stat);
      if (entry == null) {
        throw StateError('数据请求失败：${stat.error}');
      }
      return entry.raw;
    });
  }

  Future<void> _refresh(
    String key,
    FkDataStat stat,
    Future<String> Function() fetch, {
    bool replaceMemory = false,
  }) {
    final pending = _refreshing[key];
    if (pending != null) {
      return pending;
    }
    final future = () async {
      stat
        ..running = true
        ..lastAttemptAt = DateTime.now();
      _bump();
      try {
        final raw = await fetch();
        final at = DateTime.now().millisecondsSinceEpoch;
        final count = _countEntries(raw);
        final previous = _memory[key];
        final created = replaceMemory || previous == null
            ? at
            : previous.createdAt;
        // Session-stable cache: a background refresh only replaces the on-disk
        // payload. The running session keeps its snapshot; the new data becomes
        // visible on the next launch (explicit forceRefresh updates it now).
        if (replaceMemory || previous == null) {
          _memory[key] = _FkDataEntry(raw, at, created, count);
        }
        stat
          ..loaded = true
          ..lastOk = true
          ..updatedAt = DateTime.fromMillisecondsSinceEpoch(at)
          ..createdAt = DateTime.fromMillisecondsSinceEpoch(created)
          ..entryCount = count
          ..bytes = raw.length
          ..error = '';
        await _write(key, raw, at, created);
      } catch (e) {
        stat
          ..lastOk = false
          ..error = '$e';
        debugPrient('FkDataCache refresh failed [$key]: $e');
      } finally {
        stat.running = false;
        _refreshing.remove(key);
        _bump();
      }
    }();
    _refreshing[key] = future;
    return future;
  }

  Future<_FkDataEntry?> _read(String key, FkDataStat stat) async {
    final memory = _memory[key];
    if (memory != null) {
      stat.loaded = true;
      return memory;
    }
    final repository = FkComicRepository.instance;
    final rawDb = repository.readApiPayload(key);
    if (rawDb != null) {
      final updatedAt = repository.apiUpdatedAt(key) ?? 0;
      final createdAt = repository.apiCreatedAt(key) ?? updatedAt;
      final count = repository.apiEntryCount(key) ?? _countEntries(rawDb);
      final entry = _FkDataEntry(rawDb, updatedAt, createdAt, count);
      _memory[key] = entry;
      stat
        ..loaded = true
        ..lastOk = true
        ..bytes = rawDb.length
        ..entryCount = count
        ..createdAt = createdAt > 0
            ? DateTime.fromMillisecondsSinceEpoch(createdAt)
            : null
        ..updatedAt = updatedAt > 0
            ? DateTime.fromMillisecondsSinceEpoch(updatedAt)
            : null;
      return entry;
    }
    final dir = await _dir();
    if (dir == null) {
      return null;
    }
    var file = _file(dir, key);
    try {
      if (!await file.exists()) {
        File? legacy;
        for (final candidate in _legacyFiles(dir, key)) {
          if (await candidate.exists()) {
            legacy = candidate;
            break;
          }
        }
        if (legacy == null) {
          return null;
        }
        // One-time compatibility with the old JSON directories.
        file = legacy;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final raw = decoded['d'];
      final at = decoded['u'];
      final created = decoded['c'];
      if (raw is! String) {
        return null;
      }
      final updatedAt = at is int ? at : 0;
      final createdAt = created is int && created > 0 ? created : updatedAt;
      final count = _countEntries(raw);
      final entry = _FkDataEntry(raw, updatedAt, createdAt, count);
      _memory[key] = entry;
      stat
        ..loaded = true
        ..lastOk = true
        ..bytes = raw.length
        ..entryCount = count
        ..createdAt = createdAt > 0
            ? DateTime.fromMillisecondsSinceEpoch(createdAt)
            : null
        ..updatedAt = at is int
            ? DateTime.fromMillisecondsSinceEpoch(at)
            : null;
      // Backfill the database the first time a legacy payload is touched.
      FkComicRepository.instance.storeApiPayload(
        key,
        raw,
        updatedAt: updatedAt,
        createdAt: createdAt,
      );
      return entry;
    } catch (e) {
      debugPrient('FkDataCache read failed [$key]: $e');
      return null;
    }
  }

  Future<void> _write(String key, String raw, int at, int created) async {
    if (!FkDb.instance.isOpen) {
      reportFkCacheRootFailure('接口缓存保存失败：数据库未打开（${effectiveFkCacheRoot()}）');
      return;
    }
    try {
      FkComicRepository.instance.storeApiPayload(
        key,
        raw,
        updatedAt: at,
        createdAt: created,
      );
    } catch (e, stack) {
      debugPrient('FkDataCache write failed [$key]: $e\n$stack');
      FkCacheAlerts.instance.report(
        '接口缓存保存失败：数据库写入异常',
        path: FkDb.instance.dbPath,
        error: '$e',
        location: 'lib/fk_ext/data/fk_data_cache.dart:FkDataCache._write',
        stack: stack.toString(),
      );
    }
  }

  static int _countEntries(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.length;
      }
      if (decoded is Map) {
        for (final key in const [
          'list',
          'content',
          'categories',
          'series',
          'comments',
          'items',
          'images',
        ]) {
          final value = decoded[key];
          if (value is List) {
            return value.length;
          }
        }
      }
    } catch (_) {}
    return 0;
  }

  void _bump() {
    revision.value = revision.value + 1;
  }
}
