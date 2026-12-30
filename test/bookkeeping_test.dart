import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/services/accounting_breakdown.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStore.packages.clear();
    AppStore.expenses.clear();
    AppStore.itemSales.clear();
  });

  tearDown(() {
    AppStore.packages.clear();
    AppStore.expenses.clear();
    AppStore.itemSales.clear();
  });

  test('a package keeps the purchase cost the agent writes', () {
    final plan = PackagePlan(name: 'الأولى', price: 35000, cost: 22000);
    final copy = PackagePlan.fromJson(plan.toJson());
    expect(copy.cost, 22000);
    expect(PackagePlan.fromJson({'name': 'قديمة', 'price': 1}).cost, 0);
  });

  test('activation cost comes from the package, not from SAS', () {
    AppStore.packages.add(
      PackagePlan(name: 'Fiber 35', price: 35000, cost: 22000),
    );
    expect(AppStore.packageCostFor(' fiber 35 '), 22000);
    expect(AppStore.packageCostFor('غير موجودة'), 0);
  });

  test('expenses and item sales round-trip through JSON', () {
    final expense = ExpenseRecord(
      id: 'e1',
      category: ExpenseCategory.electricity,
      amount: 50000,
      at: DateTime(2026, 12, 5),
      note: 'مولدة',
    );
    final again = ExpenseRecord.fromJson(expense.toJson());
    expect(again.category, ExpenseCategory.electricity);
    expect(again.amount, 50000);
    expect(again.note, 'مولدة');

    final sale = ItemSaleRecord(
      id: 's1',
      item: 'راوتر',
      cost: 30000,
      price: 40000,
      at: DateTime(2026, 12, 6),
      buyer: 'زبون',
    );
    final saleAgain = ItemSaleRecord.fromJson(sale.toJson());
    expect(saleAgain.profit, 10000);
    expect(saleAgain.buyer, 'زبون');
    expect(saleAgain.subscriberUser, '');
  });

  test('a deleted entry from another device stays deleted', () {
    AppStore.applyExpensesPayload({
      'e1': ExpenseRecord(
        id: 'e1',
        category: ExpenseCategory.rent,
        amount: 100000,
        at: DateTime(2026, 12, 1),
      ).toJson(),
    });
    expect(AppStore.activeExpenses, hasLength(1));
    AppStore.applyExpensesPayload({
      'e1': {...AppStore.expenses.single.toJson(), 'deleted': true},
    });
    expect(AppStore.expenses, hasLength(1));
    expect(AppStore.activeExpenses, isEmpty);
  });

  test('monthly book: subscriptions + items − expenses = net profit', () {
    final book = MonthlyBook.of(
      activations: [
        AccountingActivationRecord(
          subscriberUser: 'a',
          subscriberName: 'a',
          packageName: 'الأولى',
          saleAmount: 35000,
          sasDeduction: 22000,
          at: DateTime(2026, 12, 2),
        ),
      ],
      itemSales: [
        ItemSaleRecord(
          id: 's1',
          item: 'راوتر',
          cost: 30000,
          price: 40000,
          at: DateTime(2026, 12, 3),
        ),
        ItemSaleRecord(
          id: 's2',
          item: 'راوتر',
          cost: 30000,
          price: 45000,
          at: DateTime(2026, 12, 4),
        ),
      ],
      expenses: [
        ExpenseRecord(
          id: 'e1',
          category: ExpenseCategory.electricity,
          amount: 5000,
          at: DateTime(2026, 12, 5),
        ),
        ExpenseRecord(
          id: 'e2',
          category: ExpenseCategory.electricity,
          amount: 3000,
          at: DateTime(2026, 12, 6),
        ),
      ],
      isFtth: (_) => false,
    );

    expect(book.subscriptionProfit, 13000);
    expect(book.items.single.package, 'راوتر');
    expect(book.items.single.count, 2);
    expect(book.itemProfit, 25000);
    expect(book.expenseTotals[ExpenseCategory.electricity], 8000);
    expect(book.expensesTotal, 8000);
    expect(book.netProfit, 30000);
  });
}
