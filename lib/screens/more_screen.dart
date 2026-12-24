import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../theme/app_design.dart';

/// عنصر في شاشة «المزيد»: اسم وأيقونة ولون وإجراء، وعداد اختياري يتحدّث وحده.
class MoreItem {
  const MoreItem({
    required this.title,
    required this.icon,
    required this.color,
    required this.onTap,
    this.badge,
  });

  final String title;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final ValueListenable<int>? badge;
}

class MoreGroup {
  const MoreGroup(this.title, this.items);

  final String title;
  final List<MoreItem> items;
}

/// كل ما في القائمة الجانبية والإعدادات، في مجموعات تبحث فيها باسم الأداة.
class MoreScreen extends StatefulWidget {
  const MoreScreen({
    super.key,
    required this.agentName,
    required this.planLabel,
    required this.planActive,
    required this.planEndText,
    required this.groups,
    required this.footer,
    this.onRenewPlan,
  });

  final String agentName;
  final String planLabel;
  final bool planActive;
  final String planEndText;
  final List<MoreGroup> groups;
  final List<MoreItem> footer;
  final VoidCallback? onRenewPlan;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  String _query = '';

  List<MoreGroup> get _visibleGroups {
    final q = _query.trim();
    if (q.isEmpty) return widget.groups;
    return [
      for (final group in widget.groups)
        if (group.items.where((item) => item.title.contains(q)).toList()
            case final items when items.isNotEmpty)
          MoreGroup(group.title, items),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final groups = _visibleGroups;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _header(context)),
            if (groups.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Text(
                    'لا توجد أداة بهذا الاسم',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            for (final group in groups)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
                sliver: SliverToBoxAdapter(child: _group(context, group)),
              ),
            if (_query.trim().isEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      for (var i = 0; i < widget.footer.length; i++) ...[
                        if (i > 0) const SizedBox(width: 10),
                        Expanded(child: _footerButton(widget.footer[i])),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final statusColor = widget.planActive
        ? AppColors.mint
        : const Color(0xFFFF8E7A);
    return AppHeaderBackground(
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: 'رجوع',
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(
                      Icons.arrow_forward_rounded,
                      color: Colors.white,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'المزيد',
                      style: AppFonts.displayStyle(
                        size: 20,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.18),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        gradient: AppColors.goldGradient,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(
                        widget.agentName.trim().isEmpty
                            ? 'و'
                            : widget.agentName.trim().characters.first,
                        style: AppFonts.displayStyle(
                          size: 20,
                          weight: FontWeight.w800,
                          color: AppColors.goldInk,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.agentName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppFonts.displayStyle(
                              size: 16,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${widget.planLabel} · ينتهي ${widget.planEndText}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.mintSoft,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(
                          color: statusColor.withValues(alpha: 0.5),
                        ),
                      ),
                      child: Text(
                        widget.planActive ? 'فعّال' : 'منتهي',
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.onRenewPlan != null) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: widget.onRenewPlan,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.4),
                    ),
                  ),
                  icon: const Icon(Icons.autorenew_rounded, size: 18),
                  label: const Text('تجديد اشتراكك'),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                onChanged: (value) => setState(() => _query = value),
                style: const TextStyle(color: AppColors.ink),
                decoration: InputDecoration(
                  hintText: 'ابحث عن أداة…',
                  fillColor: Colors.white,
                  prefixIcon: const Icon(Icons.search_rounded),
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(
                      color: AppColors.mint,
                      width: 1.6,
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

  Widget _group(BuildContext context, MoreGroup group) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSectionHeader(title: group.title),
        AppCard(
          padding: const EdgeInsets.all(8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 640 ? 4 : 2;
              final width =
                  (constraints.maxWidth - (columns - 1) * 6) / columns;
              return Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final item in group.items)
                    SizedBox(width: width, child: _tile(context, item)),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _tile(BuildContext context, MoreItem item) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final label = Text(
      item.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: onSurface,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        height: 1.3,
      ),
    );
    return InkWell(
      onTap: item.onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          children: [
            AppIconChip(icon: item.icon, color: item.color, size: 38),
            const SizedBox(width: 10),
            Expanded(child: label),
            if (item.badge case final badge?)
              ValueListenableBuilder<int>(
                valueListenable: badge,
                builder: (context, count, _) => count > 0
                    ? AppBadge(count: count)
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }

  Widget _footerButton(MoreItem item) {
    return OutlinedButton.icon(
      onPressed: item.onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: item.color,
        side: BorderSide(color: item.color.withValues(alpha: 0.5)),
        padding: const EdgeInsets.symmetric(vertical: 14),
      ),
      icon: Icon(item.icon, size: 20),
      label: Text(item.title),
    );
  }
}
