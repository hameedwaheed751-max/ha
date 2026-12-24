import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../models.dart';
import '../theme/app_design.dart';

String dashboardReferenceAssetPath(String path) =>
    kIsWeb ? Uri.encodeFull(path) : path;

class DebtOperationsMenu extends StatelessWidget {
  const DebtOperationsMenu({
    super.key,
    required this.subscriber,
    this.onEdit,
    this.onAddAmount,
    this.onPartialPayment,
    this.onCorrectCarriedDebt,
    this.showLabel = false,
  });

  final Subscriber subscriber;
  final Future<void> Function(Subscriber)? onEdit;
  final Future<void> Function(Subscriber)? onAddAmount;
  final Future<void> Function(Subscriber)? onPartialPayment;
  final Future<void> Function(Subscriber)? onCorrectCarriedDebt;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'العمليات',
      icon: showLabel
          ? null
          : const Icon(Icons.more_vert_rounded, color: Colors.blueGrey),
      child: showLabel
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Theme.of(context).dividerColor),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.more_vert_rounded, color: Colors.blueGrey),
                  const SizedBox(width: 4),
                  Text(
                    'العمليات',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            )
          : null,
      onSelected: (value) async {
        switch (value) {
          case 'edit':
            await onEdit?.call(subscriber);
          case 'add_amount':
            await onAddAmount?.call(subscriber);
          case 'partial_payment':
            await onPartialPayment?.call(subscriber);
          case 'correct_carried':
            await onCorrectCarriedDebt?.call(subscriber);
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          enabled: false,
          child: Text('مبلغ الاشتراك: ${moneyText(subscriber.price)}'),
        ),
        PopupMenuItem<String>(
          enabled: false,
          child: Text('الواصل: ${moneyText(subscriber.paid)}'),
        ),
        PopupMenuItem<String>(
          enabled: false,
          child: Text(
            'المتبقي: ${moneyText(subscriber.remaining)}',
            style: const TextStyle(
              color: Colors.red,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const PopupMenuDivider(),
        if (onEdit != null)
          const PopupMenuItem<String>(
            value: 'edit',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.edit_rounded),
              title: Text('تعديل المبالغ'),
            ),
          ),
        if (onAddAmount != null)
          const PopupMenuItem<String>(
            value: 'add_amount',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.add_card_rounded),
              title: Text('إضافة مبلغ'),
            ),
          ),
        if (onPartialPayment != null)
          const PopupMenuItem<String>(
            value: 'partial_payment',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.payments_rounded),
              title: Text('تسديد جزء من المبلغ'),
            ),
          ),
        if (onCorrectCarriedDebt != null && subscriber.carriedDebt > 0.0001)
          const PopupMenuItem<String>(
            value: 'correct_carried',
            child: ListTile(
              dense: true,
              leading: Icon(Icons.fact_check_rounded),
              title: Text('تصحيح الدين المرحّل'),
            ),
          ),
      ],
    );
  }
}

class DashboardSectionTitle extends StatelessWidget {
  const DashboardSectionTitle({
    super.key,
    required this.title,
    required this.icon,
    this.color,
    this.fontSize = 16,
  });

  final String title;
  final IconData icon;
  final Color? color;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, color: color ?? const Color(0xFF2E7D32), size: 20),
        const SizedBox(width: 7),
        Text(
          title,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: fontSize,
            fontWeight: FontWeight.w900,
          ),
        ),
      ],
    );
  }
}

