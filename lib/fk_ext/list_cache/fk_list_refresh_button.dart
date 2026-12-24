import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'fk_list_cache.dart';
import 'fk_list_identity.dart';

/// Nav-bar refresh icon shown when an update check found new rows for
/// [identity]. Tapping it reloads the list's first page; the icon disappears
/// once the list was refreshed, so the task manager is not needed for this.
class FkListRefreshButton extends StatelessWidget {
  const FkListRefreshButton({
    super.key,
    required this.identity,
    required this.onRefresh,
  });

  final FkListIdentity identity;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: FkListCache.instance.revision,
      builder: (context, _) {
        if (!FkListCache.instance.hasPendingUpdate(identity)) {
          return const SizedBox.shrink();
        }
        return IconButton(
          tooltip: context.l10n.tr(
            '列表有新数据，刷新列表',
            en: 'New data available; refresh list',
          ),
          onPressed: () => unawaited(onRefresh()),
          icon: const Icon(Icons.refresh),
        );
      },
    );
  }
}
