import 'i18n.dart';
import 'package:flutter/material.dart';

import 'cloud.dart';
import 'main.dart';

/// Entrée dans l'app selon le rôle déjà choisi.
Future<void> enterOwner() async {
  store.readOnly = false;
  await store.load();
  if (cloud.available && cloud.user != null) {
    final data = await cloud.pullOwner();
    if (data != null) {
      store.restore(data);
    } else if (store.workers.isNotEmpty) {
      cloud.push(store);
    }
  }
  await session.set('owner');
}

Future<void> enterWorker(String code) async {
  store.readOnly = true;
  store.applyAccount(null);
  await session.set('worker', code);
  await cloud.watchAccount(code, store);
}

/// Mode local : affiche le compte d'un عامل (lecture seule) depuis les
/// données du téléphone. Retourne false si le code n'existe pas.
bool showWorkerLocal(String code) {
  final w = store.workers.where((x) => x.code == code).firstOrNull;
  if (w == null) return false;
  final data = store.accountMap(w);
  store.applyAccount(data);
  return true;
}

Future<String?> enterWorkerLocal(String code) async {
  store.readOnly = false;
  await store.load();
  if (!showWorkerLocal(code)) return t('الكود غالط', "Code incorrect", "Wrong code");
  await session.set('worker', code);
  return null;
}

Future<void> logout() async {
  await cloud.signOut();
  store.readOnly = false;
  await store.load();
  await session.set(null);
}

/// Au démarrage : reprendre le rôle sauvegardé.
Future<void> bootSession() async {
  // Sans Firebase : les deux rôles existent en local sur ce téléphone.
  if (!cloud.available) {
    if (session.role == 'worker' && session.code != null) {
      if (!showWorkerLocal(session.code!)) await session.set(null);
    }
    return;
  }
  if (session.role == 'worker' && session.code != null) {
    store.readOnly = true;
    cloud.watchAccount(session.code!, store);
  } else if (session.role == 'owner') {
    if (cloud.available && cloud.user != null) {
      final data = await cloud.pullOwner();
      if (data != null) store.restore(data);
    }
  }
}

