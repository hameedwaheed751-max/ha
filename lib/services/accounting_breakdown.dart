import '../models.dart';

/// سطر في جدول «المبيعات حسب الباقة»: كم تفعيلاً، وكم كلّفت من رصيد
/// الشركة، وبكم بيعت، والربح بينهما.
class PackageSalesRow {
  PackageSalesRow(this.package, {required this.ftth});

  final String package;
  final bool ftth;
  int count = 0;
  double cost = 0;
  double sale = 0;

  double get profit => sale - cost;
}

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
  return rows.values.toList()..sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    return byCount != 0 ? byCount : a.package.compareTo(b.package);
  });
}

/// ربح الشهر مقسوماً: ما قُبض فعلاً، وما زال في ذمة المشتركين.
class ProfitSplit {
  const ProfitSplit({required this.total, required this.unpaid});

  final double total;
  final double unpaid;

  double get collected => total - unpaid;
}

/// الواصل يغطي كلفة الشركة أولاً، فدين التفعيل يأكل من الربح حتى ينفد.
/// [remainingOf] دين المشترك الآن: ما سدده بعد التفعيل يُعد مقبوضاً،
/// ويُوزّع على تفعيلاته من الأحدث.
ProfitSplit splitProfit(
  Iterable<AccountingActivationRecord> records,
  Map<AccountingActivationRecord, ActivationOutcome> outcomes, {
  double Function(String user)? remainingOf,
}) {
  final sorted = records.toList()..sort((a, b) => b.at.compareTo(a.at));
  final budgets = <String, double>{};
  var total = 0.0;
  var unpaid = 0.0;
  for (final record in sorted) {
    total += record.profit;
    var debt = outcomes[record]?.debt ?? 0;
    if (remainingOf != null) {
      final user = record.subscriberUser.trim().toLowerCase();
      final budget = budgets[user] ?? remainingOf(record.subscriberUser);
      if (debt > budget) debt = budget;
      if (debt < 0) debt = 0;
      budgets[user] = budget - debt;
    }
    if (record.profit <= 0 || debt <= 0) continue;
    unpaid += debt < record.profit ? debt : record.profit;
  }
  return ProfitSplit(total: total, unpaid: unpaid);
}

/// ما صرفه الساس هذا الشهر زيادة على كلفة التفعيلات المسجلة في التطبيق:
/// تفعيلات من موقع الساس مباشرة أو تحويل رصيد لوكيل. الفرق الأقل من
/// ألف دينار يُهمل.
double? unrecordedSasSpend({
  required double? journalDeductions,
  required double appCost,
}) {
  if (journalDeductions == null) return null;
  final gap = journalDeductions - appCost;
  return gap >= 1000 ? gap : null;
}
