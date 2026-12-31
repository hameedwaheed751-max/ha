import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/expenses_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStore.expenses.clear();
    AppStore.itemSales.clear();
  });

  tearDown(() {
    AppStore.expenses.clear();
    AppStore.itemSales.clear();
  });

  Future<void> pump(WidgetTester tester, {int tab = 0}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: ExpensesScreen(initialTab: tab)));
    await tester.pump();
  }

  testWidgets('an expense is added from the screen', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('add-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('category-rent')));
    await tester.enterText(
      find.byKey(const ValueKey('expense-amount')),
      '١٠٠٠٠٠',
    );
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();

    final saved = AppStore.activeExpenses.single;
    expect(saved.category, ExpenseCategory.rent);
    expect(saved.amount, 100000);
    expect(find.text('إيجار'), findsWidgets);
  });

  testWidgets('a direct sale keeps its cost and price', (tester) async {
    await pump(tester, tab: 1);
    expect(find.text('بيع مباشر'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('add-entry')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sale-item')), 'راوتر');
    await tester.enterText(find.byKey(const ValueKey('sale-cost')), '30000');
    await tester.enterText(find.byKey(const ValueKey('sale-price')), '40000');
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();

    final sale = AppStore.activeItemSales.single;
    expect(sale.item, 'راوتر');
    expect(sale.profit, 10000);
    expect(sale.subscriberUser, '');
  });

  testWidgets('deleting an expense hides it everywhere', (tester) async {
    AppStore.expenses.add(
      ExpenseRecord(
        id: 'e1',
        category: ExpenseCategory.electricity,
        amount: 5000,
        at: DateTime.now(),
      ),
    );
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('expense-e1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف'));
    await tester.pumpAndSettle();
    expect(AppStore.activeExpenses, isEmpty);
    expect(AppStore.expenses.single.deleted, isTrue);
  });
}
