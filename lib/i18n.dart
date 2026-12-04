import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Langue de l'application : 'ar' (darja, par défaut), 'fr' ou 'en'.
class Lang extends ChangeNotifier {
  String code = 'ar';

  Locale get locale => code == 'ar' ? const Locale('ar', 'TN') : Locale(code);

  /// Langue des noms de jours/mois (en arabe : chiffres latins + noms français).
  String get dateLocale => code == 'en' ? 'en' : 'fr';

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    code = p.getString('lang') ?? 'ar';
    if (!const ['ar', 'fr', 'en'].contains(code)) code = 'ar';
  }

  Future<void> set(String c) async {
    code = c;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('lang', c);
  }
}

final lang = Lang();

/// Traduction : texte arabe (darja), français, anglais.
String t(String ar, String fr, String en) =>
    lang.code == 'fr' ? fr : (lang.code == 'en' ? en : ar);

const kLangNames = {'ar': 'العربية', 'fr': 'Français', 'en': 'English'};

/// Sélecteur de langue (3 boutons).
class LangPicker extends StatelessWidget {
  const LangPicker({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: lang,
        builder: (_, _) => SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            for (final e in kLangNames.entries)
              ButtonSegment(value: e.key, label: Text(e.value)),
          ],
          selected: {lang.code},
          onSelectionChanged: (s) => lang.set(s.first),
        ),
      );
}
