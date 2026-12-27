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

/// من يمكن أن يصله تذكير الدين عبر واتساب.
class BulkDebtReminder {
  const BulkDebtReminder._();

  static bool hasPhone(Subscriber s) =>
      RenderWhatsAppService.normalizePhone(s.phone).isNotEmpty;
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
