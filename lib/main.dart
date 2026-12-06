import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud.dart';
import 'i18n.dart';
import 'login.dart';
import 'update.dart';

// ───────────────────────── Modèles & stockage ─────────────────────────

String genCode() {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final r = Random.secure();
  return List.generate(8, (_) => chars[r.nextInt(chars.length)]).join();
}

class Worker {
  Worker(this.id, this.name, this.rate, [this.halfRate, String? code])
      : code = code ?? genCode();
  final String id;
  final String code; // code personnel du عامل (lecture de son compte)
  String name;
  double rate; // prix d'une journée complète
  double? halfRate; // prix d'une demi-journée (null = moitié du prix complet)
  double get half => halfRate ?? rate / 2;
  String? photo; // photo réduite en base64

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'rate': rate,
        'half': halfRate,
        'code': code,
        'photo': photo,
      };
  factory Worker.fromJson(Map<String, dynamic> j) => Worker(
        j['id'],
        j['name'],
        (j['rate'] as num).toDouble(),
        (j['half'] as num?)?.toDouble(),
        j['code'] as String?,
      )..photo = j['photo'] as String?;
}

String dayKey(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

class Pay {
  Pay(this.id, this.workerId, this.amount, this.date);
  final String id;
  final String workerId;
  final double amount;
  final DateTime date;

  Map<String, dynamic> toJson() =>
      {'id': id, 'w': workerId, 'a': amount, 'd': dayKey(date)};
  factory Pay.fromJson(Map<String, dynamic> j) => Pay(j['id'], j['w'],
      (j['a'] as num).toDouble(), DateTime.parse(j['d']));
}

class Store extends ChangeNotifier {
  List<Worker> workers = [];
  // date -> (workerId -> 0.5 | 1.0). Absent = pas d'entrée.
  Map<String, Map<String, double>> att = {};
  int roundStep = 10;
  String currency = 'DT';
  late SharedPreferences _p;

  /// true pour un عامل : consultation seulement, rien n'est enregistré.
  bool readOnly = false;

  String backupJson() => jsonEncode({
        'workers': workers.map((e) => e.toJson()).toList(),
        'att': att,
        'payments': payments.map((e) => e.toJson()).toList(),
        'round': roundStep,
        'cur': currency,
      });

  /// Remplace toutes les données par une sauvegarde cloud (puis enregistre en local).
  void restore(String json) {
    final m = jsonDecode(json) as Map<String, dynamic>;
    workers = (m['workers'] as List)
        .map((e) => Worker.fromJson(e as Map<String, dynamic>))
        .toList();
    att = (m['att'] as Map<String, dynamic>).map((d, v) => MapEntry(
        d,
        (v as Map<String, dynamic>)
            .map((k, x) => MapEntry(k, (x as num).toDouble()))));
    payments = (m['payments'] as List)
        .map((e) => Pay.fromJson(e as Map<String, dynamic>))
        .toList();
    roundStep = (m['round'] as num?)?.toInt() ?? 10;
    currency = m['cur'] as String? ?? 'DT';
    _saveLocal();
    notifyListeners();
  }

  /// Compte d'un عامل (ce qu'il peut consulter) : cloud ou affichage local.
  Map<String, dynamic> accountMap(Worker w) => {
        'name': w.name,
        'rate': w.rate,
        'half': w.halfRate,
        'cur': currency,
        'photo': w.photo,
        'att': {
          for (final e in att.entries)
            if (e.value[w.id] != null) e.key: e.value[w.id],
        },
        'pays': [
          for (final p in payments)
            if (p.workerId == w.id) p.toJson(),
        ],
      };

  /// Compte d'un عامل reçu du cloud (null = pas encore / supprimé).
  void applyAccount(Map<String, dynamic>? d) {
    readOnly = true;
    if (d == null) {
      workers = [];
      att = {};
      payments = [];
    } else {
      final w = Worker('me', d['name'] as String, (d['rate'] as num).toDouble(),
          (d['half'] as num?)?.toDouble(), 'me')
        ..photo = d['photo'] as String?;
      workers = [w];
      att = {
        for (final e in (d['att'] as Map<String, dynamic>? ?? {}).entries)
          e.key: {'me': (e.value as num).toDouble()},
      };
      payments = [
        for (final e in (d['pays'] as List? ?? []))
          Pay.fromJson({...(e as Map<String, dynamic>), 'w': 'me'}),
      ];
      currency = d['cur'] as String? ?? 'DT';
    }
    notifyListeners();
  }

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    workers = [];
    att = {};
    payments = [];
    final w = _p.getString('workers');
    if (w != null) {
      workers = (jsonDecode(w) as List)
          .map((e) => Worker.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    final a = _p.getString('att');
    if (a != null) {
      att = (jsonDecode(a) as Map<String, dynamic>).map(
        (d, m) => MapEntry(
          d,
          (m as Map<String, dynamic>).map(
            (k, v) => MapEntry(k, (v as num).toDouble()),
          ),
        ),
      );
    }
    final py = _p.getString('payments');
    if (py != null) {
      payments = (jsonDecode(py) as List)
          .map((e) => Pay.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    roundStep = _p.getInt('round') ?? 10;
    currency = _p.getString('cur') ?? 'DT';
    // anciens enregistrements sans code : on enregistre les codes générés
    if (workers.isNotEmpty && !(_p.getString('workers') ?? '').contains('"code"')) {
      _saveLocal();
    }
    notifyListeners();
  }

  void _save() {
    if (readOnly) return;
    _saveLocal();
    notifyListeners();
    cloud.schedulePush(this);
  }

  void _saveLocal() {
    _p.setString(
      'workers',
      jsonEncode(workers.map((e) => e.toJson()).toList()),
    );
    _p.setString('att', jsonEncode(att));
    _p.setString('payments', jsonEncode(payments.map((e) => e.toJson()).toList()));
    _p.setInt('round', roundStep);
    _p.setString('cur', currency);
  }

  void saveWorker(Worker w) {
    if (!workers.any((e) => e.id == w.id)) workers.add(w);
    _save();
  }

  void deleteWorker(Worker w) {
    cloud.removeAccount(w.code);
    workers.removeWhere((e) => e.id == w.id);
    payments.removeWhere((p) => p.workerId == w.id);
    for (final m in att.values) {
      m.remove(w.id);
    }
    _save();
  }

  double value(DateTime d, String id) => att[dayKey(d)]?[id] ?? 0;

  void mark(DateTime d, String id, double v) {
    final m = att.putIfAbsent(dayKey(d), () => {});
    if (v == 0) {
      m.remove(id);
    } else {
      m[id] = v;
    }
    _save();
  }

  /// Applique la même valeur (0, 0.5 ou 1) à tous les salariés pour un jour.
  void markAll(DateTime d, double v) {
    final m = att.putIfAbsent(dayKey(d), () => {});
    for (final w in workers) {
      if (v == 0) {
        m.remove(w.id);
      } else {
        m[w.id] = v;
      }
    }
    _save();
  }

  // ───── Comptes : gains, paiements, crédit ─────
  List<Pay> payments = [];

  void addPayment(String workerId, double amount, DateTime date) {
    payments.add(Pay(DateTime.now().microsecondsSinceEpoch.toString(),
        workerId, amount, date));
    _save();
  }

  void removePayment(String id) {
    payments.removeWhere((p) => p.id == id);
    _save();
  }

  /// Gains par jour d'un salarié, du plus ancien au plus récent.
  List<(DateTime, double)> earningsOf(Worker w) {
    final out = <(DateTime, double)>[];
    for (final e in att.entries) {
      final v = e.value[w.id];
      if (v == null) continue;
      out.add((DateTime.parse(e.key), v == 1 ? w.rate : w.half));
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out;
  }

  double earned(Worker w) => earningsOf(w).fold(0.0, (s, e) => s + e.$2);

  double paidTotal(Worker w) => payments
      .where((p) => p.workerId == w.id)
      .fold(0.0, (s, p) => s + p.amount);

  /// > 0 : crédit (le salarié doit encore recevoir) ; < 0 : avance.
  double balance(Worker w) => earned(w) - paidTotal(w);

  int countAll(String id, double v) =>
      att.values.where((m) => m[id] == v).length;

  /// Dernier jour entièrement payé quand le total payé vaut [paid].
  DateTime? paidThrough(Worker w, double paid) {
    DateTime? last;
    var cum = 0.0;
    for (final e in earningsOf(w)) {
      cum += e.$2;
      if (cum <= paid + 0.001) {
        last = e.$1;
      } else {
        break;
      }
    }
    return last;
  }

  /// Jours pas encore payés (FIFO) : (date, reste dû ce jour-là).
  List<(DateTime, double)> unpaidDays(Worker w) {
    var paid = paidTotal(w);
    final out = <(DateTime, double)>[];
    for (final e in earningsOf(w)) {
      if (paid >= e.$2 - 0.001) {
        paid -= e.$2;
        continue;
      }
      out.add((e.$1, e.$2 - paid));
      paid = 0;
    }
    return out;
  }

  /// Répartit [cash] : jours les plus anciens d'abord, tous les salariés
  /// ensemble. Si l'argent ne couvre pas tout un jour, ce dernier jour est
  /// partagé au prorata (arrondi vers le bas au pas d'arrondi).
  Map<String, double> autoPlan(double cash) {
    final byDay = <DateTime, Map<String, double>>{};
    for (final w in workers) {
      for (final u in unpaidDays(w)) {
        byDay.putIfAbsent(u.$1, () => {})[w.id] = u.$2;
      }
    }
    final days = byDay.keys.toList()..sort();
    final plan = <String, double>{};
    var left = cash;
    for (final d in days) {
      final m = byDay[d]!;
      final sum = m.values.fold(0.0, (s, x) => s + x);
      if (left >= sum - 0.001) {
        m.forEach((id, x) => plan[id] = (plan[id] ?? 0) + x);
        left -= sum;
      } else {
        m.forEach((id, x) {
          final part = ((left * x / sum) / roundStep).floor() * roundStep;
          plan[id] = (plan[id] ?? 0) + part;
        });
        break;
      }
    }
    return plan;
  }

  void setSettings({int? step, String? cur}) {
    roundStep = step ?? roundStep;
    currency = cur ?? currency;
    _save();
  }

  /// Nombre de jours (0.5 = demi) d'un salarié sur la période [a, b].
  double daysFor(String id, DateTime a, DateTime b) {
    double t = 0;
    for (var d = a; !d.isAfter(b); d = d.add(const Duration(days: 1))) {
      t += value(d, id);
    }
    return t;
  }

  /// Nombre de jours égaux à [v] (1 ou 0.5) sur la période.
  int countFor(String id, DateTime a, DateTime b, double v) {
    int n = 0;
    for (var d = a; !d.isAfter(b); d = d.add(const Duration(days: 1))) {
      if (value(d, id) == v) n++;
    }
    return n;
  }

  double roundAmount(double x) =>
      (x / roundStep).round() * roundStep.toDouble();
}

final store = Store();

// ───────────────────────── Application ─────────────────────────

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('fr');
  await initializeDateFormatting('en');
  await lang.load();
  await store.load();
  await session.load();
  await cloud.init();
  await bootSession();
  runApp(const PointageApp());
}

/// Textes arabes, mais dates en chiffres latins : 15/11/2026.
class _DatesDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _DatesDelegate();
  @override
  bool isSupported(Locale l) => l.languageCode == 'ar';
  @override
  Future<MaterialLocalizations> load(Locale l) async {
    await initializeDateFormatting('fr');
    return MaterialLocalizationAr(
      fullYearFormat: DateFormat('y', 'fr'),
      compactDateFormat: DateFormat('dd/MM/yyyy', 'fr'),
      shortDateFormat: DateFormat('dd/MM/yy', 'fr'),
      mediumDateFormat: DateFormat('EEE d MMM', 'fr'),
      longDateFormat: DateFormat('EEEE d MMMM y', 'fr'),
      yearMonthFormat: DateFormat('MMMM y', 'fr'),
      shortMonthDayFormat: DateFormat('d MMM', 'fr'),
      decimalFormat: NumberFormat('#,##0.###', 'fr'),
      twoDigitZeroPaddedFormat: NumberFormat('00', 'fr'),
    );
  }

  @override
  bool shouldReload(_DatesDelegate old) => false;
}

const kSeed = Color(0xFF6C5CE7);

class PointageApp extends StatelessWidget {
  const PointageApp({super.key});

  ThemeData _theme(Brightness b) {
    final scheme = ColorScheme.fromSeed(seedColor: kSeed, brightness: b);
    final base = ThemeData(colorScheme: scheme, useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: b == Brightness.light
          ? const Color(0xFFF4F3FB)
          : null,
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lang,
    builder: (_, _) => MaterialApp(
      title: t('الحضور', 'Présence', 'Attendance'),
      debugShowCheckedModeBanner: false,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      locale: lang.locale,
      supportedLocales: const [Locale('ar', 'TN'), Locale('fr'), Locale('en')],
      localizationsDelegates: const [
        _DatesDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const Gate(),
    ),
  );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => checkForUpdate(context));
  }

  @override
  Widget build(BuildContext context) {
    // Le عامل ne voit que son compte et le calendrier (lecture seule).
    final owner = !store.readOnly;
    final dests = <NavigationDestination>[
      if (owner)
        NavigationDestination(
          icon: Icon(Icons.fact_check_outlined),
          selectedIcon: Icon(Icons.fact_check),
          label: t('الحضور', "Présence", "Attendance"),
        ),
      NavigationDestination(
        icon: Icon(Icons.payments_outlined),
        selectedIcon: Icon(Icons.payments),
        label: t('الحساب', "Comptes", "Accounts"),
      ),
      NavigationDestination(
        icon: Icon(Icons.calendar_month_outlined),
        selectedIcon: Icon(Icons.calendar_month),
        label: t('التقويم', "Calendrier", "Calendar"),
      ),
      if (!owner)
        NavigationDestination(
          icon: Icon(Icons.person_outline),
          selectedIcon: Icon(Icons.person),
          label: t('ملفي', "Mon profil", "My profile"),
        ),
      if (owner)
        NavigationDestination(
          icon: Icon(Icons.groups_outlined),
          selectedIcon: Icon(Icons.groups),
          label: t('العمال', "Ouvriers", "Workers"),
        ),
    ];
    if (tab >= dests.length) tab = 0;
    return Scaffold(
      // Les pages ne sont PAS const : sinon Flutter ne les reconstruit pas
      // quand les données changent et les couleurs ne se mettent pas à jour.
      body: ListenableBuilder(
        listenable: store,
        builder: (_, _) => [
          // ignore: prefer_const_constructors
          if (owner) PointagePage(),
          // ignore: prefer_const_constructors
          RecapPage(),
          // ignore: prefer_const_constructors
          CalendarPage(),
          // ignore: prefer_const_constructors
          if (!owner) ProfilePage(),
          // ignore: prefer_const_constructors
          if (owner) WorkersPage(),
        ][tab],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: dests,
      ),
    );
  }
}

// ───────────────────────── Composants ─────────────────────────

class GradientHeader extends StatelessWidget {
  const GradientHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.child,
    this.action,
  });
  final String title;
  final String? subtitle;
  final Widget? child;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        20,
        MediaQuery.of(context).padding.top + 16,
        20,
        22,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF6C5CE7), Color(0xFF9B8CFF)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ?action,
            ],
          ),
          if (subtitle != null)
            Text(
              subtitle!,
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          if (child != null) ...[const SizedBox(height: 14), child!],
        ],
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).hintColor),
      ),
    ),
  );
}

