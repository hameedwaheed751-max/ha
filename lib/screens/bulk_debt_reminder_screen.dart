import 'package:flutter/material.dart';

import '../models.dart';
import '../services/debt_collection.dart';
import '../services/debt_reminder_schedule.dart';
import '../services/whatsapp_notification_dispatcher.dart';
import '../theme/app_design.dart';

/// تذكير جماعي بالدين: كل المدينين محدَّدون، ويلغي الوكيل من لا يريد.
class BulkDebtReminderScreen extends StatefulWidget {
  const BulkDebtReminderScreen({
    super.key,
    required this.debtors,
    this.reminder,
    this.scheduleStore,
  });

  final List<Subscriber> debtors;

  /// للاختبار؛ في التطبيق يُرسل عبر واتساب كما في زر «تذكير» لكل مشترك.
  final BulkDebtReminder? reminder;

  /// للاختبار؛ في التطبيق يُحفظ الموعد في Firebase ويرسله السيرفر.
  final DebtReminderScheduleStore? scheduleStore;

  @override
  State<BulkDebtReminderScreen> createState() => _BulkDebtReminderScreenState();
}

class _BulkDebtReminderScreenState extends State<BulkDebtReminderScreen> {
  late final List<Subscriber> _debtors;
  late final Set<Subscriber> _picked;
  late final BulkDebtReminder _reminder;
  bool _sending = false;
  int _done = 0;
  int _total = 0;
  BulkReminderReport? _report;

  /// فارغ حتى يُقرأ الموعد، أو إذا تعذّرت قراءته فتختفي خانته.
  DebtReminderSchedule? _schedule;
  late final DebtReminderScheduleStore _scheduleStore;

  @override
  void initState() {
    super.initState();
    _scheduleStore =
        widget.scheduleStore ?? FirebaseDebtReminderScheduleStore();
    _loadSchedule();
    _debtors = widget.debtors.where((s) => s.remaining > 0.0001).toList()
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    _picked = _debtors.where(BulkDebtReminder.hasPhone).toSet();
    _reminder = widget.reminder ?? BulkDebtReminder(send: _sendOne);
  }

  Future<void> _loadSchedule() async {
    try {
      final schedule = await _scheduleStore.load();
      if (mounted) setState(() => _schedule = schedule);
    } catch (_) {
      // بلا اتصال أو بلا تسجيل دخول: تبقى الخانة مخفية.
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
                  'يُرسل السيرفر تذكير الدين لكل مدين له رقم مرة في الأسبوع، '
                  'حتى لو كان التطبيق مغلقاً، ما دام واتساب مربوطاً.',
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
                child: const Text('حفظ'),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    try {
      await _scheduleStore.save(picked);
      if (mounted) setState(() => _schedule = picked);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تعذّر حفظ التذكير الأسبوعي، تحقق من الاتصال'),
        ),
      );
    }
  }

  static Future<bool> _sendOne(Subscriber s) async {
    final day = DateTime.now().toUtc().toIso8601String().substring(0, 10);
    final result =
        await WhatsAppNotificationDispatcher(
          provider: WhatsAppNotificationDispatcher.configuredProvider,
        ).notifyDebtReminder(
          s,
          remainingBalance: s.remaining,
          // المعرّف نفسه الذي يستعمله زر «تذكير» الفردي، فلا يصل المشترك
          // تذكيران بالمبلغ نفسه في اليوم نفسه.
          eventId:
              'manual_${day}_${s.subscriberId}_${s.remaining.toStringAsFixed(0)}',
        );
    return result.success;
  }

  Future<void> _confirmAndSend() async {
    final targets = _debtors.where(_picked.contains).toList();
    if (targets.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إرسال تذكير الدين'),
          content: Text(
            'سيُرسل تذكير بمبلغ الدين إلى ${targets.length} مشترك عبر واتساب، '
            'رسالة كل بضع ثوانٍ. أبقِ هذه الشاشة مفتوحة حتى ينتهي الإرسال.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('إرسال'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _sending = true;
      _done = 0;
      _total = targets.length;
      _report = null;
    });
    final report = await _reminder.run(
      targets,
      onProgress: (done, total) {
        if (mounted) setState(() => _done = done);
      },
    );
    if (!mounted) return;
    setState(() {
      _sending = false;
      _report = report;
    });
  }

  Future<bool> _confirmLeave() async {
    if (!_sending) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إيقاف الإرسال؟'),
          content: const Text('من لم تصله الرسالة بعد لن تصله.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('متابعة الإرسال'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('إيقاف'),
            ),
          ],
        ),
      ),
    );
    if (leave == true) _reminder.stop();
    return leave == true;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final count = _picked.length;
    final report = _report;
    return PopScope(
      canPop: !_sending,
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
              if (_schedule case final schedule?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: AppCard(
                    radius: 16,
                    padding: EdgeInsets.zero,
                    child: ListTile(
                      key: const Key('weekly-reminder'),
                      onTap: _sending ? null : _editSchedule,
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
              if (_sending || report != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: AppCard(
                    radius: 18,
                    child: _sending
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'جارٍ الإرسال: $_done من $_total',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 10),
                              LinearProgressIndicator(
                                value: _total == 0 ? null : _done / _total,
                                color: AppColors.emerald,
                              ),
                              const SizedBox(height: 10),
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: TextButton.icon(
                                  onPressed: () async {
                                    if (await _confirmLeave()) setState(() {});
                                  },
                                  icon: const Icon(Icons.stop_circle_outlined),
                                  label: const Text('إيقاف'),
                                ),
                              ),
                            ],
                          )
                        : _ReportView(report: report!),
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
                          onChanged: !hasPhone || _sending
                              ? null
                              : (v) => setState(() {
                                  if (v == true) {
                                    _picked.add(s);
                                  } else {
                                    _picked.remove(s);
                                  }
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
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.emerald,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: _sending || count == 0
                          ? null
                          : _confirmAndSend,
                      icon: const Icon(Icons.send_rounded),
                      label: Text('إرسال التذكير ($count)'),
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

class _ReportView extends StatelessWidget {
  const _ReportView({required this.report});

  final BulkReminderReport report;

  @override
  Widget build(BuildContext context) {
    final lines = <String>[
      'أُرسل ${report.sent}',
      if (report.failed.isNotEmpty) 'تعذّر ${report.failed.length}',
      if (report.notSent > 0) 'لم يُرسل ${report.notSent} بعد الإيقاف',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              report.failed.isEmpty
                  ? Icons.check_circle_rounded
                  : Icons.error_outline_rounded,
              color: report.failed.isEmpty
                  ? AppColors.emerald
                  : const Color(0xFFC04A35),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                lines.join('، '),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        if (report.failed.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text('لم تصل إلى: ${report.failed.join('، ')}'),
        ],
      ],
    );
  }
}
