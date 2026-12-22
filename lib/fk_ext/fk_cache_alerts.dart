import 'dart:async';

import 'package:jmcomic3/configs/fk_cache_root.dart';

/// One cache-storage alert shown to the user (toast or debug dialog).
class FkCacheAlert {
  FkCacheAlert({
    required this.message,
    this.path = '',
    this.error = '',
    this.location = '',
    this.stack = '',
    this.isError = true,
    DateTime? time,
  }) : time = time ?? DateTime.now();

  final String message;
  final String path;
  final String error;
  final String location;
  final String stack;

  /// False for progress/recovery notices that should never pop a dialog.
  final bool isError;
  final DateTime time;

  String get dedupKey => '$isError|$message|$path|$error';

  /// Plain-text diagnostic block copied to the clipboard.
  String diagnosticText() {
    final buffer = StringBuffer()
      ..writeln('【JMComic 缓存目录异常】')
      ..writeln('问题：$message');
    if (path.isNotEmpty) {
      buffer.writeln('路径：$path');
    }
    if (error.isNotEmpty) {
      buffer.writeln('错误明细：$error');
    }
    if (location.isNotEmpty) {
      buffer.writeln('代码定位：$location');
    }
    buffer.writeln('时间：${_formatTime(time)}');
    if (stack.trim().isNotEmpty) {
      buffer
        ..writeln('堆栈：')
        ..writeln(stack.trimRight());
    }
    return buffer.toString();
  }

  static String _formatTime(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)} '
        '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
  }
}

/// Broadcasts cache-storage failures to the UI.
///
/// Cache data is solidified user data and must live in the configured cache
/// root. When a write fails there is no fallback, so the stores report the
/// structured failure here and the top-level listener shows a toast or, when
/// the debug switch is on, a copyable diagnostic dialog.
class FkCacheAlerts {
  FkCacheAlerts();

  static final FkCacheAlerts instance = FkCacheAlerts();

  final StreamController<FkCacheAlert> _controller =
      StreamController<FkCacheAlert>.broadcast();

  final Map<String, DateTime> _reportedAt = {};

  Stream<FkCacheAlert> get stream => _controller.stream;

  /// Reports [message] with optional diagnostic details.
  ///
  /// Identical alerts (same message/path/error) are de-duplicated within
  /// [window]; pass [Duration.zero] to disable de-duplication (progress).
  void report(
    String message, {
    Duration window = const Duration(seconds: 3),
    String path = '',
    String error = '',
    String location = '',
    String stack = '',
    bool isError = true,
  }) {
    final normalized = message.trim();
    if (normalized.isEmpty) {
      return;
    }
    final alert = FkCacheAlert(
      message: normalized,
      path: path,
      error: error,
      location: location,
      stack: stack,
      isError: isError,
    );
    final now = alert.time;
    if (window > Duration.zero) {
      final key = alert.dedupKey;
      final last = _reportedAt[key];
      if (last != null && now.difference(last) < window) {
        return;
      }
      _reportedAt[key] = now;
      if (_reportedAt.length > 64) {
        _reportedAt.removeWhere(
          (_, at) => now.difference(at) > const Duration(minutes: 10),
        );
      }
    }
    _controller.add(alert);
  }
}

/// Reports a store failure caused by the global cache root resolution.
///
/// Uses [fallback] when given (e.g. the failed result the caller just read),
/// otherwise the last captured global failure, so every store shows the same
/// path / error / code location / stack.
void reportFkCacheRootFailure(
  String message, {
  FkCacheRootResult? fallback,
  String path = '',
  String error = '',
  String location = '',
  String stack = '',
}) {
  final failure = fallback ?? lastFkCacheFailure ?? lastFkCacheRootResult;
  final resolvedPath = path.isNotEmpty
      ? path
      : (failure != null && failure.path.isNotEmpty)
      ? failure.path
      : effectiveFkCacheRoot();
  final resolvedError = error.isNotEmpty
      ? error
      : (failure != null && failure.error.isNotEmpty)
      ? failure.error
      : '缓存主目录解析失败（未获取到可用目录）';
  final resolvedLocation = location.isNotEmpty
      ? location
      : (failure != null && failure.location.isNotEmpty)
      ? failure.location
      : 'lib/fk_ext/fk_cache_alerts.dart:reportFkCacheRootFailure';
  FkCacheAlerts.instance.report(
    message,
    path: resolvedPath,
    error: resolvedError,
    location: resolvedLocation,
    stack: stack.isNotEmpty ? stack : (failure?.stack ?? ''),
  );
}
/// Reports a store read/write failure with its real cause.
///
/// [error]/[stack] come from the caught exception when available; otherwise
/// the failure captured by the global cache root resolution is used, so every
/// store shows the same path / error / code location / stack.
void reportFkCacheStoreFailure(
  String message, {
  required String location,
  String path = '',
  Object? error,
  StackTrace? stack,
}) {
  final failed = lastFkCacheFailure ?? lastFkCacheRootResult;
  final resolvedPath = path.isNotEmpty
      ? path
      : (failed != null && failed.path.isNotEmpty)
      ? failed.path
      : effectiveFkCacheRoot();
  final resolvedError = error != null
      ? '$error'
      : (failed != null && failed.error.isNotEmpty)
      ? failed.error
      : '缓存主目录不可写（未获取到可用目录）';
  FkCacheAlerts.instance.report(
    message,
    path: resolvedPath,
    error: resolvedError,
    location: location,
    stack: stack?.toString() ?? '',
  );
}