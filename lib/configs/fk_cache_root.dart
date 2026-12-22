import 'dart:async';
import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';

import 'string_property.dart';

const _windowsDefaultRoot = 'd:/script/data/JMC';
const _customRootProperty = 'fkCacheRoot';
const _probeFileName = '.fk_write_probe';

String _androidDefaultRoot = '';
String _customRoot = '';
String _startupError = '';
bool _startupErrorPending = false;

String _normalize(String path) =>
    path.trim().replaceAll(RegExp(r'[\\/]+$'), '');

/// Normalizes a user supplied cache root path the same way the resolver does.
String normalizeFkCacheRootPath(String path) => _normalize(path);

/// Single, process-wide result of resolving and probing the cache root.
///
/// Every store, image/data subdirectory and diagnostics entry reads this one
/// result instead of running its own write probe.
class FkCacheRootResult {
  const FkCacheRootResult({
    required this.path,
    required this.root,
    required this.writable,
    required this.error,
    required this.location,
    required this.stack,
    required this.fromCustom,
    required this.checkedAt,
    required this.scope,
  });

  /// Directory that was probed (normalized, may be empty when unresolved).
  final String path;

  /// Usable directory, or empty when the probe failed.
  final String root;

  final bool writable;

  /// Real failure detail; empty when [writable].
  final String error;

  /// Code location that produced the failure, for debugging.
  final String location;

  /// Captured stack trace string for the failure.
  final String stack;

  final bool fromCustom;
  final DateTime checkedAt;

  /// Empty string for the main root, otherwise the relative subdirectory.
  final String scope;
}

int _epoch = 0;
Future<FkCacheRootResult>? _resolveFuture;
int _resolveFutureEpoch = -1;
FkCacheRootResult? _lastResult;
FkCacheRootResult? _lastFailure;
final Map<String, FkCacheRootResult> _subResults = {};
final Map<String, Future<FkCacheRootResult>> _subFutures = {};

/// Serializes every directory probe so two probes never race on one marker.
Future<void> _probeGate = Future<void>.value();

/// Last known result of the global cache root resolution.
FkCacheRootResult? get lastFkCacheRootResult => _lastResult;

/// Most recent failed result (main root or a probed subdirectory).
FkCacheRootResult? get lastFkCacheFailure => _lastFailure;

/// Last failure detail for legacy callers that only need the text.
String fkCacheRootFailureError() => _lastFailure?.error ?? '';

/// The cache root configured by the user, or empty when using the default.
String currentFkCacheRoot() => _customRoot;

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
    debugPrient('android default cache root is empty');
  } catch (e, stack) {
    debugPrient(
      'resolve android default cache root failed: $e\n${stack.toString()}',
    );
  }
  _androidDefaultRoot = '';
  return _androidDefaultRoot;
}

/// Platform default cache root: app-private data directory on Android,
/// `d:/script/data/JMC` on Windows, unset elsewhere.
String defaultFkCacheRoot() {
  if (Platform.isAndroid) {
    return _androidDefaultRoot;
  }
  if (Platform.isWindows) {
    return _windowsDefaultRoot;
  }
  return '';
}

/// Root actually used: the configured custom root, otherwise the default.
/// Never silently falls back to a different directory.
String effectiveFkCacheRoot() =>
    _customRoot.isNotEmpty ? _customRoot : defaultFkCacheRoot();

bool hasCustomFkCacheRoot() => _customRoot.isNotEmpty;

/// Loads the persisted custom cache root (called once at startup).
Future<void> initFkCacheRoot() async {
  if (Platform.isAndroid) {
    await resolveAndroidDefaultCacheRoot();
  }
  try {
    final raw = await methods.loadProperty(_customRootProperty);
    _customRoot = _normalize(parseStringPropertyValue(raw, trim: true));
    debugPrient('custom cache root: "$_customRoot"');
  } catch (e, stack) {
    debugPrient('load custom cache root failed: $e\n${stack.toString()}');
  }
  invalidateFkCacheRoot();
}

