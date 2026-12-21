import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/fk_ext/images/fk_idle_backfill.dart';
import 'package:jmcomic3/fk_ext/list_cache/fk_list_cache.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'fk_task_manager.dart';

/// Nav-bar entry for the task manager. A small dot marks a running preload or
/// idle task.
class FkTaskManagerButton extends StatelessWidget {
  const FkTaskManagerButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: Listenable.merge([
        FkTaskManager.instance.revision,
        FkIdleBackfill.instance.revision,
        FkListCache.instance.revision,
      ]),
      builder: (context, _) {
        final busy =
            FkTaskManager.instance.preloadBusy ||
            FkIdleBackfill.instance.runningNow ||
            FkIdleBackfill.instance.waitingNow;
        return IconButton(
          tooltip: context.l10n.tr('任务管理', en: 'Task manager'),
          onPressed: onPressed,
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              const Icon(Icons.pending_actions),
              if (busy)
                Positioned(
                  right: -1,
                  top: -1,
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
