import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Live UI localization state ('en' or 'ar') with RTL layout support.
class AppI18n {
  static const String _prefLang = 'ui_language';
  static final ValueNotifier<String> lang = ValueNotifier<String>('en');

  static bool get isAr => lang.value == 'ar';
  static TextDirection get direction =>
      isAr ? TextDirection.rtl : TextDirection.ltr;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = (prefs.getString(_prefLang) ?? 'en').trim();
    lang.value = saved == 'ar' ? 'ar' : 'en';
  }

  static Future<void> setLanguage(String code) async {
    final next = code == 'ar' ? 'ar' : 'en';
    lang.value = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLang, next);
  }

  static String t(String en, String ar) => isAr ? ar : en;
}
