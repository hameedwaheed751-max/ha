import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/services/accounting_breakdown.dart';

AccountingActivationRecord _rec(
  String user,
  String package,
  double sale,
  double cost, {
  String source = 'sas',
  int minute = 0,
}) => AccountingActivationRecord(
  subscriberUser: user,
  subscriberName: user,
  packageName: package,
  saleAmount: sale,
  sasDeduction: cost,
  at: DateTime(2026, 12, 1, 10, minute),
  source: source,
);

void main() {
  test('sales are grouped by package with cost, sale and profit', () {
    final rows = packageSalesRows([
      _rec('a', 'الأولى', 35000, 22000),
      _rec('b', 'الأولى', 35000, 22000),
      _rec('c', 'الثانية', 40000, 24000),
      _rec('d', 'الأولى', 30000, 22000),
    ], isFtth: (r) => r.source == 'ftth');

    expect(rows.map((r) => r.package), ['الأولى', 'الثانية']);
    final first = rows.first;
    expect(first.count, 3);
    expect(first.cost, 66000);
    expect(first.sale, 100000);
    expect(first.profit, 34000);
    expect(rows.last.profit, 16000);
  });

  test('FTTH packages get their own rows and an empty name a label', () {
    final rows = packageSalesRows([
      _rec('a', 'الأولى', 35000, 22000),
      _rec('f', 'الأولى', 50000, 40000, source: 'ftth'),
      _rec('n', '  ', 10000, 5000),
    ], isFtth: (r) => r.source == 'ftth');

    expect(rows, hasLength(3));
    final ftth = rows.singleWhere((r) => r.ftth);
    expect(ftth.package, 'الأولى');
    expect(ftth.profit, 10000);
    expect(rows.where((r) => r.package == 'بلا باقة'), hasLength(1));
  });
}
