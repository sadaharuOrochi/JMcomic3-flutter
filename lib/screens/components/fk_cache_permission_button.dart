import 'package:material_ui/material_ui.dart';

import 'package:jmcomic3/configs/fk_cache_debug.dart';
import 'package:jmcomic3/configs/fk_cache_root_setting.dart';
import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_monitor.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_access.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/fk_cache_alert_dialog.dart';

/// Nav-bar entry shown while the cache root is not writable.
///
/// Tapping it opens the cache main directory flow from Settings. When the debug
/// switch is on, the current failure is first shown as a copyable diagnostic
/// dialog (path, code location, real error, stack). It never requests unrelated
/// storage permissions and never claims the directory was fixed.
class FkCachePermissionButton extends StatelessWidget {
  const FkCachePermissionButton({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<bool?>(
      valueListenable: FkCacheRootMonitor.instance.writableNotifier,
      builder: (context, writable, _) {
        if (writable != false) {
          return const SizedBox.shrink();
        }
        return IconButton(
          tooltip: context.l10n.tr(
            '缓存主目录不可写，点击处理',
            en: 'Cache directory is not writable; tap to fix',
          ),
          onPressed: () => requestFkCacheRootAuthorization(context),
          icon: Icon(Icons.folder_off_outlined, color: scheme.error),
        );
      },
    );
  }
}

Future<void> requestFkCacheRootAuthorization(BuildContext context) async {
  if (!context.mounted) {
    return;
  }
  if (currentFkCacheDebugEnabled()) {
    final current = await probeFkCacheRoot('');
    if (!context.mounted) {
      return;
    }
    if (current.writable) {
      // Access may have been restored meanwhile; just re-check quietly.
      await FkCacheRootMonitor.instance.check();
      return;
    }
    await showFkCacheAlertDialog(
      context,
      FkCacheAlert(
        message: '缓存主目录不可写',
        path: current.path,
        error: current.error,
        location: current.location,
        stack: current.stack,
        isError: true,
      ),
    );
    if (!context.mounted) {
      return;
    }
    await chooseCacheRoot(context);
    return;
  }
  await chooseCacheRoot(context);
}