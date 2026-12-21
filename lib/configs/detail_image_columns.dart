import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/int_property.dart';

const _key = 'fkDetailImageColumns';
const _modeKey = 'fkDetailImageMode';
const _mediumKey = 'fkDetailMediumColumns';
const _smallKey = 'fkDetailSmallColumns';

const defaultDetailImageColumns = 3;
const defaultDetailMediumColumns = 3;
const defaultDetailSmallColumns = 5;

/// Display mode: 0 = large (1 per row), 1 = medium, 2 = small.
const int detailImageModeLarge = 0;
const int detailImageModeMedium = 1;
const int detailImageModeSmall = 2;

int _mode = detailImageModeMedium;
int _columns = defaultDetailMediumColumns;
int _medium = defaultDetailMediumColumns;
int _small = defaultDetailSmallColumns;

Future<void> initDetailImageColumns() async {
  try {
    final storedColumns = parseBoundedIntPropertyValue(
      await methods.loadProperty(_key),
      fallback: defaultDetailImageColumns,
      min: 1,
      max: 8,
    );
    _medium = parseBoundedIntPropertyValue(
      await methods.loadProperty(_mediumKey),
      fallback: defaultDetailMediumColumns,
      min: 1,
      max: 8,
    );
    _small = parseBoundedIntPropertyValue(
      await methods.loadProperty(_smallKey),
      fallback: defaultDetailSmallColumns,
      min: 1,
      max: 8,
    );
    final rawMode = (await methods.loadProperty(_modeKey)).trim();
    if (rawMode.isNotEmpty) {
      _mode = parseBoundedIntPropertyValue(
        rawMode,
        fallback: detailImageModeMedium,
        min: detailImageModeLarge,
        max: detailImageModeSmall,
      );
    } else {
      // Migrate the old single-column setting (1 / 3 / 5).
      _mode = storedColumns <= 1
          ? detailImageModeLarge
          : storedColumns >= _small
          ? detailImageModeSmall
          : detailImageModeMedium;
    }
    _columns = _columnsForMode(_mode);
  } catch (e) {
    debugPrient('initDetailImageColumns failed: $e');
  }
}

int _columnsForMode(int mode) {
  switch (mode) {
    case detailImageModeLarge:
      return 1;
    case detailImageModeSmall:
      return _small;
    default:
      return _medium;
  }
}

int currentDetailImageColumns() => _columns;

int currentDetailImageMode() => _mode;

int currentDetailMediumColumns() => _medium;

int currentDetailSmallColumns() => _small;

/// Advances large → medium → small → large and returns the new column count.
Future<int> cycleDetailImageColumns() async {
  _mode = (_mode + 1) % 3;
  _columns = _columnsForMode(_mode);
  await methods.saveProperty(_modeKey, '$_mode');
  await methods.saveProperty(_key, '$_columns');
  return _columns;
}

Future<void> setDetailImageMode(int mode) async {
  _mode = mode.clamp(detailImageModeLarge, detailImageModeSmall);
  _columns = _columnsForMode(_mode);
  await methods.saveProperty(_modeKey, '$_mode');
  await methods.saveProperty(_key, '$_columns');
}

Future<void> setDetailImageColumns(int value) async {
  _columns = value.clamp(1, 8);
  await methods.saveProperty(_key, '$_columns');
}

Future<void> setDetailMediumColumns(int value) async {
  _medium = value.clamp(1, 8);
  await methods.saveProperty(_mediumKey, '$_medium');
  if (_mode == detailImageModeMedium) {
    _columns = _medium;
    await methods.saveProperty(_key, '$_columns');
  }
}

Future<void> setDetailSmallColumns(int value) async {
  _small = value.clamp(1, 8);
  await methods.saveProperty(_smallKey, '$_small');
  if (_mode == detailImageModeSmall) {
    _columns = _small;
    await methods.saveProperty(_key, '$_columns');
  }
}