/// Persists [path] as the cache root and drops cached resolution results.
/// An empty path restores the platform default.
Future<void> setFkCacheRoot(String path) async {
  final normalized = _normalize(path);
  if (normalized.isEmpty) {
    await clearFkCacheRoot();
    return;
  }
  final previous = _customRoot;
  _customRoot = normalized;
  try {
    await methods.saveProperty(_customRootProperty, normalized);
  } catch (e) {
    _customRoot = previous;
    rethrow;
  }
  invalidateFkCacheRoot();
}

/// Clears the custom root so the platform default is used again.
Future<void> clearFkCacheRoot() async {
  final previous = _customRoot;
  _customRoot = '';
  try {
    await methods.saveProperty(_customRootProperty, '');
  } catch (e) {
    _customRoot = previous;
    rethrow;
  }
  invalidateFkCacheRoot();
}

/// Drops every cached resolution/probe result so the next caller re-resolves.
void invalidateFkCacheRoot() {
  _epoch += 1;
  _lastResult = null;
  _lastFailure = null;
  _subResults.clear();
  _subFutures.clear();
  _resolveFuture = null;
  _resolveFutureEpoch = -1;
}

/// Resolves the cache root and probes it once for all stores.
///
/// A successful result is cached until [invalidateFkCacheRoot] or [force].
/// A failed result is cached briefly (1s) so the UI/store retries stay cheap.
Future<FkCacheRootResult> resolveFkCacheRoot({bool force = false}) {
  final existing = _lastResult;
  if (!force && existing != null) {
    if (existing.writable) {
      return Future<FkCacheRootResult>.value(existing);
    }
    if (DateTime.now().difference(existing.checkedAt) <
        const Duration(seconds: 1)) {
      return Future<FkCacheRootResult>.value(existing);
    }
  }
  if (!force) {
    final pending = _resolveFuture;
    if (pending != null && _resolveFutureEpoch == _epoch) {
      return pending;
    }
  }
  final epoch = _epoch;
  final future = _resolveRoot(epoch);
  _resolveFuture = future;
  _resolveFutureEpoch = epoch;
  future.whenComplete(() {
    if (identical(_resolveFuture, future) && _resolveFutureEpoch == _epoch) {
      _resolveFuture = null;
      _resolveFutureEpoch = -1;
    }
  });
  return future;
}

Future<FkCacheRootResult> _resolveRoot(int epoch) async {
  final custom = _customRoot;
  final fromCustom = custom.isNotEmpty;
  var target = fromCustom ? custom : defaultFkCacheRoot();
  if (!fromCustom && target.isEmpty && Platform.isAndroid) {
    await resolveAndroidDefaultCacheRoot();
    target = defaultFkCacheRoot();
  }
  final result = await _probeTarget(
    target,
    fromCustom: fromCustom,
    location: 'lib/configs/fk_cache_root.dart:FkCacheRoot.resolve',
  );
  if (_epoch == epoch) {
    _lastResult = result;
    if (result.writable) {
      if (_lastFailure?.scope.isEmpty ?? false) {
        _lastFailure = null;
      }
    } else {
      _lastFailure = result;
    }
  }
  return result;
}

