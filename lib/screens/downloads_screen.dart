import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/fk_ext/images/fk_image_cache.dart';
import 'package:jmcomic3/fk_ext/local/fk_download_cache.dart';
import 'package:jmcomic3/fk_ext/local/fk_download_order.dart';
import 'package:jmcomic3/configs/download_thread_count.dart';
import 'package:jmcomic3/configs/download_and_export_to.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/content_loading.dart';
import 'package:jmcomic3/screens/download_import_screen.dart';

import 'comic_info_screen.dart';
import 'components/comic_download_card.dart';
import 'components/download_polling.dart';
import 'components/right_click_pop.dart';
import 'download_export_selection_screen.dart';

enum _DownloadsAction { export, concurrency, refresh }

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends DownloadPollingState<DownloadsScreen> {
  bool _loading = true;
  bool _loadingDownloads = false;
  bool _refreshAfterPending = false;
  List<DownloadAlbum> _downloads = [];
  String? _downloadDirectory;
  String? _directoryError;
  String? _loadError;

  Future<void> _loadDirectory() async {
    try {
      final directory = await methods.getEffectiveDownloadDir();
      if (!mounted) return;
      setState(() {
        _downloadDirectory = directory;
        _directoryError = null;
      });
    } catch (error) {
      if (mounted) setState(() => _directoryError = '$error');
    }
  }

  void _setState(_) {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _load({bool showLoading = false}) async {
    if (_loadingDownloads) {
      _refreshAfterPending = true;
      return;
    }
    stopDownloadPolling();
    _loadingDownloads = true;
    if (showLoading && mounted) {
      setState(() {
        _loading = true;
      });
    }
    try {
      // Show the local snapshot immediately; the backend refresh continues in
      // the background and only replaces it when it answers.
      if (_downloads.isEmpty) {
        final cached = await FkDownloadCache.instance.read();
        if (cached.isNotEmpty && mounted && !_refreshAfterPending) {
          final sorted = await FkDownloadOrder.instance.sort(cached);
          if (mounted && !_refreshAfterPending) {
            setState(() {
              _downloads = sorted;
              _loading = false;
              _loadError = null;
            });
          }
        }
      }
      final downloads = await FkDownloadOrder.instance.sort(
        await methods.allDownloads(),
      );
      if (!mounted || _refreshAfterPending) {
        return;
      }
      setState(() {
        _downloads = downloads;
        _loadError = null;
        _loading = false;
      });
      unawaited(FkDownloadCache.instance.write(downloads));
      // Mirror completed downloads into the public image cache in the
      // background; it never blocks this list.
      unawaited(FkImageCache.instance.mirrorDownloadedAlbums(downloads));
    } catch (error) {
      if (mounted && !_refreshAfterPending) {
        setState(() {
          if (_downloads.isEmpty) {
            _loadError = '$error';
          }
          _loading = false;
        });
      }
    } finally {
      _loadingDownloads = false;
      final refreshAgain = _refreshAfterPending;
      _refreshAfterPending = false;
      if (mounted) {
        if (refreshAgain && downloadScreenVisible) {
          // A return/action during the read needs a snapshot taken afterward.
          _load(showLoading: showLoading);
        } else {
          if (showLoading && _loading) {
            setState(() {
              _loading = false;
            });
          }
          _syncAutoRefresh();
        }
      }
    }
  }

  void _syncAutoRefresh() {
    scheduleDownloadPolling(_downloads.any((e) => e.shouldAutoRefreshStatus));
  }

  @override
  void refreshDownloadStatus() => _load();

  @override
  void initState() {
    super.initState();
    downloadThreadCountEvent.subscribe(_setState);
    _load(showLoading: true);
    _loadDirectory();
  }

  @override
  void dispose() {
    downloadThreadCountEvent.unsubscribe(_setState);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return rightClickPop(child: buildScreen(context), context: context);
  }

  Widget buildScreen(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.downloads),
        actions: [
          importButton(),
          PopupMenuButton<_DownloadsAction>(
            tooltip: l10n.tr('更多下载操作', en: 'More download options'),
            icon: const Icon(Icons.more_vert),
            onSelected: _toolbarAction,
            itemBuilder: (context) => [
              _toolbarMenuItem(
                _DownloadsAction.export,
                Icons.ios_share,
                l10n.tr('导出下载', en: 'Export downloads'),
              ),
              _toolbarMenuItem(
                _DownloadsAction.concurrency,
                Icons.tune,
                l10n.tr(
                  '并发下载：$downloadThreadCount',
                  en: 'Concurrent downloads: $downloadThreadCount',
                ),
              ),
              _toolbarMenuItem(
                _DownloadsAction.refresh,
                Icons.refresh,
                l10n.tr('刷新下载状态', en: 'Refresh download status'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              children: [
                Container(
                  margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                  padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant
                          .withValues(alpha: .7),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        size: 20,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.tr(
                                '新下载保存到',
                                en: 'New downloads are saved to',
                              ),
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                            if (_directoryError != null)
                              Text(
                                l10n.tr(
                                  '无法读取下载目录：$_directoryError',
                                  en: 'Could not read download directory: $_directoryError',
                                ),
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              )
                            else
                              SelectableText(
                                _downloadDirectory ?? l10n.loading,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: _directoryError != null
                            ? l10n.tr('重试', en: 'Retry')
                            : l10n.tr('更改目录', en: 'Change directory'),
                        onPressed: () async {
                          if (_directoryError == null) {
                            await chooseDownloadDirectory(context);
                          }
                          if (mounted) await _loadDirectory();
                        },
                        icon: Icon(
                          _directoryError != null
                              ? Icons.refresh
                              : Icons.edit_outlined,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_loadError != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline,
                          color: Theme.of(context).colorScheme.error,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.tr('无法加载下载列表', en: 'Could not load downloads'),
                          ),
                        ),
                        IconButton(
                          tooltip: l10n.tr('重试', en: 'Retry'),
                          onPressed: () =>
                              _load(showLoading: _downloads.isEmpty),
                          icon: const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                  ),
                Expanded(child: _body()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading && _downloads.isEmpty) {
      return ContentLoading(label: context.l10n.loading);
    }
    if (_downloads.isEmpty && _loadError == null) {
      final scheme = Theme.of(context).colorScheme;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.download_for_offline_outlined,
                size: 36,
                color: scheme.onSurfaceVariant.withValues(alpha: .6),
              ),
              const SizedBox(height: 12),
              Text(
                context.l10n.tr(
                  '暂无下载，可从漫画详情添加或导入已有备份。',
                  en: 'No downloads yet. Add chapters from comic details or import a backup.',
                ),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return _listView();
  }

  Widget _listView() {
    // 下载记录可能长期累积；列表页只构建可见卡片，避免进入页面时一次性创建全部 Widget。
    return ListView.builder(
      itemCount: _downloads.length,
      itemBuilder: (context, index) {
        final download = _downloads[index];
        return GestureDetector(
          key: Key("DOWNLOAD:${download.id}"),
          onTap: () => _openDownload(download),
          onLongPress: () => _chooseDownloadAction(download),
          onSecondaryTap: () => _chooseDownloadAction(download),
          child: ComicDownloadCard(
            download,
            onActions: download.isDeleting
                ? null
                : () => _chooseDownloadAction(download),
          ),
        );
      },
    );
  }

  Future<void> _openDownload(DownloadAlbum download) async {
    if (download.dlStatus == 3) {
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (BuildContext context) {
          return ComicInfoScreen(
            download.id,
            ComicBasic(
              id: download.id,
              author: download.author,
              description: download.description,
              name: download.name,
              image: '',
            ),
          );
        },
      ),
    );
    if (!mounted) {
      return;
    }
    _load();
  }

  Future<void> _chooseDownloadAction(DownloadAlbum download) async {
    final deleteLabel = context.l10n.delete;
    final pauseLabel = context.l10n.tr('暂停下载', en: 'Pause download');
    final resumeLabel = context.l10n.tr('继续下载', en: 'Resume download');
    final chooseTitle = context.l10n.choose;
    final action = await chooseListDialog(
      context,
      values: [
        if (download.isQueuedOrDownloading) pauseLabel,
        if (download.isPaused || download.isFailed) resumeLabel,
        deleteLabel,
      ],
      title: chooseTitle,
    );
    if (!mounted || action == null) {
      return;
    }
    try {
      if (action == pauseLabel) {
        await methods.pauseDownload(download.id);
      } else if (action == resumeLabel) {
        await methods.resumeDownload(
          download.id,
          locale: Localizations.localeOf(context).languageCode,
        );
      } else if (action == deleteLabel) {
        await methods.deleteDownload(download.id);
      }
      if (mounted) await _load(showLoading: _downloads.isEmpty);
    } catch (error) {
      if (mounted) defaultToast(context, '$error');
    }
  }

  Widget importButton() {
    return IconButton(
      tooltip: context.l10n.tr('导入下载', en: 'Import downloads'),
      onPressed: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (context) => const DownloadImportScreen()),
        );
        if (!mounted) {
          return;
        }
        _load(showLoading: _downloads.isEmpty);
      },
      icon: const Icon(Icons.move_to_inbox_outlined),
    );
  }

  PopupMenuItem<_DownloadsAction> _toolbarMenuItem(
    _DownloadsAction action,
    IconData icon,
    String label,
  ) {
    return PopupMenuItem(
      value: action,
      height: 48,
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Expanded(child: Text(label)),
        ],
      ),
    );
  }

  Future<void> _toolbarAction(_DownloadsAction action) async {
    try {
      switch (action) {
        case _DownloadsAction.export:
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) =>
                  const DownloadExportSelectionScreen.completed(),
            ),
          );
          break;
        case _DownloadsAction.concurrency:
          await chooseDownloadThread(context);
          break;
        case _DownloadsAction.refresh:
          await methods.renewAllDownloads(
            locale: Localizations.localeOf(context).languageCode,
          );
          break;
      }
      if (mounted) await _load(showLoading: _downloads.isEmpty);
    } catch (error) {
      if (mounted) defaultToast(context, '$error');
    }
  }
}