String initials(String n) => n
    .trim()
    .split(RegExp(r'\s+'))
    .take(2)
    .map((e) => e.isEmpty ? '' : e[0].toUpperCase())
    .join();

Widget avatar(BuildContext c, String name, [String? photo]) =>
    bigAvatar(c, name, photo, r: 22);

String money(double v) => NumberFormat('#,##0', 'fr_FR').format(v);

// ───────────────────────── Pointage ─────────────────────────

class PointagePage extends StatefulWidget {
  const PointagePage({super.key});
  @override
  State<PointagePage> createState() => _PointagePageState();
}

class _PointagePageState extends State<PointagePage> {
  DateTime date = DateUtils.dateOnly(DateTime.now());

  void shift(int d) => setState(() => date = date.add(Duration(days: d)));

  Future<void> pick() async {
    final r = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      locale: lang.locale,
    );
    if (r != null) setState(() => date = r);
  }

  Widget _choice(
    BuildContext c,
    String text,
    double value,
    double current,
    Color color,
    VoidCallback onTap,
  ) {
    final on = current == value;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 50,
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? color : color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: on ? Colors.white : color,
          ),
        ),
      ),
    );
  }

  bool selecting = false;
  final Set<String> sel = {};

  void toggleSel(String id) => setState(() {
    if (!sel.remove(id)) sel.add(id);
  });

  void exitSelecting() => setState(() {
    selecting = false;
    sel.clear();
  });

  /// Applique [v] à la sélection (ou à tous si on n'est pas en sélection).
  void applyBulk(double v) {
    if (!selecting) {
      store.markAll(date, v);
      return;
    }
    if (sel.isEmpty) return;
    for (final id in sel) {
      store.mark(date, id, v);
    }
    exitSelecting();
  }

  Widget _bulk(String text, IconData icon, double v) => Expanded(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: FilledButton.tonalIcon(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 4),
        ),
        onPressed: () => applyBulk(v),
        icon: Icon(icon, size: 18),
        label: Text(text, style: const TextStyle(fontSize: 12)),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final full = store.workers
        .where((w) => store.value(date, w.id) == 1)
        .length;
    final half = store.workers
        .where((w) => store.value(date, w.id) == 0.5)
        .length;
    final label = DateFormat('EEEE dd/MM/yyyy', lang.dateLocale).format(date);
    return Column(
      children: [
        GradientHeader(
          title: t('الحضور', "Présence", "Attendance"),
          subtitle: t('$full نهار كامل · $half نص نهار', '$full journées complètes · $half demi-journées', '$full full days · $half half days'),
          child: Row(
            children: [
              IconButton(
                onPressed: () => shift(-1),
                icon: const Icon(Icons.chevron_left, color: Colors.white),
              ),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: pick,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.calendar_month,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          label[0].toUpperCase() + label.substring(1),
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                onPressed: () => shift(1),
                icon: const Icon(Icons.chevron_right, color: Colors.white),
              ),
            ],
          ),
        ),
        if (store.workers.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          selecting
                              ? t('محدّدين: ${sel.length} — اختار الحالة:', 'Sélectionnés : ${sel.length} — choisissez le statut :', 'Selected: ${sel.length} — choose status:')
                              : t('الكل مرة وحدة:', "Tous en une fois :", "All at once:"),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (selecting) ...[
                        TextButton(
                          onPressed: () => setState(() {
                            if (sel.length == store.workers.length) {
                              sel.clear();
                            } else {
                              sel.addAll(store.workers.map((w) => w.id));
                            }
                          }),
                          child: Text(t('الكل', "Tous", "All")),
                        ),
                        TextButton(
                          onPressed: exitSelecting,
                          child: Text(t('إلغاء', "Annuler", "Cancel")),
                        ),
                      ] else
                        TextButton.icon(
                          onPressed: () => setState(() => selecting = true),
                          icon: const Icon(Icons.checklist, size: 18),
                          label: Text(t('حدّد شوية عباد', "Sélectionner des ouvriers", "Select workers")),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _bulk(selecting ? t('كامل', "Complet", "Full") : t('الكل كامل', "Tous complets", "All full"), Icons.done_all, 1),
                    _bulk(
                      selecting ? t('نص نهار', "Demi-journée", "Half day") : t('الكل نص نهار', "Tous demi-journée", "All half day"),
                      Icons.timelapse,
                      0.5,
                    ),
                    _bulk(selecting ? t('غايب', "Absent", "Absent") : t('مسح', "Effacer", "Clear"), Icons.clear_all, 0),
                  ],
                ),
              ],
            ),
          ),
        Expanded(
          child: store.workers.isEmpty
              ? EmptyState(t('ما فماش عمال.\nزيد عامل من تبويب «العمال».', "Aucun ouvrier.\nAjoutez-en depuis l'onglet « Ouvriers ».", "No workers.\nAdd one from the \"Workers\" tab."))
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: store.workers.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final w = store.workers[i];
                    final v = store.value(date, w.id);
                    final picked = sel.contains(w.id);
                    final statusColor = v == 1
                        ? Colors.green
                        : v == 0.5
                        ? Colors.orange
                        : Colors.redAccent;
                    final statusText = v == 1
                        ? t('كامل', "Complet", "Full")
                        : (v == 0.5 ? t('نص نهار', "Demi-journée", "Half day") : t('غايب', "Absent", "Absent"));
                    return Card(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(22),
                        side: BorderSide(
                          color: picked
                              ? Theme.of(context).colorScheme.primary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(22),
                        onTap: selecting ? () => toggleSel(w.id) : null,
                        onLongPress: selecting
                            ? null
                            : () => setState(() {
                                selecting = true;
                                sel.add(w.id);
                              }),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              selecting
                                  ? Checkbox(
                                      value: picked,
                                      onChanged: (_) => toggleSel(w.id),
                                    )
                                  : avatar(context, w.name, w.photo),
                              const SizedBox(width: 12),
                              Expanded(
                                child: InkWell(
                                  onTap: selecting
                                      ? () => toggleSel(w.id)
                                      : () => editWorker(context, w),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        w.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 15,
                                        ),
                                      ),
                                      Text(
                                        w.halfRate == null
                                            ? '${money(w.rate)} ${store.currency} ✎'
                                            : '${money(w.rate)} · ${money(w.half)} ✎',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(context).hintColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (selecting)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: statusColor.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    statusText,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: statusColor,
                                    ),
                                  ),
                                )
                              else ...[
                                _choice(
                                  context,
                                  t('غايب', "Absent", "Absent"),
                                  0,
                                  v,
                                  Colors.redAccent,
                                  () => store.mark(date, w.id, 0),
                                ),
                                const SizedBox(width: 6),
                                _choice(
                                  context,
                                  t('نص نهار', "Demi-journée", "Half day"),
                                  0.5,
                                  v,
                                  Colors.orange,
                                  () => store.mark(date, w.id, 0.5),
                                ),
                                const SizedBox(width: 6),
                                _choice(
                                  context,
                                  t('كامل', "Complet", "Full"),
                                  1,
                                  v,
                                  Colors.green,
                                  () => store.mark(date, w.id, 1),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// ───────────────────────── Récapitulatif ─────────────────────────

Future<DateTime?> pickDate(BuildContext c, DateTime initial) => showDatePicker(
    context: c,
    initialDate: initial,
    firstDate: DateTime(2020),
    lastDate: DateTime(2100),
    locale: lang.locale);

DateFormat get _fmtDate => DateFormat('dd/MM/yyyy', lang.dateLocale);

class RecapPage extends StatelessWidget {
  const RecapPage({super.key});

  @override
  Widget build(BuildContext context) {
    final credit = store.workers.fold<double>(0, (s, w) {
      final b = store.balance(w);
      return s + (b > 0 ? b : 0);
    });
    final paid =
        store.workers.fold<double>(0, (s, w) => s + store.paidTotal(w));

    return Column(children: [
      GradientHeader(
        title: t('الحساب', "Comptes", "Accounts"),
        subtitle: store.readOnly ? t('الحساب متاعك', "Votre compte", "Your account") : t('من أقدم نهار حتى اليوم', "Depuis le premier jour jusqu'à aujourd'hui", "From the first day until today"),
        action: IconButton(
            onPressed: () => _settings(context),
            icon: const Icon(Icons.tune, color: Colors.white)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${money(credit)} ${store.currency}',
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.w700)),
          Text(
              t('باقي للعباد (كريدي) · اللي تخلّص ${money(paid)} ${store.currency}', 'Reste dû aux ouvriers (crédit) · Déjà payé ${money(paid)} ${store.currency}', 'Owed to workers (credit) · Already paid ${money(paid)} ${store.currency}'),
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ]),
      ),
      if (store.workers.isNotEmpty && !store.readOnly)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => _autoPay(context),
              icon: const Icon(Icons.auto_awesome),
              label: Text(t('دفع تلقائي حسب الفلوس', "Paiement automatique selon l'argent", "Auto-pay from cash")),
            ),
          ),
        ),
      Expanded(
        child: store.workers.isEmpty
            ? EmptyState(t('ما فماش عمال.', "Aucun ouvrier.", "No workers."))
            : ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: store.workers.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final w = store.workers[i];
                  final earned = store.earned(w);
                  final paidW = store.paidTotal(w);
                  final bal = earned - paidW;
                  final through = store.paidThrough(w, paidW);
                  final nf = store.countAll(w.id, 1);
                  final nh = store.countAll(w.id, 0.5);
                  final color = bal > 0.001
                      ? Colors.orange.shade800
                      : (bal < -0.001 ? Colors.blue : Colors.green);
                  final label = bal > 0.001
                      ? t('باقي له', "Reste dû", "Balance due")
                      : (bal < -0.001 ? t('سلف', "Avance", "Advance") : t('خالص ✓', "Payé ✓", "Paid ✓"));
                  return Card(
                    child: ListTile(
                      isThreeLine: true,
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      leading: avatar(context, w.name, w.photo),
                      title: Text(w.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(
                          t('$nf كامل · $nh نص نهار\nكسب ${money(earned)} · خلّص ${money(paidW)}\n${through == null ? 'ما تخلّص حتى نهار' : 'مخلّص حتى ${_fmtDate.format(through)}'}', '$nf complets · $nh demi-journées\nGagné ${money(earned)} · Payé ${money(paidW)}\n${through == null ? 'Aucun jour payé' : 'Payé jusqu\'au ${_fmtDate.format(through)}'}', '$nf full · $nh half days\nEarned ${money(earned)} · Paid ${money(paidW)}\n${through == null ? 'No day paid yet' : 'Paid until ${_fmtDate.format(through)}'}')),
                      onTap: () => _workerSheet(context, w),
                      trailing: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(label,
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: color)),
                          Text('${money(bal.abs())} ${store.currency}',
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: color)),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    ]);
  }

  /// Paiement automatique : le gérant écrit l'argent qu'il a, l'app paie du
  /// jour le plus ancien au plus récent selon le salaire de chaque employé.
  void _autoPay(BuildContext context) {
    final cashC = TextEditingController();
    var date = DateUtils.dateOnly(DateTime.now());
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(builder: (ctx, set) {
        final cash = double.tryParse(cashC.text.replaceAll(',', '.')) ?? 0;
        final plan = store.autoPlan(cash);
        final used = plan.values.fold<double>(0, (s, x) => s + x);
        return AlertDialog(
          title: Text(t('دفع تلقائي', "Paiement automatique", "Auto payment")),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                  controller: cashC,
                  autofocus: true,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => set(() {}),
                  decoration: InputDecoration(
                    labelText: t('الفلوس اللي عند الجيران (${store.currency})', 'Argent disponible (${store.currency})', 'Cash available (${store.currency})'),
                    prefixIcon: const Icon(Icons.account_balance_wallet),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final d = await pickDate(ctx, date);
                    if (d != null) set(() => date = d);
                  },
                  icon: const Icon(Icons.event),
                  label: Text(t('نهار الخلاص: ${_fmtDate.format(date)}', 'Date de paiement : ${_fmtDate.format(date)}', 'Payment date: ${_fmtDate.format(date)}')),
                ),
                const SizedBox(height: 8),
                if (cash > 0) ...[
                  for (final w in store.workers)
                    if ((plan[w.id] ?? 0) > 0) _planRow(w, plan[w.id]!),
                  if (used == 0)
                    Padding(
                      padding: EdgeInsets.all(8),
                      child: Text(t('ما فماش حاجة تتخلّص (الكل خالص ولا المبلغ صغير برشا)', 'Rien à payer (tout est payé ou montant trop petit)', 'Nothing to pay (all paid or amount too small)')),
                    ),
                  const Divider(),
                  Text(
                      t('اللي يتخلّص: ${money(used)} · فاضل: ${money(cash - used)} ${store.currency}', 'À payer : ${money(used)} · Reste : ${money(cash - used)} ${store.currency}', 'To pay: ${money(used)} · Left: ${money(cash - used)} ${store.currency}'),
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ],
              ]),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t('إلغاء', "Annuler", "Cancel"))),
            FilledButton(
              onPressed: used > 0
                  ? () {
                      plan.forEach((id, amt) {
                        if (amt > 0) store.addPayment(id, amt, date);
                      });
                      Navigator.pop(ctx);
                    }
                  : null,
              child: Text(t('ادفع', "Payer", "Pay")),
            ),
          ],
        );
      }),
    );
  }

  Widget _planRow(Worker w, double amt) {
    final through = store.paidThrough(w, store.paidTotal(w) + amt);
    final after = store.balance(w) - amt;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(w.name, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
          t('${through == null ? 'ما كمّل حتى نهار' : 'يغطّي حتى ${_fmtDate.format(through)}'}\nيبقى له: ${money(after < 0 ? 0 : after)}', '${through == null ? 'Ne couvre aucun jour' : 'Couvre jusqu\'au ${_fmtDate.format(through)}'}\nReste dû : ${money(after < 0 ? 0 : after)}', '${through == null ? 'Covers no full day' : 'Covers until ${_fmtDate.format(through)}'}\nBalance: ${money(after < 0 ? 0 : after)}')),
      trailing: Text('+${money(amt)}',
          style: const TextStyle(
              color: Colors.green, fontWeight: FontWeight.w700, fontSize: 16)),
    );
  }

  /// Détail d'un employé : gains, paiements, crédit + paiement manuel.
  void _workerSheet(BuildContext context, Worker w) {
    final amountC = TextEditingController();
    var date = DateUtils.dateOnly(DateTime.now());
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, set) => ListenableBuilder(
          listenable: store,
          builder: (_, _) {
            final earned = store.earned(w);
            final paid = store.paidTotal(w);
            final bal = earned - paid;
            final pays = store.payments.where((p) => p.workerId == w.id).toList()
              ..sort((a, b) => b.date.compareTo(a.date));
            Widget line(String k, String v, [Color? c]) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    Expanded(child: Text(k)),
                    Text(v,
                        style: TextStyle(
                            fontWeight: FontWeight.w700, color: c)),
                  ]),
                );
            return Padding(
              padding: EdgeInsets.fromLTRB(
                  20, 0, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(w.name,
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    line(t('كسب (الجملة)', "Gains (total)", "Earned (total)"), '${money(earned)} ${store.currency}'),
                    line(t('خلّص', "Payé", "Paid"), '${money(paid)} ${store.currency}'),
                    line(bal >= 0 ? t('باقي له (كريدي)', "Reste dû (crédit)", "Balance due (credit)") : t('سلف عليه', "Avance prise", "Advance taken"),
                        '${money(bal.abs())} ${store.currency}',
                        bal > 0.001 ? Colors.orange.shade800 : Colors.green),
                    if (!store.readOnly) ...[
                    const Divider(height: 24),
                    TextField(
                      controller: amountC,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                          labelText: t('خلاص جديد (${store.currency})', 'Nouveau paiement (${store.currency})', 'New payment (${store.currency})'),
                          prefixIcon: const Icon(Icons.payments)),
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final d = await pickDate(ctx, date);
                            if (d != null) set(() => date = d);
                          },
                          icon: const Icon(Icons.event),
                          label: Text(_fmtDate.format(date)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () {
                          final a = double.tryParse(
                              amountC.text.replaceAll(',', '.'));
                          if (a == null || a <= 0) return;
                          store.addPayment(w.id, a, date);
                          amountC.clear();
                        },
                        child: Text(t('سجّل', "Enregistrer", "Save")),
                      ),
                    ]),
                    ],
                    if (pays.isNotEmpty) ...[
                      const Divider(height: 24),
                      Text(t('الخلاصات اللي تعدّت', "Paiements passés", "Past payments"),
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      for (final p in pays)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.check_circle,
                              color: Colors.green),
                          title: Text(
                              '${money(p.amount)} ${store.currency}'),
                          subtitle: Text(_fmtDate.format(p.date)),
                          trailing: store.readOnly ? null : IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => store.removePayment(p.id),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _settings(BuildContext context) {
    final cur = TextEditingController(text: store.currency);
    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, set) => store.readOnly ? _workerSettings(ctx) : AlertDialog(
          title: Text(t('الإعدادات', "Paramètres", "Settings")),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: cur,
                decoration: InputDecoration(labelText: t('العملة', "Devise", "Currency")),
              ),
              const SizedBox(height: 16),
              const LangPicker(),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(t('قرّب المبالغ لـ :', "Arrondir les montants à :", "Round amounts to:")),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final s in [1, 5, 10, 50, 100])
                    ChoiceChip(
                      label: Text('$s'),
                      selected: store.roundStep == s,
                      onSelected: (_) {
                        store.setSettings(step: s);
                        set(() {});
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              const VersionLabel(),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                logout();
              },
              child: Text(t('خروج', "Déconnexion", "Log out")),
            ),
            FilledButton(
              onPressed: () {
                store.setSettings(
                  cur: cur.text.trim().isEmpty ? 'DT' : cur.text.trim(),
                );
                Navigator.pop(ctx);
              },
              child: Text(t('موافق', "OK", "OK")),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── Salariés ─────────────────────────

/// Choisit une photo (appareil photo / galerie) ; renvoie du base64 réduit.
Future<String?> pickPhoto(BuildContext context, String? current) async {
  final src = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.photo_camera),
          title: Text(t('صوّر', "Prendre une photo", "Take a photo")),
          onTap: () => Navigator.pop(ctx, 'camera'),
        ),
        ListTile(
          leading: const Icon(Icons.photo_library),
          title: Text(t('اختار من الصور', "Choisir dans la galerie", "Choose from gallery")),
          onTap: () => Navigator.pop(ctx, 'gallery'),
        ),
        if (current != null)
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: Text(t('فسخ الصورة', "Supprimer la photo", "Remove photo")),
            onTap: () => Navigator.pop(ctx, 'remove'),
          ),
      ]),
    ),
  );
  if (src == null) return current;
  if (src == 'remove') return null;
  try {
    final x = await ImagePicker().pickImage(
      source: src == 'camera' ? ImageSource.camera : ImageSource.gallery,
      maxWidth: 300,
      maxHeight: 300,
      imageQuality: 70,
    );
    if (x == null) return current;
    return base64Encode(await x.readAsBytes());
  } catch (_) {
    return current;
  }
}

