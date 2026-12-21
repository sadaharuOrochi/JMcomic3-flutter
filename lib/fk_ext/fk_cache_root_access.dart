import 'dart:io';

import 'package:jmcomic3/configs/fk_cache_root.dart';

/// Result of a real write probe against a cache directory.
class FkCacheRootProbe {
  const FkCacheRootProbe({
    required this.path,
    required this.writable,
    required this.error,
  });

  final String path;
  final bool writable;
  final String error;
}

/// Verifies that [path] can actually be used by `dart:io`, not only that the
/// system returned a directory URI.
///
/// On Android 11+ a SAF tree grant is not enough for the app's file-path based
/// cache: the directory must also be writable via normal file APIs. This probe
/// creates the directory when needed and writes/deletes a tiny marker file.
Future<FkCacheRootProbe> probeFkCacheRoot(String path) async {
  final normalized = path.trim().replaceAll(RegExp(r'[\\/]+$'), '');
  final target = normalized.isEmpty ? effectiveFkCacheRoot() : normalized;
  if (target.isEmpty) {
    return FkCacheRootProbe(path: target, writable: false, error: 'empty path');
  }
  try {
    final directory = Directory(target);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final marker = File('${directory.path}/.fk_write_probe');
    await marker.writeAsString('ok', flush: true);
    await marker.delete();
    return FkCacheRootProbe(path: target, writable: true, error: '');
  } catch (error) {
    return FkCacheRootProbe(path: target, writable: false, error: '$error');
  }
}

/// Returns true when the currently configured cache root is writable.
Future<bool> currentFkCacheRootWritable() async {
  final probe = await probeFkCacheRoot(effectiveFkCacheRoot());
  return probe.writable;
}
