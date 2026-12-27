import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/bulk_debt_reminder_screen.dart';
import 'package:untitled/services/debt_collection.dart';
import 'package:untitled/services/debt_reminder_schedule.dart';

class _MemoryStore implements DebtReminderScheduleStore {
  DebtReminderSchedule value = DebtReminderSchedule.off;

  final saved = <DebtReminderSchedule>[];

  @override
  Future<DebtReminderSchedule> load() async => value;

  @override
  Future<void> save(DebtReminderSchedule schedule) async {
    saved.add(schedule);
    value = schedule;
  }
}

Subscriber _debtor(String user) {
  final now = DateTime.now();
  return Subscriber(
    user: user,
    name: 'اسم $user',
    phone: '07701234567',
    address: '',
    ip: '',
    type: 'basic',
    price: 0,
    paid: 0,
    startDate: now,
    endDate: now.add(const Duration(days: 30)),
    billingMonthKey: Subscriber.monthKeyOf(now),
    carriedDebt: 5000,
  );
}

void main() {
  group('DebtReminderSchedule', () {
    test('reads what the server reads and rejects bad values', () {
      final saturday = DebtReminderSchedule.fromMap({
        'enabled': true,
        'weekday': 6,
        'hour': 18,
      });
      expect(saturday.enabled, isTrue);
      expect(saturday.weekday, 6);
      expect(saturday.hour, 18);
      expect(saturday.toMap(), {'enabled': true, 'weekday': 6, 'hour': 18});

      for (final bad in [
        null,
        'x',
        {'enabled': true, 'weekday': 0, 'hour': 18},
        {'enabled': true, 'weekday': 6, 'hour': 24},
        {'enabled': 'yes', 'weekday': 6, 'hour': 18},
      ]) {
        expect(DebtReminderSchedule.fromMap(bad).enabled, isFalse);
      }
    });

    test('describes the day and hour in Arabic', () {
      expect(
        const DebtReminderSchedule(enabled: true, weekday: 6, hour: 18).label,
        'كل سبت، الساعة 6 مساءً',
      );
      expect(
        const DebtReminderSchedule(enabled: true, weekday: 7, hour: 9).label,
        'كل أحد، الساعة 9 صباحاً',
      );
      expect(DebtReminderSchedule.hourLabel(0), '12 ليلاً');
      expect(DebtReminderSchedule.hourLabel(12), '12 ظهراً');
      expect(DebtReminderSchedule.off.label, 'متوقف');
    });
  });

  testWidgets('the bulk screen turns the weekly reminder on', (tester) async {
    tester.view.physicalSize = const Size(1170, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final store = _MemoryStore();
    await tester.pumpWidget(
      MaterialApp(
        home: BulkDebtReminderScreen(
          debtors: [_debtor('a')],
          reminder: BulkDebtReminder(send: (_) async => true),
          scheduleStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tile = find.byKey(const Key('weekly-reminder'));
    expect(tile, findsOneWidget);
    expect(
      find.descendant(of: tile, matching: find.text('متوقف')),
      findsOneWidget,
    );

    await tester.tap(tile);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('weekly-enabled')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();

    expect(store.saved.single.toMap(), {
      'enabled': true,
      'weekday': 6,
      'hour': 18,
    });
    expect(
      find.descendant(of: tile, matching: find.text('كل سبت، الساعة 6 مساءً')),
      findsOneWidget,
    );
  });
}
