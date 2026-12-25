// ignore_for_file: use_build_context_synchronously

part of 'dashboard_screen.dart';

/// الشاشة الرئيسية كما في التصميم المقترح: الرأس والدخل والرصيد، البحث، عملك
/// اليوم، يحتاج متابعتك، كل الأدوات، أعلى الديون، آخر 7 أيام، بيانات ساس،
/// آخر المشتركين. كل رقم من بيانات التطبيق نفسها.
extension _DashboardHome on _DashboardScreenState {
  static const _monthNames = [
    'كانون الثاني',
    'شباط',
    'آذار',
    'نيسان',
    'أيار',
    'حزيران',
    'تموز',
    'آب',
    'أيلول',
    'تشرين الأول',
    'تشرين الثاني',
    'كانون الأول',
  ];

  static const _weekdayNames = [
    'اثنين',
    'ثلاثاء',
    'أربعاء',
    'خميس',
    'جمعة',
    'سبت',
    'أحد',
  ];

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  DateTime _dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  String _greeting() => DateTime.now().hour < 12 ? 'صباح الخير' : 'مساء الخير';

  String _dateChipText() {
    final d = _dashboardDate;
    final text = '${d.day} ${_monthNames[d.month - 1]}';
    return _sameDay(d, DateTime.now()) ? 'اليوم، $text' : text;
  }

  /// مبلغ مختصر للمساحات الضيقة: 1.24 مليون، 320 ألف.
  String _shortMoney(double v) {
    String trim(String s) =>
        s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
    if (v.abs() >= 1000000) {
      return '${trim((v / 1000000).toStringAsFixed(2))} مليون';
    }
    if (v.abs() >= 10000) return '${trim((v / 1000).toStringAsFixed(0))} ألف';
    return moneyText(v);
  }

  String _nameOf(Subscriber s) =>
      s.name.trim().isEmpty ? s.user : s.name.trim();

  String _initialOf(String name) =>
      name.trim().isEmpty ? 'م' : name.trim().characters.first;

  /// ربح تفعيلات الساس (دون FTTH) في يوم أو شهر، كما في التقارير الحسابية.
  double _profitWhere(bool Function(DateTime at) inRange) => AppStore
      .accountingActivations
      .where((r) => inRange(r.at.toLocal()) && !isFtthActivation(r))
      .fold<double>(0, (sum, r) => sum + r.profit);

  // ───────────────────────── الرأس ─────────────────────────

