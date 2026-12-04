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
    final notes = (m['notes'] as Map<String, dynamic>?)?[lang.code] as String?;
    final force = m['force'] == true;
    await showDialog(
      context: context,
      barrierDismissible: !force,
      builder: (ctx) => PopScope(
        canPop: !force,
        child: AlertDialog(
          title: Text(t('نسخة جديدة متوفرة', 'Nouvelle version disponible',
              'New version available')),
          content: Text([
            '${t('النسخة', 'Version', 'Version')} ${m['version'] ?? latest}',
            if (notes != null && notes.isNotEmpty) notes,
          ].join('\n\n')),
          actions: [
            if (!force)
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t('موش توّا', 'Plus tard', 'Later')),
              ),
            FilledButton(
              onPressed: () {
                launchUrl(Uri.parse(apk), mode: LaunchMode.externalApplication);
                if (!force) Navigator.pop(ctx);
              },
              child: Text(t('حدّث', 'Mettre à jour', 'Update')),
            ),
          ],
        ),
      ),
    );
  } catch (_) {}
}
