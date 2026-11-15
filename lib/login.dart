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
  if (!showWorkerLocal(code)) return 'الكود غالط';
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
        setState(() => err = 'الكود السري لازم 4 أرقام على الأقل');
        return;
      }
      await session.setPin(v);
    } else if (v != session.pin) {
      setState(() => err = 'الكود السري غالط');
      return;
    }
    await enterOwner();
  }

  Future<void> _ownerLogin() async {
    final c = pass.text.trim();
    if (c.length < 6) {
      setState(() => err = 'الكود السري لازم 6 حروف أو أرقام على الأقل');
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
          title: 'مرحبا بيك 👋',
          subtitle: mode == null
              ? 'اختار شكون إنت'
              : (mode == 'owner' ? 'دخول المقاول' : 'دخول العامل'),
        ),
        Expanded(
          child: ListView(padding: const EdgeInsets.all(20), children: [
            if (mode == null) ...[
              _roleCard(Icons.engineering, 'مقاول',
                  'تسجّل الحضور والخلاص وتعدّل', () => setState(() => mode = 'owner')),
              const SizedBox(height: 12),
              _roleCard(Icons.badge, 'عامل',
                  'تشوف حسابك والتقويم متاعك (قراءة فقط)',
                  () => setState(() => mode = 'worker')),
              if (!cloud.available)
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Text(
                      'التطبيق يخدم محلّي: المقاول والعامل في نفس التليفون (بدون إنترنت).',
                      style: TextStyle(color: Theme.of(context).hintColor)),
                ),
            ] else if (mode == 'owner') ...[
              if (cloud.available) ...[
                const Text(
                    'اكتب الكود السري متاع المقاول. أول مرة: الكود اللي تكتبو يولي الكود متاعك (6 حروف أو أرقام على الأقل).'),
                const SizedBox(height: 12),
                TextField(
                  controller: pass,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                      labelText: 'الكود السري', prefixIcon: Icon(Icons.lock)),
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
                  label: const Text('ادخل'),
                ),
              ] else ...[
                // Mode local : un code secret protège l'accès du مقاول.
                Text(session.pin == null
                    ? 'اختار كود سري (4 أرقام على الأقل) باش العمال ما يدخلوش بلاصتك.'
                    : 'اكتب الكود السري متاع المقاول.'),
                const SizedBox(height: 12),
                TextField(
                  controller: pin,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                      labelText: session.pin == null
                          ? 'كود سري جديد'
                          : 'الكود السري',
                      prefixIcon: const Icon(Icons.lock)),
                  onSubmitted: (_) => _ownerLocal(),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _ownerLocal,
                  icon: const Icon(Icons.login),
                  label: Text(session.pin == null ? 'سجّل وادخل' : 'ادخل'),
                ),
              ],
              TextButton(
                  onPressed: () => setState(() => mode = null),
                  child: const Text('رجوع')),
            ] else ...[
              TextField(
                controller: code,
                textCapitalization: TextCapitalization.characters,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                    labelText: 'الكود متاعك',
                    helperText: 'المقاول يعطيك الكود (8 حروف وأرقام)',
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
                label: const Text('ادخل'),
              ),
              TextButton(
                  onPressed: () => setState(() => mode = null),
                  child: const Text('رجوع')),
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
