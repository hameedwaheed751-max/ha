import 'dart:typed_data';

import 'package:excel/excel.dart' as xls;
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';

import '../models.dart';
import '../services/accounting_breakdown.dart';
import '../theme/app_design.dart';
import 'expenses_screen.dart';
import 'packages_screen.dart';
import 'subscriber_details_screen.dart';

export '../services/sas_wallets.dart' show parseSasAmount;

/// تفعيل لمشترك FTTH. السجلات القديمة بلا مصدر تُعرف من المشترك نفسه.
bool isFtthActivation(AccountingActivationRecord record) {
  if (record.source.isNotEmpty) return record.source == 'ftth';
  final user = record.subscriberUser.trim().toLowerCase();
  if (user.isEmpty) return false;
  return AppStore.subscribers.any(
    (s) => s.source == 'ftth' && s.user.trim().toLowerCase() == user,
  );
}

/// هل سُجل في التطبيق تفعيل لهذا اليوزر خلال يوم من وقت تفعيل الساس.
/// null حين لا يمكن الحكم (لا يوزر أو لا تاريخ).
bool? isRecordedInApp(
  Map<String, List<DateTime>> recordedDays,
  String username,
  DateTime? at,
) {
  final user = username.trim().toLowerCase();
  if (user.isEmpty || at == null) return null;
  final days = recordedDays[user];
  if (days == null) return false;
  return days.any((day) => day.difference(at).abs() <= const Duration(days: 1));
}

/// التقرير الحسابي الشهري بأربعة أقسام: الاشتراكات حسب الباقة، والأجهزة
/// والمواد، والمصروفات، ثم الخلاصة. كل الكلف من جدول الأسعار ومن الوكيل.
class AccountingReportsScreen extends StatefulWidget {
  const AccountingReportsScreen({super.key});

  @override
  State<AccountingReportsScreen> createState() =>
      _AccountingReportsScreenState();
}

