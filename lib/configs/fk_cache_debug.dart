import 'package:material_ui/material_ui.dart';

import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/configs/bool_property.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/basic/methods.dart';

const _propertyName = 'fkCacheDebugDialog';
bool _fkCacheDebugDialog = false;
bool _loaded = false;

/// Loads the persisted debug-dialog switch once at startup.
Future<void> initFkCacheDebugSettings() async {
  try {
    _fkCacheDebugDialog = parseBoolPropertyValue(
      await methods.loadProperty(_propertyName),
      fallback: false,
    );
  } catch (e, stack) {
    debugPrient('initFkCacheDebugSettings failed: $e\n$stack');
    _fkCacheDebugDialog = false;
  }
  _loaded = true;
}

/// Whether cache directory failures are shown as a copyable diagnostic dialog
/// instead of a toast. Defaults to off.
bool currentFkCacheDebugEnabled() {
  if (!_loaded) {
    return _fkCacheDebugDialog;
  }
  return _fkCacheDebugDialog;
}

Future<void> setFkCacheDebugEnabled(bool value) async {
  final previous = _fkCacheDebugDialog;
  _fkCacheDebugDialog = value;
  try {
    await methods.saveProperty(_propertyName, '$value');
  } catch (e) {
    _fkCacheDebugDialog = previous;
    rethrow;
  }
}

Widget fkCacheDebugSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return SwitchListTile(
        value: _fkCacheDebugDialog,
        onChanged: (value) async {
          try {
            await setFkCacheDebugEnabled(value);
          } catch (e) {
            debugPrient('save fkCacheDebugDialog failed: $e');
            if (context.mounted) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(
                  content: Text(
                    context.l10n.tr(
                      '保存调试开关失败：$e',
                      en: 'Failed to save debug switch: $e',
                    ),
                  ),
                ),
              );
            }
          }
          if (context.mounted) {
            setState(() {});
          }
        },
        secondary: const Icon(Icons.bug_report_outlined),
        title: Text(
          context.l10n.tr(
            '缓存目录异常调试弹窗',
            en: 'Cache directory error dialog',
          ),
        ),
        subtitle: Text(
          context.l10n.tr(
            '开启后，缓存目录异常会弹窗显示路径、代码定位和错误明细，点击即可复制。',
            en:
                'When on, cache directory errors open a dialog with the path, code location and error details; tap to copy.',
          ),
        ),
      );
    },
  );
}