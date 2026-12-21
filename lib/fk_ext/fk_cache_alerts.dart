import 'dart:async';

/// Broadcasts cache-storage failures to the UI.
///
/// Cache data is solidified user data and must live in the configured cache
/// root. When a write fails there is no fallback, so the stores report the
/// failure here and a top-level listener shows a toast.
class FkCacheAlerts {
  FkCacheAlerts();

  static final FkCacheAlerts instance = FkCacheAlerts();

  final StreamController<String> _controller =
      StreamController<String>.broadcast();

  String _lastMessage = '';
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  Stream<String> get stream => _controller.stream;

  /// Reports [message], de-duplicating the same text within [window].
  void report(String message, {Duration window = const Duration(seconds: 3)}) {
    final normalized = message.trim();
    if (normalized.isEmpty) {
      return;
    }
    final now = DateTime.now();
    if (normalized == _lastMessage && now.difference(_lastAt) < window) {
      return;
    }
    _lastMessage = normalized;
    _lastAt = now;
    _controller.add(normalized);
  }
}
