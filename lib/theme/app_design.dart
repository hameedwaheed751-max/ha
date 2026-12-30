import 'package:flutter/material.dart';

/// الهوية البصرية الثانية لوكيل نت: ألوان وخطوط وعناصر مشتركة.
/// كل الشاشات تأخذ ألوانها من هنا بدل الأرقام المتفرقة.
abstract final class AppColors {
  // الأخضر الزمردي: لون التطبيق الأساسي.
  static const emerald = Color(0xFF0F7A55);
  static const emeraldDeep = Color(0xFF06463A);
  static const emeraldNight = Color(0xFF032420);
  static const teal = Color(0xFF08324A);
  static const mint = Color(0xFF35D3A4);
  static const mintSoft = Color(0xFFBFE6DA);

  // الذهبي: للمال وزر التجديد.
  static const gold = Color(0xFFF7B544);
  static const goldLight = Color(0xFFFFE29A);
  static const goldDeep = Color(0xFFE8922F);
  static const goldInk = Color(0xFF3A2200);

  static const ink = Color(0xFF10201B);
  static const inkSoft = Color(0xFF4E6159);
  static const line = Color(0xFFEDF2EF);

  /// حد البطاقات في الوضع الفاتح، بدل الظل المموّه الثقيل على الأجهزة الضعيفة.
  static const cardLine = Color(0xFFDCE6E1);
  static const canvas = Color(0xFFEEF3F1);
  static const surface = Colors.white;

  static const darkCanvas = Color(0xFF0B1714);
  static const darkSurface = Color(0xFF13241F);
  static const darkLine = Color(0xFF223630);

  // ألوان الحالات.
  static const blue = Color(0xFF2563EB);
  static const orange = Color(0xFFF07A12);
  static const orangeInk = Color(0xFF9A4A00);
  static const red = Color(0xFFE0364B);
  static const redInk = Color(0xFFBE123C);
  static const violet = Color(0xFF6D45E8);
  static const green = Color(0xFF128C4B);
  static const greenSoft = Color(0xFFE3F8EC);

  static const headerGradient = LinearGradient(
    begin: Alignment(0.3, -1),
    end: Alignment(-0.3, 1),
    colors: [emeraldNight, emeraldDeep, teal],
    stops: [0, 0.55, 1],
  );

  static const goldGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFFF7C65A), goldDeep],
  );

  /// تدرّج أيقونة ملوّنة من لون واحد: أفتح في الأعلى وأغمق في الأسفل.
  static LinearGradient chip(Color color) => LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color.lerp(color, Colors.white, 0.28)!, color],
  );
}

abstract final class AppFonts {
  static const display = 'Alexandria';
  static const body = 'IBMPlexSansArabic';

  /// خط العناوين والأرقام. خط Alexandria متغيّر، فيُضبط وزنه بمحور wght.
  static TextStyle displayStyle({
    double size = 18,
    FontWeight weight = FontWeight.w700,
    Color? color,
    double? height,
  }) => TextStyle(
    fontFamily: display,
    fontSize: size,
    fontWeight: weight,
    fontVariations: [FontVariation.weight(weight.value.toDouble())],
    color: color,
    height: height,
  );
}

/// خلفية الرأس المتدرّجة مع توهّجين، بحافة سفلية مستديرة.
class AppHeaderBackground extends StatelessWidget {
  const AppHeaderBackground({
    super.key,
    required this.child,
    this.radius = 34,
    this.gradient = AppColors.headerGradient,
    this.glow = const Color(0xFF1FC495),
  });

  final Widget child;
  final double radius;
  final Gradient gradient;
  final Color glow;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.vertical(bottom: Radius.circular(radius)),
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: gradient),
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.85, -0.9),
                    radius: 0.9,
                    colors: [
                      glow.withValues(alpha: 0.55),
                      glow.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.95, 0.75),
                    radius: 1,
                    colors: [
                      const Color(0xFF0E6A8A).withValues(alpha: 0.7),
                      const Color(0xFF0E6A8A).withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

/// شريط عنوان الشاشات الداخلية: تدرّج الرأس الأخضر فقط، بلا صور ولا ظلال،
/// ليبقى خفيفاً على الأجهزة الضعيفة. يأخذ نفس عنوان AppBar وأزراره.
class AppGradientAppBar extends StatelessWidget implements PreferredSizeWidget {
  const AppGradientAppBar({
    super.key,
    required this.title,
    this.actions,
    this.centerTitle,
    this.bottom,
  });

  final Widget title;
  final List<Widget>? actions;
  final bool? centerTitle;

  /// تبويبات تحت العنوان، مثل TabBar.
  final PreferredSizeWidget? bottom;

  @override
  Size get preferredSize => Size.fromHeight(
    kToolbarHeight + (bottom?.preferredSize.height ?? 0),
  );

  @override
  Widget build(BuildContext context) => AppBar(
    title: title,
    centerTitle: centerTitle,
    actions: actions,
    bottom: bottom,
    foregroundColor: Colors.white,
    backgroundColor: AppColors.emeraldDeep,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    scrolledUnderElevation: 0,
    titleTextStyle: AppFonts.displayStyle(size: 18, color: Colors.white),
    flexibleSpace: const DecoratedBox(
      decoration: BoxDecoration(gradient: AppColors.headerGradient),
    ),
  );
}

/// مربع أيقونة بتدرّج من نفس اللون.
class AppIconChip extends StatelessWidget {
  const AppIconChip({
    super.key,
    required this.icon,
    required this.color,
    this.size = 46,
    this.iconSize,
  });

  final IconData icon;
  final Color color;
  final double size;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: AppColors.chip(color),
        borderRadius: BorderRadius.circular(size * 0.33),
      ),
      child: Icon(icon, color: Colors.white, size: iconSize ?? size * 0.52),
    );
  }
}

/// بطاقة بيضاء مستديرة بحد رفيع (بلا ظل مموّه)، تتبع الوضع الليلي.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.radius = 22,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final shape = BorderRadius.circular(radius);
    return Material(
      color: isDark ? AppColors.darkSurface : AppColors.surface,
      borderRadius: shape,
      shadowColor: Colors.transparent,
      child: InkWell(
        borderRadius: shape,
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: shape,
            border: Border.all(
              color: isDark ? AppColors.darkLine : AppColors.cardLine,
            ),
          ),
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}

/// عنوان قسم بخط العناوين مع زر اختياري في الطرف الآخر.
class AppSectionHeader extends StatelessWidget {
  const AppSectionHeader({
    super.key,
    required this.title,
    this.actionLabel,
    this.onAction,
    this.trailing,
  });

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: AppFonts.displayStyle(size: 17, color: onSurface),
            ),
          ),
          ?trailing,
          if (actionLabel != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: AppColors.emerald,
                textStyle: const TextStyle(
                  fontFamily: AppFonts.body,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              child: Text(actionLabel!),
            ),
        ],
      ),
    );
  }
}

/// عداد أحمر صغير فوق أيقونة.
class AppBadge extends StatelessWidget {
  const AppBadge({super.key, required this.count, this.borderColor});

  final int count;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 19, minHeight: 19),
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFFFF4D5E),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor ?? Colors.white, width: 1.6),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          height: 1.2,
        ),
      ),
    );
  }
}
