import 'package:event/event.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jmcomic3/screens/components/dialogs.dart';
import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/l10n/app_localizations.dart';

import 'int_property.dart';

const _propertyName = "pager_column_number";
const int _defaultPagerColumnNumber = 4;
const int _pagerColumnMin = 1;
const int _pagerColumnMax = 10;
late int _pagerColumnNumber;

int get pagerColumnNumber => _pagerColumnNumber;
final pageColumnEvent = Event();

const _favoritesPropertyName = "favorites_column_number";
const int _defaultFavoritesColumnNumber = 3;
late int _favoritesColumnNumber;

/// Column count for the favorites list, kept separate from the browser/search
/// list so changing one never affects the other.
int get favoritesColumnNumber => _favoritesColumnNumber;
final favoritesColumnEvent = Event();

Future initPagerColumnCount() async {
  final raw = await methods.loadProperty(_propertyName);
  _pagerColumnNumber = _parsePagerColumnNumber(raw);
  final favoritesRaw = await methods.loadProperty(_favoritesPropertyName);
  _favoritesColumnNumber = _parseColumnNumber(
    favoritesRaw,
    fallback: _defaultFavoritesColumnNumber,
  );
}

int _parsePagerColumnNumber(String raw) =>
    _parseColumnNumber(raw, fallback: _defaultPagerColumnNumber);

int _parseColumnNumber(String raw, {required int fallback}) {
  // 列数是启动期配置；旧缓存损坏时回退默认值，不阻断首页初始化。
  return parseBoundedIntPropertyValue(
    raw,
    fallback: fallback,
    min: _pagerColumnMin,
    max: _pagerColumnMax,
  );
}

Future choosePagerColumnCount(BuildContext context) async {
  final choose = await chooseListDialog(
    context,
    title: context.l10n.tr("分页每行漫画数", en: "Comics per row"),
    values: List<int>.generate(10, (i) => i + 1),
  );
  if (choose != null) {
    await methods.saveProperty(_propertyName, choose.toString());
    _pagerColumnNumber = choose;
    pageColumnEvent.broadcast();
  }
}

Future chooseFavoritesColumnCount(BuildContext context) async {
  final choose = await chooseListDialog(
    context,
    title: context.l10n.tr("收藏每行漫画数", en: "Favorites per row"),
    values: List<int>.generate(10, (i) => i + 1),
  );
  if (choose != null) {
    await methods.saveProperty(_favoritesPropertyName, choose.toString());
    _favoritesColumnNumber = choose;
    favoritesColumnEvent.broadcast();
  }
}
