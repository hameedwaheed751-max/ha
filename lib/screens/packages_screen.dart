import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../sas_api_service.dart';
import '../sas_sync_service.dart';

/// باقات الساس تُضاف تلقائياً عند المزامنة، والوكيل يُدخل كلفة شراء كل باقة
/// وسعر بيعها يدوياً؛ منهما يُحسب الربح في التقرير الحسابي.
class PackagesScreen extends StatefulWidget {
  const PackagesScreen({super.key});

  @override
  State<PackagesScreen> createState() => _PackagesScreenState();
}

class _PackagesScreenState extends State<PackagesScreen> {
  final _priceControllers = <PackagePlan, TextEditingController>{};
  final _costControllers = <PackagePlan, TextEditingController>{};
  bool _dirty = false;
  bool _saving = false;
  bool _syncing = false;
  Timer? _autoSave;

  @override
  void dispose() {
    _autoSave?.cancel();
    if (_dirty) unawaited(AppStore.save());
    for (final controller in [
      ..._priceControllers.values,
      ..._costControllers.values,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  TextEditingController _priceController(PackagePlan package) {
    return _priceControllers.putIfAbsent(
      package,
      () => TextEditingController(
        text: package.price > 0 ? package.price.toStringAsFixed(0) : '',
      ),
    );
  }

  TextEditingController _costController(PackagePlan package) {
    return _costControllers.putIfAbsent(
      package,
      () => TextEditingController(
        text: package.cost > 0 ? package.cost.toStringAsFixed(0) : '',
      ),
    );
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _save({bool quiet = false}) async {
    _autoSave?.cancel();
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await AppStore.save();
      if (!mounted) return;
      setState(() => _dirty = false);
      final cloudError = AppStore.lastSaveSyncError;
      if (cloudError != null) {
        _snack('حُفظت الأسعار على الجهاز فقط: $cloudError');
      } else if (!quiet) {
        _snack('تم حفظ أسعار الباقات');
      }
    } catch (e) {
      _snack('تعذر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _scheduleSave() {
    _autoSave?.cancel();
    _autoSave = Timer(
      const Duration(milliseconds: 1200),
      () => _save(quiet: true),
    );
  }

  Future<void> _syncFromSas() async {
    final accounts = await SasSettings.loadAll();
    if (accounts.isEmpty) {
      _snack('أكمل إعدادات ربط SAS أولاً');
      return;
    }
    if (_dirty) await _save(quiet: true);
    setState(() => _syncing = true);
    try {
      final before = AppStore.packages.where((p) => p.fromSas).length;
      var added = 0;
      for (final settings in accounts) {
        added += await SasSyncService.syncPackages(
          SasApiService(settings),
          // قائمة ساس واحد لا تمثل كل الباقات حين يوجد أكثر من ساس.
          complete: accounts.length == 1,
        );
      }
      final now = AppStore.packages.where((p) => p.fromSas).length;
      if (!mounted) return;
      _snack(
        now == 0 && before == 0
            ? 'تعذرت قراءة باقات الساس'
            : added == 0
            ? 'باقات الساس محدّثة ($now باقة)'
            : 'أُضيفت $added باقة جديدة من الساس، أدخل أسعارها',
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _delete(PackagePlan package) async {
    AppStore.removePackage(package);
    _priceControllers.remove(package)?.dispose();
    _costControllers.remove(package)?.dispose();
    await _save(quiet: true);
  }

  Widget _amountField({
    required Key key,
    required TextEditingController controller,
    required String label,
    required bool missing,
    required ColorScheme colors,
    required void Function(double value) onChanged,
  }) {
    return TextField(
      key: key,
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: [
        const _WesternDigitsFormatter(),
        FilteringTextInputFormatter.digitsOnly,
      ],
      textAlign: TextAlign.center,
      decoration: InputDecoration(
        isDense: true,
        labelText: label,
        suffixText: 'د.ع',
        border: const OutlineInputBorder(),
        enabledBorder: missing
            ? OutlineInputBorder(borderSide: BorderSide(color: colors.error))
            : null,
      ),
      onChanged: (value) {
        setState(() {
          onChanged(double.tryParse(value) ?? 0);
          _dirty = true;
        });
        _scheduleSave();
      },
      onSubmitted: (_) => _save(quiet: true),
    );
  }

  Widget _tile(PackagePlan package, ColorScheme colors) {
    final missingPrice = package.price <= 0;
    final missingCost = package.cost <= 0;
    final profit = package.price - package.cost;
    final status = [
      package.fromSas ? 'من الساس' : 'غير موجودة في الساس',
      if (missingPrice) 'أدخل سعر البيع',
      if (missingCost) 'أدخل كلفة الشراء',
      if (!missingPrice && !missingCost) 'الربح ${moneyText(profit)}',
    ].join(' — ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        package.name,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        status,
                        style: TextStyle(
                          fontSize: 12,
                          color: missingPrice || missingCost
                              ? colors.error
                              : profit < 0
                              ? colors.error
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!package.fromSas)
                  IconButton(
                    tooltip: 'حذف',
                    icon: const Icon(Icons.delete_rounded, color: Colors.red),
                    onPressed: () => _delete(package),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Row(
                children: [
                  Expanded(
                    child: _amountField(
                      key: ValueKey('cost-${package.name}'),
                      controller: _costController(package),
                      label: 'كلفة الشراء',
                      missing: missingCost,
                      colors: colors,
                      onChanged: (value) => package.cost = value,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _amountField(
                      key: ValueKey('price-${package.name}'),
                      controller: _priceController(package),
                      label: 'سعر البيع',
                      missing: missingPrice,
                      colors: colors,
                      onChanged: (value) => package.price = value,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final sas = AppStore.packages.where((p) => p.fromSas).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final others = AppStore.packages.where((p) => !p.fromSas).toList();
    final unpriced = sas.where((p) => p.price <= 0).length;
    final uncosted = AppStore.packages.where((p) => p.cost <= 0).length;

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _save(quiet: true);
        if (mounted) Navigator.of(this.context).pop();
      },
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('الباقات'),
            centerTitle: true,
            actions: [
              IconButton(
                tooltip: 'جلب الباقات من الساس',
                onPressed: _syncing ? null : _syncFromSas,
                icon: _syncing
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync_rounded),
              ),
            ],
          ),
          floatingActionButton: _dirty
              ? FloatingActionButton.extended(
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.save_rounded),
                  label: const Text('حفظ الأسعار'),
                )
              : null,
          body: AppStore.packages.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'لا توجد باقات بعد.\nاضغط زر المزامنة أعلاه لجلب باقات '
                      'الساس، ثم أدخل سعر كل باقة.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  children: [
                    Text(
                      'تُضاف باقات الساس تلقائياً عند كل مزامنة. اكتب لكل '
                      'باقة كلفة شرائها من الشركة وسعر بيعها للمشترك: سعر '
                      'البيع يُقترح عند التفعيل، والفرق بينهما هو الربح في '
                      'التقرير الحسابي. يُحفظ تلقائياً.',
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                    if (unpriced > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '$unpriced باقة بدون سعر',
                          style: TextStyle(color: colors.error),
                        ),
                      ),
                    if (uncosted > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '$uncosted باقة بدون كلفة شراء: ربحها لا يُحسب صحيحاً',
                          style: TextStyle(color: colors.error),
                        ),
                      ),
                    if (sas.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'باقات الساس (${sas.length})',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      for (final package in sas) _tile(package, colors),
                    ],
                    if (others.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'باقات غير موجودة في الساس (${others.length})',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      for (final package in others) _tile(package, colors),
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}

/// يحوّل الأرقام العربية والفارسية إلى إنجليزية حتى لا يمسحها فلتر الأرقام.
class _WesternDigitsFormatter extends TextInputFormatter {
  const _WesternDigitsFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    const persian = '۰۱۲۳۴۵۶۷۸۹';
    final buffer = StringBuffer();
    for (final char in newValue.text.split('')) {
      final a = arabic.indexOf(char);
      final f = persian.indexOf(char);
      buffer.write(a >= 0 ? '$a' : (f >= 0 ? '$f' : char));
    }
    final text = buffer.toString();
    if (text == newValue.text) return newValue;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
