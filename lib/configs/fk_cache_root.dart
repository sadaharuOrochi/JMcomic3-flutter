import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

const _cacheRootKey = 'fkCacheRoot';

const _androidDefaultRoot = '/storage/emulated/0/Android/data/act.fk.jmc/-';
const _windowsDefaultRoot = 'd:/script/data/JMC';

String _cacheRoot = '';

/// Explicit cache root chosen in Settings. Empty means the platform default
/// (`/storage/emulated/0/Android/data/act.fk.jmc/-` on Android,
/// `d:/script/data/JMC` on Windows).
String currentFkCacheRoot() => _cacheRoot;

/// Root actually used when no custom path is configured.
String defaultFkCacheRoot() {
  if (Platform.isAndroid) {
    return _androidDefaultRoot;
  }
  if (Platform.isWindows) {
    return _windowsDefaultRoot;
  }
  return '';
}

/// Custom root or the platform default, suitable for probes and pickers.
String effectiveFkCacheRoot() {
  final custom = _cacheRoot.trim();
  return custom.isNotEmpty ? custom : defaultFkCacheRoot();
}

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
