import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/background_update.dart';
import 'package:jmcomic3/configs/daily_sign.dart';
import 'package:jmcomic3/configs/fk_cache_debug.dart';
import 'package:jmcomic3/configs/login.dart';
import 'package:jmcomic3/configs/versions.dart';
import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_monitor.dart';
import 'package:jmcomic3/fk_ext/images/fk_idle_backfill.dart';
import 'package:jmcomic3/fk_ext/tasks/fk_task_manager.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/browser_screen.dart';
import 'package:jmcomic3/screens/comic_search_screen.dart';
import 'package:jmcomic3/screens/components/badge.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/screens/components/fk_cache_alert_dialog.dart';
import 'package:jmcomic3/screens/components/floating_search_bar.dart';
import 'package:jmcomic3/screens/components/jm_logo.dart';
import 'package:jmcomic3/screens/user_screen.dart';
import 'package:jmcomic3/screens/components/update_dialog.dart';

import 'components/comic_floating_search_bar.dart';

class AppScreen extends StatefulWidget {
  const AppScreen({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _AppScreenState();
}

class _AppScreenState extends State<AppScreen> with WidgetsBindingObserver {
  final _searchBarController = FloatingSearchBarController();
  Timer? _dailySignTimer;
  StreamSubscription<FkCacheAlert>? _cacheAlertSub;
  bool _cacheDialogVisible = false;
  FkCacheAlert? _pendingCacheAlert;

  List<AppScreenData> _screens(BuildContext context) {
    final l10n = context.l10n;
    return [
      AppScreenData(
        BrowserScreenWrapper(searchBarController: _searchBarController),
        l10n.navBrowse,
        const Icon(Icons.menu_book_outlined),
        const Icon(Icons.menu_book),
      ),
      AppScreenData(
        const UserScreen(),
        l10n.navLibrary,
        const VersionBadged(child: Icon(Icons.collections_bookmark_outlined)),
        const VersionBadged(child: Icon(Icons.collections_bookmark)),
      ),
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    setBackgroundUpdateOpenListener(_onBackgroundUpdateOpenRequested);
    loginEvent.subscribe(_dailySignAccountChanged);
    _cacheAlertSub = FkCacheAlerts.instance.stream.listen(_onCacheAlert);
    FkCacheRootMonitor.instance.start();
    FkTaskManager.instance.start();
    // Runs while idle and keeps running in the background: the user explicitly
    // wants cache completion to continue when the app is not in front.
    FkIdleBackfill.instance.start();
    _scheduleDailySignReset();
    Future.delayed(Duration.zero, () async {
      if (!mounted) return;
      final openedUpdate = await openBackgroundUpdateIfRequested(context);
      if (!mounted) return;
      if (!openedUpdate) versionPop(context);
      await checkDailySignStatus(context);
      if (!mounted) return;
      versionEvent.subscribe(_versionSub);
    });
  }

  void _onCacheAlert(FkCacheAlert alert) {
    if (!mounted) {
      return;
    }
    if (!(alert.isError && currentFkCacheDebugEnabled())) {
      defaultToast(context, alert.message);
      return;
    }
    // Never open a dialog synchronously from a store write inside build.
    if (_cacheDialogVisible) {
      // Keep only the newest pending error while a dialog is already open.
      _pendingCacheAlert = alert;
      return;
    }
    _cacheDialogVisible = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _cacheDialogVisible = false;
        _pendingCacheAlert = null;
        return;
      }
      try {
        await showFkCacheAlertDialog(context, alert);
      } finally {
        _cacheDialogVisible = false;
        final next = _pendingCacheAlert;
        _pendingCacheAlert = null;
        if (next != null && mounted && currentFkCacheDebugEnabled()) {
          _onCacheAlert(next);
        }
      }
    });
  }

  void _onBackgroundUpdateOpenRequested() {
    if (!mounted) return;
    unawaited(openBackgroundUpdateIfRequested(context));
  }

  @override
  void dispose() {
    setBackgroundUpdateOpenListener(null);
    WidgetsBinding.instance.removeObserver(this);
    FkCacheRootMonitor.instance.stop();
    FkIdleBackfill.instance.stop();
    FkTaskManager.instance.stop();
    _cacheAlertSub?.cancel();
    loginEvent.unsubscribe(_dailySignAccountChanged);
    _dailySignTimer?.cancel();
    versionEvent.unsubscribe(_versionSub);
    _pageController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _dailySignTimer?.cancel();
    if (state == AppLifecycleState.resumed) {
      unawaited(openBackgroundUpdateIfRequested(context));
      unawaited(FkCacheRootMonitor.instance.check());
      _refreshDailySign();
      _scheduleDailySignReset();
    }
  }

