import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/app_lock.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

/// Full-screen privacy lock shown above the app on first launch and after the
/// app stayed in the background longer than the configured interval.
///
/// It is an overlay only: background preloading, downloads and notifications
/// keep running underneath.
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child});

  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  bool _locked = false;
  bool _initialApplied = false;
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    appLockEvent.subscribe(_onLockConfig);
  }

  void _onLockConfig(_) {
    if (_initialApplied || !mounted) {
      return;
    }
    _initialApplied = true;
    final enabled = currentAppLockEnabled();
    if (enabled) {
      setState(() => _locked = true);
    }
  }

  @override
  void dispose() {
    appLockEvent.unsubscribe(_onLockConfig);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _pausedAt ??= DateTime.now();
        if (currentAppLockEnabled() && lockImmediatelyOnBackground()) {
          // Mode B: lock as soon as the app leaves the foreground.
          _locked = true;
        }
        break;
      case AppLifecycleState.resumed:
        final pausedAt = _pausedAt;
        _pausedAt = null;
        if (!currentAppLockEnabled() || pausedAt == null) {
          return;
        }
        final seconds = DateTime.now().difference(pausedAt).inSeconds;
        if (lockImmediatelyOnBackground()) {
          // Mode B: auto-unlock only when the app returns within the interval.
          if (seconds < currentLockBackgroundSeconds()) {
            if (_locked && mounted) setState(() => _locked = false);
          } else if (mounted) {
            setState(() => _locked = true);
          }
        } else if (seconds >= currentLockBackgroundSeconds() &&
            mounted) {
          // Mode A: lock only when the background stay exceeded the interval.
          setState(() => _locked = true);
        }
        break;
      default:
        break;
    }
  }

  void _unlock() {
    if (!_locked) {
      return;
    }
    setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_locked)
          Positioned.fill(
            child: AppLockScreen(onUnlock: _unlock),
          ),
      ],
    );
  }
}

/// Network-error styled lock screen; double-tapping the Wi-Fi icon unlocks.
class AppLockScreen extends StatelessWidget {
  const AppLockScreen({super.key, required this.onUnlock});

  final VoidCallback onUnlock;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    return PopScope(
      canPop: false,
      child: Material(
        color: scheme.surface,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: onUnlock,
                      child: Container(
                        width: 96,
                        height: 96,
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.wifi_off_rounded,
                          size: 44,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      l10n.tr('网络异常', en: 'Network error'),
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.tr(
                        '请检查网络连接后重试',
                        en: 'Please check your network connection and retry',
                      ),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
