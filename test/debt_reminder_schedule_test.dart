import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/bulk_debt_reminder_screen.dart';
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

Subscriber _debtor(String user, {String? id}) {
  final now = DateTime.now();
  return Subscriber(
    subscriberId: id,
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

  test('keeps the subscribers left out of the weekly reminder', () {
    final schedule = DebtReminderSchedule.fromMap({
      'enabled': true,
      'weekday': 6,
      'hour': 18,
      'excluded': {_idA: true, _idB: true},
    });
    expect(schedule.excluded, {_idA, _idB});
    expect(schedule.toMap(), {
      'enabled': true,
      'weekday': 6,
      'hour': 18,
      'excluded': {_idA: true, _idB: true},
    });
    expect(
      DebtReminderSchedule.fromMap({
        'enabled': true,
        'weekday': 6,
        'hour': 18,
        'excluded': 'x',
      }).excluded,
      isEmpty,
    );
  });

  Future<void> pumpScreen(
    WidgetTester tester,
    _MemoryStore store,
    List<Subscriber> debtors,
  ) async {
    tester.view.physicalSize = const Size(1170, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: BulkDebtReminderScreen(debtors: debtors, scheduleStore: store),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the weekly reminder is saved only by the save button', (
    tester,
  ) async {
    final store = _MemoryStore();
    await pumpScreen(tester, store, [_debtor('a', id: _idA)]);

    expect(find.textContaining('إرسال'), findsNothing);
    final tile = find.byKey(const Key('weekly-reminder'));
    expect(
      find.descendant(of: tile, matching: find.text('متوقف')),
      findsOneWidget,
    );

    await tester.tap(tile);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('weekly-enabled')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تم'));
    await tester.pumpAndSettle();

    expect(store.saved, isEmpty);
    expect(
      find.descendant(of: tile, matching: find.text('كل سبت، الساعة 6 مساءً')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('weekly-save')));
    await tester.pumpAndSettle();
    expect(store.saved.single.toMap(), {
      'enabled': true,
      'weekday': 6,
      'hour': 18,
    });
  });

  testWidgets('unticked debtors are saved as left out, new ones stay ticked', (
    tester,
  ) async {
    final store = _MemoryStore()
      ..value = const DebtReminderSchedule(
        enabled: true,
        weekday: 6,
        hour: 18,
        excluded: {_idB, _idGone},
      );
    await pumpScreen(tester, store, [
      _debtor('a', id: _idA),
      _debtor('b', id: _idB),
      _debtor('c', id: _idC),
    ]);

    bool ticked(String user) =>
        tester
            .widget<CheckboxListTile>(find.byKey(ValueKey('bulk-pick-$user')))
            .value ==
        true;
    expect(ticked('a'), isTrue);
    expect(ticked('b'), isFalse);
    expect(ticked('c'), isTrue);

    await tester.tap(find.byKey(const ValueKey('bulk-pick-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('weekly-save')));
    await tester.pumpAndSettle();

    // من خرج من الديون يبقى مستثنى إن عاد مديناً.
    expect(store.saved.single.excluded, {_idA, _idB, _idGone});
    expect(find.text('تم حفظ التذكير الأسبوعي'), findsOneWidget);
  });

  testWidgets('leaving with unsaved changes asks first', (tester) async {
    tester.view.physicalSize = const Size(1170, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final store = _MemoryStore();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => BulkDebtReminderScreen(
                  debtors: [_debtor('a', id: _idA)],
                  scheduleStore: store,
                ),
              ),
            ),
            child: const Text('فتح'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bulk-pick-a')));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('حفظ التعديلات؟'), findsOneWidget);
    await tester.tap(find.text('حفظ').last);
    await tester.pumpAndSettle();

    expect(store.saved.single.excluded, {_idA});
    expect(find.text('فتح'), findsOneWidget);
  });
}

const _idA = '11111111-1111-4111-8111-111111111111';
const _idB = '22222222-2222-4222-8222-222222222222';
const _idC = '33333333-3333-4333-8333-333333333333';
const _idGone = '44444444-4444-4444-8444-444444444444';
