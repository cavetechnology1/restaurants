import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'translations_en.dart';
import 'translations_ar.dart';

/// Supported locales for the POS app.
const supportedLocales = [Locale('en'), Locale('ar')];

/// Language display names for the settings UI.
const localeNames = {'en': 'English', 'ar': 'العربية'};

/// Simple string-key based localization.
class AppLocalizations {
  final Locale locale;
  late Map<String, String> _strings;

  AppLocalizations(this.locale) {
    _loadStrings();
  }

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  Future<void> load() async {
    _loadStrings();
  }

  void _loadStrings() {
    switch (locale.languageCode) {
      case 'ar':
        _strings = translationsAr;
        break;
      default:
        _strings = translationsEn;
    }
  }

  /// Translate a key. Falls back to English, then the key itself.
  String tr(String key) => _strings[key] ?? translationsEn[key] ?? key;

  bool get isRtl => locale.languageCode == 'ar';
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      supportedLocales.map((l) => l.languageCode).contains(locale.languageCode);

  @override
  // Translations are bundled maps. Resolve synchronously so the first frame
  // already contains the saved language instead of an empty localization gate.
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale));

  @override
  bool shouldReload(covariant _AppLocalizationsDelegate old) => false;
}
