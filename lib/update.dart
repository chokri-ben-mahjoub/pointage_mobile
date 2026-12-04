import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'i18n.dart';

/// Fichier JSON publié en ligne pour annoncer une nouvelle version, par ex. :
/// {
///   "build": 2,
///   "version": "1.0.1",
///   "apk": "https://exemple.com/pointage-1.0.1.apk",
///   "notes": {"ar": "...", "fr": "...", "en": "..."},
///   "force": false
/// }
/// `build` = numéro après le `+` de `version:` dans pubspec.yaml.
const kUpdateUrl =
    'https://raw.githubusercontent.com/chokri-ben-mahjoub/pointage_mobile/main/update.json';

bool _checked = false;

/// Vérifie (une fois par lancement) s'il existe une version plus récente et la propose.
/// Silencieux en cas d'erreur (pas d'internet, fichier absent...).
Future<void> checkForUpdate(BuildContext context) async {
  if (_checked) return;
  _checked = true;
  try {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    final req = await client.getUrl(Uri.parse(kUpdateUrl));
    final res = await req.close().timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return;
    final m = jsonDecode(await res.transform(utf8.decoder).join())
        as Map<String, dynamic>;
    client.close();
    final info = await PackageInfo.fromPlatform();
    final current = int.tryParse(info.buildNumber) ?? 0;
    final latest = (m['build'] as num?)?.toInt() ?? 0;
    final apk = m['apk'] as String?;
    if (latest <= current || apk == null || !context.mounted) return;
    final raw = (m['notes'] as Map<String, dynamic>?)?[lang.code];
    // Les nouveautés peuvent être un texte ou une liste ; on affiche des puces.
    final notes = <String>[
      if (raw is List) for (final n in raw) '$n',
      if (raw is String)
        for (final l in raw.split('\n')) l,
    ].where((n) => n.trim().isNotEmpty).take(6).toList();
    final force = m['force'] == true;
    await showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x73000000),
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final fg = scheme.onInverseSurface;
        return PopScope(
          canPop: !force,
          child: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Material(
                    elevation: 6,
                    color: scheme.inverseSurface,
                    borderRadius: BorderRadius.circular(20),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 14, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${t('نسخة جديدة متوفرة', 'Nouvelle version disponible', 'New version available')} · v${m['version'] ?? latest}',
                            style: TextStyle(
                                color: fg, fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                          for (final n in notes)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child:
                                  Text('• $n', style: TextStyle(color: fg)),
                            ),
                          const SizedBox(height: 4),
                          Text(
                            t(
                                'حدّث التطبيق باش تستفيد من الجديد.',
                                'Mettez à jour pour profiter des nouveautés.',
                                'Update to get the latest changes.'),
                            style: TextStyle(color: fg),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              children: [
                                if (!force)
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx),
                                    child: Text(
                                        t('موش توّا', 'Plus tard', 'Later')),
                                  ),
                                FilledButton(
                                  onPressed: () {
                                    launchUrl(Uri.parse(apk),
                                        mode: LaunchMode.externalApplication);
                                    if (!force) Navigator.pop(ctx);
                                  },
                                  child: Text(t(
                                      'حدّث', 'Mettre à jour', 'Update')),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  } catch (_) {}
}
