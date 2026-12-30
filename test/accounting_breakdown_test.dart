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

  test('profit still owed by subscribers is split from collected profit', () {
    final paid = _rec('paid', 'الأولى', 35000, 22000, minute: 1);
    final partial = _rec('partial', 'الأولى', 35000, 22000, minute: 2);
    final debt = _rec('debt', 'الأولى', 35000, 22000, minute: 3);
    final split = splitProfit(
      [paid, partial, debt],
      {
        paid: const ActivationOutcome(
          ActivationPaymentStatus.paid,
          collected: 35000,
        ),
        // واصل 30,000: الكلفة مغطاة، يبقى 5,000 من الربح في ذمته.
        partial: const ActivationOutcome(
          ActivationPaymentStatus.partial,
          collected: 30000,
          debt: 5000,
        ),
        // دين كامل: كل الربح 13,000 في ذمته.
        debt: const ActivationOutcome(ActivationPaymentStatus.debt, debt: 35000),
      },
    );

    expect(split.total, 39000);
    expect(split.unpaid, 18000);
    expect(split.collected, 21000);
  });

  test('debts paid after activation move their profit to collected', () {
    final first = _rec('ali', 'الأولى', 35000, 22000, minute: 1);
    final second = _rec('ali', 'الأولى', 35000, 22000, minute: 2);
    final split = splitProfit(
      [first, second],
      {
        first: const ActivationOutcome(ActivationPaymentStatus.debt, debt: 35000),
        second: const ActivationOutcome(
          ActivationPaymentStatus.debt,
          debt: 35000,
        ),
      },
      // سدد علي فلم يبقَ عليه إلا 4,000.
      remainingOf: (user) => user == 'ali' ? 4000 : 0,
    );

    expect(split.total, 26000);
    expect(split.unpaid, 4000);
    expect(split.collected, 22000);
  });

  test('a loss is never counted as unpaid profit', () {
    final loss = _rec('x', 'الأولى', 20000, 22000);
    final split = splitProfit([loss], {
      loss: const ActivationOutcome(ActivationPaymentStatus.debt, debt: 20000),
    });
    expect(split.total, -2000);
    expect(split.unpaid, 0);
  });

  test('SAS spending beyond the app costs is reported, small gaps are not', () {
    expect(unrecordedSasSpend(journalDeductions: 110000, appCost: 66000), 44000);
    expect(unrecordedSasSpend(journalDeductions: 66500, appCost: 66000), isNull);
    expect(unrecordedSasSpend(journalDeductions: 50000, appCost: 66000), isNull);
    expect(unrecordedSasSpend(journalDeductions: null, appCost: 66000), isNull);
  });
}
