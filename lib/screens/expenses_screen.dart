import 'package:flutter/material.dart';

import '../models.dart';
import '../services/amount_input.dart';
import '../theme/app_design.dart';

double? _parseAmount(String raw) {
  var normalized = raw.trim().replaceAll(',', '').replaceAll('٬', '');
  const arabic = '٠١٢٣٤٥٦٧٨٩';
  const persian = '۰۱۲۳۴۵۶۷۸۹';
  for (var digit = 0; digit < 10; digit++) {
    normalized = normalized
        .replaceAll(arabic[digit], '$digit')
        .replaceAll(persian[digit], '$digit');
  }
  return double.tryParse(normalized);
}

String _day(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

IconData expenseIcon(ExpenseCategory category) => switch (category) {
  ExpenseCategory.electricity => Icons.bolt_rounded,
  ExpenseCategory.rent => Icons.home_work_rounded,
  ExpenseCategory.salaries => Icons.badge_rounded,
  ExpenseCategory.maintenance => Icons.build_rounded,
  ExpenseCategory.equipment => Icons.cell_tower_rounded,
  ExpenseCategory.other => Icons.receipt_rounded,
};

/// المصروفات وبيع الأجهزة في شهر: يدخلان في خلاصة التقرير الحسابي.
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key, this.initialTab = 0, this.month});

  /// 0 للمصروفات، 1 لبيع الأجهزة.
  final int initialTab;
  final DateTime? month;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(
    length: 2,
    vsync: this,
    initialIndex: widget.initialTab,
  )..addListener(() => setState(() {}));
  late DateTime _month = widget.month ?? DateTime.now();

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

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  bool _inMonth(DateTime at) =>
      at.year == _month.year && at.month == _month.month;

  Future<void> _run(Future<void> Function() action, String done) async {
    try {
      await action();
      if (mounted) setState(() {});
      _snack(done);
    } catch (error) {
      if (mounted) setState(() {});
      _snack('حُفظ على الجهاز وتعذرت المزامنة: $error');
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _editExpense([ExpenseRecord? existing]) async {
    final result = await showDialog<_DialogResult<ExpenseRecord>>(
      context: context,
      builder: (_) => ExpenseDialog(existing: existing, month: _month),
    );
    if (result == null) return;
    if (result.delete) {
      existing!.deleted = true;
      await _run(() => AppStore.saveExpense(existing), 'حُذف المصروف');
      return;
    }
    final template = recurringTemplateOf(existing);
    if (result.stop && template != null) {
      template.end = DateTime(existing!.at.year, existing.at.month);
      await _run(
        () => AppStore.saveRecurringExpense(template),
        'أُوقف التكرار من الشهر القادم',
      );
      return;
    }
    var record = result.record!;
    if (result.repeat) {
      final created = RecurringExpense(
        id: newBookId(),
        category: record.category,
        amount: record.amount,
        note: record.note,
        day: record.at.day,
        start: record.at,
      );
      record = ExpenseRecord(
        id: created.recordIdFor(record.at),
        category: record.category,
        amount: record.amount,
        at: record.at,
        note: record.note,
        recurringId: created.id,
      );
      await _run(() async {
        await AppStore.saveRecurringExpense(created);
        await AppStore.saveExpense(record);
      }, 'حُفظ المصروف، ويتكرر كل شهر');
      return;
    }
    if (result.applyComing && template != null) {
      template
        ..category = record.category
        ..amount = record.amount
        ..note = record.note;
      await _run(() async {
        await AppStore.saveRecurringExpense(template);
        await AppStore.saveExpense(record);
      }, 'حُفظ المصروف وللأشهر القادمة');
      return;
    }
    await _run(() => AppStore.saveExpense(record), 'حُفظ المصروف');
  }

  Future<void> _editSale([ItemSaleRecord? existing]) async {
    final result = await showDialog<_DialogResult<ItemSaleRecord>>(
      context: context,
      builder: (_) => ItemSaleDialog(existing: existing, month: _month),
    );
    if (result == null) return;
    if (result.delete) {
      existing!.deleted = true;
      await _run(() => AppStore.saveItemSale(existing), 'حُذف البيع');
    } else {
      await _run(() => AppStore.saveItemSale(result.record!), 'حُفظ البيع');
    }
  }

  @override
  Widget build(BuildContext context) {
    final expenses = AppStore.activeExpenses
        .where((e) => _inMonth(e.at))
        .toList();
    final sales = AppStore.activeItemSales
        .where((s) => _inMonth(s.at))
        .toList();
    const months = [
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
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppGradientAppBar(
          title: const Text('المصروفات'),
          bottom: TabBar(
            controller: _tabs,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            indicatorColor: Colors.white,
            tabs: const [
              Tab(text: 'المصروفات'),
              Tab(text: 'بيع الأجهزة'),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          key: const ValueKey('add-entry'),
          onPressed: () => _tabs.index == 0 ? _editExpense() : _editSale(),
          icon: const Icon(Icons.add_rounded),
          label: Text(_tabs.index == 0 ? 'إضافة مصروف' : 'بيع مباشر'),
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'الشهر السابق',
                    onPressed: () => setState(
                      () => _month = DateTime(_month.year, _month.month - 1),
                    ),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                  Expanded(
                    child: Text(
                      '${months[_month.month - 1]} ${_month.year}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'الشهر التالي',
                    onPressed: () => setState(
                      () => _month = DateTime(_month.year, _month.month + 1),
                    ),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _EntryList(
                    empty: 'لا مصروفات في هذا الشهر.\nاضغط «إضافة مصروف».',
                    total: expenses.fold<double>(0, (t, e) => t + e.amount),
                    totalLabel: 'مجموع المصروفات',
                    children: [
                      for (final e in expenses)
                        ListTile(
                          key: ValueKey('expense-${e.id}'),
                          leading: CircleAvatar(
                            backgroundColor: AppColors.red.withValues(
                              alpha: 0.12,
                            ),
                            child: Icon(
                              expenseIcon(e.category),
                              color: AppColors.red,
                            ),
                          ),
                          title: Row(
                            children: [
                              Flexible(child: Text(e.category.label)),
                              if (e.recurringId.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Tooltip(
                                  message: 'مصروف ثابت شهرياً',
                                  child: Icon(
                                    Icons.repeat_rounded,
                                    size: 16,
                                    color: AppColors.red.withValues(
                                      alpha: 0.8,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          subtitle: Text(
                            [
                              _day(e.at),
                              if (e.note.isNotEmpty) e.note,
                            ].join(' – '),
                          ),
                          trailing: Text(
                            moneyText(e.amount),
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          onTap: () => _editExpense(e),
                        ),
                    ],
                  ),
                  _EntryList(
                    empty:
                        'لا مبيعات أجهزة في هذا الشهر.\nاضغط «بيع مباشر»، '
                        'أو سجّل المشتريات من حساب المشترك.',
                    total: sales.fold<double>(0, (t, s) => t + s.profit),
                    totalLabel: 'ربح الأجهزة',
                    children: [
                      for (final s in sales)
                        ListTile(
                          key: ValueKey('sale-${s.id}'),
                          leading: CircleAvatar(
                            backgroundColor: AppColors.emerald.withValues(
                              alpha: 0.12,
                            ),
                            child: const Icon(
                              Icons.router_rounded,
                              color: AppColors.emerald,
                            ),
                          ),
                          title: Text(s.item),
                          subtitle: Text(
                            [
                              _day(s.at),
                              s.buyer.isNotEmpty ? s.buyer : 'بيع مباشر',
                              if (s.cost <= 0) 'بلا كلفة',
                            ].join(' – '),
                          ),
                          trailing: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                moneyText(s.price),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                'ربح ${moneyText(s.profit)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: s.profit < 0
                                      ? AppColors.red
                                      : AppColors.emerald,
                                ),
                              ),
                            ],
                          ),
                          onTap: () => _editSale(s),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EntryList extends StatelessWidget {
  const _EntryList({
    required this.empty,
    required this.total,
    required this.totalLabel,
    required this.children,
  });

  final String empty;
  final double total;
  final String totalLabel;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(empty, textAlign: TextAlign.center),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 96),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  totalLabel,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                moneyText(total),
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                ),
              ),
            ],
          ),
        ),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                children[i],
                if (i < children.length - 1) const Divider(height: 1),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _DialogResult<T> {
  const _DialogResult.save(
    T this.record, {
    this.repeat = false,
    this.applyComing = false,
  }) : delete = false,
       stop = false;
  const _DialogResult.delete()
    : record = null,
      delete = true,
      repeat = false,
      applyComing = false,
      stop = false;
  const _DialogResult.stop()
    : record = null,
      delete = false,
      repeat = false,
      applyComing = false,
      stop = true;

  final T? record;
  final bool delete;

  /// مصروف جديد يتكرر كل شهر.
  final bool repeat;

  /// تعديل شهر من مصروف ثابت يُطبَّق على الأشهر القادمة أيضاً.
  final bool applyComing;

  /// إيقاف المصروف الثابت بعد هذا الشهر.
  final bool stop;
}

/// المصروف الثابت المستمر الذي أضاف هذا السطر، إن وُجد.
RecurringExpense? recurringTemplateOf(ExpenseRecord? record) {
  if (record == null || record.recurringId.isEmpty) return null;
  for (final t in AppStore.recurringExpenses) {
    if (t.id == record.recurringId && !t.deleted) return t;
  }
  return null;
}

/// يوم مقترح لسطر جديد: اليوم إن كان في الشهر المعروض، وإلا أوله.
DateTime _defaultDay(DateTime month) {
  final now = DateTime.now();
  return now.year == month.year && now.month == month.month
      ? now
      : DateTime(month.year, month.month, 1, 12);
}

Future<DateTime?> _pickDay(BuildContext context, DateTime current) =>
    showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

class ExpenseDialog extends StatefulWidget {
  const ExpenseDialog({super.key, this.existing, required this.month});

  final ExpenseRecord? existing;
  final DateTime month;

  @override
  State<ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends State<ExpenseDialog> {
  final _form = GlobalKey<FormState>();
  late ExpenseCategory _category =
      widget.existing?.category ?? ExpenseCategory.electricity;
  late final _amount = TextEditingController(
    text: widget.existing == null
        ? ''
        : formatGroupedAmount(widget.existing!.amount),
  );
  late final _note = TextEditingController(text: widget.existing?.note ?? '');
  late DateTime _at = widget.existing?.at ?? _defaultDay(widget.month);
  late final RecurringExpense? _template = recurringTemplateOf(widget.existing);
  bool _repeat = false;
  bool _applyComing = false;

  bool get _templateRunning {
    final t = _template;
    final at = widget.existing?.at;
    if (t == null || at == null) return false;
    return t.end == null || t.end!.isAfter(DateTime(at.year, at.month));
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    final record = ExpenseRecord(
      id: widget.existing?.id ?? newBookId(),
      category: _category,
      amount: _parseAmount(_amount.text)!,
      at: _at,
      note: _note.text.trim(),
      recurringId: widget.existing?.recurringId ?? '',
    );
    Navigator.pop(
      context,
      _DialogResult.save(
        record,
        repeat: widget.existing == null && _repeat,
        applyComing: _templateRunning && _applyComing,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: AlertDialog(
      scrollable: true,
      title: Text(widget.existing == null ? 'إضافة مصروف' : 'تعديل مصروف'),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final c in ExpenseCategory.values)
                  ChoiceChip(
                    key: ValueKey('category-${c.value}'),
                    avatar: Icon(expenseIcon(c), size: 18),
                    label: Text(c.label),
                    selected: _category == c,
                    onSelected: (_) => setState(() => _category = c),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('expense-amount'),
              controller: _amount,
              autofocus: widget.existing == null,
              keyboardType: TextInputType.number,
              inputFormatters: const [GroupedAmountFormatter()],
              decoration: const InputDecoration(
                labelText: 'المبلغ',
                suffixText: 'د.ع',
                border: OutlineInputBorder(),
              ),
              validator: (v) {
                final amount = _parseAmount(v ?? '');
                return amount == null || amount <= 0
                    ? 'أدخل مبلغاً أكبر من صفر'
                    : null;
              },
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _note,
              decoration: const InputDecoration(
                labelText: 'ملاحظة (اختياري)',
                hintText: 'مثال: اشتراك المولدة',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () async {
                final day = await _pickDay(context, _at);
                if (day != null) setState(() => _at = day);
              },
              icon: const Icon(Icons.event_rounded),
              label: Text('التاريخ: ${_day(_at)}'),
            ),
            if (widget.existing == null)
              SwitchListTile(
                key: const ValueKey('expense-recurring'),
                contentPadding: EdgeInsets.zero,
                value: _repeat,
                onChanged: (v) => setState(() => _repeat = v),
                title: const Text('يتكرر كل شهر'),
                subtitle: const Text(
                  'مثل الإيجار والرواتب: يُضاف وحده في كل شهر بالمبلغ نفسه',
                ),
              ),
            if (_templateRunning) ...[
              CheckboxListTile(
                key: const ValueKey('expense-apply-coming'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _applyComing,
                onChanged: (v) => setState(() => _applyComing = v ?? false),
                title: const Text('تطبيق التعديل على الأشهر القادمة'),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('expense-stop-recurring'),
                  onPressed: () => Navigator.pop(
                    context,
                    const _DialogResult<ExpenseRecord>.stop(),
                  ),
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('إيقاف التكرار من الشهر القادم'),
                ),
              ),
            ] else if (widget.existing?.recurringId.isNotEmpty ?? false)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('مصروف ثابت موقوف: لا يُضاف للأشهر القادمة'),
              ),
          ],
        ),
      ),
      actions: [
        if (widget.existing != null)
          TextButton(
            onPressed: () =>
                Navigator.pop(context, const _DialogResult<ExpenseRecord>.delete()),
            style: TextButton.styleFrom(foregroundColor: AppColors.red),
            child: const Text('حذف'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(onPressed: _save, child: const Text('حفظ')),
      ],
    ),
  );
}

class ItemSaleDialog extends StatefulWidget {
  const ItemSaleDialog({super.key, this.existing, required this.month});

  final ItemSaleRecord? existing;
  final DateTime month;

  @override
  State<ItemSaleDialog> createState() => _ItemSaleDialogState();
}

class _ItemSaleDialogState extends State<ItemSaleDialog> {
  final _form = GlobalKey<FormState>();
  late final _item = TextEditingController(text: widget.existing?.item ?? '');
  late final _cost = TextEditingController(
    text: (widget.existing?.cost ?? 0) > 0
        ? formatGroupedAmount(widget.existing!.cost)
        : '',
  );
  late final _price = TextEditingController(
    text: widget.existing == null
        ? ''
        : formatGroupedAmount(widget.existing!.price),
  );
  late final _buyer = TextEditingController(text: widget.existing?.buyer ?? '');
  late DateTime _at = widget.existing?.at ?? _defaultDay(widget.month);

  /// بيع على حساب مشترك: سعره ودينه من حساب المشترك، فلا يُعدَّل هنا.
  bool get _fromSubscriber =>
      (widget.existing?.subscriberUser ?? '').isNotEmpty;

  @override
  void dispose() {
    for (final c in [_item, _cost, _price, _buyer]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    final existing = widget.existing;
    final record = ItemSaleRecord(
      id: existing?.id ?? newBookId(),
      item: _item.text.trim(),
      cost: _parseAmount(_cost.text) ?? 0,
      price: _fromSubscriber ? existing!.price : _parseAmount(_price.text)!,
      at: _at,
      buyer: _buyer.text.trim(),
      subscriberUser: existing?.subscriberUser ?? '',
    );
    Navigator.pop(context, _DialogResult.save(record));
  }

  String? _money(String? v, {bool required = true}) {
    if (!required && (v ?? '').trim().isEmpty) return null;
    final amount = _parseAmount(v ?? '');
    if (amount == null || amount < 0 || (required && amount == 0)) {
      return required ? 'أدخل مبلغاً أكبر من صفر' : 'أدخل مبلغاً صحيحاً';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: AlertDialog(
      scrollable: true,
      title: Text(widget.existing == null ? 'بيع مباشر' : 'تعديل البيع'),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              key: const ValueKey('sale-item'),
              controller: _item,
              autofocus: widget.existing == null,
              decoration: const InputDecoration(
                labelText: 'الصنف',
                hintText: 'مثال: راوتر أو كيبل',
                border: OutlineInputBorder(),
              ),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'اكتب اسم الصنف' : null,
            ),
            const SizedBox(height: 10),
            TextFormField(
              key: const ValueKey('sale-cost'),
              controller: _cost,
              keyboardType: TextInputType.number,
              inputFormatters: const [GroupedAmountFormatter()],
              decoration: const InputDecoration(
                labelText: 'كلفة الشراء',
                suffixText: 'د.ع',
                border: OutlineInputBorder(),
              ),
              validator: (v) => _money(v, required: false),
            ),
            const SizedBox(height: 10),
            TextFormField(
              key: const ValueKey('sale-price'),
              controller: _price,
              enabled: !_fromSubscriber,
              keyboardType: TextInputType.number,
              inputFormatters: const [GroupedAmountFormatter()],
              decoration: InputDecoration(
                labelText: 'سعر البيع',
                suffixText: 'د.ع',
                helperText: _fromSubscriber
                    ? 'يُعدَّل من حساب المشترك'
                    : null,
                border: const OutlineInputBorder(),
              ),
              validator: _fromSubscriber ? null : _money,
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _buyer,
              enabled: !_fromSubscriber,
              decoration: const InputDecoration(
                labelText: 'اسم الزبون (اختياري)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () async {
                final day = await _pickDay(context, _at);
                if (day != null) setState(() => _at = day);
              },
              icon: const Icon(Icons.event_rounded),
              label: Text('التاريخ: ${_day(_at)}'),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.existing != null && !_fromSubscriber)
          TextButton(
            onPressed: () => Navigator.pop(
              context,
              const _DialogResult<ItemSaleRecord>.delete(),
            ),
            style: TextButton.styleFrom(foregroundColor: AppColors.red),
            child: const Text('حذف'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(onPressed: _save, child: const Text('حفظ')),
      ],
    ),
  );
}
