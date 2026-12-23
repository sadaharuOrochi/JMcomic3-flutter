import 'dart:convert';
import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';

import '../db/fk_list_dao.dart';
import 'fk_list_entry.dart';
import 'fk_list_identity.dart';

/// Location of the extracted payload for one list.
class FkDiskPayload {
  const FkDiskPayload({
    required this.entries,
    required this.total,
    required this.pageSize,
    required this.updatedAt,
  });

  final List<FkListEntry> entries;
  final int total;
  final int pageSize;
  final int updatedAt;

  bool get isEmpty => entries.isEmpty;
}

/// Membership payload store: one row per comic id, ordered by update time.
///
/// Root resolution and probing come from the single global result in
/// `fk_cache_root.dart`; failures are reported with their real error and code
/// location, never silently degraded to another directory.
class FkListDisk {
  FkListDisk({String? rootOverride}) : _rootOverride = rootOverride {
    _instances.add(this);
  }

  /// All live resolvers, so a Settings change can make them re-resolve.
  static final List<FkListDisk> _instances = [];

  /// Drops the global root result and every instance's cached path.
  static void resetAll() {
    invalidateFkCacheRoot();
    for (final disk in _instances) {
      disk.resetResolution();
    }
  }

  /// Clears this resolver's cached path so the next call re-reads the root.
  void resetResolution() {
    _resolved = false;
    _root = null;
    _resolving = null;
    _degraded = false;
    _resolveError = null;
  }

  final String? _rootOverride;

  String? _root;
  bool _degraded = false;
  bool _resolved = false;
  String? _resolveError;
  Future<void>? _resolving;
  DateTime _lastResolveAttempt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Directory actually used, or a placeholder when nothing is writable.
  String get rootLabel => _root ?? '(不可用)';

  /// Resolved directory, or null when no location is writable.
  String? get rootPath => _root;

  /// Kept for API compatibility; the cache root never falls back.
  bool get degraded => _degraded;

  /// Reason the configured root failed, shown in the debug dialog.
  String get resolveError =>
      _resolveError ??
      (_rootOverride == null ? (lastFkCacheRootResult?.error ?? '') : '');

  Future<void> ensureReady() {
    if (_resolved && _root != null) {
      return Future<void>.value();
    }
    final pending = _resolving;
    if (pending != null) {
      return pending;
    }
    // A failed resolve must not be cached forever: the user may fix the
    // directory or storage permission later. Throttled to avoid disk churn.
    if (_resolved &&
        DateTime.now().difference(_lastResolveAttempt) <
            const Duration(seconds: 1)) {
      return Future<void>.value();
    }
    _lastResolveAttempt = DateTime.now();
    return _resolving = _resolve();
  }

  Future<void> _resolve() async {
    try {
      final override = _rootOverride;
      final result = override != null
          ? await probeFkCacheRootCandidate(override)
          : await resolveFkCacheRoot();
      if (result.writable && result.root.isNotEmpty) {
        _root = result.root;
        _resolveError = null;
      } else {
        _root = null;
        _resolveError = result.error;
        debugPrient(
          'FkListDisk resolve failed (${result.location}): ${result.error}',
        );
        reportFkCacheRootFailure(
          '缓存目录不可写，无法保存数据',
          fallback: result,
        );
      }
    } catch (e, stack) {
      debugPrient('FkListDisk resolve failed: $e\n$stack');
      _resolveError = '$e';
      _root = null;
      FkCacheAlerts.instance.report(
        '缓存目录不可写，无法保存数据',
        path: _rootOverride ?? effectiveFkCacheRoot(),
        error: '$e',
        location: 'lib/fk_ext/list_cache/fk_list_disk.dart:FkListDisk._resolve',
        stack: stack.toString(),
      );
    }
    _resolved = true;
    _resolving = null;
    _degraded = false;
    debugPrient('FkListDisk root=$rootLabel degraded=$_degraded');
  }

  File? _fileFor(FkListIdentity identity) {
    final root = _root;
    if (root == null) {
      return null;
    }
    return File('$root/lists/${_cacheName(identity)}');
  }

  File? _legacyFileFor(FkListIdentity identity) {
    final root = _root;
    if (root == null) {
      return null;
    }
    return File('$root/${identity.fileName}');
  }

  File? _legacyListsFileFor(FkListIdentity identity) {
    final root = _root;
    if (root == null) {
      return null;
    }
    return File('$root/lists/${identity.fileName}');
  }

  String _cacheName(FkListIdentity identity) =>
      identity.fileName.replaceAll('.jsonl', '.bin');

