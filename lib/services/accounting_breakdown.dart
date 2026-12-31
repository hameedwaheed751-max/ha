import '../models.dart';

/// سطر في جدول المبيعات: كم مرة بيع، وكم كلّف، وبكم بيع، والربح بينهما.
class PackageSalesRow {
  PackageSalesRow(this.package, {required this.ftth});

  final String package;
  final bool ftth;
  int count = 0;
  double cost = 0;
  double sale = 0;

  double get profit => sale - cost;
}

List<PackageSalesRow> _sortRows(Iterable<PackageSalesRow> rows) =>
    rows.toList()..sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      return byCount != 0 ? byCount : a.package.compareTo(b.package);
    });

/// يجمع التفعيلات حسب اسم الباقة، وتفعيلات FTTH في سطور خاصة بها.
/// الأكثر تفعيلاً أولاً.
List<PackageSalesRow> packageSalesRows(
  Iterable<AccountingActivationRecord> records, {
  required bool Function(AccountingActivationRecord record) isFtth,
}) {
  final rows = <String, PackageSalesRow>{};
  for (final record in records) {
    final name = record.packageName.trim().isEmpty
        ? 'بلا باقة'
        : record.packageName.trim();
    final ftth = isFtth(record);
    final row = rows.putIfAbsent(
      '${ftth ? 'ftth' : 'sas'}|$name',
      () => PackageSalesRow(name, ftth: ftth),
    );
    row
      ..count += 1
      ..cost += record.sasDeduction
      ..sale += record.saleAmount;
  }
  return _sortRows(rows.values);
}

/// يجمع مبيعات الأجهزة والمواد حسب اسم الصنف.
List<PackageSalesRow> itemSalesRows(Iterable<ItemSaleRecord> sales) {
  final rows = <String, PackageSalesRow>{};
  for (final sale in sales) {
    final name = sale.item.trim().isEmpty ? 'بلا اسم' : sale.item.trim();
    final row = rows.putIfAbsent(
      name.toLowerCase(),
      () => PackageSalesRow(name, ftth: false),
    );
    row
      ..count += 1
      ..cost += sale.cost
      ..sale += sale.price;
  }
  return _sortRows(rows.values);
}

double _sum(Iterable<PackageSalesRow> rows, double Function(PackageSalesRow) f) =>
    rows.fold<double>(0, (total, row) => total + f(row));

/// دفتر الشهر: الاشتراكات، والأجهزة، والمصروفات، وصافي الربح.
class MonthlyBook {
  MonthlyBook._(this.subscriptions, this.items, this.expenseTotals);

  factory MonthlyBook.of({
    required Iterable<AccountingActivationRecord> activations,
    required Iterable<ItemSaleRecord> itemSales,
    required Iterable<ExpenseRecord> expenses,
    required bool Function(AccountingActivationRecord record) isFtth,
  }) {
    final totals = <ExpenseCategory, double>{};
    for (final expense in expenses) {
      totals[expense.category] =
          (totals[expense.category] ?? 0) + expense.amount;
    }
    return MonthlyBook._(
      packageSalesRows(activations, isFtth: isFtth),
      itemSalesRows(itemSales),
      totals,
    );
  }

  final List<PackageSalesRow> subscriptions;
  final List<PackageSalesRow> items;

  /// مجموع كل نوع من المصروفات، بترتيب الأنواع.
  final Map<ExpenseCategory, double> expenseTotals;

  int get subscriptionCount =>
      subscriptions.fold(0, (total, row) => total + row.count);
  double get subscriptionCost => _sum(subscriptions, (row) => row.cost);
  double get subscriptionSale => _sum(subscriptions, (row) => row.sale);
  double get subscriptionProfit => _sum(subscriptions, (row) => row.profit);

  int get itemCount => items.fold(0, (total, row) => total + row.count);
  double get itemCost => _sum(items, (row) => row.cost);
  double get itemSale => _sum(items, (row) => row.sale);
  double get itemProfit => _sum(items, (row) => row.profit);

  double get expensesTotal =>
      expenseTotals.values.fold<double>(0, (total, v) => total + v);

  double get netProfit => subscriptionProfit + itemProfit - expensesTotal;
}
