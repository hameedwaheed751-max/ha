import 'package:flutter/material.dart';

import '../services/site_visits_service.dart';
import '../theme/app_design.dart';

/// للمدير: عدد زيارات موقع التطبيقين wakeelnet.web.app.
/// كل متصفح يُحسب مرة واحدة في اليوم.
class SiteVisitsScreen extends StatefulWidget {
  const SiteVisitsScreen({super.key, this.stream, this.streamFactory});

  /// للاختبار: مصدر جاهز بدل Firebase.
  final Stream<SiteVisits>? stream;

  /// للاختبار: يُستدعى عند كل تحميل وإعادة محاولة.
  final Stream<SiteVisits> Function()? streamFactory;

  @override
  State<SiteVisitsScreen> createState() => _SiteVisitsScreenState();
}

class _SiteVisitsScreenState extends State<SiteVisitsScreen> {
  late Stream<SiteVisits> _stream = _open();

  Stream<SiteVisits> _open() =>
      widget.stream ?? (widget.streamFactory ?? SiteVisits.watch)();

  void _retry() => setState(() => _stream = _open());

  static String _number(int n) {
    final s = n.toString();
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
      out.write(s[i]);
    }
    return out.toString();
  }

  static String _dayLabel(String key, int index) {
    if (index == 0) return 'اليوم';
    if (index == 1) return 'أمس';
    final parts = key.split('-');
    return '${parts[2]}/${parts[1]}';
  }

  Widget _stat(String label, int value, IconData icon, Color color) => Expanded(
    child: AppCard(
      radius: 18,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIconChip(icon: icon, color: color, size: 38),
          const SizedBox(height: 10),
          Text(
            label,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              _number(value),
              style: AppFonts.displayStyle(
                size: 22,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _body(SiteVisits v) {
    final peak = v.lastDays.fold<int>(1, (m, d) => d.$2 > m ? d.$2 : m);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Row(
          children: [
            _stat('اليوم', v.today, Icons.today_rounded, AppColors.emerald),
            const SizedBox(width: 10),
            _stat(
              'هذا الشهر',
              v.month,
              Icons.calendar_month_rounded,
              AppColors.blue,
            ),
            const SizedBox(width: 10),
            _stat('الإجمالي', v.total, Icons.public_rounded, AppColors.violet),
          ],
        ),
        const SizedBox(height: 20),
        const AppSectionHeader(title: 'آخر 14 يوماً'),
        AppCard(
          radius: 18,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Column(
            children: [
              for (var i = 0; i < v.lastDays.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 54,
                        child: Text(_dayLabel(v.lastDays[i].$1, i)),
                      ),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: v.lastDays[i].$2 / peak,
                            minHeight: 8,
                            color: AppColors.emerald,
                            backgroundColor: AppColors.emerald.withValues(
                              alpha: 0.1,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 48,
                        child: Text(
                          _number(v.lastDays[i].$2),
                          textAlign: TextAlign.left,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (v.sources.isNotEmpty) ...[
          const SizedBox(height: 20),
          const AppSectionHeader(title: 'من أين جاء الزوار'),
          AppCard(
            radius: 18,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Column(
              children: [
                for (final (key, count) in v.sources)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 120,
                          child: Text(SiteVisits.sourceLabel(key)),
                        ),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: count / v.sources.first.$2,
                              minHeight: 8,
                              color: AppColors.emerald,
                              backgroundColor: AppColors.emerald.withValues(
                                alpha: 0.1,
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 48,
                          child: Text(
                            _number(count),
                            textAlign: TextAlign.left,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          'تُحسب زيارة واحدة لكل متصفح في اليوم، بتوقيت بغداد. '
          'العدد يظهر هنا فقط، ولا يراه زوار الموقع.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 12.5,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      appBar: const AppGradientAppBar(title: Text('زيارات موقع التطبيقين')),
      body: StreamBuilder<SiteVisits>(
        stream: _stream,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.cloud_off_rounded, size: 40),
                  const SizedBox(height: 10),
                  const Text('تعذّر تحميل الزيارات'),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('إعادة المحاولة'),
                  ),
                ],
              ),
            );
          }
          final visits = snapshot.data;
          if (visits == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return _body(visits);
        },
      ),
    ),
  );
}
