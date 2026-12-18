import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/app_locale.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/mouse_and_touch_scroll_behavior.dart';
import 'package:jmcomic3/screens/components/legacy_material_boundary.dart';
import 'package:jmcomic3/screens/components/app_lock_gate.dart';
import 'package:jmcomic3/screens/init_screen.dart';

import 'basic/desktop.dart';
import 'basic/navigator.dart';
import 'configs/theme.dart';

void main() async {
  runApp(const Jenny());
}

class Jenny extends StatefulWidget {
  const Jenny({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _JennyState();
}

class _JennyState extends State<Jenny> {
  @override
  void initState() {
    onDesktopStart();
    themeEvent.subscribe(_setState);
    appLocaleEvent.subscribe(_setState);
    super.initState();
  }

  @override
  void dispose() {
    onDesktopStop();
    themeEvent.unsubscribe(_setState);
    appLocaleEvent.unsubscribe(_setState);
    super.dispose();
  }

  _setState(_) {
    setState(() => {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      scrollBehavior: mouseAndTouchScrollBehavior,
      builder: (context, child) => legacyMaterialBoundary(
        context,
        AppLockGate(child: child ?? const SizedBox.shrink()),
      ),
      debugShowCheckedModeBanner: false,
      theme: lightTheme,
      darkTheme: darkTheme,
      locale: currentAppLocale,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      navigatorObservers: [routeObserver],
      home: const InitScreen(),
    );
  }
}
