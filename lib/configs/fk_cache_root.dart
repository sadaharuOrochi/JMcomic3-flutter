import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

const _cacheRootKey = 'fkCacheRoot';

String _cacheRoot = '';

/// Explicit cache root chosen in Settings. Empty means the platform default
/// (`/storage/emulated/0/-/JMC` on Android, `d:/script/data/JMC` on Windows).
String currentFkCacheRoot() => _cacheRoot;

bool hasCustomFkCacheRoot() => _cacheRoot.isNotEmpty;

Future<void> initFkCacheRoot() async {
  try {
    final raw = (await methods.loadProperty(_cacheRootKey)).trim();
    _cacheRoot = raw.replaceAll(RegExp(r'[\\/]+$'), '');
  } catch (e) {
    debugPrient('initFkCacheRoot failed: $e');
  }
}

Future<void> setFkCacheRoot(String path) async {
  final normalized = path.trim().replaceAll(RegExp(r'[\\/]+$'), '');
  _cacheRoot = normalized;
  await methods.saveProperty(_cacheRootKey, normalized);
}
