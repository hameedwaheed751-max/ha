import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../earthlink_mobile_service.dart';
import '../earthlink_reseller_service.dart' show EarthlinkResellerSettings;
import '../fiberx_service.dart';
import '../models.dart';
import '../services/amount_input.dart';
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
        text: package.hasPrice ? formatGroupedAmount(package.price) : '',
      ),
    );
  }

  TextEditingController _costController(PackagePlan package) {
    return _costControllers.putIfAbsent(
      package,
      () => TextEditingController(
        text: package.hasCost ? formatGroupedAmount(package.cost) : '',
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
    final fiberx = kIsWeb ? null : await FiberXSettings.load();
    final hasFiberx = fiberx?.isComplete ?? false;
    final earthlink = kIsWeb ? null : await EarthlinkResellerSettings.load();
    final hasEarthlink = earthlink?.isComplete ?? false;
    if (accounts.isEmpty && !hasFiberx && !hasEarthlink) {
      _snack('أكمل إعدادات ربط SAS أولاً');
      return;
    }
    if (_dirty) await _save(quiet: true);
    setState(() => _syncing = true);
    try {
      final messages = <String>[];
      if (accounts.isNotEmpty) {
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
        messages.add(
          now == 0 && before == 0
              ? 'تعذرت قراءة باقات الساس'
              : added == 0
              ? 'باقات الساس محدّثة ($now باقة)'
              : 'أُضيفت $added باقة جديدة من الساس، أدخل أسعارها',
        );
      }
      if (hasFiberx) {
        final service = FiberXService.fromSettings(fiberx!);
        try {
          await service.login();
          final added = await service.syncPackages();
          final now = AppStore.packages.where((p) => p.fromFiberx).length;
          messages.add(
            added == 0
                ? 'باقات فايبر اكس محدّثة ($now باقة)'
                : 'أُضيفت $added باقة من فايبر اكس، أدخل سعر بيعها',
          );
        } catch (error) {
          messages.add('تعذرت قراءة باقات فايبر اكس');
        } finally {
          service.dispose();
        }
      }
      if (hasEarthlink) {
        final service = EarthlinkMobileService.fromSettings(earthlink!);
        try {
          await service.login();
          final added = await service.syncPackages();
          final now = AppStore.packages.where((p) => p.fromEarthlink).length;
          messages.add(
            added == 0
                ? 'باقات إيرثلنك محدّثة ($now باقة)'
                : 'أُضيفت $added باقة من إيرثلنك، أدخل سعر بيعها',
          );
        } catch (error) {
          messages.add('تعذرت قراءة باقات إيرثلنك');
        } finally {
          service.dispose();
        }
      }
      if (!mounted) return;
      _snack(messages.join('\n'));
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
    required void Function(double? value) onChanged,
  }) {
    return TextField(
      key: key,
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: const [GroupedAmountFormatter()],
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
          onChanged(parseGroupedAmount(value));
          _dirty = true;
        });
        _scheduleSave();
      },
      onSubmitted: (_) => _save(quiet: true),
    );
  }

  Widget _tile(PackagePlan package, ColorScheme colors) {
    final missingPrice = !package.hasPrice;
    final missingCost = !package.hasCost;
    final profit = package.price - package.cost;
    final status = [
      package.fromSas
          ? 'من الساس'
          : package.fromFiberx
          ? 'من فايبر اكس'
          : package.fromEarthlink
          ? 'من إيرثلنك'
          : 'غير موجودة في الساس',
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
                if (!package.fromSas &&
                    !package.fromFiberx &&
                    !package.fromEarthlink)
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
                      onChanged: (value) => package
                        ..cost = value ?? 0
                        ..hasCost = value != null,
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
                      onChanged: (value) => package
                        ..price = value ?? 0
                        ..hasPrice = value != null,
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
    final fiberx =
        AppStore.packages.where((p) => !p.fromSas && p.fromFiberx).toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
    final earthlink =
        AppStore.packages
            .where((p) => !p.fromSas && !p.fromFiberx && p.fromEarthlink)
            .toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
    final others = AppStore.packages
        .where((p) => !p.fromSas && !p.fromFiberx && !p.fromEarthlink)
        .toList();
    final unpriced = [
      ...sas,
      ...fiberx,
      ...earthlink,
    ].where((p) => !p.hasPrice).length;
    final uncosted = AppStore.packages.where((p) => !p.hasCost).length;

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
                tooltip: 'جلب الباقات من الساس وفايبر اكس وإيرثلنك',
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
                      'تُضاف باقات الساس وفايبر اكس وإيرثلنك تلقائياً عند كل مزامنة. اكتب لكل '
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
                    if (fiberx.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'باقات فايبر اكس (${fiberx.length})',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      for (final package in fiberx) _tile(package, colors),
                    ],
                    if (earthlink.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'باقات إيرثلنك (${earthlink.length})',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      for (final package in earthlink) _tile(package, colors),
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
