import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/int_property.dart';

const _intervalKey = 'fkDbBackupIntervalMinutes';
const _maxCountKey = 'fkDbBackupMaxCount';

const int defaultFkDbBackupIntervalMinutes = 60;
const int defaultFkDbBackupMaxCount = 5;
const int fkDbBackupIntervalMin = 5;
const int fkDbBackupIntervalMax = 1440;
const int fkDbBackupMaxCountMin = 2;
const int fkDbBackupMaxCountMax = 30;

int _intervalMinutes = defaultFkDbBackupIntervalMinutes;
int _maxCount = defaultFkDbBackupMaxCount;

Future<void> initFkDbBackupSettings() async {
  try {
    _intervalMinutes = parseBoundedIntPropertyValue(
      await methods.loadProperty(_intervalKey),
      fallback: defaultFkDbBackupIntervalMinutes,
      min: fkDbBackupIntervalMin,
      max: fkDbBackupIntervalMax,
    );
    _maxCount = parseBoundedIntPropertyValue(
      await methods.loadProperty(_maxCountKey),
      fallback: defaultFkDbBackupMaxCount,
      min: fkDbBackupMaxCountMin,
      max: fkDbBackupMaxCountMax,
    );
  } catch (error) {
    debugPrient('initFkDbBackupSettings failed: $error');
  }
}

int currentFkDbBackupIntervalMinutes() => _intervalMinutes;

int currentFkDbBackupMaxCount() => _maxCount;

Future<void> setFkDbBackupIntervalMinutes(int value) async {
  _intervalMinutes = value.clamp(fkDbBackupIntervalMin, fkDbBackupIntervalMax);
  await methods.saveProperty(_intervalKey, '$_intervalMinutes');
}

Future<void> setFkDbBackupMaxCount(int value) async {
  _maxCount = value.clamp(fkDbBackupMaxCountMin, fkDbBackupMaxCountMax);
  await methods.saveProperty(_maxCountKey, '$_maxCount');
}
