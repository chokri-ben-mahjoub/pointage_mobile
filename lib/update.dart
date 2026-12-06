import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:ota_update/ota_update.dart';
import 'package:package_info_plus/package_info_plus.dart';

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
    // null = pas démarré ; 0..100 = téléchargement ; -1 = erreur ; 101 = installation
    final progress = ValueNotifier<int?>(null);
    void startUpdate() {
      progress.value = 0;
      try {
        OtaUpdate()
            .execute(apk, destinationFilename: 'pointage.apk')
            .listen((e) {
          switch (e.status) {
            case OtaStatus.DOWNLOADING:
              progress.value = int.tryParse(e.value ?? '') ?? 0;
              break;
            case OtaStatus.INSTALLING:
              progress.value = 101;
              break;
            case OtaStatus.INSTALLATION_DONE:
              break;
            default:
              progress.value = -1;
          }
        }, onError: (_) => progress.value = -1);
      } catch (_) {
        progress.value = -1;
      }
    }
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
                          ValueListenableBuilder<int?>(
                            valueListenable: progress,
                            builder: (_, p, _) {
                              if (p != null && p >= 0) {
                                return Padding(
                                  padding: const EdgeInsets.only(
                                      top: 10, bottom: 6, right: 6),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      LinearProgressIndicator(
                                          value: p >= 100 ? null : p / 100),
                                      const SizedBox(height: 6),
                                      Text(
                                        p > 100
                                            ? t('جاري التثبيت…',
                                                'Installation…', 'Installing…')
                                            : t('جاري التنزيل $p%',
                                                'Téléchargement $p%',
                                                'Downloading $p%'),
                                        style: TextStyle(color: fg),
                                      ),
                                    ],
                                  ),
                                );
                              }
                              return Align(
                                alignment: Alignment.centerRight,
                                child: Wrap(
                                  children: [
                                    if (p == -1)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                            right: 8, top: 10),
                                        child: Text(
                                          t('فشل التنزيل', 'Échec du téléchargement',
                                              'Download failed'),
                                          style: TextStyle(color: fg),
                                        ),
                                      ),
                                    if (!force)
                                      TextButton(
                                        onPressed: () => Navigator.pop(ctx),
                                        child: Text(t(
                                            'موش توّا', 'Plus tard', 'Later')),
                                      ),
                                    FilledButton(
                                      onPressed: startUpdate,
                                      child: Text(p == -1
                                          ? t('إعادة', 'Réessayer', 'Retry')
                                          : t('حدّث', 'Mettre à jour', 'Update')),
                                    ),
                                  ],
                                ),
                              );
                            },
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

/// Affiche « v1.0.4 (5) » : permet de vérifier quelle version est installée.
class VersionLabel extends StatelessWidget {
  const VersionLabel({super.key});
  @override
  Widget build(BuildContext context) => FutureBuilder<PackageInfo>(
        future: PackageInfo.fromPlatform(),
        builder: (_, s) => Text(
          s.hasData ? 'v${s.data!.version} (${s.data!.buildNumber})' : '',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
}