class DashboardMetricCard extends StatelessWidget {
  const DashboardMetricCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.assetName,
    required this.color,
    this.minHeight = 128,
  });

  final String title;
  final String subtitle;
  final String value;
  final String assetName;
  final Color color;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      constraints: BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.green.shade100,
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: isDark ? 0.12 : 0.12),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            textDirection: TextDirection.ltr,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      color.withValues(alpha: 0.22),
                      color.withValues(alpha: 0.08),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Image.asset(
                  dashboardReferenceAssetPath(assetName),
                  width: 64,
                  height: 64,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    value,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: color,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1F2937),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: isDark ? const Color(0xFF94A3B8) : Colors.grey.shade600,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class DashboardStatCard extends StatelessWidget {
  const DashboardStatCard({
    super.key,
    required this.label,
    required this.value,
    required this.assetName,
    required this.color,
    this.caption,
    this.tinted = true,
    this.iconSize = 48,
    this.onTap,
  });

  final String label;
  final String value;
  final String assetName;
  final Color color;
  final String? caption;
  final bool tinted;
  final double iconSize;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF1E293B) : Colors.white;
    final radius = BorderRadius.circular(18);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: tinted
                  ? [
                      Color.alphaBlend(color.withValues(alpha: 0.05), surface),
                      Color.alphaBlend(color.withValues(alpha: 0.15), surface),
                    ]
                  : [surface, surface],
            ),
            border: Border.all(
              color: tinted
                  ? color.withValues(alpha: 0.28)
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : const Color(0xFFE3EDE5)),
            ),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.1),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                dashboardReferenceAssetPath(assetName),
                width: iconSize,
                height: iconSize,
                fit: BoxFit.contain,
              ),
              const SizedBox(height: 5),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  style: TextStyle(
                    color: isDark
                        ? Color.lerp(color, Colors.white, 0.35)
                        : color,
                    fontSize: 21,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 11.5,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (caption != null) ...[
                const SizedBox(height: 2),
                Text(
                  caption!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 10,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// الشريط السفلي العائم: الرئيسية، المشتركين، تجديد (الزر الذهبي)، المتجر،
/// المزيد. الأرقام ثابتة وكل شاشة تقرر ماذا يفتح كل زر.
class DashboardBottomBar extends StatelessWidget {
  const DashboardBottomBar({
    super.key,
    required this.onSelected,
    this.selectedIndex = 0,
  });

  static const homeIndex = 0;
  static const subscribersIndex = 1;
  static const renewIndex = 2;
  static const storeIndex = 3;
  static const moreIndex = 4;

  static const _items = [
    (Icons.home_rounded, 'الرئيسية'),
    (Icons.groups_rounded, 'المشتركين'),
    (Icons.autorenew_rounded, 'تجديد'),
    (Icons.storefront_rounded, 'المتجر'),
    (Icons.grid_view_rounded, 'المزيد'),
  ];

  final ValueChanged<int> onSelected;
  final int selectedIndex;

  Widget _item(int index) {
    final item = _items[index];
    final selected = index == selectedIndex;
    final color = selected ? const Color(0xFF7CF0C9) : const Color(0xFF9FC9BC);
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: item.$2,
        child: InkWell(
          onTap: () => onSelected(index),
          borderRadius: BorderRadius.circular(18),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(item.$1, color: color, size: 24),
              const SizedBox(height: 4),
              Text(
                item.$2,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AppFonts.body,
                  color: color,
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ring = Theme.of(context).scaffoldBackgroundColor;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: SizedBox(
          height: 102,
          child: Stack(
            alignment: Alignment.bottomCenter,
            children: [
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 72,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xF006241F),
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x59032420),
                        blurRadius: 34,
                        offset: Offset(0, 16),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      for (var i = 0; i < _items.length; i++)
                        i == renewIndex ? const Spacer() : _item(i),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 0,
                child: Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    color: ring,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  padding: const EdgeInsets.all(4),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: const LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [AppColors.goldLight, Color(0xFFF2A93B)],
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x73F2A93B),
                          blurRadius: 24,
                          offset: Offset(0, 10),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(20),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => onSelected(renewIndex),
                        child: const Tooltip(
                          message: 'تجديد مشترك',
                          child: Center(
                            child: Icon(
                              Icons.autorenew_rounded,
                              color: AppColors.goldInk,
                              size: 30,
                            ),
                          ),
                        ),
                      ),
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

/// تفتح شاشة «المزيد» من أي شاشة: تسجّلها الرئيسية لأن عناصرها تعتمد عليها.
abstract final class DashboardMore {
  static VoidCallback? open;
}
