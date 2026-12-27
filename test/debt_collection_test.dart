import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/bulk_debt_reminder_screen.dart';
import 'package:untitled/screens/dashboard_screen.dart';
import 'package:untitled/services/debt_collection.dart';

Subscriber _sub(String user, double debt, {String phone = '07701234567'}) {
  final now = DateTime.now();
  return Subscriber(
    user: user,
    name: 'اسم $user',
    phone: phone,
    address: '',
    ip: '',
    type: 'basic',
    price: 0,
    paid: 0,
    startDate: now,
    endDate: now.add(const Duration(days: 30)),
    billingMonthKey: Subscriber.monthKeyOf(now),
    carriedDebt: debt,
  );
}

DailyTaskEvent _payment(String user, double amount, DateTime at) =>
    DailyTaskEvent(
      type: 'debt_payment',
      subscriberUser: user,
      subscriberName: 'اسم $user',
      at: at,
      amount: amount,
      note: '',
    );

void main() {
  group('DebtCollectionSummary', () {
    test('sums debts, counts debtors and lists the five largest', () {
      final subs = [
        _sub('a', 5000),
        _sub('b', 0),
        _sub('c', 30000),
        _sub('d', 1000),
        _sub('e', 20000),
        _sub('f', 7000),
        _sub('g', 9000),
      ];
      final s = DebtCollectionSummary.of(
        subs,
        const [],
        DateTime(2026, 12, 26),
      );
      expect(s.totalDebt, 72000);
      expect(s.debtorsCount, 6);
      expect(s.topDebtors.map((x) => x.user), ['c', 'e', 'g', 'f', 'a']);
    });

    test('counts only debt payments made this month', () {
      final now = DateTime(2026, 12, 26, 12);
      final s = DebtCollectionSummary.of(
        [_sub('a', 5000)],
        [
          _payment('a', 4000, DateTime(2026, 12, 3)),
          _payment('a', 6000, DateTime(2026, 12, 25)),
          _payment('a', 9999, DateTime(2026, 11, 30)),
        ],
        now,
      );
      expect(s.collectedThisMonth, 10000);
    });
  });

  group('BulkDebtReminder', () {
    test('sends to each target in order with a gap between messages', () async {
      final sent = <String>[];
      final waits = <Duration>[];
      final reminder = BulkDebtReminder(
        send: (s) async {
          sent.add(s.user);
          return s.user != 'b';
        },
        gap: const Duration(seconds: 5),
        wait: (d) async => waits.add(d),
      );
      final progress = <int>[];
      final report = await reminder.run([
        _sub('a', 1),
        _sub('b', 1),
        _sub('c', 1),
      ], onProgress: (done, total) => progress.add(done));
      expect(sent, ['a', 'b', 'c']);
      expect(waits, List.filled(2, const Duration(seconds: 5)));
      expect(report.sent, 2);
      expect(report.failed, ['اسم b']);
      expect(report.notSent, 0);
      expect(progress, [1, 2, 3]);
    });

    test('a failing send that throws counts as failed and goes on', () async {
      final reminder = BulkDebtReminder(
        send: (s) async {
          if (s.user == 'a') throw Exception('net');
          return true;
        },
        wait: (_) async {},
      );
      final report = await reminder.run([_sub('a', 1), _sub('b', 1)]);
      expect(report.sent, 1);
      expect(report.failed, ['اسم a']);
    });

    test('stop leaves the rest unsent', () async {
      late BulkDebtReminder reminder;
      reminder = BulkDebtReminder(
        send: (s) async {
          if (s.user == 'a') reminder.stop();
          return true;
        },
        wait: (_) async {},
      );
      final report = await reminder.run([
        _sub('a', 1),
        _sub('b', 1),
        _sub('c', 1),
      ]);
      expect(report.sent, 1);
      expect(report.notSent, 2);
    });

    test('hasPhone needs a usable number', () {
      expect(BulkDebtReminder.hasPhone(_sub('a', 1)), isTrue);
      expect(BulkDebtReminder.hasPhone(_sub('a', 1, phone: '')), isFalse);
      expect(BulkDebtReminder.hasPhone(_sub('a', 1, phone: ' - ')), isFalse);
    });
  });

  group('DebtAge', () {
    test('flags debts older than 30 and 60 days', () {
      expect(DebtAge.labelFor(0), isNull);
      expect(DebtAge.labelFor(30), isNull);
      expect(DebtAge.labelFor(31), 'متأخر');
      expect(DebtAge.labelFor(60), 'متأخر');
      expect(DebtAge.labelFor(61), 'متأخر جداً');
    });
  });

  group('screens', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppStore.subscribers
        ..clear()
        ..addAll([
          _sub('a', 5000),
          _sub('c', 30000),
          _sub('n', 2000, phone: ''),
        ]);
      AppStore.dailyTaskEvents.clear();
      AppStore.accountingActivations.clear();
    });
    tearDown(() => AppStore.subscribers.clear());

    Future<void> pump(WidgetTester tester, Widget home) async {
      tester.view.physicalSize = const Size(1170, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: home));
      await tester.pump();
    }

    testWidgets('debts screen shows the collection board', (tester) async {
      await pump(tester, const DebtsTableScreen());
      expect(find.byKey(const Key('debts-collected-month')), findsOneWidget);
      expect(find.byKey(const Key('debts-top')), findsOneWidget);
      expect(find.text('أكبر المدينين'), findsOneWidget);
      expect(find.byKey(const Key('debts-remind-all')), findsOneWidget);
    });

    testWidgets('old debts carry a late badge', (tester) async {
      final now = DateTime.now();
      DailyTaskEvent added(String user, double amount, int daysAgo) =>
          DailyTaskEvent(
            type: 'debt_added',
            subscriberUser: user,
            subscriberName: 'اسم $user',
            at: now.subtract(Duration(days: daysAgo)),
            amount: amount,
            note: '',
          );
      AppStore.dailyTaskEvents.addAll([
        added('a', 5000, 45),
        added('c', 30000, 90),
      ]);
      await pump(tester, const DebtsTableScreen());
      for (final entry in const {'c': 'متأخر جداً', 'a': 'متأخر'}.entries) {
        final badge = find.byKey(Key('debt-age-${entry.key}'));
        await tester.scrollUntilVisible(
          badge,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.descendant(of: badge, matching: find.text(entry.value)),
          findsOneWidget,
        );
      }
      expect(find.byKey(const Key('debt-age-n')), findsNothing);
    });

    testWidgets('bulk screen ticks every debtor with a phone', (tester) async {
      final sent = <String>[];
      await pump(
        tester,
        BulkDebtReminderScreen(
          debtors: AppStore.subscribers.toList(),
          reminder: BulkDebtReminder(
            send: (s) async {
              sent.add(s.user);
              return true;
            },
            wait: (_) async {},
          ),
        ),
      );
      expect(find.text('إرسال التذكير (2)'), findsOneWidget);
      expect(find.text('لا يوجد رقم'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('bulk-pick-a')));
      await tester.pump();
      expect(find.text('إرسال التذكير (1)'), findsOneWidget);

      await tester.tap(find.text('إرسال التذكير (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إرسال'));
      await tester.pumpAndSettle();
      expect(sent, ['c']);
      expect(find.textContaining('أُرسل 1'), findsOneWidget);
    });
  });
}
