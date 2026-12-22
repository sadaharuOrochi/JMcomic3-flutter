import 'package:material_ui/material_ui.dart';

import 'package:jmcomic3/fk_ext/fk_cache_alerts.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/feedback.dart';

/// Copies the diagnostic text and tells the user.
Future<void> _copyDiagnostics(BuildContext context, String text) async {
  await copyToClipBoard(context, text);
}

String _formatTime(DateTime value) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${value.year}-${two(value.month)}-${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
}

/// Builds the copyable diagnostic body used by both the standalone debug
/// dialog and the alert dialog.
Widget _diagnosticRow({
  required BuildContext context,
  required String label,
  required String value,
  bool mono = false,
}) {
  if (value.trim().isEmpty) {
    return const SizedBox.shrink();
  }
  final theme = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        SelectableText(
          value,
          style: (mono
                  ? theme.textTheme.bodySmall
                  : theme.textTheme.bodyMedium)
              ?.copyWith(fontFamily: mono ? 'monospace' : null),
        ),
      ],
    ),
  );
}

/// Shows a diagnostic dialog with path, code location, error details, stack
/// and a single tap-to-copy block. Returns when the dialog is dismissed.
Future<void> showFkCacheDebugDialog(
  BuildContext context, {
  String title = '缓存目录异常',
  String message = '',
  String path = '',
  String error = '',
  String location = '',
  String stack = '',
  DateTime? time,
}) {
  final alert = FkCacheAlert(
    message: message.trim().isEmpty ? title : message,
    path: path,
    error: error,
    location: location,
    stack: stack,
    time: time,
  );
  return showFkCacheAlertDialog(context, alert, titleOverride: title);
}

/// Shows a copyable diagnostic dialog for [alert].
Future<void> showFkCacheAlertDialog(
  BuildContext context,
  FkCacheAlert alert, {
  String? titleOverride,
}) {
  final l10n = context.l10n;
  final title = titleOverride ?? '缓存目录异常';
  final copyText = alert.diagnosticText();
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      return AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.folder_off_outlined,
              color: theme.colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(l10n.tr(title, en: 'Cache directory error')),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            child: InkWell(
              onTap: () => _copyDiagnostics(dialogContext, copyText),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    alert.message,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 12),
                  _diagnosticRow(
                    context: dialogContext,
                    label: l10n.tr('路径', en: 'Path'),
                    value: alert.path,
                    mono: true,
                  ),
                  _diagnosticRow(
                    context: dialogContext,
                    label: l10n.tr('代码定位', en: 'Code location'),
                    value: alert.location,
                    mono: true,
                  ),
                  _diagnosticRow(
                    context: dialogContext,
                    label: l10n.tr('错误明细', en: 'Error details'),
                    value: alert.error,
                    mono: true,
                  ),
                  _diagnosticRow(
                    context: dialogContext,
                    label: l10n.tr('时间', en: 'Time'),
                    value: _formatTime(alert.time),
                  ),
                  _diagnosticRow(
                    context: dialogContext,
                    label: l10n.tr('堆栈', en: 'Stack trace'),
                    value: alert.stack.trim(),
                    mono: true,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        Icons.copy_outlined,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          l10n.tr(
                            '点击任意位置复制完整诊断信息',
                            en: 'Tap anywhere to copy all diagnostics',
                          ),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _copyDiagnostics(dialogContext, copyText),
            child: Text(l10n.tr('复制', en: 'Copy')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.tr('关闭', en: 'Close')),
          ),
        ],
      );
    },
  );
}