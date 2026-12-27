import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../core/models/diagnostics_models.dart';

const Map<AppLanguage, Locale> _appLocales = {
  AppLanguage.english: Locale('en'),
  AppLanguage.simplifiedChinese: Locale.fromSubtags(
    languageCode: 'zh',
    scriptCode: 'Hans',
  ),
  AppLanguage.traditionalChinese: Locale.fromSubtags(
    languageCode: 'zh',
    scriptCode: 'Hant',
  ),
  AppLanguage.japanese: Locale('ja'),
  AppLanguage.korean: Locale('ko'),
};

final List<Locale> appSupportedLocales = List<Locale>.unmodifiable(
  _appLocales.values,
);

const List<LocalizationsDelegate<dynamic>> appLocalizationsDelegates =
    GlobalMaterialLocalizations.delegates;

Locale appLocaleForLanguageCode(String? languageCode) {
  return _appLocales[AppLanguage.fromCode(languageCode)]!;
}
