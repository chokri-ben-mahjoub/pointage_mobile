import 'i18n.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'main.dart';

/// Rôle de l'utilisateur sur ce téléphone : مقاول (owner) ou عامل (worker).
class Session extends ChangeNotifier {
  String? role; // 'owner' | 'worker'
  String? code; // code personnel du عامل
  String? pin; // code secret du مقاول en mode local
  late SharedPreferences _p;

  Future<void> setPin(String v) async {
    pin = v;
    await _p.setString('pin', v);
  }

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    pin = _p.getString('pin');
    role = _p.getString('role');
    code = _p.getString('wcode');
  }

  Future<void> set(String? r, [String? c]) async {
    role = r;
    code = c;
    if (r == null) {
      await _p.remove('role');
      await _p.remove('wcode');
    } else {
      await _p.setString('role', r);
      if (c != null) await _p.setString('wcode', c);
    }
    notifyListeners();
  }
}

/// Synchronisation Firebase :
///  - le مقاول écrit (collection `owners` = sauvegarde complète,
///    collection `accounts` = un document lisible par عامل grâce à son code) ;
///  - le عامل lit seulement `accounts/{code}`.
class Cloud extends ChangeNotifier {
  bool available = false;
  String? error;
  Timer? _debounce;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sub;

  Future<void> init() async {
    try {
      await Firebase.initializeApp();
      available = true;
    } catch (_) {
      available = false;
    }
  }

  User? get user => available ? FirebaseAuth.instance.currentUser : null;
  FirebaseFirestore get _db => FirebaseFirestore.instance;

  String _msg(Object e) {
    if (e is FirebaseAuthException) {
      switch (e.code) {
        case 'invalid-credential':
        case 'wrong-password':
        case 'user-not-found':
        case 'invalid-email':
          return t('الإيميل ولا كلمة السر غالطة', "E-mail ou mot de passe incorrect", "Wrong e-mail or password");
        case 'network-request-failed':
          return t('ما فماش إنترنت', "Pas de connexion internet", "No internet connection");
        case 'operation-not-allowed':
          return t('طريقة الدخول هذي موش مفعّلة في Firebase', "Cette méthode de connexion n'est pas activée dans Firebase", "This sign-in method is not enabled in Firebase");
        default:
          return t('مشكل: ${e.code}', 'Problème : ${e.code}', 'Problem: ${e.code}');
      }
    }
    return t('مشكل في الاتصال', "Problème de connexion", "Connection problem");
  }

  // ── مقاول ──
  /// Le مقاول n'utilise qu'un code secret : en interne c'est le mot de passe
  /// d'un compte e-mail fixe ([ownerEmail], jamais affiché). Le premier code
  /// saisi crée le compte ; ensuite le même code est exigé.
  static const ownerEmail = 'moqawil@pointage-app.com';

  Future<String?> ownerLogin(String code) async {
    final auth = FirebaseAuth.instance;
    try {
      await auth.createUserWithEmailAndPassword(
          email: ownerEmail, password: code);
      return null; // premier lancement : compte créé avec ce code
    } on FirebaseAuthException catch (e) {
      if (e.code != 'email-already-in-use') return _msg(e);
    } catch (e) {
      return _msg(e);
    }
    try {
      await auth.signInWithEmailAndPassword(email: ownerEmail, password: code);
      return null;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'invalid-credential' || e.code == 'wrong-password') {
        return t('الكود السري غالط', "Code secret incorrect", "Wrong secret code");
      }
      return _msg(e);
    } catch (e) {
      return _msg(e);
    }
  }

  /// Sauvegarde du مقاول dans le cloud (null si absente ou hors-ligne).
  Future<String?> pullOwner() async {
    final u = user;
    if (u == null) return null;
    try {
      final d = await _db
          .collection('owners')
          .doc(u.uid)
          .get()
          .timeout(const Duration(seconds: 8));
      if (!d.exists) return null;
      return d.data()?['data'] as String?;
    } catch (_) {
      return null;
    }
  }

  void schedulePush(Store s) {
    if (!available || user == null || s.readOnly) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 800), () => push(s));
  }

  Future<void> push(Store s) async {
    final u = user;
    if (u == null) return;
    try {
      final batch = _db.batch();
      batch.set(_db.collection('owners').doc(u.uid),
          {'data': s.backupJson(), 'ts': FieldValue.serverTimestamp()});
      for (final w in s.workers) {
        batch.set(_db.collection('accounts').doc(w.code),
            {...s.accountMap(w), 'ts': FieldValue.serverTimestamp()});
      }
      await batch.commit();
      error = null;
    } catch (e) {
      error = '$e';
    }
    notifyListeners();
  }

  void removeAccount(String code) {
    if (!available || user == null) return;
    _db.collection('accounts').doc(code).delete().catchError((_) {});
  }

  // ── عامل ──
  Future<String?> workerLogin(String code) async {
    try {
      if (FirebaseAuth.instance.currentUser == null) {
        await FirebaseAuth.instance.signInAnonymously();
      }
      final d = await _db.collection('accounts').doc(code).get();
      return d.exists ? null : t('الكود غالط', "Code incorrect", "Wrong code");
    } catch (e) {
      return _msg(e);
    }
  }

  Future<void> watchAccount(String code, Store s) async {
    await _sub?.cancel();
    try {
      if (FirebaseAuth.instance.currentUser == null) {
        await FirebaseAuth.instance.signInAnonymously();
      }
    } catch (_) {}
    _sub = _db.collection('accounts').doc(code).snapshots().listen(
      (d) => s.applyAccount(d.exists ? d.data() : null),
      onError: (e) {
        error = '$e';
        notifyListeners();
      },
    );
  }

  Future<void> signOut() async {
    _debounce?.cancel();
    await _sub?.cancel();
    _sub = null;
    if (available) {
      try {
        await FirebaseAuth.instance.signOut();
      } catch (_) {}
    }
  }
}

final session = Session();
final cloud = Cloud();
