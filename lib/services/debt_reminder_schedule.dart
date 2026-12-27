import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';

/// موعد التذكير الأسبوعي بالدين. يقرؤه السيرفر من
/// agents/{uid}/settings/debtReminderSchedule ويرسل لكل مدين له رقم مرة في
/// الأسبوع، في اليوم المختار من الساعة المختارة (بتوقيت بغداد).
class DebtReminderSchedule {
  const DebtReminderSchedule({
    required this.enabled,
    required this.weekday,
    required this.hour,
  });

  /// متوقف، وإذا شغّله الوكيل يبدأ بالسبت الساعة ٦ مساءً.
  static const off = DebtReminderSchedule(
    enabled: false,
    weekday: DateTime.saturday,
    hour: 18,
  );

  final bool enabled;

  /// بترقيم DateTime: ١ الاثنين ... ٧ الأحد.
  final int weekday;
  final int hour;

  static const dayNames = {
    DateTime.saturday: 'سبت',
    DateTime.sunday: 'أحد',
    DateTime.monday: 'اثنين',
    DateTime.tuesday: 'ثلاثاء',
    DateTime.wednesday: 'أربعاء',
    DateTime.thursday: 'خميس',
    DateTime.friday: 'جمعة',
  };

  factory DebtReminderSchedule.fromMap(Object? value) {
    if (value is! Map) return off;
    final enabled = value['enabled'];
    final weekday = value['weekday'];
    final hour = value['hour'];
    if (enabled is! bool ||
        weekday is! int ||
        weekday < 1 ||
        weekday > 7 ||
        hour is! int ||
        hour < 0 ||
        hour > 23) {
      return off;
    }
    return DebtReminderSchedule(enabled: enabled, weekday: weekday, hour: hour);
  }

  Map<String, Object> toMap() => {
    'enabled': enabled,
    'weekday': weekday,
    'hour': hour,
  };

  DebtReminderSchedule copyWith({bool? enabled, int? weekday, int? hour}) =>
      DebtReminderSchedule(
        enabled: enabled ?? this.enabled,
        weekday: weekday ?? this.weekday,
        hour: hour ?? this.hour,
      );

  static String hourLabel(int hour) {
    if (hour == 0) return '12 ليلاً';
    if (hour < 12) return '$hour صباحاً';
    if (hour == 12) return '12 ظهراً';
    return '${hour - 12} مساءً';
  }

  String get label =>
      enabled ? 'كل ${dayNames[weekday]}، الساعة ${hourLabel(hour)}' : 'متوقف';
}

abstract interface class DebtReminderScheduleStore {
  Future<DebtReminderSchedule> load();

  Future<void> save(DebtReminderSchedule schedule);
}

class FirebaseDebtReminderScheduleStore implements DebtReminderScheduleStore {
  DatabaseReference get _ref {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      throw StateError('A signed-in Firebase user is required.');
    }
    return FirebaseDatabase.instance.ref(
      'agents/$uid/settings/debtReminderSchedule',
    );
  }

  @override
  Future<DebtReminderSchedule> load() async =>
      DebtReminderSchedule.fromMap((await _ref.get()).value);

  @override
  Future<void> save(DebtReminderSchedule schedule) =>
      _ref.set(schedule.toMap());
}
