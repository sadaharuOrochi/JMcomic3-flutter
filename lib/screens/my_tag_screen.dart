import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/fk_ext/local/fk_my_tags.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/screens/components/feedback.dart';

/// Edit the user-maintained MY_TAG list shown before the real categories.
class MyTagScreen extends StatefulWidget {
  const MyTagScreen({super.key});

  @override
  State<MyTagScreen> createState() => _MyTagScreenState();
}

class _MyTagScreenState extends State<MyTagScreen> {
  @override
  void initState() {
    super.initState();
    // Retry in case the startup read happened before the cache root was ready.
    unawaited(FkMyTags.instance.init());
  }

  Future<void> _add() async {
    final l10n = context.l10n;
    final value = await displayTextInputDialog(
      context,
      title: l10n.tr('添加自定义标签', en: 'Add custom tag'),
      hint: l10n.tr('标签名称（搜索关键词）', en: 'Tag (search keyword)'),
    );
    if (value == null || value.trim().isEmpty) {
      return;
    }
    await FkMyTags.instance.add(value.trim());
  }

  Future<void> _rename(String tag) async {
    final l10n = context.l10n;
    final value = await displayTextInputDialog(
      context,
      title: l10n.tr('重命名标签', en: 'Rename tag'),
      src: tag,
      hint: l10n.tr('标签名称（搜索关键词）', en: 'Tag (search keyword)'),
    );
    if (value == null || value.trim().isEmpty || value.trim() == tag) {
      return;
    }
    await FkMyTags.instance.rename(tag, value.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('标签管理', en: 'Tag management')),
        actions: [
          IconButton(
            tooltip: l10n.tr('添加标签', en: 'Add tag'),
            onPressed: _add,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: FkMyTags.instance.revision,
        builder: (context, _, _) {
          final tags = FkMyTags.instance.all;
          if (tags.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n.tr(
                    '还没有自定义标签。\n添加后会在首页分类栏最前面显示，点击即按该标签搜索。',
                    en: 'No custom tags yet.\nThey appear first on the browse page and run a search when tapped.',
                  ),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            );
          }
          return ListView.separated(
            itemCount: tags.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final tag = tags[index];
              return ListTile(
                leading: const Icon(Icons.sell_outlined),
                title: Text(tag),
                subtitle: Text(
                  l10n.tr('点击进入标签搜索', en: 'Tap to search this tag'),
                ),
                onTap: () => _rename(tag),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: l10n.tr('重命名', en: 'Rename'),
                      onPressed: () => _rename(tag),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                    IconButton(
                      tooltip: l10n.tr('删除', en: 'Delete'),
                      onPressed: () async {
                        await FkMyTags.instance.remove(tag);
                        if (context.mounted) {
                          defaultToast(
                            context,
                            l10n.tr('已删除', en: 'Deleted'),
                          );
                        }
                      },
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
