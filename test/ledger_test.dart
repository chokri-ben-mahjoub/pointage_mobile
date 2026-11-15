import 'package:flutter_test/flutter_test.dart';
import 'package:pointage/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('auto plan pays oldest days first', () async {
    SharedPreferences.setMockInitialValues({});
    await store.load();
    final a = Worker('a', 'A', 30), b = Worker('b', 'B', 60);
    store.saveWorker(a);
    store.saveWorker(b);
    final start = DateTime(2026, 11, 1);
    for (var i = 0; i < 20; i++) {
      final d = start.add(Duration(days: i));
      final v = i < 15 ? 1.0 : 0.5;
      store.mark(d, 'a', v);
      store.mark(d, 'b', v);
    }
    expect(store.earned(a), 15 * 30 + 5 * 15);
    // 8 full days for both = 8*(30+60)=720
    final plan = store.autoPlan(720);
    expect(plan['a'], 240);
    expect(plan['b'], 480);
    plan.forEach((id, x) => store.addPayment(id, x, start));
    expect(store.paidThrough(a, store.paidTotal(a)), DateTime(2026, 11, 8));
    expect(store.balance(a), 525 - 240);
    // 2nd round: partial day
    final p2 = store.autoPlan(100);
    expect((p2['a'] ?? 0) + (p2['b'] ?? 0), lessThanOrEqualTo(100));
    expect(p2['b']! > p2['a']!, true);
  });
}