Widget bigAvatar(BuildContext c, String name, String? photo, {double r = 44}) =>
    Container(
      width: r * 2,
      height: r * 2,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: photo == null
            ? const LinearGradient(
                colors: [Color(0xFF6C5CE7), Color(0xFF9B8CFF)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight)
            : null,
        image: photo != null
            ? DecorationImage(
                image: MemoryImage(base64Decode(photo)), fit: BoxFit.cover)
            : null,
      ),
      child: photo == null
          ? Icon(Icons.person_rounded, size: r * 1.25, color: Colors.white)
          : null,
    );

Future<void> confirmLogout(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(t('تخرج من التطبيق؟', "Quitter l'application ?", "Leave the app?")),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('إلغاء', "Annuler", "Cancel"))),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('خروج', "Déconnexion", "Log out"))),
      ],
    ),
  );
  if (ok == true) await logout();
}

void editWorker(BuildContext context, [Worker? w]) {
  String fmt(double v) => v.toStringAsFixed(v % 1 == 0 ? 0 : 2);
  final name = TextEditingController(text: w?.name ?? '');
  final rate = TextEditingController(text: w == null ? '' : fmt(w.rate));
  final half = TextEditingController(text: w == null ? '' : fmt(w.half));
  String? photo = w?.photo;
  double? parse(TextEditingController c) =>
      double.tryParse(c.text.replaceAll(',', '.'));
  const kb = TextInputType.numberWithOptions(decimal: true);
  showDialog(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(w == null ? t('عامل جديد', "Nouvel ouvrier", "New worker") : t('البروفيل', "Profil", "Profile")),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onTap: () async {
                  final p = await pickPhoto(ctx, photo);
                  set(() => photo = p);
                },
                child: Stack(children: [
                  bigAvatar(ctx, name.text.isEmpty ? '?' : name.text, photo),
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: CircleAvatar(
                      radius: 15,
                      backgroundColor: Theme.of(ctx).colorScheme.primary,
                      child: const Icon(Icons.camera_alt,
                          size: 16, color: Colors.white),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: name,
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => set(() {}),
                decoration: InputDecoration(
                  labelText: t('الاسم', "Nom", "Name"),
                  prefixIcon: Icon(Icons.person),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: rate,
                keyboardType: kb,
                decoration: InputDecoration(
                  labelText: t('ثمن النهار الكامل (${store.currency})', 'Prix journée complète (${store.currency})', 'Full day rate (${store.currency})'),
                  helperText: w == null ? t('نص النهار يتحسب وحدو (النصف)', 'La demi-journée est calculée seule (moitié)', 'Half day is calculated automatically (half)') : null,
                  prefixIcon: const Icon(Icons.wb_sunny),
                ),
                onChanged: (_) {
                  if (w != null) return; // en modification, le prix du demi-jour reste libre
                  final r = parse(rate);
                  half.text = r == null ? '' : fmt(r / 2);
                },
              ),
              // Le prix du demi-jour n'apparaît pas à la création (calculé
              // automatiquement) ; on peut le changer en modifiant le profil.
              if (w != null) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: half,
                  keyboardType: kb,
                  decoration: InputDecoration(
                    labelText: t('ثمن نص النهار (${store.currency})', 'Prix demi-journée (${store.currency})', 'Half day rate (${store.currency})'),
                    prefixIcon: const Icon(Icons.timelapse),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('إلغاء', "Annuler", "Cancel")),
          ),
          FilledButton(
            onPressed: () {
              final r = parse(rate);
              if (name.text.trim().isEmpty || r == null) return;
              final worker = w ??
                  Worker(DateTime.now().microsecondsSinceEpoch.toString(), '', 0);
              worker.name = name.text.trim();
              worker.rate = r;
              worker.photo = photo;
              final h = w == null ? null : parse(half);
              worker.halfRate = (h == null || (h - r / 2).abs() < 0.001) ? null : h;
              store.saveWorker(worker);
              Navigator.pop(ctx);
            },
            child: Text(t('سجّل', "Enregistrer", "Save")),
          ),
        ],
      ),
    ),
  );
}

