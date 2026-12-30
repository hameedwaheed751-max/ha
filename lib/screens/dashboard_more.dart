// ignore_for_file: use_build_context_synchronously

part of 'dashboard_screen.dart';

/// شاشة «المزيد» وإجراءات القائمة الجانبية المشتركة بينهما.
extension _DashboardMore on _DashboardScreenState {
  void _openMore() {
    AppStore.refreshSubscriptionStatus();
    final planActive = AppStore.subscriptionStatus == 'active';
    final end = AppStore.subscriptionEndsAt;
    final agentName = AppStore.agentName.isNotEmpty
        ? AppStore.agentName
        : (AppStore.officeName.isNotEmpty ? AppStore.officeName : 'وكيل نت');
    void push(Widget page) => _pushDashboard(page);

    final groups = <MoreGroup>[
      MoreGroup('الحساب والمكتب', [
        MoreItem(
          title: 'الملف الشخصي',
          icon: Icons.person_rounded,
          color: AppColors.emerald,
          onTap: _showProfileDialog,
        ),
        MoreItem(
          title: 'الإعدادات وباركود الماستر',
          icon: Icons.settings_rounded,
          color: const Color(0xFF475569),
          onTap: () => push(const SettingsScreen()),
        ),
        MoreItem(
          title: 'تغيير المظهر',
          icon: Icons.contrast_rounded,
          color: const Color(0xFF334155),
          onTap: AppStore.toggleTheme,
        ),
      ]),
      MoreGroup('المشتركون', [
        MoreItem(
          title: 'قائمة المشتركين',
          icon: Icons.groups_rounded,
          color: AppColors.blue,
          onTap: () => open('all'),
        ),
        MoreItem(
          title: 'المتصلين',
          icon: Icons.wifi_rounded,
          color: const Color(0xFF12A77A),
          onTap: () => open('active'),
        ),
        MoreItem(
          title: 'مشترك جديد',
          icon: Icons.person_add_alt_1_rounded,
          color: const Color(0xFF12A77A),
          onTap: () => push(const AddSubscriberScreen()),
        ),
        MoreItem(
          title: 'النقاط التشجيعية',
          icon: Icons.redeem_rounded,
          color: AppColors.goldDeep,
          onTap: _points,
        ),
        if (_cardsAccount != null)
          MoreItem(
            title: 'الكروت',
            icon: Icons.credit_card_rounded,
            color: AppColors.goldDeep,
            onTap: () => _openCards(fromDrawer: false),
          ),
        MoreItem(
          title: 'طلبات مشترك نت',
          icon: Icons.phone_iphone_rounded,
          color: AppColors.violet,
          badge: SubscriberPortalSync.instance.openRequests,
          onTap: () => push(const SubscriberPortalRequestsScreen()),
        ),
      ]),
      MoreGroup('الحسابات والتقارير', [
        MoreItem(
          title: 'فواتير المشتركين',
          icon: Icons.receipt_long_rounded,
          color: AppColors.red,
          onTap: () => open('debts'),
        ),
        MoreItem(
          title: 'الديون',
          icon: Icons.payments_rounded,
          color: AppColors.red,
          onTap: _openDebtsTable,
        ),
        MoreItem(
          title: 'التقارير الحسابية',
          icon: Icons.calculate_rounded,
          color: AppColors.violet,
          onTap: () => push(const AccountingReportsScreen()),
        ),
        MoreItem(
          title: 'المصروفات',
          icon: Icons.receipt_rounded,
          color: AppColors.red,
          onTap: () => push(const ExpensesScreen()),
        ),
        MoreItem(
          title: 'تقارير سريعة',
          icon: Icons.insights_rounded,
          color: AppColors.violet,
          onTap: () => push(const QuickReportsScreen()),
        ),
        MoreItem(
          title: 'المهام اليومية',
          icon: Icons.task_alt_rounded,
          color: AppColors.blue,
          onTap: () => push(const TodayTasksScreen()),
        ),
        MoreItem(
          title: 'المشتركين الفعالين',
          icon: Icons.verified_rounded,
          color: const Color(0xFF12A77A),
          onTap: () => open('active'),
        ),
        MoreItem(
          title: 'المنتهي اشتراكهم',
          icon: Icons.event_busy_rounded,
          color: AppColors.red,
          onTap: () => open('expired'),
        ),
        MoreItem(
          title: 'سجل العمليات',
          icon: Icons.history_rounded,
          color: const Color(0xFF475569),
          onTap: () => push(const ActivityLogScreen()),
        ),
      ]),
      MoreGroup('الباقات', [
        MoreItem(
          title: 'جدول الاسعار',
          icon: Icons.extension_rounded,
          color: AppColors.orange,
          onTap: () => push(const PackagesScreen()),
        ),
      ]),
      MoreGroup('الشبكة وساس', [
        MoreItem(
          title: 'ربط SAS Radius',
          icon: Icons.cloud_sync_rounded,
          color: AppColors.emerald,
          onTap: () => push(const SasSettingsScreen()),
        ),
        MoreItem(
          title: 'بيانات SAS المباشرة',
          icon: Icons.dashboard_rounded,
          color: AppColors.emerald,
          onTap: _showSasLiveData,
        ),
        MoreItem(
          title: 'فحص الاتصال',
          icon: Icons.network_ping_rounded,
          color: const Color(0xFF0E9AA7),
          onTap: () => push(const PingScreen()),
        ),
        MoreItem(
          title: 'اختبار السرعة',
          icon: Icons.speed_rounded,
          color: const Color(0xFF1D6FD8),
          onTap: () => push(const SpeedTestScreen()),
        ),
        MoreItem(
          title: 'قائمة الأجهزة',
          icon: Icons.router_rounded,
          color: const Color(0xFF4F46E5),
          onTap: () => push(const DevicesMonitorScreen()),
        ),
      ]),
      MoreGroup('التواصل', [
        MoreItem(
          title: 'الدردشة',
          icon: Icons.forum_rounded,
          color: AppColors.orange,
          onTap: () => push(const ChatScreen()),
        ),
        MoreItem(
          title: 'ربط واتساب',
          icon: Icons.chat_rounded,
          color: const Color(0xFF1FAF5A),
          onTap: () => push(const WhatsAppLinkingScreen()),
        ),
        MoreItem(
          title: 'قوالب الرسائل',
          icon: Icons.edit_note_rounded,
          color: const Color(0xFF1FAF5A),
          onTap: () => push(const MessageTemplatesScreen()),
        ),
        MoreItem(
          title: 'تنبيهات واتساب',
          icon: Icons.notifications_active_rounded,
          color: const Color(0xFF1FAF5A),
          onTap: () => push(const AlertsScreen()),
        ),
        MoreItem(
          title: 'الدعم الفني',
          icon: Icons.support_agent_rounded,
          color: AppColors.emerald,
          onTap: () =>
              push(const SubscriberPortalRequestsScreen(initialTab: 1)),
        ),
        MoreItem(
          title: 'الإشعارات',
          icon: Icons.notifications_rounded,
          color: AppColors.blue,
          onTap: _openNotifications,
        ),
      ]),
      MoreGroup('المتجر', [
        MoreItem(
          title: 'المتجر',
          icon: Icons.storefront_rounded,
          color: AppColors.goldDeep,
          onTap: () => push(const PurchasesHomeScreen()),
        ),
      ]),
      if (!widget.isAgentMode)
        MoreGroup('للمدير فقط', [
          MoreItem(
            title: 'طلبات الاشتراك',
            icon: Icons.assignment_turned_in_rounded,
            color: AppColors.redInk,
            onTap: () => push(const SubscriptionRequestsAdminScreen()),
          ),
          MoreItem(
            title: 'الأسعار وبيانات الدفع',
            icon: Icons.sell_rounded,
            color: AppColors.redInk,
            onTap: () => push(const PlanPricesAdminScreen()),
          ),
          MoreItem(
            title: 'زيارات الموقع',
            icon: Icons.insights_rounded,
            color: AppColors.redInk,
            onTap: () => push(const SiteVisitsScreen()),
          ),
          MoreItem(
            title: 'مدراء',
            icon: Icons.admin_panel_settings_rounded,
            color: AppColors.redInk,
            onTap: () => _comingSoon('مدراء'),
          ),
        ]),
    ];

    _pushDashboard(
      MoreScreen(
        agentName: agentName,
        planLabel: AppStore.subscriptionPlanLabel.isNotEmpty
            ? AppStore.subscriptionPlanLabel
            : 'لا توجد باقة',
        planActive: planActive,
        planEndText: end == null ? '—' : _dashboardDateText(end.toLocal()),
        onRenewPlan: widget.isAgentMode ? _openRenewal : null,
        groups: groups,
        footer: [
          MoreItem(
            title: 'حول التطبيق',
            icon: Icons.info_rounded,
            color: AppColors.emerald,
            onTap: _showAbout,
          ),
          MoreItem(
            title: 'تسجيل الخروج',
            icon: Icons.logout_rounded,
            color: AppColors.red,
            onTap: _logout,
          ),
        ],
      ),
    );
  }

