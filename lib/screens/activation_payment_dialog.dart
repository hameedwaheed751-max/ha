import 'package:flutter/material.dart';
import '../models.dart';
import '../services/finance_ledger.dart';
import '../services/voucher_store.dart';
import '../theme/app_design.dart';

typedef ActivationPayment = ({
  double saleAmount,
  double collected,
  ActivationSettlement settlement,
  bool alreadyRecorded,
  String? cardPin,
});

class ActivationPaymentDialog extends StatefulWidget {
  const ActivationPaymentDialog({
    super.key,
    required this.subscriber,
    required this.suggestedPrice,
    this.recordedAmount = 0,
    this.cardActivationAvailable = false,
    this.loadUnusedCards,
  });

  final Subscriber subscriber;
  final double suggestedPrice;

  /// مبلغ الاشتراك المسجل وواصله كاملاً قبل التفعيل.
  final double recordedAmount;

  /// عند توفّره يظهر اختيار طريقة التفعيل (رصيد / بطاقة) — otto-isp فقط.
  final bool cardActivationAvailable;

  /// يجلب الكروت غير المستخدمة لاختيار واحدٍ منها بدل الإدخال اليدوي.
  /// غيابه يُبقي حقل الـ PIN قابلاً للكتابة.
  final Future<List<CardPin>> Function()? loadUnusedCards;

  @override
  State<ActivationPaymentDialog> createState() =>
      _ActivationPaymentDialogState();
}

