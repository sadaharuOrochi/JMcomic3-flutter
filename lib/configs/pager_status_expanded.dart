import 'package:jmcomic3/basic/log.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/bool_property.dart';

const _key = 'fkPagerStatusExpanded';

bool _expanded = true;

Future<void> initPagerStatusExpanded() async {
  try {
    _expanded = parseBoolPropertyValue(
      await methods.loadProperty(_key),
      fallback: true,
    );
  } catch (e) {
    debugPrient('initPagerStatusExpanded failed: $e');
  }
}

bool currentPagerStatusExpanded() => _expanded;

Future<void> setPagerStatusExpanded(bool value) async {
  _expanded = value;
  await methods.saveProperty(_key, value ? 'true' : 'false');
}
