import 'package:material_ui/material_ui.dart';

import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_monitor.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/screens/components/file_actions.dart';


/// Lets the user pick the cache main directory or restore the app default.
///
/// No storage permission is requested here: the selected directory is verified
/// with a real write probe through the single global resolver and is used
/// strictly as chosen. A failed directory is reported with the real error and
/// code location; it never silently falls back to another directory.
Future<void> chooseCacheRoot(BuildContext context) async {
  final l10n = context.l10n;
  final custom = hasCustomFkCacheRoot();
  // chooseListDialog runs l10n.tr('$e') on each value, so pass already
  // localized labels and compare the returned label below.
  final chooseNew = l10n.tr('选择新的缓存目录…', en: 'Choose a new cache directory…');
  final restoreDefault = l10n.tr(
    '恢复默认缓存目录（应用目录）',
    en: 'Restore default cache directory (app directory)',
  );
  final values = <String>[
    chooseNew,
    if (custom) restoreDefault,
  ];
  final choice = await chooseListDialog<String>(
    context,
    values: values,
    title: l10n.tr('缓存主目录', en: 'Cache main directory'),
    tips: l10n.tr(
      '所有缓存严格使用所选目录，不会自动切换到其他目录。',
      en:
          'All cache data strictly uses the selected directory; it never switches to another directory automatically.',
    ),
  );
  if (choice == null || !context.mounted) {
    return;
  }
  if (custom && choice == restoreDefault) {
    try {
      await clearFkCacheRoot();
    } catch (e, stack) {
      FkCacheAlerts.instance.report(
        '恢复默认缓存主目录失败：$e',
        path: effectiveFkCacheRoot(),
        error: '$e',
        location: 'lib/configs/fk_cache_root_setting.dart:chooseCacheRoot',
        stack: stack.toString(),
      );
      return;
    }
    if (!context.mounted) {
      return;
    }
    final l10nRestored = context.l10n;
    await _finishChange(
      context,
      successMessage: l10nRestored.tr('已恢复默认缓存主目录', en: 'Restored default cache directory'),
    );
    return;
  }
  final selected = await chooseFolder(
    context,
    initialDirectory: custom ? currentFkCacheRoot() : effectiveFkCacheRoot(),
  );
  if (!context.mounted || selected == null) {
    return;
  }
  final probe = await probeFkCacheRootCandidate(
    selected,
    location: 'lib/configs/fk_cache_root_setting.dart:chooseCacheRoot',
  );
  if (!context.mounted) {
    return;
  }
  if (!probe.writable) {
    // Report the candidate failure; the AppScreen listener shows the toast or,
    // with the debug switch on, the copyable diagnostic dialog.
    FkCacheAlerts.instance.report(
      '所选缓存主目录不可写：${probe.error}',
      path: probe.path.isNotEmpty ? probe.path : selected,
      error: probe.error,
      location: probe.location,
      stack: probe.stack,
    );
    return;
  }
  try {
    await setFkCacheRoot(selected);
  } catch (e, stack) {
    FkCacheAlerts.instance.report(
      '保存缓存主目录失败：$e',
      path: selected,
      error: '$e',
      location: 'lib/configs/fk_cache_root_setting.dart:chooseCacheRoot',
      stack: stack.toString(),
    );
    return;
  }
  if (!context.mounted) {
    return;
  }
  await _finishChange(
    context,
    successMessage: l10n.tr('缓存主目录已更新', en: 'Cache main directory updated'),
  );
}

Future<void> _finishChange(
  BuildContext context, {
  required String successMessage,
}) async {
  final monitor = FkCacheRootMonitor.instance;
  await monitor.reconfigure();
  final result = await resolveFkCacheRoot();
  if (!context.mounted || !result.writable) {
    // reconfigure() -> check() already reported the real failure through
    // FkCacheAlerts (toast, or the diagnostic dialog when debug is on).
    return;
  }
  defaultToast(context, successMessage);
}
/// Settings entry: shows the active cache main directory and lets the user
/// change it or restore the app default.
Widget cacheRootSetting() {
  final monitor = FkCacheRootMonitor.instance;
  return AnimatedBuilder(
    animation: Listenable.merge([monitor.revision, monitor.writableNotifier]),
    builder: (context, child) {
      return StatefulBuilder(
        builder: (context, setState) {
          final l10n = context.l10n;
          final custom = hasCustomFkCacheRoot();
          final root = effectiveFkCacheRoot();
          final failure = lastFkCacheFailure;
          final unavailable = monitor.writable == false || failure != null;
          final lines = <String>[
            root.isEmpty
                ? l10n.tr('未配置或无法获取（不可用）', en: 'Not configured or unavailable')
                : root,
            custom
                ? l10n.tr('自定义目录（严格使用，不降级）', en: 'Custom directory (strict, no fallback)')
                : l10n.tr('默认应用目录（严格使用，不降级）', en: 'Default app directory (strict, no fallback)'),
            if (unavailable)
              l10n.tr('当前不可写，点击修改或重试', en: 'Not writable; tap to change or retry'),
          ];
          return ListTile(
            leading: Icon(
              unavailable ? Icons.folder_off_outlined : Icons.folder_outlined,
              color: unavailable ? Theme.of(context).colorScheme.error : null,
            ),
            title: Text(l10n.tr('缓存主目录', en: 'Cache main directory')),
            subtitle: Text(lines.join('\n')),
            onTap: () async {
              await chooseCacheRoot(context);
              if (context.mounted) setState(() {});
            },
          );
        },
      );
    },
  );
}