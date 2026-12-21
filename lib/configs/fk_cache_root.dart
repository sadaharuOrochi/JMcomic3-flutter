import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

const _cacheRootKey = 'fkCacheRoot';

/// Fallback used only when the native `androidAppCacheRoot` lookup fails.
///
/// The real default is `/storage/emulated/<user>/Android/data/act.fk.jmc`,
/// resolved at runtime from `getExternalFilesDir(null)`. That location is the
/// app's own package directory and needs no storage permission on any Android
/// version, so it must never be hard-coded as the primary value.
const _androidDefaultRootFallback =
    '/storage/emulated/0/Android/data/act.fk.jmc';
const _windowsDefaultRoot = 'd:/script/data/JMC';

String _cacheRoot = '';
String _androidDefaultRoot = '';
String _startupError = '';
bool _startupErrorPending = false;

String _normalize(String path) =>
    path.trim().replaceAll(RegExp(r'[\\/]+$'), '');

/// Explicit cache root chosen in Settings. Empty means the platform default.
String currentFkCacheRoot() => _cacheRoot;

/// Resolves the Android package directory once
/// (`/storage/emulated/<user>/Android/data/act.fk.jmc`).
Future<String> resolveAndroidDefaultCacheRoot() async {
  if (_androidDefaultRoot.isNotEmpty) {
    return _androidDefaultRoot;
  }
  try {
    final raw = _normalize(await methods.androidAppCacheRoot());
    if (raw.isNotEmpty) {
      _androidDefaultRoot = raw;
      debugPrient('android default cache root: $_androidDefaultRoot');
      return _androidDefaultRoot;
    }
  } catch (e) {
    debugPrient('resolve android default cache root failed: $e');
  }
  _androidDefaultRoot = _androidDefaultRootFallback;
  debugPrient('android default cache root fallback: $_androidDefaultRoot');
  return _androidDefaultRoot;
}

/// Root actually used when no custom path is configured.
String defaultFkCacheRoot() {
  if (Platform.isAndroid) {
    return _androidDefaultRoot.isNotEmpty
        ? _androidDefaultRoot
        : _androidDefaultRootFallback;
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
    if (Platform.isAndroid) {
      await resolveAndroidDefaultCacheRoot();
    }
    final raw = (await methods.loadProperty(_cacheRootKey)).trim();
    _cacheRoot = _normalize(raw);
  } catch (e) {
    debugPrient('initFkCacheRoot failed: $e');
  }
}

Future<void> setFkCacheRoot(String path) async {
  final normalized = _normalize(path);
  _cacheRoot = normalized;
  await methods.saveProperty(_cacheRootKey, normalized);
}

/// Creates the effective cache root at startup and verifies it is writable.
///
/// A failure is never silent: the full exception (including the errno Android
/// reports) is logged here and kept so the UI can surface it once the toast
/// listener is attached.
Future<void> ensureFkCacheRootDirectory() async {
  final root = effectiveFkCacheRoot();
  if (root.trim().isEmpty) {
    return;
  }
  try {
    final directory = Directory(root);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final probe = File('${directory.path}/.fk_write_probe');
    await probe.writeAsString('ok', flush: true);
    await probe.delete();
    _startupError = '';
    _startupErrorPending = false;
  } catch (error) {
    final detail = '$root: $error';
    _startupError = detail;
    _startupErrorPending = true;
    debugPrient('FkCacheRoot startup create failed: $detail');
  }
}

String get fkCacheRootStartupError => _startupError;

/// Returns the startup failure once, so the UI can report it a single time.
String takeFkCacheRootStartupError() {
  if (!_startupErrorPending) {
    return '';
  }
  _startupErrorPending = false;
  return _startupError;
}
