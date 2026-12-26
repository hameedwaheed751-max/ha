import 'package:flutter/material.dart';

import '../models.dart';
import '../services/debt_collection.dart';
import '../services/whatsapp_notification_dispatcher.dart';
import '../theme/app_design.dart';

/// تذكير جماعي بالدين: كل المدينين محدَّدون، ويلغي الوكيل من لا يريد.
class BulkDebtReminderScreen extends StatefulWidget {
  const BulkDebtReminderScreen({
    super.key,
    required this.debtors,
    this.reminder,
  });

  final List<Subscriber> debtors;

  /// للاختبار؛ في التطبيق يُرسل عبر واتساب كما في زر «تذكير» لكل مشترك.
  final BulkDebtReminder? reminder;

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

  @override
  void initState() {
    super.initState();
    _debtors = widget.debtors.where((s) => s.remaining > 0.0001).toList()
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    _picked = _debtors.where(BulkDebtReminder.hasPhone).toSet();
    _reminder = widget.reminder ?? BulkDebtReminder(send: _sendOne);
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
