import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/int_property.dart';

const _key = 'fkDetailImageColumns';
const defaultDetailImageColumns = 3;

int _columns = defaultDetailImageColumns;

Future<void> initDetailImageColumns() async {
  try {
    _columns = parseBoundedIntPropertyValue(
      await methods.loadProperty(_key),
      fallback: defaultDetailImageColumns,
      min: 1,
      max: 5,
    );
  } catch (e) {
    debugPrient('initDetailImageColumns failed: $e');
  }
}

int currentDetailImageColumns() => _columns;

Future<void> setDetailImageColumns(int value) async {
  _columns = value.clamp(1, 5);
  await methods.saveProperty(_key, '$_columns');
}
