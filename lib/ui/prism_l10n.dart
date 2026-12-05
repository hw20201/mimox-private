import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../l10n/l10n.dart';

/// The text prism_ui's components show on their own (search fields, menus,
/// selection handles, dialogs), in MimoX's words.
///
/// Without a delegate on the app, prism components that need one assert in
/// debug and read null in release, so this is registered in [MaterialApp]
/// before any of them are used.
class MimoUiLocalizations extends prism.UiLocalizations {
  MimoUiLocalizations();

  @override
  String get back => tr('返回');
  @override
  String get cancel => tr('取消');
  @override
  String get clearSearch => tr('清除搜索');
  @override
  String get close => tr('关闭');
  @override
  String get copy => tr('复制');
  @override
  String get cut => tr('剪切');
  @override
  String get dialog => tr('对话框');
  @override
  String get hidePassword => tr('隐藏密码');
  @override
  String get more => tr('更多');
  @override
  String get noSearchResults => tr('没有匹配结果');
  @override
  String get paste => tr('粘贴');
  @override
  String get reset => tr('重置');
  @override
  String get search => tr('搜索');
  @override
  String get select => tr('选择');
  @override
  String get selectAll => tr('全选');
  @override
  String get showLess => tr('收起');
  @override
  String get showMore => tr('展开');
  @override
  String get showPassword => tr('显示密码');
  @override
  String get sort => tr('排序');
  @override
  String get submit => tr('确定');
}

/// Loads [MimoUiLocalizations]. MimoX switches language by rebuilding the
/// app, so there is nothing to reload.
class MimoUiLocalizationsDelegate
    extends LocalizationsDelegate<prism.UiLocalizations> {
  const MimoUiLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<prism.UiLocalizations> load(Locale locale) async =>
      MimoUiLocalizations();

  @override
  bool shouldReload(covariant LocalizationsDelegate<prism.UiLocalizations> old) =>
      false;
}
