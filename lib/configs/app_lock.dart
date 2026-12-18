import 'package:event/event.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/bool_property.dart';
import 'package:jmcomic3/configs/int_property.dart';

const _enabledKey = 'fkAppLockEnabled';
const _secondsKey = 'fkLockBackgroundSeconds';
const _modeKey = 'fkLockMode';

const defaultLockBackgroundSeconds = 60;
const lockModeResumeCheck = 'resume';
const lockModeBackground = 'background';

bool _enabled = true;
int _backgroundSeconds = defaultLockBackgroundSeconds;
String _mode = lockModeResumeCheck;

final appLockEvent = Event();

Future<void> initAppLock() async {
  try {
    _enabled = parseBoolPropertyValue(
      await methods.loadProperty(_enabledKey),
      fallback: true,
    );
    _backgroundSeconds = parseBoundedIntPropertyValue(
      await methods.loadProperty(_secondsKey),
      fallback: defaultLockBackgroundSeconds,
      min: 5,
      max: 3600,
    );
    final mode = (await methods.loadProperty(_modeKey)).trim();
    _mode = mode == lockModeBackground ? lockModeBackground : lockModeResumeCheck;
  } catch (e) {
    debugPrient('initAppLock failed: $e');
  }
  appLockEvent.broadcast();
}

bool currentAppLockEnabled() => _enabled;

int currentLockBackgroundSeconds() => _backgroundSeconds;

String currentLockMode() => _mode;

bool lockImmediatelyOnBackground() => _mode == lockModeBackground;

Future<void> setAppLockEnabled(bool value) async {
  _enabled = value;
  await methods.saveProperty(_enabledKey, value ? 'true' : 'false');
  appLockEvent.broadcast();
}

Future<void> setLockBackgroundSeconds(int value) async {
  _backgroundSeconds = value.clamp(5, 3600);
  await methods.saveProperty(_secondsKey, '$_backgroundSeconds');
  appLockEvent.broadcast();
}

Future<void> setLockMode(String mode) async {
  _mode = mode == lockModeBackground ? lockModeBackground : lockModeResumeCheck;
  await methods.saveProperty(_modeKey, _mode);
  appLockEvent.broadcast();
}
