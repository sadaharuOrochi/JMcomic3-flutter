import 'dart:convert';
import 'dart:io';

import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../fk_cache_alerts.dart';
import '../list_cache/fk_list_disk.dart';

/// Stable download-list ordering by the moment a record was first seen.
///
/// The backend does not expose a creation timestamp and its list order can
/// change between polls. The first time an album appears we remember "now";
/// afterwards it keeps that position (newest first).
class FkDownloadOrder {
  FkDownloadOrder({FkListDisk? disk}) : _disk = disk ?? FkListDisk();

  static final FkDownloadOrder instance = FkDownloadOrder();

  static const _fileName = 'download_order.bin';

  final FkListDisk _disk;
  final Map<int, int> _seenAt = {};
  bool _loaded = false;
  Future<void>? _loading;

  bool get loaded => _loaded;

  Future<void> init() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loading ??= _restore();
  }

  /// Returns [albums] sorted newest-first using the persisted first-seen time.
  Future<List<DownloadAlbum>> sort(List<DownloadAlbum> albums) async {
    await init();
    if (albums.isEmpty) {
      return albums;
    }
    var changed = false;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var index = 0; index < albums.length; index++) {
      final id = albums[index].id;
      if (_seenAt.containsKey(id)) {
        continue;
      }
      // Preserve the first observed backend order instead of randomizing it.
      _seenAt[id] = now - index;
      changed = true;
    }
    if (changed) {
      await _persist();
    }
    final sorted = List<DownloadAlbum>.from(albums);
    sorted.sort((a, b) {
      final left = _seenAt[a.id] ?? 0;
      final right = _seenAt[b.id] ?? 0;
      if (left != right) {
        return right.compareTo(left);
      }
      return b.id.compareTo(a.id);
    });
    return sorted;
  }

  /// Drops the in-memory copy and re-reads from the cache root.
  Future<void> reload() async {
    _seenAt.clear();
    _loaded = false;
    _loading = null;
    await init();
  }

  Future<void> _restore() async {
    try {
      final root = await _root();
      if (root == null) {
        _loading = null;
        return;
      }
      for (final name in ['download_order.bin', 'download_order.json']) {
        final file = File('$root/$name');
        if (!await file.exists()) {
          continue;
        }
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final id = int.tryParse('$key');
            final at = value is int ? value : int.tryParse('$value');
            if (id != null && id > 0 && at != null && at > 0) {
              _seenAt[id] = at;
            }
          });
        }
        break;
      }
    } catch (e) {
      debugPrient('FkDownloadOrder restore failed: $e');
    }
    _loaded = true;
    _loading = null;
  }

  Future<String?> _root() async {
    await _disk.ensureReady();
    return _disk.rootPath;
  }

  Future<void> _persist() async {
    try {
      final root = await _root();
      if (root == null) {
        reportFkCacheStoreFailure(
          '下载顺序保存失败：缓存目录不可写',
          location: 'lib/fk_ext/local/fk_download_order.dart:FkDownloadOrder._persist',
        );
        return;
      }
      final data = <String, int>{
        for (final entry in _seenAt.entries) '${entry.key}': entry.value,
      };
      await File('$root/$_fileName')
          .writeAsString(jsonEncode(data), flush: true);
    } catch (e, stack) {
      debugPrient('FkDownloadOrder save failed: $e\n$stack');
      reportFkCacheStoreFailure(
        '下载顺序保存失败：缓存目录不可写',
        location: 'lib/fk_ext/local/fk_download_order.dart:FkDownloadOrder._persist',
        error: e,
        stack: stack,
      );
    }
  }
}