  /// مثل _coming لكن دون إغلاق القائمة الجانبية لأنها ليست مفتوحة.
  void _comingSoon(String title) {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(title),
          content: const Text('هذه الصفحة سنربط تفاصيلها في التحديث القادم.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('حسناً'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSasLiveData() async {
    final settings = await pickSasAccount(context, title: 'بيانات أي ساس؟');
    if (settings == null || !context.mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final api = SasApiService(settings);
      final data = await api.fetchDashboardWidgets();
      if (context.mounted) Navigator.pop(context);
      if (!context.mounted) return;

      String val(String key) {
        final v = data[key];
        if (v == null) return '—';
        if (v is Map) {
          for (final k in ['data', 'value', 'count', 'result']) {
            if (v[k] != null) return v[k].toString();
          }
        }
        return v.toString();
      }

      showDialog(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Text('بيانات SAS المباشرة — ${settings.displayName}'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    title: const Text('كل المشتركين'),
                    trailing: Text(val('users_count')),
                  ),
                  ListTile(
                    title: const Text('الفعالون'),
                    trailing: Text(val('users_active_count')),
                  ),
                  ListTile(
                    title: const Text('أونلاين'),
                    trailing: Text(val('users_online')),
                  ),
                  ListTile(
                    title: const Text('المنتهون'),
                    trailing: Text(val('users_expired_count')),
                  ),
                  ListTile(
                    title: const Text('ينتهون خلال 3 أيام'),
                    trailing: Text(val('users_expiring_in_3_days')),
                  ),
                  ListTile(
                    title: const Text('ينتهون اليوم'),
                    trailing: Text(val('users_expiring_today')),
                  ),
                  ListTile(
                    title: const Text('الرصيد'),
                    trailing: Text(_formatSasBalanceText(val('balance'))),
                  ),
                  ListTile(
                    title: const Text('النقاط'),
                    trailing: Text(val('reward_points')),
                  ),
                  ListTile(
                    title: const Text('الديون المستحقة'),
                    trailing: Text(val('outstanding_debts')),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إغلاق'),
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      if (context.mounted) Navigator.pop(context);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر جلب Dashboard من SAS: $e')),
        );
      }
    }
  }

  Future<void> _showAbout() async {
    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    showAboutDialog(
      context: context,
      applicationName: 'وكيل نت',
      applicationVersion: info.version,
      applicationLegalese: 'إدارة مشتركي الإنترنت',
      children: const [
        SizedBox(height: 14),
        Directionality(
          textDirection: TextDirection.rtl,
          child: Row(
            children: [
              Icon(Icons.call_rounded, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: SelectableText('للتواصل والدعم اتصل على: 07731163883'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _logout() async {
    await AgentPush.instance.stop();
    await AppStore.clearForAccountSwitch(clearStorage: false);
    await FirebaseAuth.instance.signOut();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => LoginScreen()),
      (route) => false,
    );
  }
}
