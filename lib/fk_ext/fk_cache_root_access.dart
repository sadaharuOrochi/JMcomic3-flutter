import 'package:jmcomic3/configs/fk_cache_root.dart';

/// Result of a real write probe against a cache directory.
class FkCacheRootProbe {
  const FkCacheRootProbe({
    required this.path,
    required this.writable,
    required this.error,
    this.location = '',
    this.stack = '',
  });

  final String path;
  final bool writable;
  final String error;
  final String location;
  final String stack;
}

FkCacheRootProbe _fromResult(FkCacheRootResult result) => FkCacheRootProbe(
  path: result.path,
  writable: result.writable,
  error: result.error,
  location: result.location,
  stack: result.stack,
);

/// Probes [path] (or the active cache root when [path] is empty) through the
/// single global probe, so no store runs its own marker write/delete.
Future<FkCacheRootProbe> probeFkCacheRoot(String path) async {
  final target = normalizeFkCacheRootPath(path);
  if (target.isEmpty) {
    return _fromResult(await resolveFkCacheRoot());
  }
  return _fromResult(
    await probeFkCacheRootCandidate(
      target,
      location: 'lib/fk_ext/fk_cache_root_access.dart:probeFkCacheRoot',
    ),
  );
}

/// Returns true when the currently configured cache root is writable.
Future<bool> currentFkCacheRootWritable() async {
  final result = await resolveFkCacheRoot();
  return result.writable;
}