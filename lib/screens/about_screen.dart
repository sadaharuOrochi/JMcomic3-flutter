import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/configs/versions.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'components/right_click_pop.dart';
import 'components/update_dialog.dart';
import 'components/jm_logo.dart';

class AboutScreen extends StatefulWidget {
  const AboutScreen({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() {
    return _AboutState();
  }
}

class _AboutState extends State<AboutScreen> {
  @override
  void initState() {
    super.initState();
    versionEvent.subscribe(_refreshVersion);
    // Update checks are disabled in this build.
  }

  void _refreshVersion(_) {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    versionEvent.unsubscribe(_refreshVersion);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return rightClickPop(child: buildScreen(context), context: context);
  }

  Widget buildScreen(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.about)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              children: [
                _buildLogo(),
                const SizedBox(height: 12),
                const Divider(height: 24),
                _buildVersionText(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLogo() {
    final theme = Theme.of(context);
    return Row(
      children: [
        const JmLogo(size: 48),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('JMComic3', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                context.l10n.currentVersionLabel(currentVersion()),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildVersionText() {
    final info = latestVersionInfo();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.l10n.updateContent,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        ReleaseNotes(
          body: info != null && info.trim().isNotEmpty
              ? info
              : context.l10n.updateContentUnavailable,
        ),
      ],
    );
  }
}