/// Resolves and probes a subdirectory (e.g. `data`) of the cache root.
///
/// The result shares the global epoch and is invalidated together with the
/// main root, so stores never probe the same directory themselves.
Future<FkCacheRootResult> resolveFkCacheSubdirectory(String relative) async {
  final clean = relative.trim().replaceAll(RegExp(r'^[\\/]+|[\\/]+$'), '');
  if (clean.isEmpty) {
    return resolveFkCacheRoot();
  }
  final rootResult = await resolveFkCacheRoot();
  if (!rootResult.writable || rootResult.root.isEmpty) {
    return rootResult;
  }
  final epoch = _epoch;
  final cached = _subResults[clean];
  if (cached != null) {
    if (cached.writable ||
        DateTime.now().difference(cached.checkedAt) <
            const Duration(seconds: 1)) {
      return cached;
    }
  }
  final pending = _subFutures[clean];
  if (pending != null) {
    return pending;
  }
  final target = _joinPath(rootResult.root, clean);
  final future = () async {
    final result = await _probeTarget(
      target,
      fromCustom: rootResult.fromCustom,
      location: 'lib/configs/fk_cache_root.dart:FkCacheRoot.subdirectory($clean)',
      scope: clean,
    );
    if (_epoch == epoch) {
      _subResults[clean] = result;
      if (result.writable) {
        if (_lastFailure?.scope == clean) {
          _lastFailure = null;
        }
      } else {
        _lastFailure = result;
      }
    }
    return result;
  }();
  _subFutures[clean] = future;
  try {
    return await future;
  } finally {
    if (identical(_subFutures[clean], future)) {
      _subFutures.remove(clean);
    }
  }
}

/// Probes a candidate directory chosen by the user. Not cached globally:
/// the caller applies it with [setFkCacheRoot] and then re-resolves.
Future<FkCacheRootResult> probeFkCacheRootCandidate(
  String path, {
  String location = 'lib/configs/fk_cache_root.dart:FkCacheRoot.probeCandidate',
}) {
  return _probeTarget(
    path,
    fromCustom: false,
    location: location,
  );
}

String _joinPath(String base, String relative) {
  final normalizedBase = _normalize(base);
  if (relative.isEmpty) {
    return normalizedBase;
  }
  if (normalizedBase.endsWith('/') || normalizedBase.endsWith('\\')) {
    return '$normalizedBase$relative';
  }
  return '$normalizedBase/$relative';
}

Future<FkCacheRootResult> _probeTarget(
  String rawPath, {
  required bool fromCustom,
  required String location,
  String scope = '',
}) async {
  final target = _normalize(rawPath);
  if (target.isEmpty) {
    return FkCacheRootResult(
      path: '',
      root: '',
      writable: false,
      error: '缓存主目录未配置或无法获取（目录路径为空）',
      location: location,
      stack: StackTrace.current.toString(),
      fromCustom: fromCustom,
      checkedAt: DateTime.now(),
      scope: scope,
    );
  }
  final previous = _probeGate;
  final gate = Completer<void>();
  _probeGate = gate.future;
  await previous;
  try {
    final directory = Directory(target);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final marker = File('${directory.path}/$_probeFileName');
    final token = 'ok $pid ${DateTime.now().microsecondsSinceEpoch}';
    await marker.writeAsString(token, flush: true);
    try {
      await marker.delete();
    } catch (error) {
      // The directory is writable even if the marker cannot be removed now.
      debugPrient('FkCacheRoot probe marker delete failed: $target ($error)');
    }
    return FkCacheRootResult(
      path: target,
      root: directory.path,
      writable: true,
      error: '',
      location: location,
      stack: '',
      fromCustom: fromCustom,
      checkedAt: DateTime.now(),
      scope: scope,
    );
  } catch (error, stack) {
    final detail = '$target: $error';
    debugPrient('FkCacheRoot probe failed ($location): $detail');
    return FkCacheRootResult(
      path: target,
      root: '',
      writable: false,
      error: detail,
      location: location,
      stack: stack.toString(),
      fromCustom: fromCustom,
      checkedAt: DateTime.now(),
      scope: scope,
    );
  } finally {
    gate.complete();
  }
}

/// Creates the cache root at startup and verifies it is writable.
///
/// A failure is never silent: the full exception (including the errno Android
/// reports) is logged here and kept so the UI can surface it once the toast
/// listener is attached.
Future<void> ensureFkCacheRootDirectory() async {
  final result = await resolveFkCacheRoot(force: true);
  if (result.writable) {
    _startupError = '';
    _startupErrorPending = false;
    return;
  }
  _startupError = result.error;
  _startupErrorPending = true;
  debugPrient('FkCacheRoot startup create failed: ${result.error}');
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