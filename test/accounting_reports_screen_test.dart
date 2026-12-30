import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/accounting_reports_screen.dart';

Finder _inside(String key, String text) => find.descendant(
  of: find.byKey(ValueKey(key)),
  matching: find.text(text),
);

void main() {
  void reset() {
    AppStore.accountingActivations.clear();
    AppStore.dailyTaskEvents.clear();
    AppStore.expenses.clear();
    AppStore.itemSales.clear();
    AppStore.packages.clear();
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    reset();
  });

  tearDown(reset);

  Future<void> pumpReport(WidgetTester tester, {bool dark = false}) async {
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: dark ? ThemeData.dark() : null,
        home: const AccountingReportsScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  AccountingActivationRecord activation(
    String user,
    String package,
    double sale,
    double cost, {
    String source = 'sas',
  }) {
    final now = DateTime.now();
    return AccountingActivationRecord(
      subscriberUser: user,
      subscriberName: 'name $user',
      packageName: package,
      saleAmount: sale,
      sasDeduction: cost,
      at: DateTime(now.year, now.month, 1, 10),
      source: source,
    );
  }

  testWidgets('subscriptions, items and expenses add up to the net profit', (
    tester,
  ) async {
    final now = DateTime.now();
    AppStore.accountingActivations.addAll([
      activation('a', 'الأولى', 35000, 22000),
      activation('b', 'الأولى', 35000, 22000),
      activation('c', 'الثانية', 40000, 24000),
    ]);
    AppStore.itemSales.add(
      ItemSaleRecord(
        id: 's1',
        item: 'راوتر',
        cost: 30000,
        price: 40000,
        at: DateTime(now.year, now.month, 2),
      ),
    );
    AppStore.expenses.addAll([
      ExpenseRecord(
        id: 'e1',
        category: ExpenseCategory.electricity,
        amount: 5000,
        at: DateTime(now.year, now.month, 3),
      ),
      ExpenseRecord(
        id: 'e2',
        category: ExpenseCategory.rent,
        amount: 10000,
        at: DateTime(now.year, now.month, 4),
      ),
    ]);

    await pumpReport(tester);

    expect(find.text('الاشتراكات'), findsOneWidget);
    expect(find.byKey(const ValueKey('package-row-sas|الأولى')), findsOneWidget);
    expect(_inside('package-row-sas|الأولى', '26,000 د.ع'), findsOneWidget);
    expect(_inside('package-row-total', '42,000 د.ع'), findsOneWidget);
    expect(_inside('item-row-total', '10,000 د.ع'), findsOneWidget);
    expect(_inside('expenses-total', '15,000 د.ع'), findsOneWidget);
    // 42,000 + 10,000 − 15,000
    expect(_inside('summary-net', '37,000 د.ع'), findsOneWidget);
    expect(find.byKey(const ValueKey('summary-debt')), findsOneWidget);
    // النقد المستلم وتفاصيل التفعيلات لم تعد في التقرير.
    expect(find.text('النقد المستلم'), findsNothing);
    expect(find.text('تفاصيل عمليات التفعيل'), findsNothing);
    expect(find.byKey(const ValueKey('missing-cost')), findsNothing);

    final exception = tester.takeException();
    expect(exception, isNull, reason: '$exception');
  });

  testWidgets('a package without a purchase cost is flagged', (tester) async {
    AppStore.accountingActivations.add(activation('a', 'Fiber 35', 35000, 0));
    await pumpReport(tester);
    expect(find.byKey(const ValueKey('missing-cost')), findsOneWidget);
    expect(find.textContaining('Fiber 35'), findsWidgets);
  });

  testWidgets('tapping a package lists who bought it', (tester) async {
    AppStore.accountingActivations.addAll([
      activation('a', 'الأولى', 35000, 22000),
      activation('b', 'الأولى', 35000, 22000),
    ]);
    await pumpReport(tester);
    await tester.tap(find.byKey(const ValueKey('package-row-sas|الأولى')));
    await tester.pumpAndSettle();
    expect(find.text('name a'), findsOneWidget);
    expect(find.text('name b'), findsOneWidget);
  });

  testWidgets('dark mode renders and FTTH sales get their own row', (
    tester,
  ) async {
    AppStore.accountingActivations.addAll([
      activation('sas.user', 'p', 35000, 29000),
      activation('ftth.user', 'p', 35000, 29000, source: 'ftth'),
    ]);
    await pumpReport(tester, dark: true);
    expect(find.byKey(const ValueKey('package-row-sas|p')), findsOneWidget);
    expect(find.byKey(const ValueKey('package-row-ftth|p')), findsOneWidget);
    expect(_inside('package-row-total', '70,000 د.ع'), findsOneWidget);
    expect(_inside('package-row-total', '12,000 د.ع'), findsOneWidget);
    final exception = tester.takeException();
    expect(exception, isNull, reason: '$exception');
  });
}
