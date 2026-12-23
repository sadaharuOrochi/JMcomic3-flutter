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
  /// Unlock gesture is required.
  bool _locked = false;

  /// Left the foreground: cover immediately so the retained surface (and the
  /// recents snapshot taken from it) never shows the previous screen.
  bool _masked = false;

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
    if (currentAppLockEnabled()) {
      setState(() {
        _locked = true;
        _masked = true;
      });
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
      case AppLifecycleState.inactive:
        // Still rendering here: this frame puts the cover into the surface, so
        // neither the resume transition nor the recents snapshot shows the
        // unlocked screen. The start time is not recorded: system dialogs and
        // the notification shade also move the app to inactive.
        _cover();
        break;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _pausedAt ??= DateTime.now();
        _cover();
        break;
      case AppLifecycleState.resumed:
        _onResumed();
        break;
      default:
        break;
    }
  }

  void _cover() {
    if (!currentAppLockEnabled()) {
      return;
    }
    if (!_masked) {
      setState(() => _masked = true);
    }
    // Frames stop being produced once the app is paused, so force this one to
    // make sure the cover really lands in the surface.
    WidgetsBinding.instance.scheduleForcedFrame();
  }

  void _onResumed() {
    final pausedAt = _pausedAt;
    _pausedAt = null;
    if (!currentAppLockEnabled() || pausedAt == null) {
      // Only briefly obscured by a system dialog: drop the cover, no background
      // time is accumulated.
      if (_masked) setState(() => _masked = false);
      return;
    }
    final seconds = DateTime.now().difference(pausedAt).inSeconds;
    // Both the cover and the lock state are decided in the same frame: a quick
    // return rebuilds straight to the content, a long stay straight to the
    // lock screen.
    final shouldLock = seconds >= currentLockBackgroundSeconds();
    setState(() {
      _masked = false;
      _locked = shouldLock;
    });
  }

  void _unlock() {
    if (!_locked) {
      return;
    }
    setState(() {
      _locked = false;
      _masked = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_masked || _locked)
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
