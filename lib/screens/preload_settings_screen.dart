import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/app_lock.dart';
import 'package:jmcomic3/configs/detail_image_columns.dart';
import 'package:jmcomic3/configs/fk_cache_root.dart';
import 'package:jmcomic3/configs/fk_preload_settings.dart';
import 'package:jmcomic3/fk_ext/data/fk_data_cache.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_disk.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/screens/components/file_actions.dart';

class PreloadSettingsScreen extends StatefulWidget {
  const PreloadSettingsScreen({super.key});

  @override
  State<PreloadSettingsScreen> createState() => _PreloadSettingsScreenState();
}

class _PreloadSettingsScreenState extends State<PreloadSettingsScreen> {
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

  Future<void> _chooseLockMode() async {
    final l10n = context.l10n;
    final resumeCheck = l10n.tr(
      '激活时检查（后台超时才锁定）',
      en: 'Check on resume (lock after timeout)',
    );
    final backgroundLock = l10n.tr(
      '切后台立即锁定（超时内返回自动解锁）',
      en: 'Lock on background (auto-unlock within timeout)',
    );
    final choice = await chooseListDialog(
      context,
      values: [resumeCheck, backgroundLock],
      title: l10n.tr('锁定方式', en: 'Lock mode'),
    );
    if (choice == null) return;
    await setLockMode(
      choice == backgroundLock ? lockModeBackground : lockModeResumeCheck,
    );
    if (mounted) setState(() {});
  }

  Future<void> _chooseDetailColumns() async {
    final l10n = context.l10n;
    final large = l10n.tr('大图（每行 1 张）', en: 'Large (1 per row)');
    final medium = l10n.tr('中图（每行 3 张）', en: 'Medium (3 per row)');
    final small = l10n.tr('小图（每行 5 张）', en: 'Small (5 per row)');
    final choice = await chooseListDialog(
      context,
      values: [large, medium, small],
      title: l10n.tr('详情图片大小', en: 'Detail image size'),
    );
    if (choice == null) return;
    final columns = choice == large
        ? 1
        : choice == small
        ? 5
        : 3;
    await setDetailImageColumns(columns);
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

  Future<void> _chooseCacheRoot() async {
    final l10n = context.l10n;
    final chooseNew = l10n.tr('选择新位置', en: 'Choose new location');
    final useDefault = l10n.tr('使用默认目录', en: 'Use default directory');
    final choice = await chooseListDialog(
      context,
      values: [chooseNew, useDefault],
      title: l10n.tr('缓存主目录', en: 'Cache root directory'),
    );
    if (choice == null || !mounted) return;
    String path;
    if (choice == useDefault) {
      path = '';
    } else {
      if (!await androidMangeStorageRequest()) {
        if (mounted) {
          defaultToast(
            context,
            l10n.tr('文件访问权限被拒绝', en: 'File access was denied'),
          );
        }
        return;
      }
      if (!mounted) return;
      final selected = await chooseFolder(context);
      if (selected == null || !mounted) return;
      path = selected;
    }
    await setFkCacheRoot(path);
    // Make every cached store re-resolve its directory immediately.
    FkListDisk.resetAll();
    FkImageCache.instance.resetRoot();
    FkDataCache.instance.resetRoot();
    if (mounted) {
      setState(() {});
      defaultToast(
        context,
        path.isEmpty
            ? l10n.tr('已恢复默认缓存目录', en: 'Default cache directory restored')
            : l10n.tr('缓存目录已更新', en: 'Cache directory updated'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('设置', en: 'Settings'))),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(l10n.tr('缓存主目录', en: 'Cache root directory')),
            subtitle: Text(
              hasCustomFkCacheRoot()
                  ? currentFkCacheRoot()
                  : l10n.tr(
                      '默认目录（/storage/emulated/0/-/JMC）',
                      en: 'Default directory (/storage/emulated/0/-/JMC)',
                    ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: _chooseCacheRoot,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: Text(l10n.tr('应用锁', en: 'App lock')),
            subtitle: Text(
              l10n.tr(
                '启动时和切到后台超过间隔后显示锁定页',
                en: 'Show the lock screen on launch and after the background delay',
              ),
            ),
            trailing: Switch(
              value: currentAppLockEnabled(),
              onChanged: (value) async {
                await setAppLockEnabled(value);
                if (mounted) setState(() {});
              },
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.lock_clock_outlined),
            title: Text(l10n.tr('锁定方式', en: 'Lock mode')),
            subtitle: Text(
              currentLockMode() == lockModeBackground
                  ? l10n.tr(
                      '切到后台立即锁定，超时内回来自动解锁',
                      en: 'Locks on background; auto-unlocks if back within timeout',
                    )
                  : l10n.tr(
                      '回到前台时检查后台时长，超过间隔才锁定',
                      en: 'Checks background time on resume; locks after timeout',
                    ),
            ),
            onTap: _chooseLockMode,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: Text(
              l10n.tr('后台锁定间隔（秒）', en: 'Background lock delay (s)'),
            ),
            subtitle: Text(
              l10n.tr(
                '当前 ${currentLockBackgroundSeconds()} 秒',
                en: 'Currently ${currentLockBackgroundSeconds()} seconds',
              ),
            ),
            onTap: _editLockSeconds,
          ),
          const Divider(height: 1),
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
            leading: const Icon(Icons.image_outlined),
            title: Text(
              l10n.tr('图片预加载并发数', en: 'Image preload concurrency'),
            ),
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
            title: Text(
              l10n.tr('图片预加载重试次数', en: 'Image preload retries'),
            ),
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
            leading: const Icon(Icons.grid_view_outlined),
            title: Text(l10n.tr('详情图片大小', en: 'Detail image size')),
            subtitle: Text(
              currentDetailImageColumns() == 1
                  ? l10n.tr('大图（每行 1 张）', en: 'Large (1 per row)')
                  : currentDetailImageColumns() == 5
                  ? l10n.tr('小图（每行 5 张）', en: 'Small (5 per row)')
                  : l10n.tr('中图（每行 3 张）', en: 'Medium (3 per row)'),
            ),
            onTap: _chooseDetailColumns,
          ),
        ],
      ),
    );
  }
}
