import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_access.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_monitor.dart';
import 'package:jmcomic3/fk_ext/fk_storage.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'feedback.dart';
import 'file_actions.dart';

/// Nav-bar authorization entry shown while the cache root is not writable.
///
/// Android needs the "All files access" app-op for the app's file-path cache;
/// a SAF tree grant alone is not enough. Tapping the button first asks for that
/// permission, then opens the SAF directory picker at the current cache root so
/// the folder can be re-authorized without navigating through Settings.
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
          tooltip: context.l10n.tr('缓存目录授权', en: 'Authorize cache folder'),
          onPressed: () => requestFkCacheRootAuthorization(context),
          icon: Icon(Icons.folder_off_outlined, color: scheme.error),
        );
      },
    );
  }
}

Future<void> requestFkCacheRootAuthorization(BuildContext context) async {
  final l10n = context.l10n;
  final monitor = FkCacheRootMonitor.instance;

  if (Platform.isAndroid) {
    // 1. The real requirement for dart:io file paths is the all-files app-op.
    await requestAndroidStoragePermissions();
    while (monitor.checking) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await monitor.check();
    if (!context.mounted) {
      return;
    }
    if (monitor.writable == true) {
      defaultToast(
        context,
        l10n.tr('缓存目录已恢复', en: 'Cache folder access restored'),
      );
      return;
    }

    // 2. Re-authorize the current directory through the SAF tree picker. The
    // native picker starts at the configured cache root.
    final selected = await chooseFolder(
      context,
      initialDirectory: effectiveFkCacheRoot(),
    );
    if (!context.mounted || selected == null) {
      return;
    }
    final probe = await probeFkCacheRoot(selected);
    if (!context.mounted) {
      return;
    }
    if (!probe.writable) {
      defaultToast(
        context,
        l10n.tr(
          '目录仍不可写，请在应用设置中开启“所有文件访问”',
          en: 'Folder is still not writable; enable All files access',
        ),
      );
      await _offerAppSettings(context);
      return;
    }
    await setFkCacheRoot(selected);
    await monitor.reconfigure();
    if (context.mounted) {
      defaultToast(context, l10n.tr('缓存目录已更新', en: 'Cache directory updated'));
    }
    return;
  }

  // Desktop: the folder picker is the only grant path.
  final selected = await chooseFolder(
    context,
    initialDirectory: effectiveFkCacheRoot(),
  );
  if (!context.mounted || selected == null) {
    return;
  }
  final probe = await probeFkCacheRoot(selected);
  if (!probe.writable) {
    if (context.mounted) {
      defaultToast(context, l10n.tr('该目录不可写', en: 'Folder is not writable'));
    }
    return;
  }
  await setFkCacheRoot(selected);
  await monitor.reconfigure();
  if (context.mounted) {
    defaultToast(context, l10n.tr('缓存目录已更新', en: 'Cache directory updated'));
  }
}

Future<void> _offerAppSettings(BuildContext context) async {
  final l10n = context.l10n;
  final open = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.tr('目录不可写', en: 'Folder not writable')),
      content: Text(
        l10n.tr(
          '系统没有授予该目录的文件访问权限。请打开应用设置，允许“所有文件访问”后重试。',
          en: 'The system did not grant file access to this folder. Open app settings, allow All files access, then retry.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.tr('取消', en: 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.tr('打开设置', en: 'Open settings')),
        ),
      ],
    ),
  );
  if (open == true) {
    await openAppSettings();
  }
}