class _AccountingReportsScreenState extends State<AccountingReportsScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  static const _monthNames = <String>[
    'كانون الثاني',
    'شباط',
    'آذار',
    'نيسان',
    'أيار',
    'حزيران',
    'تموز',
    'آب',
    'أيلول',
    'تشرين الأول',
    'تشرين الثاني',
    'كانون الأول',
  ];

  String get _monthLabel => '${_monthNames[_month.month - 1]} ${_month.year}';

  bool _inMonth(DateTime date) {
    final local = date.toLocal();
    return local.year == _month.year && local.month == _month.month;
  }

  List<AccountingActivationRecord> get _activations =>
      AppStore.accountingActivations.where((r) => _inMonth(r.at)).toList()
        ..sort((a, b) => b.at.compareTo(a.at));

  List<ItemSaleRecord> get _itemSales =>
      AppStore.activeItemSales.where((r) => _inMonth(r.at)).toList();

  List<ExpenseRecord> get _expenses =>
      AppStore.activeExpenses.where((r) => _inMonth(r.at)).toList();

  MonthlyBook get _book => MonthlyBook.of(
    activations: _activations,
    itemSales: _itemSales,
    expenses: _expenses,
    isFtth: isFtthActivation,
  );

  double get _outstandingDebt => AppStore.subscribers.fold<double>(
    0,
    (total, subscriber) => total + subscriber.remaining,
  );

  String _money(double value) {
    final rounded = value.round();
    final sign = rounded < 0 ? '-' : '';
    final digits = rounded.abs().toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'),
      (_) => ',',
    );
    return '$sign$digits د.ع';
  }

  String _day(DateTime value) {
    final d = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}/${two(d.month)}/${two(d.day)}';
  }

  @override
  void initState() {
    super.initState();
    _fillRecurring();
  }

  Future<void> _fillRecurring() async {
    if (await AppStore.ensureRecurringExpenses() > 0 && mounted) {
      setState(() {});
    }
  }

  void _changeMonth(int offset) =>
      setState(() => _month = DateTime(_month.year, _month.month + offset));

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    if (mounted) setState(() {});
  }

  void _openSubscriber(String user) {
    final key = user.trim().toLowerCase();
    for (final subscriber in AppStore.subscribers) {
      if (subscriber.user.trim().toLowerCase() == key) {
        _open(SubscriberDetailsScreen(subscriber: subscriber));
        return;
      }
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('المشترك لم يعد موجوداً في التطبيق')),
    );
  }

  /// من اشترى هذه الباقة أو هذا الصنف في الشهر.
  void _showRow(PackageSalesRow row, {required bool items}) {
    final entries = <({String who, String user, DateTime at, double sale, double cost})>[
      if (items)
        for (final s in _itemSales.where(
          (s) => s.item.trim().toLowerCase() == row.package.toLowerCase(),
        ))
          (
            who: s.buyer.isNotEmpty ? s.buyer : 'بيع مباشر',
            user: s.subscriberUser,
            at: s.at,
            sale: s.price,
            cost: s.cost,
          )
      else
        for (final r in _activations.where(
          (r) =>
              isFtthActivation(r) == row.ftth &&
              (r.packageName.trim().isEmpty
                      ? 'بلا باقة'
                      : r.packageName.trim()) ==
                  row.package,
        ))
          (
            who: r.subscriberName.trim().isNotEmpty
                ? r.subscriberName
                : r.subscriberUser,
            user: r.subscriberUser,
            at: r.at,
            sale: r.saleAmount,
            cost: r.sasDeduction,
          ),
    ];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => Directionality(
        textDirection: TextDirection.rtl,
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          maxChildSize: 0.92,
          builder: (_, controller) => ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text(
                  '${row.package} – ${row.count}',
                  style: AppFonts.displayStyle(
                    size: 17,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              for (final e in entries)
                ListTile(
                  title: Text(e.who),
                  subtitle: Text(
                    '${_day(e.at)} – كلفة ${_money(e.cost)}',
                  ),
                  trailing: Text(
                    _money(e.sale),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  onTap: e.user.isEmpty
                      ? null
                      : () {
                          Navigator.pop(sheet);
                          _openSubscriber(e.user);
                        },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _export() async {
    try {
      final book = _book;
      final excel = xls.Excel.createExcel();
      const sheetName = 'التقرير الحسابي';
      final sheet = excel[sheetName];
      final defaultSheet = excel.getDefaultSheet();
      if (defaultSheet != null && defaultSheet != sheetName) {
        excel.delete(defaultSheet);
      }
      void line(List<Object?> cells) => sheet.appendRow([
        for (final value in cells)
          switch (value) {
            null => xls.TextCellValue(''),
            int v => xls.IntCellValue(v),
            double v => xls.DoubleCellValue(v),
            _ => xls.TextCellValue('$value'),
          },
      ]);
      void table(
        String title,
        List<PackageSalesRow> rows,
        int count,
        double cost,
        double sale,
        double profit,
      ) {
        line([title]);
        line(['الصنف', 'العدد', 'الكلفة', 'البيع', 'الربح']);
        for (final r in rows) {
          line([
            r.ftth ? '${r.package} (FTTH)' : r.package,
            r.count,
            r.cost,
            r.sale,
            r.profit,
          ]);
        }
        line(['المجموع', count, cost, sale, profit]);
        line([]);
      }

      line(['الشهر', _monthLabel]);
      line([]);
      table(
        'الاشتراكات',
        book.subscriptions,
        book.subscriptionCount,
        book.subscriptionCost,
        book.subscriptionSale,
        book.subscriptionProfit,
      );
      table(
        'الأجهزة والمواد',
        book.items,
        book.itemCount,
        book.itemCost,
        book.itemSale,
        book.itemProfit,
      );
      line(['المصروفات']);
      for (final entry in book.expenseTotals.entries) {
        line([entry.key.label, entry.value]);
      }
      line(['المجموع', book.expensesTotal]);
      line([]);
      line(['الخلاصة']);
      line(['ربح الاشتراكات', book.subscriptionProfit]);
      line(['ربح الأجهزة والمواد', book.itemProfit]);
      line(['المصروفات', -book.expensesTotal]);
      line(['صافي الربح', book.netProfit]);
      line(['الدين الباقي على المشتركين', _outstandingDebt]);

      final encoded = excel.encode();
      if (encoded == null) throw Exception('تعذر إنشاء ملف Excel');
      final stamp = '${_month.year}${_month.month.toString().padLeft(2, '0')}';
      final saved = await FileSaver.instance.saveFile(
        name: 'وكيل-نت_تقرير-حسابي_$stamp',
        bytes: Uint8List.fromList(encoded),
        fileExtension: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved.isEmpty ? 'تم حفظ التقرير' : 'تم حفظ التقرير:\n$saved',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تعذر تصدير التقرير: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    final missingCost = [
      for (final row in book.subscriptions)
        if (row.cost <= 0 &&
            row.sale > 0 &&
            !AppStore.packageCostSet(row.package))
          row.package,
    ];
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppGradientAppBar(
          title: const Text('التقارير الحسابية'),
          actions: [
            IconButton(
              onPressed: _export,
              tooltip: 'تصدير تقرير الشهر إلى Excel',
              icon: const Icon(Icons.download_rounded),
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                _MonthSelector(
                  label: _monthLabel,
                  onPrevious: () => _changeMonth(-1),
                  onNext: () => _changeMonth(1),
                ),
                const SizedBox(height: 16),
                _SectionTitle(
                  icon: Icons.wifi_rounded,
                  title: 'الاشتراكات',
                  action: TextButton(
                    onPressed: () => _open(const PackagesScreen()),
                    child: const Text('جدول الأسعار'),
                  ),
                ),
                if (missingCost.isNotEmpty)
                  _NoteBand(
                    key: const ValueKey('missing-cost'),
                    text:
                        'باقات بلا كلفة شراء: ${missingCost.join('، ')}. '
                        'اكتبها في جدول الأسعار ليُحسب ربحها.',
                  ),
                _BookTable(
                  rowKey: 'package-row',
                  rows: book.subscriptions,
                  count: book.subscriptionCount,
                  cost: book.subscriptionCost,
                  sale: book.subscriptionSale,
                  profit: book.subscriptionProfit,
                  unit: 'تفعيل',
                  empty: 'لا تفعيلات مسجلة لهذا الشهر',
                  money: _money,
                  onRow: (row) => _showRow(row, items: false),
                ),
                const SizedBox(height: 22),
                _SectionTitle(
                  icon: Icons.router_rounded,
                  title: 'الأجهزة والمواد',
                  action: TextButton(
                    key: const ValueKey('open-item-sales'),
                    onPressed: () =>
                        _open(ExpensesScreen(initialTab: 1, month: _month)),
                    child: const Text('بيع مباشر'),
                  ),
                ),
                _BookTable(
                  rowKey: 'item-row',
                  rows: book.items,
                  count: book.itemCount,
                  cost: book.itemCost,
                  sale: book.itemSale,
                  profit: book.itemProfit,
                  unit: 'بيع',
                  empty: 'لا مبيعات أجهزة لهذا الشهر',
                  money: _money,
                  onRow: (row) => _showRow(row, items: true),
                ),
                const SizedBox(height: 22),
                _SectionTitle(
                  icon: Icons.receipt_rounded,
                  title: 'المصروفات',
                  action: TextButton(
                    key: const ValueKey('open-expenses'),
                    onPressed: () => _open(ExpensesScreen(month: _month)),
                    child: const Text('إضافة وتعديل'),
                  ),
                ),
                _ExpensesCard(
                  totals: book.expenseTotals,
                  total: book.expensesTotal,
                  money: _money,
                ),
                const SizedBox(height: 22),
                const _SectionTitle(
                  icon: Icons.calculate_rounded,
                  title: 'الخلاصة',
                ),
                _SummaryCard(
                  book: book,
                  debt: _outstandingDebt,
                  money: _money,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.icon, required this.title, this.action});

  final IconData icon;
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        Icon(icon, size: 20, color: AppColors.emerald),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: AppFonts.displayStyle(
              size: 16,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );
}

/// ملاحظة تحت عنوان قسم، بلون تنبيه هادئ.
class _NoteBand extends StatelessWidget {
  const _NoteBand({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xFFE65100).withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: const Color(0xFFE65100).withValues(alpha: 0.35),
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(
          Icons.info_outline_rounded,
          size: 18,
          color: Color(0xFFE65100),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
      ],
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1) const Divider(height: 1),
          ],
        ],
      ),
    ),
  );
}

class _EmptyBox extends StatelessWidget {
  const _EmptyBox(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 12),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      border: Border.all(color: Theme.of(context).dividerColor),
      borderRadius: BorderRadius.circular(18),
    ),
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

/// جدول: سطر لكل باقة أو صنف (الكلفة، البيع، الربح)، ثم سطر المجموع.
class _BookTable extends StatelessWidget {
  const _BookTable({
    required this.rowKey,
    required this.rows,
    required this.count,
    required this.cost,
    required this.sale,
    required this.profit,
    required this.unit,
    required this.empty,
    required this.money,
    required this.onRow,
  });

  final String rowKey;
  final List<PackageSalesRow> rows;
  final int count;
  final double cost;
  final double sale;
  final double profit;
  final String unit;
  final String empty;
  final String Function(double) money;
  final void Function(PackageSalesRow row) onRow;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return _EmptyBox(empty);
    return _Card(
      children: [
        for (final row in rows)
          _BookLine(
            key: ValueKey(
              '$rowKey-${row.ftth ? 'ftth' : 'sas'}|${row.package}',
            ),
            title: row.package,
            ftth: row.ftth,
            count: '${row.count} $unit',
            cost: row.cost,
            sale: row.sale,
            profit: row.profit,
            money: money,
            onTap: () => onRow(row),
          ),
        _BookLine(
          key: ValueKey('$rowKey-total'),
          title: 'المجموع',
          count: '$count $unit',
          cost: cost,
          sale: sale,
          profit: profit,
          money: money,
          isTotal: true,
        ),
      ],
    );
  }
}

class _BookLine extends StatelessWidget {
  const _BookLine({
    super.key,
    required this.title,
    required this.count,
    required this.cost,
    required this.sale,
    required this.profit,
    required this.money,
    this.ftth = false,
    this.isTotal = false,
    this.onTap,
  });

  final String title;
  final String count;
  final double cost;
  final double sale;
  final double profit;
  final String Function(double) money;
  final bool ftth;
  final bool isTotal;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget cell(String label, double value, Color? color) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: muted)),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              money(value),
              style: TextStyle(
                fontWeight: isTotal ? FontWeight.w900 : FontWeight.w800,
                fontSize: isTotal ? 15 : 14,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
    return Material(
      color: isTotal
          ? AppColors.emerald.withValues(alpha: 0.07)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: isTotal ? FontWeight.w900 : FontWeight.w800,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  if (ftth) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF6A1B9A).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: const Text(
                        'FTTH',
                        style: TextStyle(
                          color: Color(0xFF6A1B9A),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  Text(
                    count,
                    style: TextStyle(color: muted, fontWeight: FontWeight.w700),
                  ),
                  if (onTap != null)
                    Icon(Icons.chevron_left_rounded, size: 18, color: muted),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  cell('الكلفة', cost, null),
                  cell('البيع', sale, const Color(0xFF2468A2)),
                  cell(
                    'الربح',
                    profit,
                    profit < 0 ? AppColors.red : AppColors.emerald,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExpensesCard extends StatelessWidget {
  const _ExpensesCard({
    required this.totals,
    required this.total,
    required this.money,
  });

  final Map<ExpenseCategory, double> totals;
  final double total;
  final String Function(double) money;

  @override
  Widget build(BuildContext context) {
    if (totals.isEmpty) return const _EmptyBox('لا مصروفات مسجلة لهذا الشهر');
    final ordered = [
      for (final c in ExpenseCategory.values)
        if (totals[c] != null) MapEntry(c, totals[c]!),
    ];
    Widget line(String label, double value, {IconData? icon, bool bold = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: AppColors.red),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontWeight: bold ? FontWeight.w900 : FontWeight.w600,
                  ),
                ),
              ),
              Text(
                money(value),
                style: TextStyle(
                  fontWeight: bold ? FontWeight.w900 : FontWeight.w800,
                ),
              ),
            ],
          ),
        );
    return _Card(
      children: [
        for (final entry in ordered)
          line(entry.key.label, entry.value, icon: expenseIcon(entry.key)),
        KeyedSubtree(
          key: const ValueKey('expenses-total'),
          child: line('المجموع', total, bold: true),
        ),
      ],
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.book,
    required this.debt,
    required this.money,
  });

  final MonthlyBook book;
  final double debt;
  final String Function(double) money;

  @override
  Widget build(BuildContext context) {
    Widget line(
      String key,
      String label,
      String value, {
      Color? color,
      bool big = false,
    }) => Padding(
      key: ValueKey(key),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: big ? 14 : 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontWeight: big ? FontWeight.w900 : FontWeight.w600,
                fontSize: big ? 16 : 14,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: big ? 20 : 15,
              color: color,
            ),
          ),
        ],
      ),
    );
    final net = book.netProfit;
    return _Card(
      children: [
        line(
          'summary-subscriptions',
          'ربح الاشتراكات',
          money(book.subscriptionProfit),
        ),
        line('summary-items', 'ربح الأجهزة والمواد', '+${money(book.itemProfit)}'),
        line(
          'summary-expenses',
          'المصروفات',
          '−${money(book.expensesTotal)}',
          color: AppColors.red,
        ),
        Container(
          color: AppColors.emerald.withValues(alpha: 0.08),
          child: line(
            'summary-net',
            'صافي الربح',
            money(net),
            color: net < 0 ? AppColors.red : AppColors.emerald,
            big: true,
          ),
        ),
        line(
          'summary-debt',
          'الدين الباقي على المشتركين',
          money(debt),
          color: AppColors.redInk,
        ),
      ],
    );
  }
}

class _MonthSelector extends StatelessWidget {
  const _MonthSelector({
    required this.label,
    required this.onPrevious,
    required this.onNext,
  });

  final String label;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: AppColors.emerald.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      children: [
        IconButton(
          onPressed: onPrevious,
          tooltip: 'الشهر السابق',
          icon: const Icon(Icons.chevron_right_rounded),
        ),
        Expanded(
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Theme.of(context).brightness == Brightness.dark
                  ? Colors.white
                  : AppColors.emeraldDeep,
            ),
          ),
        ),
        IconButton(
          onPressed: onNext,
          tooltip: 'الشهر التالي',
          icon: const Icon(Icons.chevron_left_rounded),
        ),
      ],
    ),
  );
}
