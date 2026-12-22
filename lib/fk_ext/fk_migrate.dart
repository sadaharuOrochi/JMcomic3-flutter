import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

import 'package:jmcomic3/configs/fk_cache_root.dart';

/// One-time move from old cache layouts into the unified `/JMC` tree.
///
/// * Android used `/JMC/<package>/` for list/page JSON and meta files.
/// * Images used `/JMC/tmp/{c,p,u}` or `/JMC/images/{list,detail,...}`.
/// * Data payloads used `/JMC/<package>/data` or `/JMC/data/*.json`.
///
/// Caches are solidified user data, so this moves instead of deleting.
Future<void> migrateLegacyCacheLayout() async {
  try {
    final result = await resolveFkCacheRoot();
    if (!result.writable || result.root.isEmpty) {
      debugPrient(
        'cache layout migration skipped (${result.location}): ${result.error}',
      );
      return;
    }
    final root = result.root;
    await _migrateMeta(root);
    await _migrateApi(root);
    await _migrateLists(root);
    await _migrateImages(root);
    await _migrateOldDownloadRoot(root);
    await _migrateHomeFallbackRoot(root);
  } catch (e, stack) {
    debugPrient('cache layout migration failed: $e\n$stack');
  }
}

Future<void> _migrateMeta(String root) async {
  const names = ['favorites', 'my_tags', 'search_history'];
  for (final dir in [root, '$root/com.fk.jmcomic3']) {
    for (final name in names) {
      await _moveFile('$dir/$name.json', '$root/$name.bin');
    }
  }
}

Future<void> _migrateApi(String root) async {
  final apiLegacy = Directory('$root/api_legacy');
  try {
    await apiLegacy.create(recursive: true);
  } catch (_) {}
  final oldPackageData = Directory('$root/com.fk.jmcomic3/data');
  if (await oldPackageData.exists()) {
    try {
      await for (final entity in oldPackageData.list(followLinks: false)) {
        if (entity is File) {
          await _moveFile(
            entity.path,
            '${apiLegacy.path}/${_baseName(entity.path)}',
          );
        }
      }
    } catch (_) {}
  }
  // The previous build used /JMC/data for API payloads, which is now the image
  // directory. Move only the flat JSON files out; subdirectories stay.
  final oldData = Directory('$root/data');
  if (await oldData.exists()) {
    try {
      await for (final entity in oldData.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.json')) {
          await _moveFile(
            entity.path,
            '${apiLegacy.path}/${_baseName(entity.path)}',
          );
        }
      }
    } catch (_) {}
  }
}

Future<void> _migrateLists(String root) async {
  final lists = Directory('$root/lists');
  try {
    await lists.create(recursive: true);
  } catch (_) {}
  for (final dir in [root, '$root/com.fk.jmcomic3', '$root/lists']) {
    final source = Directory(dir);
    if (!await source.exists()) {
      continue;
    }
    try {
      await for (final entity in source.list(followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.jsonl')) {
          continue;
        }
        final name = _baseName(entity.path).replaceAll('.jsonl', '.bin');
        await _moveFile(entity.path, '${lists.path}/$name');
      }
    } catch (_) {}
  }
}

Future<void> _migrateImages(String root) async {
  final data = Directory('$root/data');
  try {
    await data.create(recursive: true);
  } catch (_) {}
  const mapping = {
    'c': 'list',
    'p': 'detail',
    'u': 'avatar',
    'misc': 'other',
    'list': 'list',
    'detail': 'detail',
    'avatar': 'avatar',
    'other': 'other',
  };
  for (final base in ['$root/tmp', '$root/images']) {
    final old = Directory(base);
    if (!await old.exists()) {
      continue;
    }
    for (final entry in mapping.entries) {
      final source = Directory('${old.path}/${entry.key}');
      if (!await source.exists()) {
        continue;
      }
      final target = Directory('${data.path}/${entry.value}');
      if (await target.exists()) {
        continue;
      }
      try {
        await source.rename(target.path);
      } catch (_) {}
    }
    for (final name in ['fkImageCacheIndex.json', 'fkImageCacheIndex.bin']) {
      await _moveFile('${old.path}/$name', '${data.path}/fkImageCacheIndex.bin');
    }
  }
}

Future<void> _migrateOldDownloadRoot(String root) async {
  // Older builds used the download directory as the cache root. After the two
  // settings were separated, recover the user-owned metadata and list files
  // from that old location.
  String? oldRoot;
  try {
    final raw = (await methods.getDownloadAndExportTo()).trim();
    if (raw.isNotEmpty) {
      oldRoot = raw.replaceAll(RegExp(r'[\\/]+$'), '');
    }
  } catch (_) {}
  if (oldRoot == null || oldRoot == root) {
    return;
  }
  for (final name in const [
    'favorites',
    'my_tags',
    'search_history',
    'view_log',
    'downloads',
    'download_order',
  ]) {
    for (final ext in const ['bin', 'json']) {
      await _moveFile('$oldRoot/$name.$ext', '$root/$name.$ext');
    }
  }
  final oldLists = Directory('$oldRoot/lists');
  if (await oldLists.exists()) {
    final targetLists = Directory('$root/lists');
    try {
      await targetLists.create(recursive: true);
    } catch (_) {}
    try {
      await for (final entity in oldLists.list(followLinks: false)) {
        if (entity is File) {
          await _moveFile(
            entity.path,
            '${targetLists.path}/${_baseName(entity.path)}',
          );
        }
      }
    } catch (_) {}
  }
}

Future<void> _migrateHomeFallbackRoot(String root) async {
  String? homeRoot;
  try {
    final home = await methods.getHomeDir();
    homeRoot = '${home.replaceAll(RegExp(r'[\\/]+$'), '')}/JMC';
  } catch (_) {}
  if (homeRoot == null || homeRoot == root) {
    return;
  }
  for (final name in const [
    'favorites',
    'my_tags',
    'search_history',
    'view_log',
    'downloads',
    'download_order',
  ]) {
    for (final ext in const ['bin', 'json']) {
      await _moveFile('$homeRoot/$name.$ext', '$root/$name.$ext');
    }
  }
  final oldLists = Directory('$homeRoot/lists');
  if (await oldLists.exists()) {
    final targetLists = Directory('$root/lists');
    try {
      await targetLists.create(recursive: true);
    } catch (_) {}
    try {
      await for (final entity in oldLists.list(followLinks: false)) {
        if (entity is File) {
          await _moveFile(
            entity.path,
            '${targetLists.path}/${_baseName(entity.path)}',
          );
        }
      }
    } catch (_) {}
  }
}

Future<void> _moveFile(String from, String to) async {
  try {
    final source = File(from);
    if (!await source.exists()) {
      return;
    }
    final target = File(to);
    if (await target.exists()) {
      return;
    }
    await target.parent.create(recursive: true);
    await source.rename(target.path);
  } catch (e) {
    debugPrient('cache migrate file failed: $e');
  }
}

String _baseName(String path) {
  final index = path.lastIndexOf(RegExp(r'[\\/]'));
  return index < 0 ? path : path.substring(index + 1);
}
