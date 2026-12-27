import '../models.dart';
import 'render_whatsapp_service.dart';

/// أرقام لوحة التحصيل أعلى شاشة الديون.
class DebtCollectionSummary {
  const DebtCollectionSummary({
    required this.totalDebt,
    required this.debtorsCount,
    required this.collectedThisMonth,
    required this.topDebtors,
  });

  final double totalDebt;
  final int debtorsCount;

  /// تسديد الديون في الشهر الجاري، بالحساب نفسه الذي في التقارير الحسابية.
  final double collectedThisMonth;

  /// أكبر المدينين، الأكبر أولاً.
  final List<Subscriber> topDebtors;

  static DebtCollectionSummary of(
    Iterable<Subscriber> subscribers,
    Iterable<DailyTaskEvent> events,
    DateTime now, {
    Iterable<AccountingActivationRecord> activations = const [],
    int top = 5,
  }) {
    final debtors = subscribers.where((s) => s.remaining > 0.0001).toList()
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    bool thisMonth(DateTime d) => d.year == now.year && d.month == now.month;
    final month = DailyTaskSummary.fromEvents(
      events.where((e) => thisMonth(e.at)),
      activations: activations.where((r) => thisMonth(r.at)),
    );
    return DebtCollectionSummary(
      totalDebt: debtors.fold(0.0, (t, s) => t + s.remaining),
      debtorsCount: debtors.length,
      collectedThisMonth: month.debtPaymentsCollected,
      topDebtors: debtors.take(top).toList(),
    );
  }
}

class BulkReminderReport {
  const BulkReminderReport({
    required this.sent,
    required this.failed,
    required this.notSent,
  });

  final int sent;

  /// أسماء من تعذّر الإرسال لهم.
  final List<String> failed;

  /// من بقوا دون إرسال بعد الإيقاف.
  final int notSent;
}

/// يرسل تذكير الدين لعدة مشتركين واحداً بعد آخر، بفاصل بين الرسائل حتى لا
/// يُعدّ الرقم مرسلاً مزعجاً.
class BulkDebtReminder {
  BulkDebtReminder({
    required this.send,
    this.gap = const Duration(seconds: 5),
    Future<void> Function(Duration)? wait,
  }) : _wait = wait ?? Future<void>.delayed;

  final Future<bool> Function(Subscriber subscriber) send;
  final Duration gap;
  final Future<void> Function(Duration) _wait;
  bool _stopped = false;

  bool get stopped => _stopped;
  void stop() => _stopped = true;

  static bool hasPhone(Subscriber s) =>
      RenderWhatsAppService.normalizePhone(s.phone).isNotEmpty;

  Future<BulkReminderReport> run(
    List<Subscriber> targets, {
    void Function(int done, int total)? onProgress,
  }) async {
    _stopped = false;
    var sent = 0;
    var done = 0;
    final failed = <String>[];
    for (final s in targets) {
      if (_stopped) break;
      if (done > 0) await _wait(gap);
      if (_stopped) break;
      bool ok;
      try {
        ok = await send(s);
      } catch (_) {
        ok = false;
      }
      if (ok) {
        sent++;
      } else {
        failed.add(s.name);
      }
      done++;
      onProgress?.call(done, targets.length);
    }
    return BulkReminderReport(
      sent: sent,
      failed: failed,
      notSent: targets.length - done,
    );
  }
}

/// تمييز الديون القديمة: بعد ٣٠ يوماً «متأخر» وبعد ٦٠ يوماً «متأخر جداً».
class DebtAge {
  const DebtAge._();

  static const lateDays = 30;
  static const overdueDays = 60;

  static String? labelFor(int days) {
    if (days > overdueDays) return 'متأخر جداً';
    if (days > lateDays) return 'متأخر';
    return null;
  }
}