class _ActivationPaymentDialogState extends State<ActivationPaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _priceController;
  final _partialController = TextEditingController();
  final _cardController = TextEditingController();
  ActivationSettlement _settlement = ActivationSettlement.paidOnActivation;
  late bool _useRecorded;

  /// طريقة التفعيل المختارة: false=رصيد، true=بطاقة.
  bool _useCard = false;

  /// الكارت المختار من قائمة غير المستخدمة (لعرض قيمته/سلسلته).
  CardPin? _pickedCard;

  /// يُفعَّل عند فشل جلب الكروت ليُسمح بإدخال الـ PIN يدوياً.
  bool _manualPin = false;

  bool get _hasCardPicker => widget.loadUnusedCards != null && !_manualPin;

  @override
  void initState() {
    super.initState();
    _useRecorded = widget.recordedAmount > 0.0001;
    _priceController = TextEditingController(
      text: widget.suggestedPrice > 0
          ? widget.suggestedPrice.toStringAsFixed(0)
          : '',
    );
  }

  @override
  void dispose() {
    _priceController.dispose();
    _partialController.dispose();
    _cardController.dispose();
    super.dispose();
  }

  double _amount(String raw) {
    var normalized = raw.trim().replaceAll(',', '').replaceAll('٬', '');
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    for (var digit = 0; digit < arabicDigits.length; digit++) {
      normalized = normalized.replaceAll(arabicDigits[digit], '$digit');
    }
    final value = double.tryParse(normalized);
    return value != null && value.isFinite ? value : 0;
  }

  double get _price => _amount(_priceController.text);

  double get _collected => switch (_settlement) {
    ActivationSettlement.paidOnActivation => _price,
    ActivationSettlement.partialPayment => _amount(_partialController.text),
    ActivationSettlement.fullDebt => 0,
  };

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final ActivationPayment payment = (
      saleAmount: _useRecorded ? widget.recordedAmount : _price,
      collected: _useRecorded ? widget.recordedAmount : _collected,
      settlement: _useRecorded
          ? ActivationSettlement.paidOnActivation
          : _settlement,
      alreadyRecorded: _useRecorded,
      cardPin: _useCard ? _cardController.text.trim() : null,
    );
    Navigator.pop(context, payment);
  }

  /// يفتح قائمة الكروت غير المستخدمة لاختيار واحدٍ منها.
  Future<void> _pickCard() async {
    final loader = widget.loadUnusedCards;
    if (loader == null) return;
    FocusScope.of(context).unfocus();
    final result = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _UnusedCardsSheet(load: loader),
    );
    if (!mounted || result == null) return;
    if (result is CardPin) {
      setState(() {
        _pickedCard = result;
        _cardController.text = result.pin;
      });
    } else if (result == _manualEntrySignal) {
      setState(() {
        _manualPin = true;
        _pickedCard = null;
        _cardController.clear();
      });
    }
  }

  bool get _dark => Theme.of(context).brightness == Brightness.dark;

  Widget _summaryRow(String label, double amount, Color? color) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label),
        Text(
          moneyText(amount),
          style: TextStyle(fontWeight: FontWeight.w800, color: color),
        ),
      ],
    ),
  );

  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: AppFonts.displayStyle(
        size: 14,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
  );

  InputDecoration _field(String label, {String? helper, Widget? suffixIcon}) {
    final dark = _dark;
    final radius = BorderRadius.circular(14);
    return InputDecoration(
      labelText: label,
      helperText: helper,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: dark ? AppColors.darkCanvas : AppColors.canvas,
      border: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(
          color: dark ? AppColors.darkLine : AppColors.line,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: const BorderSide(color: AppColors.emerald, width: 1.6),
      ),
    );
  }

  /// زر اختيار كبير بأيقونة (طريقة الدفع / طريقة التفعيل).
  Widget _option({
    Key? key,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final dark = _dark;
    final radius = BorderRadius.circular(14);
    final fg = selected
        ? Colors.white
        : (dark ? AppColors.mintSoft : AppColors.inkSoft);
    return Expanded(
      child: Material(
        key: key,
        color: selected
            ? AppColors.emerald
            : (dark ? AppColors.darkCanvas : AppColors.canvas),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected
                ? AppColors.emerald
                : (dark ? AppColors.darkLine : AppColors.line),
          ),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 20, color: fg),
                const SizedBox(height: 4),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: fg,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static IconData _settlementIcon(ActivationSettlement settlement) =>
      switch (settlement) {
        ActivationSettlement.paidOnActivation => Icons.payments_rounded,
        ActivationSettlement.partialPayment => Icons.call_split_rounded,
        ActivationSettlement.fullDebt => Icons.schedule_rounded,
      };

  Widget _header(Subscriber subscriber) {
    final name = subscriber.name.trim();
    final now = DateTime.now();
    final end = subscriber.endDate;
    final days = DateTime(
      end.year,
      end.month,
      end.day,
    ).difference(DateTime(now.year, now.month, now.day)).inDays;
    final daysText = days < 0
        ? 'منتهٍ'
        : days == 0
        ? 'ينتهي اليوم'
        : days == 1
        ? 'بقي يوم واحد'
        : days == 2
        ? 'بقي يومان'
        : days <= 10
        ? 'بقي $days أيام'
        : 'بقي $days يوماً';
    return DecoratedBox(
      decoration: const BoxDecoration(gradient: AppColors.headerGradient),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              days < 0 ? 'تفعيل مشترك' : 'تجديد مشترك',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.75),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.16),
                    border: Border.all(
                      color: days < 0 ? AppColors.red : AppColors.mint,
                      width: 2,
                    ),
                  ),
                  child: Text(
                    name.isEmpty ? '؟' : name.characters.first,
                    style: AppFonts.displayStyle(size: 19, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.displayStyle(
                          size: 17,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${subscriber.packageDisplay} · $daysText',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.8),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (subscriber.carriedDebt > 0.0001) ...[
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFB4B4).withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'دين سابق: ${moneyText(subscriber.carriedDebt)}',
                    style: const TextStyle(
                      color: Color(0xFFFFD2D2),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final subscriber = widget.subscriber;
    final dark = _dark;
    final newDebt = (_price - _collected).clamp(0, double.infinity).toDouble();
    final summaryBox = BoxDecoration(
      color: dark ? AppColors.darkCanvas : AppColors.canvas,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: dark ? AppColors.darkLine : AppColors.line),
    );
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        backgroundColor: dark ? AppColors.darkSurface : AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(subscriber),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_useRecorded) ...[
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: summaryBox,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _summaryRow(
                                  'واصل عند التفعيل',
                                  widget.recordedAmount,
                                  AppColors.green,
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'المبلغ مسجل مسبقاً، ولن يُضاف مرة ثانية.',
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                setState(() => _useRecorded = false),
                            child: const Text('هذا اشتراك جديد بمبلغ آخر'),
                          ),
                        ] else ...[
                          TextFormField(
                            controller: _priceController,
                            autofocus: widget.suggestedPrice <= 0,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: _field('مبلغ الاشتراك'),
                            onChanged: (_) => setState(() {}),
                            validator: (_) =>
                                _price <= 0 ? 'أدخل مبلغ الاشتراك' : null,
                          ),
                          const SizedBox(height: 14),
                          _sectionLabel('كيف دفع المشترك؟'),
                          Row(
                            children: [
                              for (final settlement
                                  in ActivationSettlement.values) ...[
                                if (settlement !=
                                    ActivationSettlement.values.first)
                                  const SizedBox(width: 8),
                                _option(
                                  label: settlement.label,
                                  icon: _settlementIcon(settlement),
                                  selected: _settlement == settlement,
                                  onTap: () =>
                                      setState(() => _settlement = settlement),
                                ),
                              ],
                            ],
                          ),
                          if (_settlement ==
                              ActivationSettlement.partialPayment) ...[
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _partialController,
                              autofocus: true,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: _field('المبلغ الواصل'),
                              onChanged: (_) => setState(() {}),
                              validator: (_) {
                                final partial = _amount(
                                  _partialController.text,
                                );
                                if (partial <= 0 || partial >= _price) {
                                  return 'أدخل مبلغاً أقل من مبلغ الاشتراك';
                                }
                                return null;
                              },
                            ),
                          ],
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: summaryBox,
                            child: Column(
                              children: [
                                _summaryRow(
                                  'يُسجل في الواصل',
                                  _collected,
                                  AppColors.green,
                                ),
                                _summaryRow(
                                  'يُسجل في الديون',
                                  newDebt,
                                  AppColors.redInk,
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (widget.cardActivationAvailable) ...[
                          const SizedBox(height: 16),
                          _sectionLabel('طريقة التفعيل'),
                          Row(
                            children: [
                              _option(
                                label: 'رصيد',
                                icon: Icons.account_balance_wallet_rounded,
                                selected: !_useCard,
                                onTap: () => setState(() => _useCard = false),
                              ),
                              const SizedBox(width: 8),
                              _option(
                                key: const Key('activation-card-chip'),
                                label: 'بطاقة',
                                icon: Icons.credit_card_rounded,
                                selected: _useCard,
                                onTap: () => setState(() => _useCard = true),
                              ),
                            ],
                          ),
                          if (_useCard) ...[
                            const SizedBox(height: 12),
                            TextFormField(
                              key: const Key('activation-card-pin'),
                              controller: _cardController,
                              readOnly: _hasCardPicker,
                              autofocus: !_hasCardPicker,
                              keyboardType: TextInputType.number,
                              onTap: _hasCardPicker ? _pickCard : null,
                              decoration: _field(
                                'رقم البطاقة (PIN)',
                                helper: _hasCardPicker
                                    ? 'اضغط لاختيار كارت غير مستخدم'
                                    : 'أدخل الرقم المطبوع على بطاقة الشحن',
                                suffixIcon: _hasCardPicker
                                    ? const Icon(Icons.arrow_drop_down_rounded)
                                    : null,
                              ),
                              validator: (_) {
                                if (!_useCard) return null;
                                final v = _cardController.text.trim();
                                if (v.isEmpty) {
                                  return _hasCardPicker
                                      ? 'اختر كارتاً من القائمة'
                                      : 'أدخل رقم البطاقة';
                                }
                                if (!RegExp(r'^[0-9]{4,}$').hasMatch(v)) {
                                  return 'رقم البطاقة أرقام فقط';
                                }
                                return null;
                              },
                            ),
                            if (_hasCardPicker && _pickedCard != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                'القيمة: ${moneyText(_pickedCard!.value.toDouble())}'
                                ' · السلسلة: ${_pickedCard!.series}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: dark
                                      ? AppColors.mintSoft
                                      : AppColors.inkSoft,
                                ),
                              ),
                            ],
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إلغاء'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _submit,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.emerald,
                          minimumSize: const Size.fromHeight(50),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        icon: const Icon(Icons.bolt_rounded),
                        label: const Text('تفعيل'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// إشارة يُعيدها قائمة الكروت لطلب الإدخال اليدوي بدلاً من الاختيار.
const String _manualEntrySignal = 'manual';

/// ورقة سفلية تعرض الكروت غير المستخدمة لاختيار واحد. عند تعذّر الجلب أو
/// عدم وجود كروت، تتيح زرّ الإدخال اليدوي (تعيد [_manualEntrySignal]).
class _UnusedCardsSheet extends StatefulWidget {
  const _UnusedCardsSheet({required this.load});

  final Future<List<CardPin>> Function() load;

  @override
  State<_UnusedCardsSheet> createState() => _UnusedCardsSheetState();
}

class _UnusedCardsSheetState extends State<_UnusedCardsSheet> {
  late Future<List<CardPin>> _future = widget.load();

  void _retry() => setState(() => _future = widget.load());

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.6,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(
                  children: [
                    Icon(Icons.credit_card_rounded, color: AppColors.emerald),
                    SizedBox(width: 8),
                    Text(
                      'اختر كارتاً غير مستخدم',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: FutureBuilder<List<CardPin>>(
                  future: _future,
                  builder: (context, snap) {
                    if (snap.connectionState == ConnectionState.waiting) {
                      return const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (snap.hasError) {
                      return _message(
                        icon: Icons.error_rounded,
                        color: Colors.red.shade700,
                        text: 'تعذّر جلب الكروت. تحقق من الاتصال.',
                        showRetry: true,
                      );
                    }
                    final cards = snap.data ?? const <CardPin>[];
                    if (cards.isEmpty) {
                      return _message(
                        icon: Icons.inbox_rounded,
                        color: Colors.grey.shade600,
                        text: 'لا توجد كروت غير مستخدمة. اشترِ كروتاً أولاً.',
                      );
                    }
                    return ListView.separated(
                      shrinkWrap: true,
                      itemCount: cards.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final c = cards[i];
                        return ListTile(
                          key: Key('unused-card-${c.pin}'),
                          leading: const Icon(
                            Icons.confirmation_number_rounded,
                          ),
                          title: Text(
                            c.pin,
                            style: const TextStyle(
                              fontFeatures: [FontFeature.tabularFigures()],
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            'القيمة: ${moneyText(c.value.toDouble())}'
                            '${c.series.isNotEmpty ? ' · السلسلة: ${c.series}' : ''}',
                          ),
                          onTap: () => Navigator.pop(context, c),
                        );
                      },
                    );
                  },
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(8),
                child: TextButton.icon(
                  onPressed: () => Navigator.pop(context, _manualEntrySignal),
                  icon: const Icon(Icons.keyboard_rounded),
                  label: const Text('إدخال رقم الكارت يدوياً'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _message({
    required IconData icon,
    required Color color,
    required String text,
    bool showRetry = false,
  }) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 40),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center),
          if (showRetry) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _retry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ],
      ),
    );
  }
}
