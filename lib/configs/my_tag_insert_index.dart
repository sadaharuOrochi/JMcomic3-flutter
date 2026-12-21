import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/int_property.dart';

const _key = 'fkMyTagInsertIndex';

/// Default: insert MY_TAGs before the first system category.
const int defaultMyTagInsertIndex = 0;

int _index = defaultMyTagInsertIndex;

Future<void> initMyTagInsertIndex() async {
  try {
    _index = parseBoundedIntPropertyValue(
      await methods.loadProperty(_key),
      fallback: defaultMyTagInsertIndex,
      min: 0,
      max: 50,
    );
  } catch (e) {
    debugPrient('initMyTagInsertIndex failed: $e');
  }
}

/// Number of system categories to keep before the MY_TAG block.
///
/// 0 = before the first category, 1 = before the second category, and so on.
int currentMyTagInsertIndex() => _index;

Future<void> setMyTagInsertIndex(int value) async {
  _index = value.clamp(0, 50);
  await methods.saveProperty(_key, '$_index');
}
