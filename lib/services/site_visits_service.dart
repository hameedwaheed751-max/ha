import 'package:firebase_database/firebase_database.dart';

/// زيارات موقع التطبيقين wakeelnet.web.app كما يكتبها الموقع في
/// `siteVisits`: الإجمالي، وكل يوم وكل شهر بتوقيت بغداد.
/// القراءة للمدير فقط (قواعد Firebase).
class SiteVisits {
  const SiteVisits({
    required this.total,
    required this.today,
    required this.month,
    required this.lastDays,
    this.sources = const [],
  });

  final int total;
  final int today;
  final int month;

  /// آخر 14 يوماً من اليوم إلى الأقدم: (yyyy-mm-dd، العدد).
  final List<(String, int)> lastDays;

  static const lastDaysCount = 14;

  /// من أين جاء الزوار، الأكثر أولاً: (المصدر، العدد). المصادر كما في القواعد.
  final List<(String, int)> sources;

  static const _sourceLabels = <String, String>{
    'whatsapp': 'واتساب',
    'facebook': 'فيسبوك',
    'instagram': 'إنستغرام',
    'tiktok': 'تيك توك',
    'telegram': 'تيليغرام',
    'google': 'بحث جوجل',
    'direct': 'مباشر أو غير معروف',
    'other': 'مواقع أخرى',
  };

  static String sourceLabel(String key) => _sourceLabels[key] ?? key;

  /// اليوم بتوقيت بغداد (UTC+3)، كما يحسبه الموقع.
  static DateTime baghdadDay(DateTime now) {
    final b = now.toUtc().add(const Duration(hours: 3));
    return DateTime.utc(b.year, b.month, b.day);
  }

  static String dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static int _count(Object? v) => v is num ? v.toInt() : 0;

  static SiteVisits fromValue(Object? value, DateTime now) {
    final data = value is Map ? value : const {};
    final days = data['days'] is Map ? data['days'] as Map : const {};
    final months = data['months'] is Map ? data['months'] as Map : const {};
    final sources = data['sources'] is Map ? data['sources'] as Map : const {};
    final today = baghdadDay(now);
    final todayKey = dayKey(today);
    return SiteVisits(
      total: _count(data['total']),
      today: _count(days[todayKey]),
      month: _count(months[todayKey.substring(0, 7)]),
      sources: [
        for (final key in _sourceLabels.keys)
          if (_count(sources[key]) > 0) (key, _count(sources[key])),
      ]..sort((a, b) => b.$2.compareTo(a.$2)),
      lastDays: [
        for (var i = 0; i < lastDaysCount; i++)
          () {
            final key = dayKey(today.subtract(Duration(days: i)));
            return (key, _count(days[key]));
          }(),
      ],
    );
  }

  static Stream<SiteVisits> watch() => FirebaseDatabase.instance
      .ref('siteVisits')
      .onValue
      .map((event) => fromValue(event.snapshot.value, DateTime.now()));
}
