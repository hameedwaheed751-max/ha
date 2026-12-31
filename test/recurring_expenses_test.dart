import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/expenses_screen.dart';

RecurringExpense _rent({DateTime? start, DateTime? end, int day = 31}) =>
    RecurringExpense(
      id: 'r1',
      category: ExpenseCategory.rent,
      amount: 250000,
      note: 'المحل',
      day: day,
      start: start ?? DateTime(2026, 10),
      end: end,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStore.expenses.clear();
    AppStore.recurringExpenses.clear();
  });

  tearDown(() {
    AppStore.expenses.clear();
    AppStore.recurringExpenses.clear();
  });

  test('a recurring expense round-trips through JSON', () {
    final back = RecurringExpense.fromJson(
      _rent(end: DateTime(2027, 2)).toJson(),
    );
    expect(back.id, 'r1');
    expect(back.category, ExpenseCategory.rent);
    expect(back.amount, 250000);
    expect(back.note, 'المحل');
    expect(back.day, 31);
    expect(back.start, DateTime(2026, 10));
    expect(back.end, DateTime(2027, 2));

    final record = ExpenseRecord.fromJson(
      ExpenseRecord(
        id: 'x',
        category: ExpenseCategory.rent,
        amount: 1,
        at: DateTime(2026, 10, 1),
        recurringId: 'r1',
      ).toJson(),
    );
    expect(record.recurringId, 'r1');
  });

  test('each month from the start to now gets one entry, day clamped', () {
    final due = dueRecurringRecords(
      [_rent()],
      const {},
      DateTime(2027, 2, 3),
    );
    expect(due.map((r) => r.at), [
      DateTime(2026, 10, 31, 12),
      DateTime(2026, 11, 30, 12),
      DateTime(2026, 12, 31, 12),
      DateTime(2027, 1, 31, 12),
      DateTime(2027, 2, 28, 12),
    ]);
    expect(due.every((r) => r.recurringId == 'r1'), isTrue);
    expect(due.every((r) => r.amount == 250000 && r.note == 'المحل'), isTrue);
    expect(due.map((r) => r.id).toSet().length, 5);
  });

  test('existing, stopped and deleted months are not generated', () {
    final rent = _rent(end: DateTime(2026, 12));
    final existing = {rent.recordIdFor(DateTime(2026, 11))};
    final due = dueRecurringRecords([rent], existing, DateTime(2027, 2, 3));
    expect(due.map((r) => r.at.month), [10, 12]);

    final gone = _rent()..deleted = true;
    expect(dueRecurringRecords([gone], const {}, DateTime(2027, 2)), isEmpty);
  });

  test('AppStore fills months once and never revives a deleted month', () async {
    AppStore.recurringExpenses.add(_rent(start: DateTime(2026, 11)));
    final now = DateTime(2027, 1, 5);
    expect(await AppStore.ensureRecurringExpenses(now: now), 3);
    expect(await AppStore.ensureRecurringExpenses(now: now), 0);

    final december = AppStore.expenses.firstWhere((e) => e.at.month == 12)
      ..deleted = true;
    await AppStore.saveExpense(december);
    expect(await AppStore.ensureRecurringExpenses(now: now), 0);
    expect(AppStore.activeExpenses.length, 2);

    // بعد إعادة التحميل من الجهاز تبقى القوالب والمصروفات.
    AppStore.expenses.clear();
    AppStore.recurringExpenses.clear();
    await AppStore.loadBookForTest();
    expect(AppStore.recurringExpenses.single.id, 'r1');
    expect(AppStore.expenses.length, 3);
  });

  Future<void> pump(WidgetTester tester, {DateTime? month}) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: ExpensesScreen(month: month)));
    await tester.pumpAndSettle();
  }

  testWidgets('a new expense can repeat every month', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('add-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('category-rent')));
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount')),
      '250000',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('expense-recurring')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('expense-recurring')));
    await tester.pump();
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();

    final template = AppStore.recurringExpenses.single;
    expect(template.amount, 250000);
    expect(template.category, ExpenseCategory.rent);
    final record = AppStore.activeExpenses.single;
    expect(record.recurringId, template.id);
    expect(record.id, template.recordIdFor(DateTime.now()));
    expect(find.byIcon(Icons.repeat_rounded), findsOneWidget);
  });

  testWidgets('opening the screen fills the months since the start', (
    tester,
  ) async {
    final now = DateTime.now();
    AppStore.recurringExpenses.add(
      _rent(start: DateTime(now.year, now.month - 2), day: 1),
    );
    await pump(tester);
    expect(AppStore.activeExpenses.length, 3);
    expect(find.text('إيجار'), findsOneWidget);
  });

  testWidgets('editing a month can change the coming months or stop', (
    tester,
  ) async {
    final now = DateTime.now();
    AppStore.recurringExpenses.add(_rent(start: DateTime(now.year, now.month)));
    await pump(tester);
    final record = AppStore.activeExpenses.single;

    await tester.tap(find.byKey(ValueKey('expense-${record.id}')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount')),
      '300000',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('expense-apply-coming')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('expense-apply-coming')));
    await tester.pump();
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();
    expect(AppStore.activeExpenses.single.amount, 300000);
    expect(AppStore.activeExpenses.single.recurringId, 'r1');
    expect(AppStore.recurringExpenses.single.amount, 300000);

    await tester.tap(find.byKey(ValueKey('expense-${record.id}')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('expense-stop-recurring')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('expense-stop-recurring')));
    await tester.pumpAndSettle();
    final stopped = AppStore.recurringExpenses.single;
    expect(stopped.end, DateTime(now.year, now.month));
    // الشهر الحالي يبقى، ولا يُضاف شيء بعده.
    expect(AppStore.activeExpenses.length, 1);
    expect(
      dueRecurringRecords(
        [stopped],
        const {},
        DateTime(now.year, now.month + 3, 1),
      ).length,
      1,
    );
  });
}
