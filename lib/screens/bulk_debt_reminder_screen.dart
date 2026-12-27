import 'package:flutter/material.dart';

import '../models.dart';
import '../services/debt_collection.dart';
import '../services/debt_reminder_schedule.dart';
import '../theme/app_design.dart';

/// التذكير الأسبوعي بالدين: الموعد ومن يصله التذكير، ويُحفظان معاً بزر «حفظ».
/// كل المدينين محدَّدون، ويلغي الوكيل من لا يريد.
class BulkDebtReminderScreen extends StatefulWidget {
  const BulkDebtReminderScreen({
    super.key,
    required this.debtors,
    this.scheduleStore,
  });

  final List<Subscriber> debtors;

  /// للاختبار؛ في التطبيق يُحفظ في Firebase ويرسله السيرفر.
  final DebtReminderScheduleStore? scheduleStore;

  @override
  State<BulkDebtReminderScreen> createState() => _BulkDebtReminderScreenState();
}

class _BulkDebtReminderScreenState extends State<BulkDebtReminderScreen> {
  late final List<Subscriber> _debtors;
  final Set<Subscriber> _picked = {};

  /// فارغ حتى يُقرأ الموعد، أو إذا تعذّرت قراءته فلا يمكن الحفظ.
  DebtReminderSchedule? _schedule;
  late final DebtReminderScheduleStore _scheduleStore;
  bool _changed = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _scheduleStore =
        widget.scheduleStore ?? FirebaseDebtReminderScheduleStore();
    _debtors = widget.debtors.where((s) => s.remaining > 0.0001).toList()
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    _loadSchedule();
  }

  Future<void> _loadSchedule() async {
    try {
      final schedule = await _scheduleStore.load();
      if (!mounted) return;
      setState(() {
        _schedule = schedule;
        _picked
          ..clear()
          ..addAll(
            _debtors.where(
              (s) =>
                  BulkDebtReminder.hasPhone(s) &&
                  !schedule.excluded.contains(s.subscriberId),
            ),
          );
      });
    } catch (_) {
      // بلا اتصال أو بلا تسجيل دخول: يبقى الحفظ معطلاً.
    }
  }

  Future<void> _editSchedule() async {
    final current = _schedule;
    if (current == null) return;
    var draft = current;
    final picked = await showDialog<DebtReminderSchedule>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setDialog) => AlertDialog(
            title: const Text('التذكير الأسبوعي'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'يُرسل السيرفر تذكير الدين للمحدَّدين في القائمة مرة في '
                  'الأسبوع، حتى لو كان التطبيق مغلقاً، ما دام واتساب مربوطاً.',
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const Key('weekly-enabled'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('تشغيل التذكير الأسبوعي'),
                  value: draft.enabled,
                  activeThumbColor: AppColors.emerald,
                  onChanged: (v) =>
                      setDialog(() => draft = draft.copyWith(enabled: v)),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  key: const Key('weekly-day'),
                  initialValue: draft.weekday,
                  decoration: const InputDecoration(labelText: 'اليوم'),
                  items: [
                    for (final day in DebtReminderSchedule.dayNames.entries)
                      DropdownMenuItem(value: day.key, child: Text(day.value)),
                  ],
                  onChanged: draft.enabled
                      ? (v) =>
                            setDialog(() => draft = draft.copyWith(weekday: v))
                      : null,
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  key: const Key('weekly-hour'),
                  initialValue: draft.hour,
                  decoration: const InputDecoration(labelText: 'الساعة'),
                  items: [
                    for (var hour = 0; hour < 24; hour++)
                      DropdownMenuItem(
                        value: hour,
                        child: Text(DebtReminderSchedule.hourLabel(hour)),
                      ),
                  ],
                  onChanged: draft.enabled
                      ? (v) => setDialog(() => draft = draft.copyWith(hour: v))
                      : null,
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, draft),
                child: const Text('تم'),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _schedule = picked;
      _changed = true;
    });
  }

  /// المستثنون: من أُلغي تحديده هنا، ومن استُثني سابقاً وليس في القائمة الآن
  /// فيبقى مستثنى إن عاد مديناً.
  Set<String> _excluded(DebtReminderSchedule schedule) {
    final listed = {for (final s in _debtors) s.subscriberId};
    return {
      ...schedule.excluded.where((id) => !listed.contains(id)),
      for (final s in _debtors)
        if (BulkDebtReminder.hasPhone(s) && !_picked.contains(s))
          s.subscriberId,
    };
  }

  Future<bool> _save() async {
    final schedule = _schedule;
    if (schedule == null || _saving) return false;
    setState(() => _saving = true);
    final next = schedule.copyWith(excluded: _excluded(schedule));
    try {
      await _scheduleStore.save(next);
      if (!mounted) return true;
      setState(() {
        _schedule = next;
        _changed = false;
        _saving = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تم حفظ التذكير الأسبوعي')));
      return true;
    } catch (_) {
      if (!mounted) return false;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تعذّر حفظ التذكير الأسبوعي، تحقق من الاتصال'),
        ),
      );
      return false;
    }
  }

  /// يسأل قبل الخروج إن بقيت تعديلات لم تُحفظ.
  Future<bool> _confirmLeave() async {
    if (!_changed) return true;
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حفظ التعديلات؟'),
          content: const Text('لم تُحفظ تعديلات التذكير الأسبوعي بعد.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('خروج دون حفظ'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return false;
    if (choice == false) return true;
    return _save();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final schedule = _schedule;
    return PopScope(
      canPop: !_changed,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) navigator.pop();
      },
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          appBar: AppGradientAppBar(title: const Text('تذكير المدينين')),
          body: Column(
            children: [
              if (schedule != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: AppCard(
                    radius: 16,
                    padding: EdgeInsets.zero,
                    child: ListTile(
                      key: const Key('weekly-reminder'),
                      onTap: _saving ? null : _editSchedule,
                      leading: Icon(
                        Icons.event_repeat_rounded,
                        color: schedule.enabled
                            ? AppColors.emerald
                            : const Color(0xFF8A94A6),
                      ),
                      title: const Text(
                        'التذكير الأسبوعي',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(schedule.label),
                      trailing: const Icon(Icons.chevron_left_rounded),
                    ),
                  ),
                ),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                  itemCount: _debtors.length,
                  itemBuilder: (context, i) {
                    final s = _debtors[i];
                    final hasPhone = BulkDebtReminder.hasPhone(s);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: AppCard(
                        radius: 16,
                        padding: EdgeInsets.zero,
                        child: CheckboxListTile(
                          key: ValueKey('bulk-pick-${s.user}'),
                          value: hasPhone && _picked.contains(s),
                          onChanged: !hasPhone || schedule == null || _saving
                              ? null
                              : (v) => setState(() {
                                  if (v == true) {
                                    _picked.add(s);
                                  } else {
                                    _picked.remove(s);
                                  }
                                  _changed = true;
                                }),
                          activeColor: AppColors.emerald,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            s.name,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: hasPhone
                              ? null
                              : const Text(
                                  'لا يوجد رقم',
                                  style: TextStyle(color: Color(0xFF8A94A6)),
                                ),
                          secondary: Text(
                            moneyText(s.remaining),
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: isDark
                                  ? const Color(0xFFFFB4AB)
                                  : const Color(0xFFC04A35),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const Key('weekly-save'),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.emerald,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: schedule == null || _saving ? null : _save,
                      icon: const Icon(Icons.save_rounded),
                      label: Text('حفظ (${_picked.length})'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
