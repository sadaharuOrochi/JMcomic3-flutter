import 'dart:convert';
import 'dart:io';

import 'package:jmcomic3/basic/entities.dart';
import 'package:jmcomic3/basic/log.dart';

import '../fk_cache_alerts.dart';
import '../list_cache/fk_list_disk.dart';

/// Local snapshot of the download list so opening Downloads renders instantly
/// and stays usable when the backend is slow or offline.
class FkDownloadCache {
  FkDownloadCache({FkListDisk? disk}) : _disk = disk ?? FkListDisk();

  static final FkDownloadCache instance = FkDownloadCache();

  static const _fileName = 'downloads.bin';

  final FkListDisk _disk;

  Future<List<DownloadAlbum>> read() async {
    try {
      final root = await _root();
      if (root == null) {
        return const [];
      }
      var file = File('$root/$_fileName');
      if (!await file.exists()) {
        final legacy = File('$root/downloads.json');
        if (await legacy.exists()) {
          file = legacy;
        }
      }
      if (!await file.exists()) {
        return const [];
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) {
        return const [];
      }
      final result = <DownloadAlbum>[];
      for (final item in decoded) {
        if (item is! Map) {
          continue;
        }
        try {
          result.add(
            DownloadAlbum.fromJson(
              item.map((key, value) => MapEntry('$key', value)),
            ),
          );
        } catch (e) {
          debugPrient('download cache entry decode failed: $e');
        }
      }
      return result;
    } catch (e) {
      debugPrient('FkDownloadCache read failed: $e');
      return const [];
    }
  }

  Future<void> write(List<DownloadAlbum> downloads) async {
    try {
      final root = await _root();
      if (root == null) {
        reportFkCacheStoreFailure(
          '下载列表保存失败：缓存目录不可写',
          location: 'lib/fk_ext/local/fk_download_cache.dart:FkDownloadCache.write',
        );
        return;
      }
      final data = [for (final entry in downloads) entry.toJson()];
      await File('$root/$_fileName')
          .writeAsString(jsonEncode(data), flush: true);
    } catch (e, stack) {
      debugPrient('FkDownloadCache write failed: $e\n$stack');
      reportFkCacheStoreFailure(
        '下载列表保存失败：缓存目录不可写',
        location: 'lib/fk_ext/local/fk_download_cache.dart:FkDownloadCache.write',
        error: e,
        stack: stack,
      );
    }
  }

  Future<String?> _root() async {
    await _disk.ensureReady();
    return _disk.rootPath;
  }
}
