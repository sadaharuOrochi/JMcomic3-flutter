import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/app_font_size.dart';
import 'package:jmcomic3/configs/app_locale.dart';
import 'package:jmcomic3/configs/app_orientation.dart';
import 'package:jmcomic3/configs/fk_cache_debug.dart';
import 'package:jmcomic3/configs/fk_cache_root_setting.dart';
import 'package:jmcomic3/screens/components/network_api_host_setting.dart';
import 'package:jmcomic3/screens/components/network_cdn_host_setting.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/download_export_selection_screen.dart';

import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/screens/components/feedback.dart';
import 'package:jmcomic3/screens/components/login_agreement.dart';

import '../basic/web_dav_sync.dart';
import '../configs/Authentication.dart';
import 'components/android_display_mode_setting.dart';
import '../configs/categories_sort.dart';
import '../configs/display_jmcode.dart';
import '../configs/download_and_export_to.dart';
import '../configs/disable_recommend_content.dart';
import '../configs/export_rename.dart';
import '../configs/ignore_upgrade_pop.dart';
import '../configs/ignore_view_log.dart';
import '../configs/is_pro.dart';
import '../configs/login.dart';
import '../configs/no_animation.dart';
import '../configs/proxy.dart';
import '../configs/search_title_words.dart';
import '../configs/theme.dart';
import '../configs/two_page_direction.dart';
import '../configs/using_right_click_pop.dart';

// Update checks are disabled in this build.
import '../configs/volume_key_control.dart';
import '../configs/web_dav_password.dart';
import '../configs/web_dav_sync_switch.dart';
import '../configs/web_dav_url.dart';
import '../configs/web_dav_username.dart';
import 'init_screen.dart';
import 'components/right_click_pop.dart';
import 'image_cache_screen.dart';
import 'reader/reader_quiet_mode_setting.dart';
import 'runtime_log_screen.dart';
import 'tag_block_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() {
    return _SettingsState();
  }
}

class _SettingsState extends State<SettingsScreen> {
  bool _clearingAccount = false;

