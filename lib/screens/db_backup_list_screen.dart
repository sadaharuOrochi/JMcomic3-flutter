import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_backup.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_restore.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/feedback.dart';

class DbBackupListScreen extends StatefulWidget {
  const DbBackupListScreen({super.key});

  @override
  State<DbBackupListScreen> createState() => _DbBackupListScreenState();
}

class _DbBackupListScreenState extends State<DbBackupListScreen> {
  List<FkDbBackupEntry> _entries = const [];
  bool _loading = true;
  bool _restoring = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    setState(() {
      _loading = true;
      _entries = FkDbRestore.instance.listBackups();
      _loading = false;
    });
  }

  Future<void> _restore(FkDbBackupEntry entry) async {
    if (_restoring) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.tr('恢复备份', en: 'Restore backup')),
        content: Text(
          context.l10n.tr(
            '是否恢复此备份？\n${entry.name}\n恢复将覆盖当前数据库，是否继续？',
            en: 'Restore this backup?\n${entry.name}\nThis will overwrite the current database. Continue?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.l10n.tr('恢复', en: 'Restore')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _restoring = true);
    final ok = await FkDbRestore.instance.restore(entry.path);
    if (!mounted) {
      return;
    }
    setState(() {
      _restoring = false;
      _entries = FkDbRestore.instance.listBackups();
    });
    defaultToast(
      context,
      ok
          ? context.l10n.tr('已恢复备份', en: 'Backup restored')
          : context.l10n.tr('恢复失败，已回滚', en: 'Restore failed, rolled back'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('数据库备份', en: 'Database backups')),
        actions: [
          IconButton(
            onPressed: _restoring ? null : _load,
            icon: const Icon(Icons.refresh),
            tooltip: l10n.tr('刷新', en: 'Refresh'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _entries.isEmpty
              ? Center(
                  child: Text(l10n.tr('暂无备份', en: 'No backups yet')),
                )
              : ListView.separated(
                  itemCount: _entries.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final entry = _entries[index];
                    return ListTile(
                      leading: const Icon(Icons.storage_outlined),
                      title: Text(entry.name),
                      subtitle: Text(
                        '${_formatDate(entry.modified)} · '
                        '${_formatBytes(entry.bytes)}',
                      ),
                      enabled: !_restoring,
                      onTap: () => _restore(entry),
                    );
                  },
                ),
    );
  }
}

String _formatDate(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}-${two(value.month)}-${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
}

String _formatBytes(int bytes) {
  if (bytes <= 0) {
    return '0 B';
  }
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  final text = unit == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}