  Widget _homeHeader({
    required DailyTaskSummary summary,
    required int alertsCount,
  }) {
    final name = AppStore.effectiveAgentName.isEmpty
        ? 'وكيل نت'
        : AppStore.effectiveAgentName;
    return AppHeaderBackground(
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SasAutoSyncBar(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 58),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Builder(
                        builder: (ctx) => _glassButton(
                          icon: Icons.menu_rounded,
                          tooltip: 'القائمة الرئيسية',
                          onTap: () => Scaffold.of(ctx).openDrawer(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        width: 46,
                        height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          gradient: AppColors.goldGradient,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Text(
                          _initialOf(name),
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
                              _greeting(),
                              style: const TextStyle(
                                color: AppColors.mintSoft,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppFonts.displayStyle(
                                size: 19,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          _glassButton(
                            icon: Icons.notifications_none_rounded,
                            tooltip: 'الإشعارات',
                            onTap: _openNotifications,
                          ),
                          if (alertsCount > 0)
                            Positioned(
                              top: -4,
                              left: -4,
                              child: AppBadge(
                                count: alertsCount,
                                borderColor: AppColors.emeraldDeep,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 6,
                    runSpacing: 8,
                    children: [_syncChip(), _dateChip()],
                  ),
                  const SizedBox(height: 16),
                  _incomeCard(summary),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _glassButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: 0.1),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.18)),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }

  Widget _pill({
    required Widget leading,
    required String text,
    required Color background,
    required Color border,
    required Color foreground,
    VoidCallback? onTap,
  }) {
    return Material(
      color: background,
      shape: StadiumBorder(side: BorderSide(color: border)),
      child: InkWell(
        onTap: onTap,
        customBorder: const StadiumBorder(),
        child: SizedBox(
          height: 30,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                leading,
                const SizedBox(width: 7),
                Text(
                  text,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _syncChip() {
    return ListenableBuilder(
      listenable: Listenable.merge([
        SasAutoSync.instance.running,
        SasAutoSync.instance.error,
      ]),
      builder: (context, _) {
        final running = SasAutoSync.instance.running.value;
        final failed = SasAutoSync.instance.error.value != null;
        final color = failed ? const Color(0xFFFF8E7A) : AppColors.mint;
        final text = running
            ? 'جارٍ مزامنة ساس…'
            : failed
            ? 'تعذّرت مزامنة ساس'
            : 'ساس متزامن';
        return _pill(
          leading: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          text: text,
          background: color.withValues(alpha: 0.14),
          border: color.withValues(alpha: 0.35),
          foreground: const Color(0xFFC9F5E6),
          onTap: running ? null : _syncSubscribersFromDashboard,
        );
      },
    );
  }

  Widget _dateChip() {
    return _pill(
      leading: const Icon(
        Icons.calendar_month_rounded,
        size: 14,
        color: Colors.white,
      ),
      text: _dateChipText(),
      background: Colors.white.withValues(alpha: 0.1),
      border: Colors.white.withValues(alpha: 0.25),
      foreground: Colors.white,
      onTap: _pickDashboardDate,
    );
  }

  List<DateTime> _weekDays() {
    final end = _dayOnly(_dashboardDate);
    return [for (var i = 6; i >= 0; i--) end.subtract(Duration(days: i))];
  }

  Widget _incomeCard(DailyTaskSummary summary) {
    final isToday = _sameDay(_dashboardDate, DateTime.now());
    final week = [
      for (final d in _weekDays()) AppStore.summaryOfDay(d).totalCollected,
    ];
    final top = week.fold<double>(0, max);
    final radius = BorderRadius.circular(24);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: () => _pushDashboard(const TodayTasksScreen()),
        child: Ink(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [
                Colors.white.withValues(alpha: 0.16),
                Colors.white.withValues(alpha: 0.05),
              ],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isToday
                              ? 'دخل اليوم'
                              : 'دخل ${_dashboardDateText(_dashboardDate)}',
                          style: const TextStyle(
                            color: AppColors.mintSoft,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: ShaderMask(
                            blendMode: BlendMode.srcIn,
                            shaderCallback: (bounds) => const LinearGradient(
                              colors: [AppColors.goldLight, AppColors.gold],
                            ).createShader(bounds),
                            child: Text(
                              _money(summary.totalCollected),
                              style: AppFonts.displayStyle(
                                size: 36,
                                weight: FontWeight.w800,
                                color: Colors.white,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ),
                        const Text(
                          'دينار عراقي',
                          style: TextStyle(
                            color: AppColors.mintSoft,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Semantics(
                    label: 'الدخل في آخر سبعة أيام',
                    child: SizedBox(
                      height: 64,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var i = 0; i < week.length; i++) ...[
                            if (i > 0) const SizedBox(width: 5),
                            Container(
                              width: 9,
                              height: top <= 0 ? 8 : max(8, 64 * week[i] / top),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(4),
                                color: i == week.length - 1
                                    ? null
                                    : Colors.white.withValues(alpha: 0.28),
                                gradient: i == week.length - 1
                                    ? const LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          AppColors.goldLight,
                                          AppColors.gold,
                                        ],
                                      )
                                    : null,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  _incomeStat('${summary.activationCases}', 'حالات التفعيل'),
                  const SizedBox(width: 8),
                  _incomeStat(
                    _money(summary.activationCollected),
                    'من التفعيل',
                  ),
                  const SizedBox(width: 8),
                  _incomeStat(
                    _money(summary.debtPaymentsCollected),
                    'من التسديد (${summary.debtPaymentCases})',
                  ),
                ],
              ),
              if (summary.otherCollected > 0.0001) ...[
                const SizedBox(height: 8),
                Text(
                  'واصل آخر: ${_money(summary.otherCollected)}',
                  style: const TextStyle(
                    color: Color(0xFFFFE7B8),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              _walletStrip(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _incomeStat(String value, String label) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(9),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                value,
                style: AppFonts.displayStyle(size: 16, color: Colors.white),
              ),
            ),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.mintSoft, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  /// الشريط الذهبي: «الرصيد» ثم رصيد كل ساس برقمه (باسمه المختصر إن كانت
  /// أكثر من ساس) ونقاط الرئيسي؛ الضغط يفتح تفصيل بقية الشركات.
  Widget _walletStrip() {
    final wallets = providerWallets ?? const ProviderWallets([]);
    final sas = wallets.sasItems;
    final main = sas.firstOrNull;
    String valueOf(ProviderWallet w) =>
        w.balance == null ? (sasWalletLoading ? '…' : '—') : _money(w.balance!);
    final balanceText = sas.isEmpty
        ? (sasWalletLoading ? '…' : '—')
        : sas.length == 1
        ? valueOf(sas.first)
        : [for (final w in sas) '${w.shortTitle}: ${valueOf(w)}'].join('  ·  ');
    final pointsText = main?.rewardPoints?.toStringAsFixed(0);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: AppColors.gold.withValues(alpha: 0.14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: AppColors.gold.withValues(alpha: 0.3)),
        ),
        child: InkWell(
          onTap: _showWalletsSheet,
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                const Icon(
                  Icons.account_balance_wallet_outlined,
                  color: AppColors.gold,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: 'الرصيد ',
                      children: [
                        TextSpan(
                          text: balanceText,
                          style: AppFonts.displayStyle(
                            size: 12.5,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFFFE7B8),
                      fontSize: 12,
                    ),
                  ),
                ),
                if (pointsText != null)
                  Text.rich(
                    TextSpan(
                      text: 'النقاط ',
                      children: [
                        TextSpan(
                          text: pointsText,
                          style: AppFonts.displayStyle(
                            size: 12.5,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                    style: const TextStyle(
                      color: Color(0xFFFFE7B8),
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// تفصيل أرصدة كل شركة مع زر التحديث: نفس عرض «الرصيد» السابق.
  void _showWalletsSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setSheet) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'الرصيد',
                          style: AppFonts.displayStyle(size: 18),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: sasWalletLoading
                            ? null
                            : () async {
                                await _loadSasWallet();
                                if (ctx.mounted) setSheet(() {});
                              },
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('تحديث الأرصدة'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ProviderWalletsView(
                    // الساسات الأخرى ظاهرة في الشريط؛ لا تتكرر هنا.
                    wallets: (providerWallets ?? const ProviderWallets([]))
                        .withoutExtraSas,
                    loading: sasWalletLoading,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ───────────────────────── البحث ─────────────────────────

  Widget _searchRow() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      children: [
        Expanded(
          child: Container(
            height: 56,
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkSurface : Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: isDark ? Border.all(color: AppColors.darkLine) : null,
              boxShadow: AppShadows.lifted,
            ),
            alignment: Alignment.center,
            child: TextField(
              textInputAction: TextInputAction.search,
              onSubmitted: (value) {
                final query = value.trim();
                if (query.isEmpty) return;
                _pushDashboard(SubscribersScreen(initialSearch: query));
              },
              decoration: const InputDecoration(
                hintText: 'ابحث عن مشترك لتجديده…',
                filled: false,
                prefixIcon: Icon(Icons.search_rounded, size: 24),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 16),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        _gradientSquare(
          icon: Icons.person_add_alt_1_rounded,
          tooltip: 'مشترك جديد',
          onTap: () => _pushDashboard(const AddSubscriberScreen()),
        ),
      ],
    );
  }

  Widget _gradientSquare({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Ink(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              gradient: const LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [Color(0xFF12A77A), Color(0xFF0B6B52)],
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x590B6B52),
                  blurRadius: 28,
                  offset: Offset(0, 12),
                ),
              ],
            ),
            child: Icon(icon, color: Colors.white, size: 24),
          ),
        ),
      ),
    );
  }

  // ───────────────────────── عملك اليوم ─────────────────────────

  int get _expiringToday {
    final now = DateTime.now();
    return AppStore.subscribers
        .where((s) => !s.disabled && !s.expired && _sameDay(s.endDate, now))
        .length;
  }

  Widget _workToday(DailyTaskSummary summary) {
    final debtors = AppStore.subscribers.where((s) => s.hasDebt).toList();
    final debtTotal = debtors.fold<double>(0, (sum, s) => sum + s.remaining);
    final today = _expiringToday;
    final now = DateTime.now();
    final thisMonth = _profitWhere(
      (at) => at.year == now.year && at.month == now.month,
    );
    final last = DateTime(now.year, now.month - 1);
    final lastMonth = _profitWhere(
      (at) => at.year == last.year && at.month == last.month,
    );
    final change = lastMonth > 0
        ? ((thisMonth - lastMonth) / lastMonth * 100).round()
        : null;
    final tiles = [
      _workTile(
        icon: Icons.autorenew_rounded,
        color: AppColors.blue,
        value: '${summary.activationCases}',
        label: _sameDay(_dashboardDate, now)
            ? 'تجديد اليوم'
            : 'تجديدات اليوم المختار',
        caption: 'تجديد سريع',
        captionColor: const Color(0xFF1D4ED8),
        onTap: () =>
            _pushDashboard(const SubscribersScreen(filter: 'expiring3Days')),
      ),
      _workTile(
        icon: Icons.timer_outlined,
        color: AppColors.orange,
        value: '$_expiring3Days',
        label: 'ينتهي قريباً',
        caption: today > 0 ? '$today منهم اليوم' : 'خلال 3 أيام',
        captionColor: const Color(0xFFB45309),
        onTap: () =>
            _pushDashboard(const SubscribersScreen(filter: 'expiring3Days')),
      ),
      _workTile(
        icon: Icons.credit_card_rounded,
        color: AppColors.red,
        value: _money(debtTotal),
        label: 'ديون على ${debtors.length}',
        caption: 'ابدأ التحصيل',
        captionColor: AppColors.redInk,
        onTap: _openDebtsTable,
      ),
      _workTile(
        icon: Icons.bar_chart_rounded,
        color: AppColors.violet,
        value: _shortMoney(thisMonth),
        label: 'ربح الشهر',
        caption: change == null
            ? 'التقارير الحسابية'
            : '${change >= 0 ? '+' : ''}$change% عن الشهر الماضي',
        captionColor: const Color(0xFF5B21B6),
        onTap: () => _pushDashboard(const AccountingReportsScreen()),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppSectionHeader(title: 'عملك اليوم'),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 720 ? 4 : 2;
            final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final tile in tiles) SizedBox(width: width, child: tile),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _workTile({
    required IconData icon,
    required Color color,
    required String value,
    required String label,
    required String caption,
    required Color captionColor,
    required VoidCallback onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIconChip(icon: icon, color: color),
          const SizedBox(height: 14),
          SizedBox(
            height: 36,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                value,
                style: AppFonts.displayStyle(
                  size: 26,
                  weight: FontWeight.w800,
                  color: onSurface,
                ),
              ),
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: onSurface,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark
                  ? Color.lerp(captionColor, Colors.white, 0.45)
                  : captionColor,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────── يحتاج متابعتك ─────────────────────────

  List<Subscriber> _soonToEnd() {
    final now = DateTime.now();
    return AppStore.subscribers
        .where((s) => !s.disabled && !s.expired && s.endsWithinDays(3, now))
        .toList()
      ..sort((a, b) => a.endDate.compareTo(b.endDate));
  }

  Widget _followUpSection() {
    final soon = _soonToEnd();
    if (soon.isEmpty) return const SizedBox.shrink();
    final now = DateTime.now();
    final shown = soon.take(4).toList();
    final reachable = soon
        .where((s) => RenderWhatsAppService.normalizePhone(s.phone).isNotEmpty)
        .toList();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: AppCard(
        radius: 24,
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _cardTitle(
              'يحتاج متابعتك الآن',
              action: 'الكل (${soon.length})',
              actionColor: AppColors.emerald,
              onAction: () => _pushDashboard(
                const SubscribersScreen(filter: 'expiring3Days'),
              ),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < shown.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              _followUpRow(shown[i], now),
            ],
            if (reachable.isNotEmpty) ...[
              const SizedBox(height: 8),
              _gradientButton(
                label: 'تذكير الـ ${reachable.length} بواتساب',
                icon: Icons.chat_rounded,
                colors: const [Color(0xFF25D366), Color(0xFF128C4B)],
                onTap: () => _remindAllByWhatsApp(reachable),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _cardTitle(
    String title, {
    String? action,
    Color? actionColor,
    VoidCallback? onAction,
    Color? titleColor,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: AppFonts.displayStyle(
              size: 17,
              color: titleColor ?? Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        if (action != null)
          InkWell(
            onTap: onAction,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Text(
                action,
                style: TextStyle(
                  color: actionColor ?? AppColors.emerald,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _gradientButton({
    required String label,
    required IconData icon,
    required List<Color> colors,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Ink(
          height: 48,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: colors,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _endsText(Subscriber s, DateTime now) {
    final days = _dayOnly(s.endDate).difference(_dayOnly(now)).inDays;
    if (days <= 0) return 'ينتهي اليوم';
    if (days == 1) return 'ينتهي غداً';
    if (days == 2) return 'ينتهي بعد يومين';
    return 'ينتهي بعد $days أيام';
  }

  Widget _avatar(String name, List<Color> colors, {double size = 44}) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: colors,
        ),
      ),
      child: Text(
        _initialOf(name),
        style: AppFonts.displayStyle(size: size * 0.38, color: Colors.white),
      ),
    );
  }

  Widget _followUpRow(Subscriber s, DateTime now) {
    final name = _nameOf(s);
    final package = s.packageDisplay.trim();
    final today = _sameDay(s.endDate, now);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return InkWell(
      onTap: () => _pushDashboard(SubscriberDetailsScreen(subscriber: s)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            _avatar(
              name,
              today
                  ? const [Color(0xFFFFC259), Color(0xFFF07A12)]
                  : const [Color(0xFFFFE08A), Color(0xFFE6A100)],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: onSurface,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    package.isEmpty
                        ? _endsText(s, now)
                        : '${_endsText(s, now)} · $package',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: today
                          ? AppColors.orangeInk
                          : const Color(0xFF8A5A00),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: 'مراسلة $name بواتساب',
              child: Material(
                color: AppColors.greenSoft,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _remindByWhatsApp(s),
                  child: const SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(
                      Icons.chat_rounded,
                      color: AppColors.green,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              height: 40,
              child: _smallGradientButton(
                'جدّد',
                const [Color(0xFF3B82F6), Color(0xFF1D4ED8)],
                () => _pushDashboard(SubscribersScreen(initialSearch: s.user)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _smallGradientButton(
    String label,
    List<Color> colors,
    VoidCallback onTap,
  ) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: colors,
            ),
          ),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _reminderText(Subscriber s) =>
      'مرحباً ${s.name}، تحية من ${AppStore.officeName}. تاريخ انتهاء اشتراكك ${_dashboardDateText(s.endDate)}.';

  Future<bool> _confirm(String title, String body, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ),
    );
    return ok == true && mounted;
  }

  /// نفس رسالة «واتساب» في شاشة المشتركين، بعد تأكيد لأنها ترسل فعلاً.
  Future<void> _remindByWhatsApp(Subscriber s) async {
    if (RenderWhatsAppService.normalizePhone(s.phone).isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا يوجد رقم هاتف لهذا المشترك')),
      );
      return;
    }
    if (!await _confirm(
      'تذكير بواتساب',
      'إرسال تذكير بتاريخ انتهاء الاشتراك إلى ${_nameOf(s)}؟',
      'إرسال',
    )) {
      return;
    }
    final result = await WhatsAppNotificationDispatcher().sendSubscriberMessage(
      s,
      message: _reminderText(s),
      eventType: 'general_message',
      eventId: 'manual_${DateTime.now().microsecondsSinceEpoch}',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result.success
              ? 'تم الإرسال بنجاح'
              : 'فشل إرسال واتساب: ${result.friendlyError}',
        ),
      ),
    );
  }

  Future<void> _remindAllByWhatsApp(List<Subscriber> subscribers) async {
    if (!await _confirm(
      'تذكير جماعي بواتساب',
      'إرسال تذكير بتاريخ انتهاء الاشتراك إلى ${subscribers.length} مشترك؟',
      'إرسال للجميع',
    )) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('جارٍ الإرسال إلى ${subscribers.length} مشترك…')),
    );
    var sent = 0;
    for (final s in subscribers) {
      final result = await WhatsAppNotificationDispatcher()
          .sendSubscriberMessage(
            s,
            message: _reminderText(s),
            eventType: 'general_message',
            eventId: 'manual_${DateTime.now().microsecondsSinceEpoch}',
          );
      if (result.success) sent++;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent == subscribers.length
              ? 'أُرسل التذكير إلى $sent مشترك'
              : 'أُرسل إلى $sent من ${subscribers.length}، والباقي فشل',
        ),
      ),
    );
  }

  // ───────────────────────── أعلى الديون ─────────────────────────

  Widget _topDebtsSection() {
    final debtors = AppStore.subscribers.where((s) => s.hasDebt).toList()
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    if (debtors.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: isDark
              ? const [Color(0xFF2A1518), AppColors.darkSurface]
              : const [Color(0xFFFFF4F2), Colors.white],
          stops: const [0, 0.6],
        ),
        border: Border.all(
          color: isDark ? const Color(0xFF4A2228) : const Color(0xFFFFE0DA),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardTitle(
            'أعلى الديون',
            action: 'كل الديون',
            actionColor: AppColors.redInk,
            onAction: _openDebtsTable,
          ),
          const SizedBox(height: 6),
          for (final s in debtors.take(3))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _nameOf(s),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    _money(s.remaining),
                    style: AppFonts.displayStyle(
                      size: 15,
                      color: isDark
                          ? const Color(0xFFFF8E9E)
                          : AppColors.redInk,
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () async {
                      await recordPartialPayment(context, s);
                      _refreshHome();
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: isDark
                          ? const Color(0xFFFF8E9E)
                          : AppColors.redInk,
                      side: const BorderSide(color: Color(0xFFF5B5AC)),
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      textStyle: const TextStyle(
                        fontFamily: AppFonts.body,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    child: const Text('تسجيل دفعة'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ───────────────────────── آخر 7 أيام ─────────────────────────

  Widget _weekChart() {
    final days = _weekDays();
    final income = [
      for (final d in days) AppStore.summaryOfDay(d).totalCollected,
    ];
    final profit = [
      for (final d in days) max(0.0, _profitWhere((at) => _sameDay(at, d))),
    ];
    final top = [...income, ...profit].fold<double>(0, max);
    final isToday = _sameDay(days.last, DateTime.now());
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    double h(double v) => top <= 0 ? 4 : max(4, 120 * v / top);

    Widget legend(Color c, String t) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: c,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 6),
        Text(t, style: TextStyle(color: muted, fontSize: 12)),
      ],
    );

    Widget bar(double height, List<Color> colors) => Container(
      width: 10,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(5),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: AppCard(
        radius: 24,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _cardTitle(
              'آخر 7 أيام',
              action: 'التقارير',
              actionColor: const Color(0xFF5B21B6),
              onAction: () => _pushDashboard(const AccountingReportsScreen()),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                legend(const Color(0xFF0F9F74), 'الدخل'),
                const SizedBox(width: 14),
                legend(const Color(0xFF8B6CF6), 'الربح'),
              ],
            ),
            const SizedBox(height: 12),
            Semantics(
              label: 'مخطط الدخل والربح لآخر سبعة أيام',
              child: SizedBox(
                height: 130,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < days.length; i++)
                      Expanded(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            bar(
                              h(income[i]),
                              i == days.length - 1
                                  ? const [
                                      AppColors.goldLight,
                                      Color(0xFFF2A93B),
                                    ]
                                  : const [
                                      Color(0xFF2ED3A0),
                                      Color(0xFF0F9F74),
                                    ],
                            ),
                            const SizedBox(width: 3),
                            bar(h(profit[i]), const [
                              Color(0xFFB69CFF),
                              Color(0xFF7C5CF0),
                            ]),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < days.length; i++)
                  Expanded(
                    child: Text(
                      i == days.length - 1 && isToday
                          ? 'اليوم'
                          : _weekdayNames[days[i].weekday - 1],
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: i == days.length - 1
                            ? Theme.of(context).colorScheme.onSurface
                            : muted,
                        fontSize: 11,
                        fontWeight: i == days.length - 1
                            ? FontWeight.w700
                            : FontWeight.w400,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ───────────────────────── بيانات ساس ─────────────────────────

  /// أرقام المشتركين من آخر مزامنة مع ساس؛ «بيانات SAS المباشرة» في المزيد
  /// تجلبها من الخادم لحظياً.
  Widget _sasDataCard() {
    final subs = AppStore.subscribers;
    final online = subs.where((s) => s.isOnline).length;
    final active = subs.where((s) => s.isActive).length;
    final expired = subs.where((s) => s.expired).length;
    final today = _expiringToday;
    final debts = subs
        .where((s) => s.hasDebt)
        .fold<double>(0, (sum, s) => sum + s.remaining);
    final cells = <(String, String, Color, String?)>[
      ('$online', 'أونلاين', const Color(0xFF7CF0C9), 'online'),
      ('$active', 'الفعّالون', Colors.white, 'active'),
      ('${subs.length}', 'كل المشتركين', Colors.white, 'all'),
      ('$expired', 'المنتهون', const Color(0xFFFFB4A8), 'expired'),
      ('$today', 'ينتهون اليوم', const Color(0xFFFFD58A), 'today'),
      (_shortMoney(debts), 'الديون المستحقة', const Color(0xFFFFB4A8), 'debts'),
    ];
    return Container(
      margin: const EdgeInsets.only(top: 16),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFF052A24), Color(0xFF0A3F48)],
        ),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.8, -1),
                  radius: 1,
                  colors: [
                    const Color(0xFF1FC495).withValues(alpha: 0.35),
                    const Color(0xFF1FC495).withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'بيانات ساس',
                        style: AppFonts.displayStyle(
                          size: 17,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: _showSasLiveData,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: const BoxDecoration(
                                color: AppColors.mint,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Text(
                              'جلب مباشر',
                              style: TextStyle(
                                color: Color(0xFF7CF0C9),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final width = (constraints.maxWidth - 16) / 3;
                    return Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in cells)
                          SizedBox(
                            width: width,
                            child: Material(
                              color: Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(14),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: c.$4 == null
                                    ? null
                                    : () => _pushDashboard(
                                        SubscribersScreen(filter: c.$4!),
                                      ),
                                child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: Text(
                                          c.$1,
                                          style: AppFonts.displayStyle(
                                            size: 18,
                                            color: c.$3,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        c.$2,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AppColors.mintSoft,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────── آخر المشتركين ─────────────────────────

  String _addedText(Subscriber s) {
    final days = _dayOnly(
      DateTime.now(),
    ).difference(_dayOnly(s.startDate)).inDays;
    if (days <= 0) return 'بدأ اليوم';
    if (days == 1) return 'بدأ أمس';
    if (days == 2) return 'بدأ قبل يومين';
    if (days <= 10) return 'بدأ قبل $days أيام';
    return 'بدأ ${_dashboardDateText(s.startDate)}';
  }

  Widget _latestSection(List<Subscriber> latest) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: AppCard(
        radius: 24,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _cardTitle(
              'آخر المشتركين',
              action: 'عرض الكل',
              onAction: () => _pushDashboard(const SubscribersScreen()),
            ),
            const SizedBox(height: 4),
            if (latest.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'لا يوجد مشتركون حتى الآن',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: muted),
                ),
              ),
            for (var i = 0; i < latest.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              InkWell(
                onTap: () => _pushDashboard(
                  SubscriberDetailsScreen(subscriber: latest[i]),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Row(
                    children: [
                      _avatar(
                        _nameOf(latest[i]),
                        _statusOf(latest[i]).avatar,
                        size: 42,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _nameOf(latest[i]),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: onSurface,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              latest[i].packageDisplay.trim().isEmpty
                                  ? _addedText(latest[i])
                                  : '${_addedText(latest[i])} · ${latest[i].packageDisplay.trim()}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: muted, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      _statusPill(_statusOf(latest[i])),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  _HomeStatus _statusOf(Subscriber s) {
    if (s.expired) {
      return const _HomeStatus('منتهٍ', Color(0xFFFDE8E8), Color(0xFF9E2A2A), [
        Color(0xFFFF8E7A),
        Color(0xFFE0364B),
      ]);
    }
    if (s.endsWithinDays(3)) {
      return const _HomeStatus(
        'قريب الانتهاء',
        Color(0xFFFFF1DC),
        Color(0xFF8A4F00),
        [Color(0xFFFFC259), Color(0xFFF07A12)],
      );
    }
    return const _HomeStatus('فعّال', Color(0xFFE7F4EE), Color(0xFF0B5C40), [
      Color(0xFF2ED3A0),
      Color(0xFF0B7A5C),
    ]);
  }

  Widget _statusPill(_HomeStatus status) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: isDark ? status.ink.withValues(alpha: 0.25) : status.background,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        status.label,
        style: TextStyle(
          color: isDark
              ? Color.lerp(status.ink, Colors.white, 0.6)
              : status.ink,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  // ───────────────────────── التجميع ─────────────────────────

  Widget _homeBody({
    required DailyTaskSummary summary,
    required String? renewalNotice,
    required int alertsCount,
    required List<Subscriber> latest,
  }) {
    return RefreshIndicator(
      onRefresh: _syncSubscribersFromDashboard,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 112),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 30),
                  child: _homeHeader(
                    summary: summary,
                    alertsCount: alertsCount,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 920),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _searchRow(),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 920),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.isAgentMode && renewalNotice != null) ...[
                        _renewalBanner(renewalNotice),
                        const SizedBox(height: 14),
                      ],
                      _workToday(summary),
                      _followUpSection(),
                      const SizedBox(height: 16),
                      ListenableBuilder(
                        listenable: Listenable.merge([
                          AppStore.chatMessagesChange,
                          SubscriberPortalSync.instance.openRequests,
                        ]),
                        builder: (context, _) => _quickActionsGrid(),
                      ),
                      _topDebtsSection(),
                      _weekChart(),
                      _sasDataCard(),
                      _latestSection(latest),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeStatus {
  const _HomeStatus(this.label, this.background, this.ink, this.avatar);

  final String label;
  final Color background;
  final Color ink;
  final List<Color> avatar;
}
