import 'dart:convert';
import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';

import 'fk_list_entry.dart';
import 'fk_list_identity.dart';
import 'fk_list_policy.dart';

/// Location of the extracted payload for one list.
class FkDiskPayload {
  const FkDiskPayload({
    required this.entries,
    required this.segmentRanges,
    required this.total,
    required this.pageSize,
    required this.updatedAt,
  });

  final List<FkListEntry> entries;
  final List<List<int>> segmentRanges;
  final int total;
  final int pageSize;
  final int updatedAt;

  bool get isEmpty => entries.isEmpty;
}

/// JSONL payload store: a header line with segment ranges, then one
/// `{"r":rank,"c":{...}}` object per comic.
///
/// There is no generic read/write method on the backend bridge, so this class
/// talks to `dart:io` directly. Every failure is swallowed: a cache that cannot
/// write simply behaves like an empty cache, it never blocks the list.
class FkListDisk {
  FkListDisk({String? rootOverride}) : _rootOverride = rootOverride {
    _instances.add(this);
  }

  /// All live resolvers, so a Settings change can make them re-resolve.
  static final List<FkListDisk> _instances = [];

  static void resetAll() {
    for (final disk in _instances) {
      disk.resetResolution();
    }
  }

  /// Forces this resolver to resolve the configured root again.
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

  /// True when the primary location was rejected and a fallback was used.
  bool get degraded => _degraded;

  /// Reason the primary location failed, shown in the debug dialog.
  String get resolveError => _resolveError ?? '';

  static const _windowsPrimary = 'd:/script/data/JMC';

  Future<void> ensureReady() {
    if (_resolved && _root != null) {
      return Future<void>.value();
    }
    final pending = _resolving;
    if (pending != null) {
      return pending;
    }
    // A failed resolve must not be cached forever: the user may grant access
    // later. Retry on the next operation, throttled to avoid disk churn.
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
      if (_rootOverride != null) {
        _root = await _ensureWritable(_rootOverride);
      } else {
        // The configured download directory is the cache root too. An empty
        // setting keeps the original platform default.
        final configured = await _configuredRoot();
        if (configured != null) {
          _root = await _ensureWritable(configured);
        }
        if (_root == null && configured == null) {
          // The Android primary is the app's own package directory, resolved
          // at runtime so 双开/多用户 设备上的 user id 不会被写死。
          final primary = Platform.isWindows
              ? _windowsPrimary
              : Platform.isAndroid
              ? defaultFkCacheRoot()
              : null;
          if (primary != null) {
            _root = await _ensureWritable(primary);
          }
        }
      }
      if (_root == null) {
        // No fallback: cache data must stay in the configured root. Report the
        // failure so the UI can toast instead of silently degrading.
        FkCacheAlerts.instance.report('缓存目录不可写，无法保存数据');
      }
    } catch (e) {
      debugPrient('FkListDisk resolve failed: $e');
      _resolveError = '$e';
      _root = null;
      FkCacheAlerts.instance.report('缓存目录不可写，无法保存数据');
    }
    _resolved = true;
    _resolving = null;
    debugPrient('FkListDisk root=$rootLabel degraded=$_degraded');
  }

  Future<String?> _configuredRoot() async {
    try {
      final raw = currentFkCacheRoot().trim();
      if (raw.isEmpty) {
        return null;
      }
      return raw.replaceAll(RegExp(r'[\\/]+$'), '');
    } catch (_) {
      return null;
    }
  }

  Future<String?> _ensureWritable(String? path) async {
    if (path == null || path.trim().isEmpty) {
      return null;
    }
    try {
      final dir = Directory(path);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final probe = File('${dir.path}/.fk_write_probe');
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
      return dir.path;
    } catch (e) {
      debugPrient('FkListDisk not writable: $path ($e)');
      _resolveError = '$path: $e';
      return null;
    }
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
      var segments = const <List<int>>[];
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
        final rawRanges = header['_seg'];
        if (rawRanges is List) {
          segments = [
            for (final range in rawRanges)
              if (range is List && range.length == 2)
                [_int(range[0]), _int(range[1])],
          ];
        }
      }
      final entries = <FkListEntry>[];
      for (var i = firstLine; i < lines.length; i++) {
        final line = lines[i];
        if (line.isEmpty) {
          continue;
        }
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) {
          final entry = FkListEntry.fromJson(decoded);
          if (entry.id != 0) {
            entries.add(entry);
          }
        }
      }
      if (entries.isEmpty) {
        return null;
      }
      return FkDiskPayload(
        entries: entries,
        segmentRanges: segments,
        total: total,
        pageSize: pageSize,
        updatedAt: updatedAt,
      );
    } catch (e) {
      debugPrient('FkListDisk read failed for ${identity.key}: $e');
      return null;
    }
  }

  /// Rewrites the whole payload for [identity]; bounded by [fkDiskEntryLimit].
  Future<void> write(
    FkListIdentity identity,
    List<FkListEntry> entries, {
    required List<List<int>> segmentRanges,
    required int total,
    required int pageSize,
    required int updatedAt,
  }) async {
    await ensureReady();
    final file = _fileFor(identity);
    if (file == null) {
      return;
    }
    try {
      final buffer = StringBuffer();
      buffer.writeln(
        jsonEncode({
          '_seg': segmentRanges,
          '_total': total,
          '_pageSize': pageSize,
          '_updatedAt': updatedAt,
        }),
      );
      final limit = entries.length > fkDiskEntryLimit
          ? fkDiskEntryLimit
          : entries.length;
      for (var i = 0; i < limit; i++) {
        buffer.writeln(jsonEncode(entries[i].toJson()));
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(buffer.toString(), flush: true);
    } catch (e) {
      debugPrient('FkListDisk write failed for ${identity.key}: $e');
      FkCacheAlerts.instance.report('缓存写入失败：列表数据');
    }
  }

  /// Size of the cached payload file, 0 when absent.
  Future<int> fileSize(FkListIdentity identity) async {
    await ensureReady();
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
      } catch (_) {}
    }
    return 0;
  }

  Future<void> delete(FkListIdentity identity) async {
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
      } catch (e) {
        debugPrient('FkListDisk delete failed for ${identity.key}: $e');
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