  Future<FkDiskPayload?> read(FkListIdentity identity) async {
    await ensureReady();
    final record = FkListDao.instance.read(identity);
    if (record != null) {
      final metaOnly = record.entries.isEmpty &&
          record.nextServerPage == 0 &&
          !record.complete;
      if (!metaOnly) {
        return FkDiskPayload(
          entries: record.entries,
          total: record.total,
          pageSize: record.pageSize,
          updatedAt: record.updatedAt,
        );
      }
      // A slot imported by the "initialize database" step only carries
      // metadata. Let the legacy payload below fill in the actual rows once.
    }
    var candidate = _fileFor(identity);
    if (candidate == null) {
      return null;
    }
    File? file = await candidate.exists() ? candidate : null;
    if (file == null) {
      for (final legacy in [
        _legacyListsFileFor(identity),
        _legacyFileFor(identity),
      ]) {
        if (legacy != null && await legacy.exists()) {
          // One-time compatibility with the pre-`.bin` layouts.
          file = legacy;
          break;
        }
      }
    }
    if (file == null) {
      return null;
    }
    final source = file;
    try {
      final lines = await source.readAsLines();
      if (lines.isEmpty) {
        return null;
      }
      var total = 0;
      var pageSize = 0;
      var updatedAt = 0;
      var firstLine = 0;
      final header = jsonDecode(lines.first);
      if (header is Map && header.containsKey('_seg')) {
        firstLine = 1;
        total = _int(header['_total']);
        pageSize = _int(header['_pageSize']);
        updatedAt = _int(header['_updatedAt']);
      }
      final byId = <int, FkListEntry>{};
      for (var i = firstLine; i < lines.length; i++) {
        final line = lines[i];
        if (line.isEmpty) {
          continue;
        }
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) {
          final entry = FkListEntry.fromJson(decoded);
          if (entry.id != 0) {
            byId[entry.id] = entry;
          }
        }
      }
      if (byId.isEmpty) {
        return null;
      }
      final entries = byId.values.toList()
        ..sort(compareFkListEntries);
      final payload = FkDiskPayload(
        entries: entries,
        total: total,
        pageSize: pageSize,
        updatedAt: updatedAt,
      );
      // First access to a legacy payload imports it into SQLite.
      FkListDao.instance.write(
        identity,
        entries,
        total: total,
        pageSize: pageSize,
        updatedAt: updatedAt,
        nextServerPage: 0,
        complete: false,
      );
      return payload;
    } catch (e, stack) {
      debugPrient(
        'FkListDisk read failed for ${identity.key} (${source.path}): $e\n$stack',
      );
      return null;
    }
  }

  /// Upserts the whole membership payload for [identity].
  ///
  /// The cache is solidified user data, so nothing is truncated and rows are
  /// never deleted. Returns false when the write failed, so the caller can
  /// retry instead of dropping rows it just fetched.
  Future<bool> write(
    FkListIdentity identity,
    List<FkListEntry> entries, {
    required int total,
    required int pageSize,
    required int nextServerPage,
    required bool complete,
    required int updatedAt,
  }) async {
    await ensureReady();
    try {
      return FkListDao.instance.write(
        identity,
        entries,
        total: total,
        pageSize: pageSize,
        nextServerPage: nextServerPage,
        complete: complete,
        updatedAt: updatedAt,
      );
    } catch (e, stack) {
      debugPrient(
        'FkListDisk write failed for ${identity.key}: $e',
      );
      FkCacheAlerts.instance.report(
        '缓存写入失败：列表数据',
        path: FkListDao.instance.toString(),
        error: '$e',
        location: 'lib/fk_ext/list_cache/fk_list_disk.dart:FkListDisk.write',
        stack: stack.toString(),
      );
      return false;
    }
  }

  /// Size of the cached payload, 0 when absent.
  Future<int> fileSize(FkListIdentity identity) async {
    await ensureReady();
    final size = FkListDao.instance.fileSize(identity);
    if (size > 0) {
      return size;
    }
    for (final file in [
      _fileFor(identity),
      _legacyListsFileFor(identity),
      _legacyFileFor(identity),
    ]) {
      if (file == null) {
        continue;
      }
      try {
        if (await file.exists()) {
          return await file.length();
        }
      } catch (e) {
        debugPrient('FkListDisk fileSize failed (${file.path}): $e');
      }
    }
    return 0;
  }

  Future<void> delete(FkListIdentity identity) async {
    FkListDao.instance.delete(identity);
    final files = [
      _fileFor(identity),
      _legacyListsFileFor(identity),
      _legacyFileFor(identity),
    ];
    for (final file in files) {
      if (file == null) {
        continue;
      }
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (e, stack) {
        debugPrient(
          'FkListDisk delete failed for ${identity.key} (${file.path}): $e\n$stack',
        );
      }
    }
  }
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
