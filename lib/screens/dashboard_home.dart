part of 'dashboard_screen.dart';

/// الشاشة الرئيسية بالشكل الثاني. البيانات والإجراءات نفسها، الترتيب جديد:
/// الرأس والدخل أولاً، ثم عمل اليوم، ثم ما يحتاج متابعة، ثم كل الأدوات.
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

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'صباح الخير';
    return 'مساء الخير';
  }

  String _dateChipText() {
    final d = _dashboardDate;
    final text = '${d.day} ${_monthNames[d.month - 1]}';
    return _sameDay(d, DateTime.now()) ? 'اليوم، $text' : text;
  }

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
            // المزامنة تلقائية: خط رفيع أثناءها.
            const SasAutoSyncBar(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 48),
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
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          gradient: AppColors.goldGradient,
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Text(
                          name.trim().characters.first,
                          style: AppFonts.displayStyle(
                            size: 19,
                            weight: FontWeight.w800,
                            color: AppColors.goldInk,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _greeting(),
                              style: const TextStyle(
                                color: AppColors.mintSoft,
                                fontSize: 12.5,
                              ),
                            ),
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppFonts.displayStyle(
                                size: 17,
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
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [_syncChip(), _dateChip()],
                  ),
                  const SizedBox(height: 14),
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
            child: Icon(icon, color: Colors.white, size: 23),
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
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
        size: 15,
        color: Colors.white,
      ),
      text: _dateChipText(),
      background: Colors.white.withValues(alpha: 0.1),
      border: Colors.white.withValues(alpha: 0.25),
      foreground: Colors.white,
      onTap: _pickDashboardDate,
    );
  }

  /// مجموع الواصل لسبعة أيام تنتهي باليوم المختار، للأعمدة الصغيرة.
  List<double> _weekTotals() {
    final end = DateTime(
      _dashboardDate.year,
      _dashboardDate.month,
      _dashboardDate.day,
    );
    return [
      for (var i = 6; i >= 0; i--)
        AppStore.summaryOfDay(end.subtract(Duration(days: i))).totalCollected,
    ];
  }

  Widget _incomeCard(DailyTaskSummary summary) {
    final isToday = _sameDay(_dashboardDate, DateTime.now());
    final week = _weekTotals();
    final top = week.fold<double>(0, max);
    final radius = BorderRadius.circular(24);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: () => _pushDashboard(const TodayTasksScreen()),
        child: Ink(
          padding: const EdgeInsets.all(16),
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
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isToday
                              ? 'الواصل اليوم'
                              : 'الواصل في ${_dashboardDateText(_dashboardDate)}',
                          style: const TextStyle(
                            color: AppColors.mintSoft,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 2),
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
                                size: 34,
                                weight: FontWeight.w800,
                                color: Colors.white,
                                height: 1.25,
                              ),
                            ),
                          ),
                        ),
                        const Text(
                          'اضغط لتفاصيل تقرير اليوم',
                          style: TextStyle(
                            color: AppColors.mintSoft,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Semantics(
                    label: 'الواصل في آخر سبعة أيام',
                    child: SizedBox(
                      height: 58,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var i = 0; i < week.length; i++) ...[
                            if (i > 0) const SizedBox(width: 5),
                            Container(
                              width: 8,
                              height: top <= 0
                                  ? 6
                                  : max(6, 58 * week[i] / top),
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
              const SizedBox(height: 12),
              Row(
                children: [
                  _incomeStat(
                    '${summary.activationCases}',
                    'حالات التفعيل',
                  ),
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
            ],
          ),
        ),
      ),
    );
  }

  Widget _incomeStat(String value, String label) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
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
                style: AppFonts.displayStyle(size: 15, color: Colors.white),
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

  /// شريط البحث الذي يتداخل مع أسفل الرأس، وبجانبه زر مشترك جديد.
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
                hintText: 'ابحث عن مشترك بالاسم أو الهاتف…',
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
        Tooltip(
          message: 'مشترك جديد',
          child: Material(
            borderRadius: BorderRadius.circular(18),
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () => _pushDashboard(const AddSubscriberScreen()),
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
                      blurRadius: 24,
                      offset: Offset(0, 10),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.person_add_alt_1_rounded,
                  color: Colors.white,
                  size: 25,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  int get _expiringToday {
    final now = DateTime.now();
    return AppStore.subscribers.where((s) {
      if (s.disabled || s.expired) return false;
      return _sameDay(s.endDate, now);
    }).length;
  }

  Widget _workToday({
    required int total,
    required int active,
    required int expired,
  }) {
    final debtors = AppStore.subscribers.where((s) => s.hasDebt).toList();
    final debtTotal = debtors.fold<double>(0, (sum, s) => sum + s.remaining);
    final today = _expiringToday;
    final tiles = [
      _workTile(
        icon: Icons.wifi_rounded,
        color: const Color(0xFF12A77A),
        value: '$active',
        label: 'المشتركون الفعّالون',
        caption: 'من أصل $total مشترك',
        captionColor: AppColors.emerald,
        onTap: () => _pushDashboard(const SubscribersScreen(filter: 'active')),
      ),
      _workTile(
        icon: Icons.timer_outlined,
        color: AppColors.orange,
        value: '$_expiring3Days',
        label: 'تنتهي خلال 3 أيام',
        caption: today > 0 ? '$today منهم اليوم' : 'تابعهم قبل الانتهاء',
        captionColor: const Color(0xFFB45309),
        onTap: () =>
            _pushDashboard(const SubscribersScreen(filter: 'expiring3Days')),
      ),
      _workTile(
        icon: Icons.event_busy_rounded,
        color: AppColors.red,
        value: '$expired',
        label: 'المنتهية',
        caption: 'تحتاج تجديداً',
        captionColor: AppColors.redInk,
        onTap: () => _pushDashboard(const SubscribersScreen(filter: 'expired')),
      ),
      _workTile(
        icon: Icons.account_balance_wallet_outlined,
        color: AppColors.violet,
        value: _money(debtTotal),
        label: 'ديون على ${debtors.length}',
        caption: 'ابدأ التحصيل',
        captionColor: const Color(0xFF5B21B6),
        onTap: _openDebtsTable,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppSectionHeader(title: 'عملك اليوم'),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 720 ? 4 : 2;
            final width =
                (constraints.maxWidth - (columns - 1) * 12) / columns;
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
    return AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIconChip(icon: icon, color: color),
          const SizedBox(height: 12),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              value,
              style: AppFonts.displayStyle(
                size: 24,
                weight: FontWeight.w800,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark ? Color.lerp(captionColor, Colors.white, 0.45) : captionColor,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// المشتركون الذين ينتهي اشتراكهم خلال 3 أيام، الأقرب أولاً.
  Widget _followUpSection() {
    final now = DateTime.now();
    final soon = AppStore.subscribers
        .where((s) => !s.disabled && !s.expired && s.endsWithinDays(3, now))
        .toList()
      ..sort((a, b) => a.endDate.compareTo(b.endDate));
    if (soon.isEmpty) return const SizedBox.shrink();
    final shown = soon.take(4).toList();
    return Padding(
      padding: const EdgeInsets.only(top: 22),
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppSectionHeader(
              title: 'يحتاج متابعتك الآن',
              actionLabel: 'الكل (${soon.length})',
              onAction: () => _pushDashboard(
                const SubscribersScreen(filter: 'expiring3Days'),
              ),
            ),
            for (var i = 0; i < shown.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              _followUpRow(shown[i], now),
            ],
          ],
        ),
      ),
    );
  }

  String _endsText(Subscriber s, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final end = DateTime(s.endDate.year, s.endDate.month, s.endDate.day);
    final days = end.difference(today).inDays;
    if (days <= 0) return 'ينتهي اليوم';
    if (days == 1) return 'ينتهي غداً';
    if (days == 2) return 'ينتهي بعد يومين';
    return 'ينتهي بعد $days أيام';
  }

  Widget _followUpRow(Subscriber s, DateTime now) {
    final name = s.name.trim().isEmpty ? s.user : s.name.trim();
    final package = s.type.trim();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return InkWell(
      onTap: () => _pushDashboard(SubscriberDetailsScreen(subscriber: s)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: AppColors.chip(AppColors.orange),
              ),
              child: Text(
                name.characters.first,
                style: AppFonts.displayStyle(size: 16, color: Colors.white),
              ),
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
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    package.isEmpty
                        ? _endsText(s, now)
                        : '${_endsText(s, now)} · $package',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFC2620A),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'تذكير $name بواتساب',
              onPressed: () => _remindByWhatsApp(s),
              style: IconButton.styleFrom(
                backgroundColor: AppColors.greenSoft,
                foregroundColor: AppColors.green,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.chat_rounded, size: 20),
            ),
            const SizedBox(width: 4),
            FilledButton(
              onPressed: () =>
                  _pushDashboard(SubscribersScreen(initialSearch: s.user)),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.blue,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                minimumSize: const Size(0, 40),
              ),
              child: const Text('جدّد'),
            ),
          ],
        ),
      ),
    );
  }

  /// نفس رسالة «واتساب» في شاشة المشتركين، بعد تأكيد لأنها ترسل فعلاً.
  Future<void> _remindByWhatsApp(Subscriber s) async {
    if (RenderWhatsAppService.normalizePhone(s.phone).isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا يوجد رقم هاتف لهذا المشترك')),
      );
      return;
    }
    final name = s.name.trim().isEmpty ? s.user : s.name.trim();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تذكير بواتساب'),
          content: Text('إرسال تذكير بتاريخ انتهاء الاشتراك إلى $name؟'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('إرسال'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final message =
        'مرحباً ${s.name}، تحية من ${AppStore.officeName}. تاريخ انتهاء اشتراكك ${_dashboardDateText(s.endDate)}.';
    final result = await WhatsAppNotificationDispatcher().sendSubscriberMessage(
      s,
      message: message,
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

  Widget _homeBody({
    required DailyTaskSummary summary,
    required String? renewalNotice,
    required int alertsCount,
    required int total,
    required int active,
    required int expired,
    required List<Subscriber> latest,
  }) {
    return RefreshIndicator(
      onRefresh: _syncSubscribersFromDashboard,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 110),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 28),
                  child: _homeHeader(summary: summary, alertsCount: alertsCount),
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
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.isAgentMode && renewalNotice != null) ...[
                        _renewalBanner(renewalNotice),
                        const SizedBox(height: 14),
                      ],
                      _workToday(total: total, active: active, expired: expired),
                      _followUpSection(),
                      const SizedBox(height: 22),
                      const AppSectionHeader(title: 'كل الأدوات'),
                      ListenableBuilder(
                        listenable: Listenable.merge([
                          AppStore.chatMessagesChange,
                          SubscriberPortalSync.instance.openRequests,
                        ]),
                        builder: (context, _) => _quickActionsGrid(),
                      ),
                      const SizedBox(height: 22),
                      _sasInformationSection(),
                      const SizedBox(height: 22),
                      _latestSubscribersSection(latest),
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
