import 'dart:convert';

import 'package:event/event.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/basic/trusted_updates.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'int_property.dart';

const releasePageUrl = officialReleasePage;
const _propertyName = 'checkVersionPeriod';
const _releaseCacheKey = 'verifiedGithubReleaseCacheV1';
String _version = 'dirty';
TrustedRelease? _release;
int _period = -1;
String? updateCheckError;
final versionEvent = Event<EventArgs>();

Future<void> initVersion() async {
  _release = null;
  updateCheckError = null;
  try {
    _version = (await rootBundle.loadString('lib/assets/version.txt')).trim();
  } catch (_) {
    _version = 'dirty';
  }
  // The old mirror/app-config cache had no provenance. Never migrate it into
  // the trusted cache, even when its version string happens to look valid.
  for (final key in [
    'latestVersionNameCache',
    'latestVersionInfoCache',
    'latestVersionRepoCache',
  ]) {
    if ((await methods.loadProperty(key)).isNotEmpty) {
      await methods.saveProperty(key, '');
    }
  }
  final cached = await methods.loadProperty(_releaseCacheKey);
  if (cached.isNotEmpty) {
    try {
      final data = jsonDecode(cached);
      if (data is! Map || data['repository'] != updateRepository) {
        throw const FormatException('Invalid update cache');
      }
      _release = TrustedRelease.parse(data['release']);
    } catch (_) {
      await methods.saveProperty(_releaseCacheKey, '');
    }
  }
  _period = parseBoundedIntPropertyValue(
    await methods.loadProperty(_propertyName),
    fallback: 0,
    min: -1,
  );
  if (_period > 0 && DateTime.now().millisecondsSinceEpoch > _period) {
    _period = 0;
    await methods.saveProperty(_propertyName, '0');
  }
}

String currentVersion() => _version;
TrustedRelease? get latestRelease => _release;
String? get latestVersion =>
    _release?.isNewerThan(_version) == true ? _release!.tag : null;
String? get latestVersionName =>
    _release?.tag ?? (dirtyVersion() ? null : _version);
String? latestVersionInfo() => _release?.body;
String latestDownloadUrl() => releasePageUrl;
bool dirtyVersion() => AppVersion.parse(_version) == null;

Future<void> autoCheckNewVersion() async {
  // Update checks are disabled in this build.
}

Future<void> silentCheckNewVersion() async {
  // Update checks are disabled in this build.
}

Future<void> manualCheckNewVersion(BuildContext context) async {
  // Update checks are disabled in this build.
}

String _periodText(BuildContext context) {
  if (_period < 0) {
    return context.l10n.tr('自动检查更新已关闭', en: 'Automatic update checks are off');
  }
  if (_period == 0) {
    return context.l10n.tr('自动检查更新已开启', en: 'Automatic update checks are on');
  }
  return '${context.l10n.tr('下次检查时间', en: 'Next check')}: ${formatDateTimeToDateTime(DateTime.fromMillisecondsSinceEpoch(_period))}';
}

Future<void> _choosePeriod(BuildContext context) async {
  final result = await chooseMapDialog<int>(
    context,
    title: context.l10n.tr('自动检查更新', en: 'Automatic update checks'),
    values: {
      context.l10n.tr('开启', en: 'On'): 0,
      context.l10n.tr('一周后', en: 'In one week'): 7,
      context.l10n.tr('一个月后', en: 'In one month'): 30,
      context.l10n.tr('一年后', en: 'In one year'): 365,
      context.l10n.tr('关闭', en: 'Off'): -1,
    },
  );
  if (result == null) return;
  _period = result <= 0
      ? result
      : DateTime.now().add(Duration(days: result)).millisecondsSinceEpoch;
  await methods.saveProperty(_propertyName, '$_period');
}

Widget autoUpdateCheckSetting() => StatefulBuilder(
  builder: (context, setState) {
    return ListTile(
      title: Text(context.l10n.tr('自动检查更新', en: 'Automatic update checks')),
      subtitle: Text(_periodText(context)),
      onTap: () async {
        await _choosePeriod(context);
        if (context.mounted) {
          setState(() {});
        }
      },
    );
  },
);

String formatDateTimeToDateTime(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';

void versionPop(BuildContext context) {
  // Update prompts are disabled in this build.
  return;
}