  void _dailySignAccountChanged(_) {
    refreshDailySignScope();
    // Login broadcasts can run while another widget is completing its build.
    scheduleMicrotask(_refreshDailySign);
  }

  void _refreshDailySign() {
    if (!mounted) return;
    refreshDailySignScope();
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) {
      unawaited(checkDailySignStatus(context));
    }
  }

  void _scheduleDailySignReset() {
    _dailySignTimer?.cancel();
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _dailySignTimer = Timer(tomorrow.difference(now), () {
      _refreshDailySign();
      if (mounted) _scheduleDailySignReset();
    });
  }

  _versionSub(_) {
    versionPop(context);
  }

  var _selectedIndex = 0;
  late final _pageController = PageController(initialPage: 0);

  void _onItemTapped(int index) {
    if (_selectedIndex == index) return;
    setState(() {
      _selectedIndex = index;
    });
    _pageController.jumpToPage(index);
  }

  /// The system back key must never leave the app: on the library tab it
  /// switches back to the browse tab; on the browse tab it does nothing.
  void _handleSystemBack() {
    if (_selectedIndex != 0) {
      _onItemTapped(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final screens = _screens(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleSystemBack();
        }
      },
      child: ComicFloatingSearchBarScreen(
        onQuery: (value) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) {
                return ComicSearchScreen(initKeywords: value);
              },
            ),
          );
        },
        controller: _searchBarController,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final useRail = constraints.maxWidth >= 840;
            return Scaffold(
              body: Row(
                children: [
                  if (useRail) _buildNavigationRail(context, screens),
                  Expanded(
                    key: const ValueKey('app-pages'),
                    child: PageView(
                      physics: const NeverScrollableScrollPhysics(),
                      allowImplicitScrolling: false,
                      controller: _pageController,
                      onPageChanged: (index) {
                        setState(() {
                          _selectedIndex = index;
                        });
                      },
                      children: screens.map((e) => e.screen).toList(),
                    ),
                  ),
                ],
              ),
              bottomNavigationBar: useRail
                  ? null
                  : _buildBottomNavigationBar(context, screens),
            );
          },
        ),
      ),
    );
  }

  Widget _buildNavigationRail(
    BuildContext context,
    List<AppScreenData> screens,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final railSurface = theme.brightness == Brightness.dark
        ? scheme.surfaceContainerLow
        : scheme.surfaceContainerLowest;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: railSurface,
        border: Border(
          right: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: .8),
            width: .8,
          ),
        ),
      ),
      child: SafeArea(
        right: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: IntrinsicHeight(
                  child: NavigationRail(
                    backgroundColor: Colors.transparent,
                    minWidth: 84,
                    groupAlignment: -1,
                    labelType: NavigationRailLabelType.all,
                    leading: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 20, 12, 24),
                      child: Tooltip(
                        message: 'JMComic3',
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: scheme.surface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: scheme.outlineVariant.withValues(
                                alpha: .7,
                              ),
                            ),
                          ),
                          child: const JmLogo(size: 28),
                        ),
                      ),
                    ),
                    selectedIndex: _selectedIndex,
                    onDestinationSelected: _onItemTapped,
                    destinations: screens
                        .map(
                          (screen) => NavigationRailDestination(
                            icon: screen.icon,
                            selectedIcon: screen.activeIcon,
                            label: Text(screen.title),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildBottomNavigationBar(
    BuildContext context,
    List<AppScreenData> screens,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final barSurface = theme.brightness == Brightness.dark
        ? scheme.surfaceContainerLow
        : scheme.surfaceContainerLowest;

    return SafeArea(
      top: false,
      minimum: EdgeInsets.zero,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: barSurface,
          border: Border(
            top: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: .7),
              width: .8,
            ),
          ),
        ),
        child: NavigationBar(
          backgroundColor: Colors.transparent,
          selectedIndex: _selectedIndex,
          onDestinationSelected: _onItemTapped,
          destinations: screens
              .map(
                (e) => NavigationDestination(
                  icon: e.icon,
                  selectedIcon: e.activeIcon,
                  label: e.title,
                ),
              )
              .toList(),
        ),
      ),
    );
  }
}

class AppScreenData {
  final Widget screen;
  final String title;
  final Widget icon;
  final Widget activeIcon;

  const AppScreenData(this.screen, this.title, this.icon, this.activeIcon);
}