/// Page « ملفي » du عامل : ses infos (lecture seule) + déconnexion.
class ProfilePage extends StatelessWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context) {
    final w = store.workers.isEmpty ? null : store.workers.first;
    Widget line(IconData i, String k, String v) => ListTile(
          leading: Icon(i),
          title: Text(k),
          trailing:
              Text(v, style: const TextStyle(fontWeight: FontWeight.w700)),
        );
    return Column(children: [
      GradientHeader(title: t('ملفي', "Mon profil", "My profile")),
      Expanded(
        child: ListView(padding: const EdgeInsets.all(20), children: [
          if (w != null) ...[
            Center(child: bigAvatar(context, w.name, w.photo, r: 56)),
            const SizedBox(height: 12),
            Center(
              child: Text(w.name,
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 16),
            Card(
              child: Column(children: [
                line(Icons.wb_sunny, t('نهار كامل', "Journée complète", "Full day"),
                    '${money(w.rate)} ${store.currency}'),
                if (w.halfRate != null)
                  line(Icons.timelapse, t('نص نهار', "Demi-journée", "Half day"),
                      '${money(w.half)} ${store.currency}'),
                if (session.code != null)
                  line(Icons.key, t('الكود', "Code", "Code"), session.code!),
              ]),
            ),
          ] else
            EmptyState(t('ما لقينا حسابك. اطلب من المقاول.', "Compte introuvable. Demandez à l'entrepreneur.", "Account not found. Ask the contractor.")),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: () => confirmLogout(context),
            icon: const Icon(Icons.logout),
            label: Text(t('خروج', "Déconnexion", "Log out")),
          ),
        ]),
      ),
    ]);
  }
}

