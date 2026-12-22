import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

const _windowsDefaultRoot = 'd:/script/data/JMC';

String _androidDefaultRoot = '';
String _startupError = '';
bool _startupErrorPending = false;

String _normalize(String path) =>
    path.trim().replaceAll(RegExp(r'[\\/]+$'), '');

/// The cache root is fixed: on Android it is the app's own private data
/// directory (`getFilesDir()`), which needs no storage permission at all. The
/// folder-choice setting was removed, so this is always empty.
String currentFkCacheRoot() => '';

/// Resolves the Android private data directory once.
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
  _androidDefaultRoot = '';
  return _androidDefaultRoot;
}

/// Root actually used: the app-private data directory on Android.
String defaultFkCacheRoot() {
  if (Platform.isAndroid) {
    return _androidDefaultRoot;
  }
  if (Platform.isWindows) {
    return _windowsDefaultRoot;
  }
  return '';
}

/// Custom root was removed; the effective root is always the default.
String effectiveFkCacheRoot() => defaultFkCacheRoot();

bool hasCustomFkCacheRoot() => false;

Future<void> initFkCacheRoot() async {
  if (Platform.isAndroid) {
    await resolveAndroidDefaultCacheRoot();
  }
}

Future<void> setFkCacheRoot(String path) async {
  // The cache root is no longer configurable.
}

/// Creates the cache root at startup and verifies it is writable.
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