class Gate extends StatelessWidget {
  const Gate({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: session,
        builder: (_, _) =>
            // ignore: prefer_const_constructors
            session.role == null ? LoginPage() : Shell(),
      );
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  String? mode; // null | 'owner' | 'worker'
  final pass = TextEditingController();
  final code = TextEditingController();
  final pin = TextEditingController();
  bool busy = false;
  String? err;

  Future<void> _ownerLocal() async {
    final v = pin.text.trim();
    if (session.pin == null) {
      if (v.length < 4) {
        setState(() => err = t('الكود السري لازم 4 أرقام على الأقل', "Le code secret doit avoir au moins 4 chiffres", "The secret code needs at least 4 digits"));
        return;
      }
      await session.setPin(v);
    } else if (v != session.pin) {
      setState(() => err = t('الكود السري غالط', "Code secret incorrect", "Wrong secret code"));
      return;
    }
    await enterOwner();
  }

  Future<void> _ownerLogin() async {
    final c = pass.text.trim();
    if (c.length < 6) {
      setState(() => err = t('الكود السري لازم 6 حروف أو أرقام على الأقل', "Le code secret doit avoir au moins 6 caractères", "The secret code needs at least 6 characters"));
      return;
    }
    setState(() {
      busy = true;
      err = null;
    });
    final e = await cloud.ownerLogin(c);
    if (e != null) {
      setState(() {
        busy = false;
        err = e;
      });
      return;
    }
    await enterOwner();
  }

  Future<void> _workerLogin() async {
    final c = code.text.trim().toUpperCase();
    if (c.isEmpty) return;
    setState(() {
      busy = true;
      err = null;
    });
    final e = cloud.available
        ? await cloud.workerLogin(c)
        : await enterWorkerLocal(c);
    if (e != null) {
      setState(() {
        busy = false;
        err = e;
      });
      return;
    }
    if (cloud.available) await enterWorker(c);
  }

  Widget _roleCard(IconData icon, String title, String sub, VoidCallback on) =>
      Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: on,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(children: [
              CircleAvatar(
                  radius: 28,
                  backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                  child: Icon(icon, size: 28)),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w700)),
                      Text(sub,
                          style: TextStyle(
                              color: Theme.of(context).hintColor,
                              fontSize: 13)),
                    ]),
              ),
              const Icon(Icons.chevron_left),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(children: [
        GradientHeader(
          title: t('مرحبا بيك 👋', "Bienvenue 👋", "Welcome 👋"),
          subtitle: mode == null
              ? t('اختار شكون إنت', "Choisissez qui vous êtes", "Choose who you are")
              : (mode == 'owner' ? t('دخول المقاول', "Connexion entrepreneur", "Contractor login") : t('دخول العامل', "Connexion ouvrier", "Worker login")),
        ),
        Expanded(
          child: ListView(padding: const EdgeInsets.all(20), children: [
            const LangPicker(),
            const SizedBox(height: 16),
            if (mode == null) ...[
              _roleCard(Icons.engineering, t('مقاول', "Entrepreneur", "Contractor"),
                  t('تسجّل الحضور والخلاص وتعدّل', "Enregistre présences et paiements, modifie", "Record attendance and payments, edit"), () => setState(() => mode = 'owner')),
              const SizedBox(height: 12),
              _roleCard(Icons.badge, t('عامل', "Ouvrier", "Worker"),
                  t('تشوف حسابك والتقويم متاعك (قراءة فقط)', "Consultez votre compte et calendrier (lecture seule)", "View your account and calendar (read only)"),
                  () => setState(() => mode = 'worker')),
              if (!cloud.available)
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Text(
                      t('التطبيق يخدم محلّي: المقاول والعامل في نفس التليفون (بدون إنترنت).', "L'application fonctionne en local : entrepreneur et ouvrier sur le même téléphone (sans internet).", "The app works locally: contractor and worker on the same phone (no internet)."),
                      style: TextStyle(color: Theme.of(context).hintColor)),
                ),
            ] else if (mode == 'owner') ...[
              if (cloud.available) ...[
                Text(
                    t('اكتب الكود السري متاع المقاول. أول مرة: الكود اللي تكتبو يولي الكود متاعك (6 حروف أو أرقام على الأقل).', "Saisissez le code secret de l'entrepreneur. Première fois : le code saisi devient le vôtre (6 caractères minimum).", "Enter the contractor secret code. First time: the code you type becomes yours (at least 6 characters).")),
                const SizedBox(height: 12),
                TextField(
                  controller: pass,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                      labelText: t('الكود السري', "Code secret", "Secret code"), prefixIcon: Icon(Icons.lock)),
                  onSubmitted: (_) => busy ? null : _ownerLogin(),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: busy ? null : _ownerLogin,
                  icon: busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.login),
                  label: Text(t('ادخل', "Entrer", "Enter")),
                ),
              ] else ...[
                // Mode local : un code secret protège l'accès du مقاول.
                Text(session.pin == null
                    ? t('اختار كود سري (4 أرقام على الأقل) باش العمال ما يدخلوش بلاصتك.', "Choisissez un code secret (4 chiffres minimum) pour que les ouvriers ne prennent pas votre place.", "Choose a secret code (at least 4 digits) so workers cannot log in as you.")
                    : t('اكتب الكود السري متاع المقاول.', "Saisissez le code secret de l'entrepreneur.", "Enter the contractor secret code.")),
                const SizedBox(height: 12),
                TextField(
                  controller: pin,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                      labelText: session.pin == null
                          ? t('كود سري جديد', "Nouveau code secret", "New secret code")
                          : t('الكود السري', "Code secret", "Secret code"),
                      prefixIcon: const Icon(Icons.lock)),
                  onSubmitted: (_) => _ownerLocal(),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _ownerLocal,
                  icon: const Icon(Icons.login),
                  label: Text(session.pin == null ? t('سجّل وادخل', "S'inscrire et entrer", "Sign up and enter") : t('ادخل', "Entrer", "Enter")),
                ),
              ],
              TextButton(
                  onPressed: () => setState(() => mode = null),
                  child: Text(t('رجوع', "Retour", "Back"))),
            ] else ...[
              TextField(
                controller: code,
                textCapitalization: TextCapitalization.characters,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                    labelText: t('الكود متاعك', "Votre code", "Your code"),
                    helperText: t('المقاول يعطيك الكود (8 حروف وأرقام)', "L'entrepreneur vous donne le code (8 caractères)", "The contractor gives you the code (8 characters)"),
                    prefixIcon: Icon(Icons.key)),
                onSubmitted: (_) => _workerLogin(),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: busy ? null : _workerLogin,
                icon: busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login),
                label: Text(t('ادخل', "Entrer", "Enter")),
              ),
              TextButton(
                  onPressed: () => setState(() => mode = null),
                  child: Text(t('رجوع', "Retour", "Back"))),
            ],
            if (err != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(err!,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontWeight: FontWeight.w600)),
              ),
          ]),
        ),
      ]),
    );
  }
}