  Future<void> _clearAccount() async {
    if (_clearingAccount) return;
    final l10n = context.l10n;
    final route = ModalRoute.of(context);
    setState(() => _clearingAccount = true);
    try {
      if (!await confirmDialog(
        context,
        l10n.clearAccount,
        l10n.clearAccountConfirm,
      )) {
        return;
      }
      await logout();
      if (!mounted || route?.isCurrent != true) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const InitScreen()),
        (route) => false,
      );
    } catch (_) {
      if (mounted && route?.isCurrent == true) {
        defaultToast(
          context,
          l10n.tr('清除账号失败，请重试', en: 'Unable to clear the account. Retry.'),
        );
      }
    } finally {
      if (mounted) setState(() => _clearingAccount = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return rightClickPop(child: buildScreen(context), context: context);
  }

  Widget _subHeader(BuildContext context, String label) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget buildScreen(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final groupSurface = theme.brightness == Brightness.dark
        ? scheme.surfaceContainerLow
        : scheme.surfaceContainerLowest;
    final borderColor = scheme.outlineVariant.withValues(alpha: .75);

    Widget section({
      required IconData icon,
      required String title,
      required String summary,
      required List<Widget> children,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: groupSurface,
        shape: wide
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: borderColor),
              )
            : Border.symmetric(
                horizontal: BorderSide(color: borderColor, width: .7),
              ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          minTileHeight: 56,
          leading: Icon(icon, size: 22, color: scheme.primary),
          title: Text(title, style: theme.textTheme.titleSmall),
          subtitle: Text(
            summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
          children: children,
        ),
      ),
    );

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Theme(
              data: theme.copyWith(
                listTileTheme: theme.listTileTheme.copyWith(
                  minTileHeight: 48,
                  minVerticalPadding: 8,
                  minLeadingWidth: 24,
                  horizontalTitleGap: 12,
                  titleAlignment: ListTileTitleAlignment.center,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                expansionTileTheme: theme.expansionTileTheme.copyWith(
                  tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                  childrenPadding: const EdgeInsets.only(bottom: 6),
                  shape: const Border(),
                  collapsedShape: const Border(),
                ),
                dividerTheme: theme.dividerTheme.copyWith(space: 6),
              ),
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(vertical: wide ? 14 : 8),
                child: Column(
                  children: [
                    section(
                      icon: Icons.palette_outlined,
                      title: l10n.tr('外观与显示', en: 'Appearance & Display'),
                      summary: l10n.tr(
                        '主题 · 语言 · 屏幕与字号',
                        en: 'Theme · Language · Display & font',
                      ),
                      children: [
                        themeSetting(context),
                        appLocaleSetting(context),
                        androidDisplayModeSetting(),
                        appOrientationWidget(),
                        categoriesSortSetting(context),
                        ...fontSizeAdjustSettings(),
                      ],
                    ),
                    section(
                      icon: Icons.manage_accounts_outlined,
                      title: l10n.sectionUserNetwork,
                      summary: l10n.tr(
                        '线路分流 · 代理 · 收藏夹 · 屏蔽标签',
                        en: 'Routes · Proxy · Folders · Blocked tags',
                      ),
                      children: [
                        _subHeader(context, l10n.tr('网络连接', en: 'Network')),
                        apiHostSetting(),
                        cdnHostSetting(),
                        proxySetting(),
                        _subHeader(context, l10n.tr('账号偏好', en: 'Account')),
                        createFavoriteFolderItemTile(context),
                        deleteFavoriteFolderItemTile(context),
                        renameFavoriteFolderItemTile(context),
                        ListTile(
                          title: Text(l10n.tr('标签屏蔽', en: 'Blocked tags')),
                          subtitle: Text(
                            l10n.tr(
                              '账号内容偏好 · 修改次数受限',
                              en: 'Account preferences · limited changes',
                            ),
                          ),
                          trailing: const Icon(Icons.chevron_right, size: 20),
                          onTap: () async {
                            if (await ensureJwtAccess(
                                  context,
                                  feature: l10n.tr('标签屏蔽', en: 'Blocked tags'),
                                ) &&
                                context.mounted) {
                              await Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const TagBlockScreen(),
                                ),
                              );
                            }
                          },
                        ),
                        const Divider(),
                        ListTile(
                          enabled: !_clearingAccount,
                          onTap: _clearingAccount ? null : _clearAccount,
                          title: Text(
                            l10n.clearAccount,
                            style: TextStyle(color: scheme.error),
                          ),
                          subtitle: _clearingAccount
                              ? Text(l10n.tr('处理中…', en: 'Processing…'))
                              : null,
                        ),
                      ],
                    ),
                    section(
                      icon: Icons.menu_book_outlined,
                      title: l10n.sectionReading,
                      summary: l10n.tr(
                        '沉浸阅读 · 翻页操控 · 浏览记录',
                        en: 'Immersive · Controls · Reading history',
                      ),
                      children: [
                        const ReaderQuietModeSetting(),
                        volumeKeyControlSetting(),
                        noAnimationSetting(),
                        twoGalleryDirectionSetting(context),
                        const Divider(),
                        ignoreVewLogSetting(),
                        searchTitleWordsSetting(),
                        usingRightClickPopSetting(),
                      ],
                    ),
                    section(
                      icon: Icons.sync_outlined,
                      title: l10n.sectionSync,
                      summary: l10n.tr(
                        'WebDAV 配置与跨设备同步',
                        en: 'WebDAV server & cross-device sync',
                      ),
                      children: [
                        webDavSyncSwitchSetting(),
                        webDavUrlSetting(),
                        webDavUserNameSetting(),
                        webDavPasswordSetting(),
                        const Divider(),
                        webDavSyncClick(context),
                        webDavSyncUploadClick(context),
                        webDavSyncDownloadClick(context),
                      ],
                    ),
                    section(
                      icon: Icons.download_outlined,
                      title: l10n.tr('下载与导出', en: 'Downloads & Export'),
                      summary: l10n.tr(
                        '保存路径 · 导出命名 · JM 编号',
                        en: 'Storage path · Export naming · JM code',
                      ),
                      children: [
                        downloadAndExportToSetting(),
                        exportRenameSetting(),
                        displayJmcodeSetting(),
                        ListTile(
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (c) =>
                                    const DownloadExportSelectionScreen.includingIncomplete(),
                              ),
                            );
                          },
                          title: Text(l10n.exportIncomplete),
                          trailing: const Icon(Icons.chevron_right, size: 20),
                        ),
                      ],
                    ),
                    section(
                      icon: Icons.tune_outlined,
                      title: l10n.sectionSystemApp,
                      summary: l10n.tr(
                        '缓存主目录 · 缓存清理 · 日志 · 应用锁 · 更新与协议',
                        en: 'Cache root · Cache · Logs · App lock · Updates & terms',
                      ),
                      children: [
                        cacheRootSetting(),
                        const Divider(),
                        fkCacheDebugSetting(),
                        const Divider(),
                        ListTile(
                          title: Text(l10n.tr('图片缓存', en: 'Image cache')),
                          trailing: const Icon(Icons.chevron_right, size: 20),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const ImageCacheScreen(),
                            ),
                          ),
                        ),
                        ListTile(
                          title: Text(l10n.tr('运行日志', en: 'Runtime log')),
                          trailing: const Icon(Icons.chevron_right, size: 20),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const RuntimeLogScreen(),
                            ),
                          ),
                        ),
                        authenticationSetting(),
                        if (hasProAccess) ...[
                          const Divider(),
                          // Update checks are disabled in this build.
                          ignoreUpgradePopSetting(),
                        ],
                        const Divider(),
                        disableRecommendContentSetting(),
                        userAgreementSetting(context),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
