import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/fk_ext/db/fk_db.dart';
import 'package:jmcomic3/fk_ext/db/fk_local_dao.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

/// History of idle-task rounds, read from the `idle_round` table.
///
/// Rows are written when a round starts and refreshed every minute and when it
/// ends; this screen only displays that log.
class IdleRoundLogScreen extends StatefulWidget {
  const IdleRoundLogScreen({super.key});

  @override
  State<IdleRoundLogScreen> createState() => _IdleRoundLogScreenState();
}

class _IdleRoundLogScreenState extends State<IdleRoundLogScreen> {
  List<FkIdleRoundRow> _rows = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      await FkDb.instance.ensureOpen();
    } catch (error) {
      debugPrient('idle round log open db failed: $error');
    }
    final rows = FkLocalDao.instance.idleRounds();
    if (!mounted) {
      return;
    }
    setState(() {
      _rows = rows;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('空闲任务日志', en: 'Idle task log')),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
            tooltip: l10n.tr('刷新', en: 'Refresh'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _rows.isEmpty
              ? Center(
                  child: Text(
                    l10n.tr('暂无执行记录', en: 'No rounds recorded yet'),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.separated(
                    itemCount: _rows.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) =>
                        _roundTile(context, _rows[index]),
                  ),
                ),
    );
  }

  Widget _roundTile(BuildContext context, FkIdleRoundRow row) {
    final l10n = context.l10n;
    final end = row.endedAt == null
        ? l10n.tr('未结束', en: 'not finished')
        : _formatDate(row.endedAt!);
    final average = l10n.tr('平均', en: 'avg');
    return ListTile(
      leading: CircleAvatar(
        child: Text(
          '#${row.number}',
          style: const TextStyle(fontSize: 12),
        ),
      ),
      title: Text('${row.images}P · ${_formatBytes(row.bytes)}'),
      subtitle: Text(
        '${l10n.tr('开始', en: 'Start')} ${_formatDate(row.startedAt)}\n'
        '${l10n.tr('结束', en: 'End')} $end\n'
        '${_formatElapsed(row.elapsed)} · '
        '$average ${_formatSpeed(row.bytesPerSecond)}',
      ),
      isThreeLine: true,
    );
  }
}

String _formatDate(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}-${two(value.month)}-${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
}

String _formatBytes(int bytes) {
  if (bytes < 1024) {
    return '${bytes}B';
  }
  final kb = bytes / 1024;
  if (kb < 1024) {
    return '${kb.round()}KB';
  }
  final mb = kb / 1024;
  if (mb < 1024) {
    return '${mb.round()}MB';
  }
  return '${(mb / 1024).round()}GB';
}

String _formatSpeed(double bytesPerSecond) {
  if (!bytesPerSecond.isFinite || bytesPerSecond <= 0) {
    return '0B/s';
  }
  return '${_formatBytes(bytesPerSecond.round())}/s';
}

String _formatElapsed(Duration duration) {
  final seconds = duration.inSeconds;
  if (seconds < 60) {
    return '${seconds}s';
  }
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes < 60) {
    return '${minutes}m${rest}s';
  }
  return '${minutes ~/ 60}h${minutes % 60}m';
}