class WorkersPage extends StatelessWidget {
  const WorkersPage({super.key});

  Future<void> _delete(BuildContext context, Worker w) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('تفسخ ${w.name} ؟', 'Supprimer ${w.name} ?', 'Delete ${w.name}?')),
        content: Text(t('تاريخ الحضور متاعو يتفسخ زادة.', "Son historique de présence sera aussi supprimé.", "Their attendance history will be deleted too.")),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('إلغاء', "Annuler", "Cancel")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('فسخ', "Supprimer", "Delete")),
          ),
        ],
      ),
    );
    if (ok == true) store.deleteWorker(w);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => editWorker(context),
        icon: const Icon(Icons.person_add),
        label: Text(t('زيد عامل', "Ajouter un ouvrier", "Add worker")),
      ),
      body: Column(
        children: [
          GradientHeader(
            title: t('العمال', "Ouvriers", "Workers"),
            subtitle:
                '${store.workers.length} ${t('عامل', 'ouvriers', 'workers')} · ${cloud.available && cloud.user != null ? (cloud.error == null ? t('متزامن ☁️', 'Synchronisé ☁️', 'Synced ☁️') : t('مشكل في المزامنة', 'Erreur de synchro', 'Sync problem')) : t('محلّي فقط', 'Local seulement', 'Local only')}',
            action: IconButton(
              tooltip: t('خروج', "Déconnexion", "Log out"),
              onPressed: () => confirmLogout(context),
              icon: const Icon(Icons.logout, color: Colors.white),
            ),
          ),
          Expanded(
            child: store.workers.isEmpty
                ? EmptyState(t('إضغط على «زيد عامل» باش تزيد أول عامل.', "Appuyez sur « Ajouter un ouvrier » pour ajouter le premier.", "Tap \"Add worker\" to add the first one."))
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
                    itemCount: store.workers.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, i) {
                      final w = store.workers[i];
                      return Card(
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 6,
                          ),
                          leading: avatar(context, w.name, w.photo),
                          title: Text(
                            w.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          isThreeLine: true,
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                w.halfRate == null
                                    ? '${money(w.rate)} ${store.currency} / ${t('نهار', 'jour', 'day')}'
                                    : t('كامل ${money(w.rate)} · نص ${money(w.half)} ${store.currency}', 'Complet ${money(w.rate)} · Demi ${money(w.half)} ${store.currency}', 'Full ${money(w.rate)} · Half ${money(w.half)} ${store.currency}'),
                              ),
                              InkWell(
                                onTap: () {
                                  Clipboard.setData(ClipboardData(text: w.code));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(t('تنسخ الكود ${w.code}', 'Code copié ${w.code}', 'Code copied ${w.code}')),
                                    ),
                                  );
                                },
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '${t('الكود', 'Code', 'Code')}: ${w.code}  ⧉',
                                    textDirection: ui.TextDirection.ltr,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: Theme.of(context).colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          onTap: () => editWorker(context, w),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _delete(context, w),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── Calendrier (vue globale) ─────────────────────────

class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key});
  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);

  void shift(int n) =>
      setState(() => month = DateTime(month.year, month.month + n));

  List<String> get _heads => lang.code == 'ar'
      ? ['إث', 'ثل', 'أر', 'خم', 'جم', 'سب', 'أح']
      : lang.code == 'fr'
          ? ['Lu', 'Ma', 'Me', 'Je', 'Ve', 'Sa', 'Di']
          : ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];

  @override
  Widget build(BuildContext context) {
    // Reste dû par (salarié, jour) : sert à savoir si un jour est payé.
    final due = <String, Map<String, double>>{
      for (final w in store.workers)
        w.id: {for (final u in store.unpaidDays(w)) dayKey(u.$1): u.$2},
    };

    final first = month;
    final daysInMonth = DateUtils.getDaysInMonth(month.year, month.month);
    final offset = first.weekday - 1; // lundi = 0

    // Résumé du mois
    var nFull = 0, nHalf = 0;
    var earned = 0.0, unpaid = 0.0;
    for (var d = 1; d <= daysInMonth; d++) {
      final date = DateTime(month.year, month.month, d);
      for (final w in store.workers) {
        final v = store.value(date, w.id);
        if (v == 0) continue;
        v == 1 ? nFull++ : nHalf++;
        earned += v == 1 ? w.rate : w.half;
        unpaid += due[w.id]?[dayKey(date)] ?? 0;
      }
    }

    final title = DateFormat('MMMM yyyy', lang.dateLocale).format(month);
    final today = DateUtils.dateOnly(DateTime.now());

    return Column(children: [
      GradientHeader(
        title: t('التقويم', "Calendrier", "Calendar"),
        subtitle: t('$nFull نهار كامل · $nHalf نص نهار في الشهر', '$nFull journées complètes · $nHalf demi-journées ce mois', '$nFull full days · $nHalf half days this month'),
        child: Column(children: [
          Row(children: [
            IconButton(
                onPressed: () => shift(-1),
                icon: const Icon(Icons.chevron_left, color: Colors.white)),
            Expanded(
              child: Text(title[0].toUpperCase() + title.substring(1),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700)),
            ),
            IconButton(
                onPressed: () => shift(1),
                icon: const Icon(Icons.chevron_right, color: Colors.white)),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            _stat(t('كسب', "Gains", "Earned"), '${money(earned)} ${store.currency}'),
            _stat(t('باقي ما تخلّصش', "Reste à payer", "Still unpaid"), '${money(unpaid)} ${store.currency}'),
          ]),
        ]),
      ),
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            Row(children: [
              for (final h in _heads)
                Expanded(
                  child: Center(
                      child: Text(h,
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: Theme.of(context).hintColor))),
                ),
            ]),
            const SizedBox(height: 6),
            GridView.count(
              crossAxisCount: 7,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
              childAspectRatio: 0.72,
              children: [
                for (var i = 0; i < offset; i++) const SizedBox(),
                for (var d = 1; d <= daysInMonth; d++)
                  _cell(context, DateTime(month.year, month.month, d), due,
                      today),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 14, runSpacing: 6, children: [
              _legend(Colors.green, t('نهار كامل', "Journée complète", "Full day")),
              _legend(Colors.orange, t('نص نهار', "Demi-journée", "Half day")),
              _legend(Colors.green.shade700, t('مخلّص ✓', "Payé ✓", "Paid ✓")),
              _legend(Colors.redAccent, t('باقي ما تخلّصش', "Reste à payer", "Still unpaid")),
            ]),
            const SizedBox(height: 8),
            Text(t('اضغط على نهار باش تشوف التفاصيل', "Appuyez sur un jour pour les détails", "Tap a day for details"),
                style: TextStyle(
                    fontSize: 12, color: Theme.of(context).hintColor)),
          ]),
        ),
      ),
    ]);
  }

  Widget _stat(String k, String v) => Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(14)),
          child: Column(children: [
            Text(k,
                style: const TextStyle(color: Colors.white70, fontSize: 11)),
            Text(v,
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w700)),
          ]),
        ),
      );

  Widget _legend(Color c, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text(t, style: const TextStyle(fontSize: 12)),
      ]);

  Widget _cell(BuildContext context, DateTime date,
      Map<String, Map<String, double>> due, DateTime today) {
    var full = 0, half = 0;
    var dayDue = 0.0;
    for (final w in store.workers) {
      final v = store.value(date, w.id);
      if (v == 1) full++;
      if (v == 0.5) half++;
      if (v != 0) dayDue += due[w.id]?[dayKey(date)] ?? 0;
    }
    final worked = full + half > 0;
    final isToday = date == today;
    final cs = Theme.of(context).colorScheme;
    final Color? status = !worked
        ? null
        : (dayDue <= 0.001 ? Colors.green.shade700 : Colors.redAccent);

    Widget chip(int n, Color c) => Container(
          margin: const EdgeInsets.only(top: 2),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
              color: c, borderRadius: BorderRadius.circular(8)),
          child: Text('$n',
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w700)),
        );

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _daySheet(context, date),
      child: Container(
        decoration: BoxDecoration(
          color: worked ? cs.surface : cs.surface.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: isToday ? cs.primary : Colors.transparent, width: 2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('${date.day}',
                style: TextStyle(
                    fontWeight: isToday ? FontWeight.w800 : FontWeight.w600,
                    color: isToday ? cs.primary : null)),
            if (full > 0) chip(full, Colors.green),
            if (half > 0) chip(half, Colors.orange),
            if (status != null)
              Container(
                margin: const EdgeInsets.only(top: 3),
                width: 18,
                height: 4,
                decoration: BoxDecoration(
                    color: status, borderRadius: BorderRadius.circular(2)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pick(String text, double value, double current, Color color,
      VoidCallback onTap) {
    final on = current == value;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 46,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? color : color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: on ? Colors.white : color)),
        ),
      ),
    );
  }

  /// Fenêtre d'un jour : on peut y modifier le pointage de chaque employé.
  void _daySheet(BuildContext context, DateTime date) {
    final label = DateFormat('EEEE dd/MM/yyyy', lang.dateLocale).format(date);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => ListenableBuilder(
        listenable: store,
        builder: (_, _) {
          final due = <String, Map<String, double>>{
            for (final w in store.workers)
              w.id: {for (final u in store.unpaidDays(w)) dayKey(u.$1): u.$2},
          };
          var total = 0.0, rest = 0.0;
          final rows = <Widget>[];
          for (final w in store.workers) {
            final v = store.value(date, w.id);
            final amount = v == 1 ? w.rate : (v == 0.5 ? w.half : 0.0);
            final left = v == 0 ? 0.0 : (due[w.id]?[dayKey(date)] ?? 0);
            total += amount;
            rest += left;
            final paid = left <= 0.001;
            final partial = !paid && left < amount - 0.001;
            final c = paid
                ? Colors.green.shade700
                : (partial ? Colors.orange.shade800 : Colors.redAccent);
            final info = v == 0
                ? t('غايب', "Absent", "Absent")
                : '${money(amount)} · ${paid ? t('مخلّص ✓', 'Payé ✓', 'Paid ✓') : (partial ? t('باقي ${money(left)}', 'Reste ${money(left)}', 'Left ${money(left)}') : t('ما تخلّصش', 'Non payé', 'Unpaid'))}';
            rows.add(Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                avatar(context, w.name, w.photo),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(w.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        Text(info,
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: v == 0 ? Theme.of(ctx).hintColor : c)),
                      ]),
                ),
                if (!store.readOnly) ...[
                _pick(t('غايب', "Absent", "Absent"), 0, v, Colors.redAccent,
                    () => store.mark(date, w.id, 0)),
                _pick(t('نص', "Demi", "Half"), 0.5, v, Colors.orange,
                    () => store.mark(date, w.id, 0.5)),
                _pick(t('كامل', "Complet", "Full"), 1, v, Colors.green,
                    () => store.mark(date, w.id, 1)),
                ],
              ]),
            ));
          }
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label[0].toUpperCase() + label.substring(1),
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(
                        t('الجملة: ${money(total)} · باقي ما تخلّصش: ${money(rest)} ${store.currency}', 'Total : ${money(total)} · Reste à payer : ${money(rest)} ${store.currency}', 'Total: ${money(total)} · Unpaid: ${money(rest)} ${store.currency}'),
                        style: TextStyle(color: Theme.of(ctx).hintColor)),
                    const SizedBox(height: 8),
                    if (!store.readOnly) Row(children: [
                      for (final e in [
                        (t('الكل كامل', "Tous complets", "All full"), 1.0),
                        (t('الكل نص', "Tous demi", "All half"), 0.5),
                        (t('مسح', "Effacer", "Clear"), 0.0),
                      ])
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: FilledButton.tonal(
                              style: FilledButton.styleFrom(
                                  padding: EdgeInsets.zero),
                              onPressed: () => store.markAll(date, e.$2),
                              child: Text(e.$1,
                                  style: const TextStyle(fontSize: 12)),
                            ),
                          ),
                        ),
                    ]),
                    const Divider(height: 20),
                    if (rows.isEmpty)
                      Text(t('ما فماش عمال.', "Aucun ouvrier.", "No workers."))
                    else
                      ...rows,
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

AlertDialog _workerSettings(BuildContext ctx) => AlertDialog(
      title: Text(t('الإعدادات', "Paramètres", "Settings")),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const LangPicker(),
        const SizedBox(height: 16),
        Text(t('داخل كـ عامل (قراءة فقط).', "Connecté en tant qu'ouvrier (lecture seule).", "Logged in as worker (read only).")),
        const SizedBox(height: 12),
        const VersionLabel(),
      ]),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(ctx);
            logout();
          },
          child: Text(t('خروج', "Déconnexion", "Log out")),
        ),
        FilledButton(
            onPressed: () => Navigator.pop(ctx), child: Text(t('موافق', "OK", "OK"))),
      ],
    );
