import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/app_lock.dart';
import 'package:jmcomic3/configs/battery_optimization.dart';
import 'package:jmcomic3/configs/detail_image_columns.dart';
import 'package:jmcomic3/configs/fk_cache_debug.dart';
import 'package:jmcomic3/configs/fk_cache_root_setting.dart';
import 'package:jmcomic3/configs/fk_preload_settings.dart';
import 'package:jmcomic3/configs/idle_keep_alive.dart';
import 'package:jmcomic3/configs/my_tag_insert_index.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_backup.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_init.dart';
import 'package:jmcomic3/fk_ext/db/fk_db_settings.dart';
import 'package:jmcomic3/fk_ext/fk_cache_root_monitor.dart';
import 'package:jmcomic3/fk_ext/fk_cache_transfer.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/screens/components/file_actions.dart';
import 'package:jmcomic3/screens/components/fk_cache_permission_button.dart';
import 'package:jmcomic3/screens/db_backup_list_screen.dart';
import 'package:jmcomic3/screens/idle_round_log_screen.dart';

class PreloadSettingsScreen extends StatefulWidget {
  const PreloadSettingsScreen({super.key});

  @override
  State<PreloadSettingsScreen> createState() => _PreloadSettingsScreenState();
}

class _PreloadSettingsScreenState extends State<PreloadSettingsScreen> {
  bool _dbBusy = false;
  FkBatteryStatus _battery = fkBatteryStatus.value;

  @override
  void initState() {
    super.initState();
    _loadBattery();
  }

  Future<void> _loadBattery() async {
    final status = await refreshFkBatteryStatus();
    if (mounted) {
      setState(() => _battery = status);
    }
  }

  Future<void> _openBatteryOptimization() async {
    try {
      await requestIgnoreBatteryOptimizations();
    } catch (error) {
      if (mounted) {
        defaultToast(context, '$error');
      }
    }
    // The system dialog returns immediately; give the setting a moment to land.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final status = await refreshFkBatteryStatus();
    if (mounted) {
      setState(() => _battery = status);
    }
  }

