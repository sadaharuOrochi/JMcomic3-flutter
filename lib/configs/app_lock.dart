import 'package:event/event.dart';
import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/int_property.dart';

const _secondsKey = 'fkLockBackgroundSeconds';

const defaultLockBackgroundSeconds = 60;

int _backgroundSeconds = defaultLockBackgroundSeconds;

final appLockEvent = Event();

Future<void> initAppLock() async {
  try {
    _backgroundSeconds = parseBoundedIntPropertyValue(
      await methods.loadProperty(_secondsKey),
      fallback: defaultLockBackgroundSeconds,
      min: 5,
      max: 3600,
    );
  } catch (e) {
    debugPrient('initAppLock failed: $e');
  }
  appLockEvent.broadcast();
}

/// App lock is always on; its settings entries were removed from the UI.
bool currentAppLockEnabled() => true;

int currentLockBackgroundSeconds() => _backgroundSeconds;

/// Fixed mode: lock as soon as the app leaves the foreground and auto-unlock
/// when it returns within the configured interval.
bool lockImmediatelyOnBackground() => true;

Future<void> setLockBackgroundSeconds(int value) async {
  _backgroundSeconds = value.clamp(5, 3600);
  await methods.saveProperty(_secondsKey, '$_backgroundSeconds');
  appLockEvent.broadcast();
}
