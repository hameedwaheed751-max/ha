import 'package:flutter/material.dart';

/// امتلاء عمود الإشارة 0..1 (من -90 ضعيف جداً إلى -40 ممتاز)، مثل صفحة الأنتينا.
double signalBarLevel(double dbm) => ((dbm + 90) / 50).clamp(0.0, 1.0);

/// «الإشارة» عموداً أفقياً ملوّناً والرقم بجانبه، مثل صفحة airOS.
class SignalBar extends StatelessWidget {
  const SignalBar({super.key, required this.dbm, this.label = 'الإشارة'});

  final double dbm;
  final String label;

  static const segments = 12;

  static Color segmentColor(int i) {
    final t = i / (segments - 1);
    if (t < 0.34) return const Color(0xFFE53935);
    if (t < 0.58) return const Color(0xFFF9A825);
    return const Color(0xFF22A447);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filled = (signalBarLevel(dbm) * segments).round();
    final empty = theme.brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.grey.shade300;
    return Row(
      children: [
        Text(
          label,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Directionality(
            // الامتلاء من اليسار كما في صفحة الأنتينا.
            textDirection: TextDirection.ltr,
            child: Row(
              key: const Key('signal-bar'),
              children: [
                for (var i = 0; i < segments; i++)
                  Expanded(
                    child: Container(
                      height: 14,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: i < filled ? segmentColor(i) : empty,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          '\u200E${dbm.round()} dBm',
          key: const Key('signal-value'),
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}