  Future<String?> _askText({
    required String title,
    required String current,
    required String hint,
  }) async {
    final controller = TextEditingController(text: current);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(context.l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: Text(context.l10n.tr('确定', en: 'OK')),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _editKeepAliveTitle() async {
    final value = await _askText(
      title: context.l10n.tr('通知标题', en: 'Notification title'),
      current: idleKeepAliveTitle(),
      hint: defaultIdleKeepAliveTitle,
    );
    if (value == null) return;
    await setIdleKeepAliveTitle(value);
    if (mounted) setState(() {});
  }

  Future<void> _editKeepAliveContent() async {
    final value = await _askText(
      title: context.l10n.tr('通知详情文字', en: 'Notification text'),
      current: idleKeepAliveContent(),
      hint: defaultIdleKeepAliveContent,
    );
    if (value == null) return;
    await setIdleKeepAliveContent(value);
    if (mounted) setState(() {});
  }

  Future<int?> _askNumber({
    required String title,
    required int current,
    required int min,
    required int max,
  }) async {
    final controller = TextEditingController(text: '$current');
    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(hintText: '$min - $max'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(context.l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              final value = int.tryParse(controller.text.trim());
              if (value == null || value < min || value > max) {
                Navigator.of(dialogContext).pop();
                return;
              }
              Navigator.of(dialogContext).pop(value);
            },
            child: Text(context.l10n.tr('确定', en: 'OK')),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _editPages() async {
    final value = await _askNumber(
      title: context.l10n.tr('列表预加载页数', en: 'Preload page count'),
      current: currentFkPreloadPages(),
      min: 1,
      max: 100,
    );
    if (value == null) return;
    await setFkPreloadPages(value);
    if (mounted) setState(() {});
  }

  Future<void> _editInterval() async {
    final value = await _askNumber(
      title: context.l10n.tr('接口预加载间隔（秒）', en: 'Preload interval (s)'),
      current: currentFkPreloadIntervalSeconds(),
      min: 1,
      max: 300,
    );
    if (value == null) return;
    await setFkPreloadIntervalSeconds(value);
    if (mounted) setState(() {});
  }

  Future<void> _editRetryInterval() async {
    final value = await _askNumber(
      title: context.l10n.tr('预加载失败重试间隔（秒）', en: 'Preload retry interval (s)'),
      current: currentFkPreloadRetryIntervalSeconds(),
      min: 1,
      max: 300,
    );
    if (value == null) return;
    await setFkPreloadRetryIntervalSeconds(value);
    if (mounted) setState(() {});
  }

  Future<void> _editConcurrency() async {
    final value = await _askNumber(
      title: context.l10n.tr('图片预加载并发数', en: 'Image preload concurrency'),
      current: currentFkPreloadImageConcurrency(),
      min: 1,
      max: 16,
    );
    if (value == null) return;
    await setFkPreloadImageConcurrency(value);
    if (mounted) setState(() {});
  }

  Future<void> _editRetries() async {
    final value = await _askNumber(
      title: context.l10n.tr('图片预加载重试次数', en: 'Image preload retries'),
      current: currentFkPreloadImageRetries(),
      min: 0,
      max: 5,
    );
    if (value == null) return;
    await setFkPreloadImageRetries(value);
    if (mounted) setState(() {});
  }

  Future<void> _editIdleScanConcurrency() async {
    final value = await _askNumber(
      title: context.l10n.tr('空闲任务计算并发数', en: 'Idle scan concurrency'),
      current: currentFkIdleScanConcurrency(),
      min: 1,
      max: 16,
    );
    if (value == null) return;
    await setFkIdleScanConcurrency(value);
    if (mounted) setState(() {});
  }

  Future<void> _editMediumColumns() async {
    final value = await _askNumber(
      title: context.l10n.tr('中图每行数量', en: 'Medium images per row'),
      current: currentDetailMediumColumns(),
      min: 1,
      max: 8,
    );
    if (value == null) return;
    await setDetailMediumColumns(value);
    if (mounted) setState(() {});
  }

  Future<void> _editMyTagInsertIndex() async {
    final value = await _askNumber(
      title: context.l10n.tr('自定义标签插入位置', en: 'Custom tag insertion position'),
      current: currentMyTagInsertIndex(),
      min: 0,
      max: 20,
    );
    if (value == null) return;
    await setMyTagInsertIndex(value);
    if (mounted) setState(() {});
  }

  Future<void> _editSmallColumns() async {
    final value = await _askNumber(
      title: context.l10n.tr('小图每行数量', en: 'Small images per row'),
      current: currentDetailSmallColumns(),
      min: 1,
      max: 8,
    );
    if (value == null) return;
    await setDetailSmallColumns(value);
    if (mounted) setState(() {});
  }

  Future<void> _editLockSeconds() async {
    final value = await _askNumber(
      title: context.l10n.tr('后台锁定间隔（秒）', en: 'Background lock delay (s)'),
      current: currentLockBackgroundSeconds(),
      min: 5,
      max: 3600,
    );
    if (value == null) return;
    await setLockBackgroundSeconds(value);
    if (mounted) setState(() {});
  }

  Future<void> _importCache() async {
    final selected = await chooseFolder(context, initialDirectory: '');
    if (selected == null || !mounted) return;
    final result = await importFkCacheFrom(selected);
    if (!mounted) return;
    if (!result.ok) {
      defaultToast(
        context,
        context.l10n.tr(
          '导入失败：${result.error}',
          en: 'Import failed: ${result.error}',
        ),
      );
      return;
    }
    await FkCacheRootMonitor.instance.reconfigure();
    if (mounted) {
      setState(() {});
      defaultToast(
        context,
        context.l10n.tr(
          '已导入 ${result.files} 个文件',
          en: 'Imported ${result.files} files',
        ),
      );
    }
  }

  Future<void> _exportCache() async {
    final selected = await chooseFolder(context, initialDirectory: '');
    if (selected == null || !mounted) return;
    final result = await exportFkCacheTo(selected);
    if (!mounted) return;
    if (!result.ok) {
      defaultToast(
        context,
        context.l10n.tr(
          '导出失败：${result.error}',
          en: 'Export failed: ${result.error}',
        ),
      );
      return;
    }
    defaultToast(
      context,
      context.l10n.tr(
        '已导出 ${result.files} 个文件',
        en: 'Exported ${result.files} files',
      ),
    );
  }

  Future<void> _editDbInterval() async {
    final value = await _askNumber(
      title: context.l10n.tr('定时备份间隔（分钟）', en: 'Backup interval (min)'),
      current: currentFkDbBackupIntervalMinutes(),
      min: fkDbBackupIntervalMin,
      max: fkDbBackupIntervalMax,
    );
    if (value == null) return;
    await setFkDbBackupIntervalMinutes(value);
    FkDbBackup.instance.restartTimer();
    if (mounted) setState(() {});
  }

  Future<void> _editDbMaxCount() async {
    final value = await _askNumber(
      title: context.l10n.tr('备份数量上限', en: 'Backup count limit'),
      current: currentFkDbBackupMaxCount(),
      min: fkDbBackupMaxCountMin,
      max: fkDbBackupMaxCountMax,
    );
    if (value == null) return;
    await setFkDbBackupMaxCount(value);
    if (mounted) setState(() {});
  }

  Future<void> _backupNow() async {
    if (_dbBusy) return;
    setState(() => _dbBusy = true);
    final entry = await FkDbBackup.instance.backupNow(reason: 'manual');
    if (!mounted) return;
    setState(() => _dbBusy = false);
    defaultToast(
      context,
      entry == null
          ? context.l10n.tr('备份失败', en: 'Backup failed')
          : context.l10n.tr(
              '备份成功：${entry.name}',
              en: 'Backup created: ${entry.name}',
            ),
    );
  }

  Future<void> _openBackupList() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const DbBackupListScreen(),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openIdleRoundLog() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const IdleRoundLogScreen(),
      ),
    );
  }

  Future<void> _initializeDatabase() async {
    if (_dbBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.tr('初始化数据库', en: 'Initialize database')),
        content: Text(
          context.l10n.tr(
            '初始化会从当前缓存文件重建数据库并覆盖现有数据，是否继续？\n执行前会自动备份当前数据库。',
            en: 'Rebuilding the database from the current cache files will overwrite existing data. Continue?\nThe current database is backed up first.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.l10n.tr('取消', en: 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.l10n.tr('初始化', en: 'Initialize')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _dbBusy = true);
    try {
      final result = await FkDbInitService.initializeNow();
      if (!mounted) return;
      defaultToast(
        context,
        context.l10n.tr(
          '初始化完成：导入 ${result.imported} 条，跳过 ${result.skipped} 条',
          en: 'Initialized: imported ${result.imported}, skipped ${result.skipped}',
        ),
      );
    } catch (error) {
      if (!mounted) return;
      defaultToast(
        context,
        context.l10n.tr('初始化失败：$error', en: 'Initialization failed: $error'),
      );
    } finally {
      if (mounted) setState(() => _dbBusy = false);
    }
  }

  Widget _sectionHeader(String title) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('设置', en: 'Settings')),
        actions: const [FkCachePermissionButton()],
      ),
      body: ListView(
        children: [
          _sectionHeader(l10n.tr('缓存目录', en: 'Cache root')),
          cacheRootSetting(),
          const Divider(height: 1),
          fkCacheDebugSetting(),
          const Divider(height: 1),
          _sectionHeader(l10n.tr('存储', en: 'Storage')),
          ListTile(
            leading: const Icon(Icons.file_download_outlined),
            title: Text(l10n.tr('导入数据', en: 'Import data')),
            subtitle: Text(
              l10n.tr(
                '把所选目录下的全部文件导入到应用数据目录（覆盖同名文件）',
                en: 'Copy every file from the chosen folder into the app data directory (same names are overwritten)',
              ),
            ),
            onTap: _importCache,
          ),
          ListTile(
            leading: const Icon(Icons.file_upload_outlined),
            title: Text(l10n.tr('导出数据', en: 'Export data')),
            subtitle: Text(
              l10n.tr(
                '把全部缓存数据导出到所选目录（覆盖同名文件）',
                en: 'Copy all cache data into the chosen folder (same names are overwritten)',
              ),
            ),
            onTap: _exportCache,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: Text(l10n.tr('后台锁定间隔（秒）', en: 'Background lock delay (s)')),
            subtitle: Text(
              l10n.tr(
                '当前 ${currentLockBackgroundSeconds()} 秒',
                en: 'Currently ${currentLockBackgroundSeconds()} seconds',
              ),
            ),
            onTap: _editLockSeconds,
          ),
          const Divider(height: 1),
          _sectionHeader(l10n.tr('后台运行', en: 'Background')),
          ListTile(
            leading: const Icon(Icons.battery_saver_outlined),
            title: Text(
              l10n.tr('忽略电池优化', en: 'Ignore battery optimization'),
            ),
            subtitle: Text(
              _battery.ignoringOptimizations
                  ? l10n.tr(
                      '已允许后台运行，开启省电模式也会继续预加载',
                      en: 'Allowed; preloading keeps running even in battery saver',
                    )
                  : _battery.powerSaveMode
                      ? l10n.tr(
                          '当前开启了省电模式，系统会切断后台联网；点此允许后台运行',
                          en: 'Battery saver is on and blocks background network; tap to allow',
                        )
                      : l10n.tr(
                          '未加入白名单；开启省电模式后后台将无法下载，点此允许',
                          en: 'Not exempt yet; battery saver would block background downloads',
                        ),
            ),
            trailing: _battery.ignoringOptimizations
                ? const Icon(Icons.check_circle_outline, size: 20)
                : const Icon(Icons.chevron_right, size: 20),
            onTap: _openBatteryOptimization,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.notifications_outlined),
            title: Text(
              l10n.tr('通知标题', en: 'Notification title'),
            ),
            subtitle: Text(
              l10n.tr(
                '空闲任务运行时的前台通知标题（当前「${idleKeepAliveTitle()}」）',
                en: 'Foreground notification title while the idle task runs in the background (currently "${idleKeepAliveTitle()}")',
              ),
            ),
            onTap: _editKeepAliveTitle,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.notes_outlined),
            title: Text(
              l10n.tr('通知详情文字', en: 'Notification text'),
            ),
            subtitle: Text(
              l10n.tr(
                '空闲任务前台通知的第二行文字（当前「${idleKeepAliveContent()}」）',
                en: 'Second line of the idle-task notification (currently "${idleKeepAliveContent()}")',
              ),
            ),
            onTap: _editKeepAliveContent,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.history_outlined),
            title: Text(
              l10n.tr('空闲任务日志', en: 'Idle task log'),
            ),
            subtitle: Text(
              l10n.tr(
                '查看每轮空闲任务的开始/结束时间与下载统计',
                en: 'Start/end time and download stats of every idle round',
              ),
            ),
            onTap: _openIdleRoundLog,
          ),
          const Divider(height: 1),
          _sectionHeader(l10n.tr('列表预加载', en: 'List preload')),
          ListTile(
            leading: const Icon(Icons.layers_outlined),
            title: Text(l10n.tr('列表预加载页数', en: 'Preload page count')),
            subtitle: Text(
              l10n.tr(
                '每次预加载连续抓取的页数（当前 ${currentFkPreloadPages()}）',
                en: 'Pages fetched per preload run (currently ${currentFkPreloadPages()})',
              ),
            ),
            onTap: _editPages,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: Text(l10n.tr('接口预加载间隔（秒）', en: 'Preload interval (s)')),
            subtitle: Text(
              l10n.tr(
                '成功后等待多久再抓下一页（当前 ${currentFkPreloadIntervalSeconds()} 秒）',
                en: 'Delay before the next page (currently ${currentFkPreloadIntervalSeconds()}s)',
              ),
            ),
            onTap: _editInterval,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.replay_outlined),
            title: Text(l10n.tr('失败重试间隔（秒）', en: 'Retry interval (s)')),
            subtitle: Text(
              l10n.tr(
                '请求失败后等待多久重试（当前 ${currentFkPreloadRetryIntervalSeconds()} 秒）',
                en: 'Delay before retrying a failed request (currently ${currentFkPreloadRetryIntervalSeconds()}s)',
              ),
            ),
            onTap: _editRetryInterval,
          ),
          const Divider(height: 1),
          _sectionHeader(l10n.tr('图片', en: 'Images')),
          ListTile(
            leading: const Icon(Icons.image_outlined),
            title: Text(l10n.tr('图片预加载并发数', en: 'Image preload concurrency')),
            subtitle: Text(
              l10n.tr(
                '列表封面后台缓存的并发数量（当前 ${currentFkPreloadImageConcurrency()}）',
                en: 'Parallel list-cover downloads (currently ${currentFkPreloadImageConcurrency()})',
              ),
            ),
            onTap: _editConcurrency,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.replay_outlined),
            title: Text(l10n.tr('图片预加载重试次数', en: 'Image preload retries')),
            subtitle: Text(
              l10n.tr(
                '封面下载失败后的重试次数（当前 ${currentFkPreloadImageRetries()}）',
                en: 'Retries after a failed cover download (currently ${currentFkPreloadImageRetries()})',
              ),
            ),
            onTap: _editRetries,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.hourglass_bottom),
            title: Text(
              l10n.tr('空闲任务计算并发数', en: 'Idle scan concurrency'),
            ),
            subtitle: Text(
              l10n.tr(
                '同时扫描/统计的收藏数量（当前 ${currentFkIdleScanConcurrency()}）',
                en: 'Favorites scanned in parallel (currently ${currentFkIdleScanConcurrency()})',
              ),
            ),
            onTap: _editIdleScanConcurrency,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.view_module_outlined),
            title: Text(l10n.tr('中图每行数量', en: 'Medium images per row')),
            subtitle: Text(
              l10n.tr(
                '中图模式下每行显示的图片数（当前 ${currentDetailMediumColumns()}）',
                en: 'Images per row in medium mode (currently ${currentDetailMediumColumns()})',
              ),
            ),
            onTap: _editMediumColumns,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.grid_view),
            title: Text(l10n.tr('小图每行数量', en: 'Small images per row')),
            subtitle: Text(
              l10n.tr(
                '小图模式下每行显示的图片数（当前 ${currentDetailSmallColumns()}）',
                en: 'Images per row in small mode (currently ${currentDetailSmallColumns()})',
              ),
            ),
            onTap: _editSmallColumns,
          ),
          const Divider(height: 1),
          _sectionHeader(l10n.tr('首页标签', en: 'Home tags')),
          ListTile(
            leading: const Icon(Icons.sell_outlined),
            title: Text(
              l10n.tr('自定义标签插入位置', en: 'Custom tag insertion position'),
            ),
            subtitle: Text(
              l10n.tr(
                '插在第几个系统分类之前（当前 ${currentMyTagInsertIndex()}；0=第一个分类前，1=第二个分类前）',
                en: 'Insert before which system category (currently ${currentMyTagInsertIndex()}; 0=before first, 1=before second)',
              ),
            ),
            onTap: _editMyTagInsertIndex,
          ),
          const Divider(height: 1),
          _sectionHeader(l10n.tr('数据库', en: 'Database')),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: Text(l10n.tr('定时备份间隔', en: 'Backup interval')),
            subtitle: Text(
              l10n.tr(
                '每 ${currentFkDbBackupIntervalMinutes()} 分钟备份一次数据库',
                en: 'Back up the database every ${currentFkDbBackupIntervalMinutes()} minutes',
              ),
            ),
            onTap: _editDbInterval,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: Text(l10n.tr('备份数量上限', en: 'Backup count limit')),
            subtitle: Text(
              l10n.tr(
                '保留 ${currentFkDbBackupMaxCount()} 个备份，超限先删无效再删最旧',
                en: 'Keep ${currentFkDbBackupMaxCount()} backups; invalid ones are removed first, then the oldest',
              ),
            ),
            onTap: _editDbMaxCount,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.backup_outlined),
            title: Text(l10n.tr('立即备份', en: 'Back up now')),
            subtitle: Text(
              l10n.tr(
                '生成并校验当前数据库的备份',
                en: 'Create and verify a backup of the current database',
              ),
            ),
            trailing: _dbBusy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : null,
            enabled: !_dbBusy,
            onTap: _backupNow,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.restore_outlined),
            title: Text(l10n.tr('数据库备份列表', en: 'Database backups')),
            subtitle: Text(
              l10n.tr(
                '查看备份并恢复所选备份',
                en: 'Browse backups and restore a selected backup',
              ),
            ),
            enabled: !_dbBusy,
            onTap: _openBackupList,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.auto_awesome_outlined),
            title: Text(l10n.tr('初始化数据库', en: 'Initialize database')),
            subtitle: Text(
              l10n.tr(
                '从当前缓存文件重建数据库（执行前自动备份）',
                en: 'Rebuild the database from the current cache files (backup first)',
              ),
            ),
            enabled: !_dbBusy,
            onTap: _initializeDatabase,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
