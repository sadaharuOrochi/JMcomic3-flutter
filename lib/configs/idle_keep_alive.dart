import 'package:event/event.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/bool_property.dart';
import 'package:jmcomic3/configs/string_property.dart';

const _enabledKey = 'fkIdleKeepAlive';
const _titleKey = 'fkIdleKeepAliveTitle';

/// Default text shown by the idle keep-alive notification.
const defaultIdleKeepAliveTitle = 'Testing...';

bool _enabled = false;
String _title = defaultIdleKeepAliveTitle;

/// Fires when the activation state or the notification title changes.
final idleKeepAliveEvent = Event();

Future<void> initIdleKeepAlive() async {
  try {
    _enabled = parseBoolPropertyValue(
      await methods.loadProperty(_enabledKey),
      fallback: false,
    );
    _title = parseStringPropertyValue(
      await methods.loadProperty(_titleKey),
      fallback: defaultIdleKeepAliveTitle,
      trim: true,
    );
  } catch (e) {
    debugPrient('initIdleKeepAlive failed: $e');
  }
  idleKeepAliveEvent.broadcast();
}

/// Whether the idle task may hold a foreground notification while the app is
/// in the background, so the system keeps background network available.
bool idleKeepAliveEnabled() => _enabled;

String idleKeepAliveTitle() => _title;

Future<void> setIdleKeepAliveEnabled(bool value) async {
  _enabled = value;
  await methods.saveProperty(_enabledKey, value ? 'true' : 'false');
  idleKeepAliveEvent.broadcast();
}

Future<void> setIdleKeepAliveTitle(String value) async {
  final trimmed = value.trim();
  _title = trimmed.isEmpty ? defaultIdleKeepAliveTitle : trimmed;
  await methods.saveProperty(_titleKey, _title);
  idleKeepAliveEvent.broadcast();
}
