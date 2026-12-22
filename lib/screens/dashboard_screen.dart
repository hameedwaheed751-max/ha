// ignore_for_file: use_build_context_synchronously, unused_element, unused_local_variable, unnecessary_underscores

import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:excel/excel.dart' as xls;
import 'package:file_saver/file_saver.dart';
import 'package:file_picker/file_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../models.dart';
import '../sas_api_service.dart';
import '../services/app_notifications.dart';
import '../services/render_whatsapp_service.dart';
import '../services/sas_auto_sync.dart';
import '../services/sas_directory_service.dart';
import '../services/provider_wallets.dart';
import '../services/subscriber_financial_ledger.dart';
import '../services/whatsapp_notification_dispatcher.dart';
import 'subscribers_screen.dart';
import 'settings_screen.dart';
import 'purchases_home_screen.dart';
import 'whatsapp_linking_screen.dart';
import 'app_notifications_screen.dart';
import 'subscriber_details_screen.dart';
import 'packages_screen.dart';
import 'sas_settings_screen.dart';
import 'cards_screen.dart';
import 'sas_onboarding_screen.dart';
import '../services/onboarding_gate.dart';
import 'provider_wallets_view.dart';
import 'receipt_screen.dart';
import 'quick_reports_screen.dart';
import 'today_tasks_screen.dart';
import 'activity_log_screen.dart';
import 'plan_prices_admin_screen.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../services/user_role_service.dart';
import 'login_screen.dart';
import 'subscription_requests_admin_screen.dart';
import 'chat_screen.dart';
import 'add_subscriber_screen.dart';
import 'devices_monitor_screen.dart';
import 'dashboard_widgets.dart';
import 'manual_entry_flow.dart';
import 'partial_payment_flow.dart';
import 'speed_test_screen.dart';
import 'ping_screen.dart';
import 'accounting_reports_screen.dart';
import 'subscriber_portal_requests_screen.dart';
import '../services/agent_push_service.dart';
import '../services/subscriber_portal_service.dart';

class DashboardScreen extends StatefulWidget {
  final bool isAgentMode;
  const DashboardScreen({super.key, this.isAgentMode = false});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with WidgetsBindingObserver {
  /// رصيد كل شركة مربوطة على حدة (RADIUS/إيرثلنك/فايبر اكس/FTTH).
  ProviderWallets? providerWallets;
  bool sasWalletLoading = false;
  DateTime _dashboardDate = DateTime.now();
  Timer? _subscriptionGuardTimer;
  Timer? _monthlyRolloverTimer;
  bool _handlingExpiredLockout = false;
  DateTime? _notificationsSeenAt;
  DateTime? _knownPlanEnd;

  void _openRenewal() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RenewalRequestStatusScreen(
          fromDashboard: true,
          account: ExpiredAccountData(
            uid: user.uid,
            email: (user.email ?? AppStore.agentEmail).trim().toLowerCase(),
            name: AppStore.agentName.trim(),
            phone: AppStore.officePhone.trim(),
            role: 'agent',
            governorate: '',
            region: '',
            address: AppStore.officeAddress.trim(),
          ),
        ),
      ),
    );
  }

  Widget _renewalBanner(String notice) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    color: const Color(0xFFFFF3E0),
    child: ListTile(
      leading: const Icon(Icons.schedule_rounded, color: Color(0xFFEF6C00)),
      title: Text(
        notice,
        style: const TextStyle(
          color: Color(0xFF29323A),
          fontWeight: FontWeight.w700,
        ),
      ),
      trailing: FilledButton(
        onPressed: _openRenewal,
        child: const Text('تجديد'),
      ),
    ),
  );

  Future<void> _loadNotificationsSeenAt() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final seenAt = await AppNotifications.loadSeenAt(uid);
    if (mounted) setState(() => _notificationsSeenAt = seenAt);
  }

  Future<void> _openNotifications() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AppNotificationsScreen()),
    );
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final seenAt = DateTime.now();
    await AppNotifications.markSeen(uid, seenAt);
    if (mounted) setState(() => _notificationsSeenAt = seenAt);
  }

  /// حساب SAS الذي يدعم متجر الكروت (otto-isp) إن وُجد؛ يُظهر عنصر «الكروت».
  SasSettings? _cardsAccount;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SasAutoSync.instance
      ..attach()
      ..error.addListener(_onAutoSyncError)
      ..running.addListener(_onAutoSyncRunning);
    _startSubscriptionGuard();
    unawaited(_checkCardsAccount());
    _monthlyRolloverTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _handleMonthlyRollover(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadSasWallet();
      unawaited(_backfillSasDirectory());
      unawaited(_loadNotificationsSeenAt());
      _handleSubscriptionGuardTick();
      _handleMonthlyRollover();
      unawaited(_enforceOnboardingAndReminder());
      unawaited(_startAgentPush());
      unawaited(SasAutoSync.instance.trigger());
    });
  }

  /// خطأ المزامنة التلقائية يظهر مرة واحدة، ومن الشاشة الظاهرة فقط.
  bool _pulling = false;

  void _onAutoSyncError() {
    if (_pulling) return;
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!SasAutoSync.instance.claimErrorNotice()) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('خطأ المزامنة: ${SasAutoSync.instance.error.value}')),
    );
  }

  /// بعد انتهاء المزامنة تُحدَّث الأرقام في الرئيسية.
  void _onAutoSyncRunning() {
    if (mounted && !SasAutoSync.instance.running.value) setState(() {});
  }

  /// الإشعارات الفورية (Android والويب): مشترك نت، والدردشة، وطلبات الاشتراك،
  /// وتذكير اشتراك الوكيل، والملخص الصباحي.
  Future<void> _startAgentPush() async {
    await AgentPush.instance.start(
      onOpen: _openPushTarget,
      onForeground: _showPushBanner,
    );
    // الويب: المتصفح يشترط ضغطة من المستخدم قبل طلب الإذن.
    if (!await AgentPush.instance.takeWebOffer() || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'فعّل الإشعارات لتصلك طلبات المشتركين ورسائل الإدارة فوراً.',
        ),
        duration: const Duration(seconds: 15),
        action: SnackBarAction(
          label: 'تفعيل',
          onPressed: () async {
            final ok = await AgentPush.instance.enableOnWeb();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  ok
                      ? 'تم تفعيل الإشعارات على هذا المتصفح.'
                      : 'لم تُفعَّل الإشعارات. يمكنك السماح بها من إعدادات الموقع في المتصفح.',
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _showPushBanner(AgentPushTarget target, String title, String body) {
    if (!mounted) return;
    final screen = _pushTargetScreen(target);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(body.isEmpty ? title : '$title\n$body'),
        duration: const Duration(seconds: 6),
        action: screen == null
            ? null
            : SnackBarAction(label: 'عرض', onPressed: () => _pushDashboard(screen)),
      ),
    );
  }

  /// الشاشة التي يفتحها الإشعار، أو null للبقاء في الرئيسية.
  Widget? _pushTargetScreen(AgentPushTarget target) => switch (target) {
    AgentPushTarget.renewals => const SubscriberPortalRequestsScreen(),
    AgentPushTarget.tickets => const SubscriberPortalRequestsScreen(initialTab: 1),
    AgentPushTarget.chat => const ChatScreen(),
    // طلبات اشتراك الوكلاء للمدير فقط.
    AgentPushTarget.agentRequests =>
      widget.isAgentMode ? null : const SubscriptionRequestsAdminScreen(),
    AgentPushTarget.expiringSubscribers =>
      const SubscribersScreen(filter: 'expiring3Days'),
    AgentPushTarget.home => null,
  };

  void _openPushTarget(AgentPushTarget target) {
    if (!mounted) return;
    final screen = _pushTargetScreen(target);
    if (screen == null) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _pushDashboard(screen);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SasAutoSync.instance
      ..error.removeListener(_onAutoSyncError)
      ..running.removeListener(_onAutoSyncRunning)
      ..detach();
    _subscriptionGuardTimer?.cancel();
    _monthlyRolloverTimer?.cancel();
    super.dispose();
  }

  /// يبحث عن حساب SAS يدعم الكروت (otto-isp أو nbtel) لإظهار العنصر في القائمة.
  /// otto يُظهر المتجر كاملاً؛ nbtel يُظهر سلاسل الكروت وأرقامها فقط.
  Future<void> _checkCardsAccount() async {
    try {
      final accounts = await SasSettings.loadAll();
      final match = accounts
          .where((a) => SasApiService.supportsCardActivation(a.serverUrl))
          .cast<SasSettings?>()
          .firstWhere((a) => true, orElse: () => null);
      if (mounted && match != null) setState(() => _cardsAccount = match);
    } catch (_) {
      // بلا حساب كروت: لا يظهر العنصر، دون إزعاج.
    }
  }

  void _openCards() {
    final account = _cardsAccount;
    if (account == null) return;
    Navigator.pop(context); // إغلاق القائمة الجانبية
    final label = account.company.trim().isNotEmpty
        ? account.company.trim()
        : account.label.trim();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CardsScreen(
          api: SasApiService(account),
          companyLabel: label,
          showStore: SasApiService.supportsCardStore(account.serverUrl),
        ),
      ),
    );
  }

  /// دفاع ثانٍ: لو وصل وكيل مجاني غير مربوط إلى الداشبورد (مسار غير متوقّع)
  /// يُعاد إلى بوابة الربط. وللمدفوع: تذكير لطيف لمرة واحدة بالمزامنة.
  Future<void> _enforceOnboardingAndReminder() async {
    if (!mounted || !widget.isAgentMode) return;
    if (await OnboardingGate.isTrialOnboardingRequired()) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const SasOnboardingScreen()),
      );
      return;
    }
    if (!mounted) return;
    if (await OnboardingGate.shouldShowPaidSyncReminder()) {
      await OnboardingGate.markPaidReminderShown();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            icon: const Icon(Icons.sync_rounded, color: Colors.indigo),
            title: const Text('اربط ساسك وزامن مشتركيك'),
            content: const Text(
              'لتحصل على كل مزايا التطبيق، اربط حساب الساس وزامن مشتركيك من '
              'الإعدادات. تكفي مرة واحدة.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('لاحقاً'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const SasSettingsScreen(),
                    ),
                  );
                },
                child: const Text('ربط الآن'),
              ),
            ],
          ),
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(SasAutoSync.instance.trigger());
      _handleSubscriptionGuardTick();
      _handleMonthlyRollover();
    }
  }

  Future<void> _handleMonthlyRollover() async {
    if (!mounted || !AppStore.rolloverMonthlyBalances()) return;
    await AppStore.save();
    if (mounted) setState(() {});
  }

  void _startSubscriptionGuard() {
    if (!widget.isAgentMode) return;
    _subscriptionGuardTimer?.cancel();
    _subscriptionGuardTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      _handleSubscriptionGuardTick();
    });
  }

  Future<void> _handleSubscriptionGuardTick() async {
    if (!mounted || !widget.isAgentMode || _handlingExpiredLockout) return;

    AppStore.refreshSubscriptionStatus();
    if (_knownPlanEnd != AppStore.subscriptionEndsAt) {
      setState(() => _knownPlanEnd = AppStore.subscriptionEndsAt);
    }
    if (!AppStore.isSubscriptionBlocked) return;

    _handlingExpiredLockout = true;
    final user = FirebaseAuth.instance.currentUser;
    final expiredUid = user?.uid ?? '';
    final expiredEmail = (user?.email ?? AppStore.agentEmail)
        .trim()
        .toLowerCase();
    final expiredName = AppStore.agentName.trim();
    final expiredPhone = AppStore.officePhone.trim();

    try {
      await AgentPush.instance.stop();
      await AppStore.clearForAccountSwitch(clearStorage: false);
      await FirebaseAuth.instance.signOut();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => LoginScreen(
            forceExpiredMode: true,
            expiredUid: expiredUid,
            expiredEmail: expiredEmail,
            expiredName: expiredName,
            expiredPhone: expiredPhone,
            expiredRole: 'agent',
          ),
        ),
        (route) => false,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('انتهى اشتراكك، تم تسجيل الخروج تلقائياً.'),
        ),
      );
    } finally {
      _handlingExpiredLockout = false;
    }
  }

  /// ينشر ساسات هذا الجهاز المحفوظة مسبقاً في دليل الشركات مرة واحدة، كي
  /// تظهر الشركات الموجودة قبل هذه الميزة دون انتظار ربط جديد (اسم + رابط
  /// فقط، بلا كلمة مرور أو اسم مستخدم). فشله لا يؤثّر على الداشبورد.
  Future<void> _backfillSasDirectory() async {
    try {
      final accounts = await SasSettings.loadAll();
      await SasDirectoryService.backfill(
        accounts.map(
          (a) => DirectoryCompany(
            host: SasDirectoryService.normalizeHost(a.serverUrl),
            company: a.company,
            serverUrl: a.serverUrl,
          ),
        ),
      );
    } catch (_) {
      // تعبئة اختيارية؛ نتجاهل أي خطأ.
    }
  }

  Future<void> _loadSasWallet() async {
    if (sasWalletLoading) return;
    setState(() => sasWalletLoading = true);
    try {
      final wallets = await ProviderWallets.load();
      if (!mounted) return;
      setState(() => providerWallets = wallets);
    } catch (_) {
      // نبقي الداشبورد شغال حتى إذا تعذر جلب بيانات SAS.
    } finally {
      if (mounted) setState(() => sasWalletLoading = false);
    }
  }

  Widget _statCard(
    IconData icon,
    String title,
    String value,
    Color color,
    VoidCallback tap,
  ) {
    return InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF1E293B)
              : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: Theme.of(context).brightness == Brightness.dark
                ? Colors.white.withValues(alpha: 0.06)
                : Colors.grey.shade200,
          ),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.15),
              blurRadius: 16,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      color.withValues(alpha: 0.25),
                      color.withValues(alpha: 0.08),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, color: color, size: 28),
              ),
              const SizedBox(height: 12),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFE2E8F0)
                        : const Color(0xFF1F2937),
                    shadows: [
                      Shadow(
                        color: color.withValues(alpha: 0.3),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFF94A3B8)
                      : Colors.grey.shade600,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> open(String f) async {
    Navigator.popUntil(context, (route) => route.isFirst);
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SubscribersScreen(filter: f)),
    );
    if (mounted) setState(() {});
  }

  void _showProfileDialog() {
    final nameController = TextEditingController(
      text: AppStore.agentName.isNotEmpty
          ? AppStore.agentName
          : AppStore.officeName.isNotEmpty
          ? AppStore.officeName
          : '',
    );
    final emailController = TextEditingController(text: AppStore.agentEmail);
    final phoneController = TextEditingController(text: AppStore.officePhone);
    final currentPasswordController = TextEditingController();
    final passwordController = TextEditingController();
    final confirmPasswordController = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        bool isEditing = false;
        bool showPasswordFields = false;
        bool isSaving = false;

        return StatefulBuilder(
          builder: (sheetContext, setSheet) {
            final isDark = Theme.of(sheetContext).brightness == Brightness.dark;

            return Directionality(
              textDirection: TextDirection.rtl,
              child: AnimatedPadding(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
                ),
                child: Container(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
                  ),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF111827) : Colors.white,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(28),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.12),
                        blurRadius: 24,
                        offset: const Offset(0, -6),
                      ),
                    ],
                  ),
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: Container(
                                width: 58,
                                height: 5,
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.2)
                                      : Colors.grey.shade300,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'الملف الشخصي',
                                    style: TextStyle(
                                      fontSize: 24,
                                      fontWeight: FontWeight.w900,
                                      color: isDark
                                          ? const Color(0xFFE2E8F0)
                                          : const Color(0xFF172033),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  onPressed: () => Navigator.pop(sheetContext),
                                  icon: const Icon(Icons.close_rounded),
                                  tooltip: 'إغلاق',
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [
                                    Color(0xFF2E7D32),
                                    Color(0xFF1F5D2F),
                                  ],
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                ),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 56,
                                    height: 56,
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(
                                        alpha: 0.18,
                                      ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.person_pin_rounded,
                                      color: Colors.white,
                                      size: 30,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          AppStore.agentName.isNotEmpty
                                              ? AppStore.agentName
                                              : AppStore.officeName.isNotEmpty
                                              ? AppStore.officeName
                                              : 'اسم المستخدم',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 20,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          AppStore.agentEmail.isNotEmpty
                                              ? AppStore.agentEmail
                                              : 'no-email@example.com',
                                          style: TextStyle(
                                            color: Colors.white.withValues(
                                              alpha: 0.9,
                                            ),
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                            _profileSectionTitle(
                              'البيانات الشخصية',
                              Icons.badge_rounded,
                              isDark,
                            ),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 220),
                              transitionBuilder: (child, animation) =>
                                  SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0.08, 0),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: FadeTransition(
                                      opacity: animation,
                                      child: child,
                                    ),
                                  ),
                              child: isEditing
                                  ? _profileEditingForm(
                                      isDark: isDark,
                                      nameController: nameController,
                                      emailController: emailController,
                                      phoneController: phoneController,
                                    )
                                  : Column(
                                      key: const ValueKey('profile_view'),
                                      children: [
                                        _profileInfoTile(
                                          icon: Icons.person_rounded,
                                          label: 'الاسم الكامل',
                                          value: AppStore.agentName.isNotEmpty
                                              ? AppStore.agentName
                                              : AppStore.officeName.isNotEmpty
                                              ? AppStore.officeName
                                              : 'غير محدد',
                                          isDark: isDark,
                                        ),
                                        const SizedBox(height: 10),
                                        _profileInfoTile(
                                          icon: Icons.email_rounded,
                                          label: 'البريد الإلكتروني',
                                          value: AppStore.agentEmail.isNotEmpty
                                              ? AppStore.agentEmail
                                              : 'غير محدد',
                                          isDark: isDark,
                                        ),
                                        const SizedBox(height: 10),
                                        _profileInfoTile(
                                          icon: Icons.phone_rounded,
                                          label: 'رقم الهاتف',
                                          value: AppStore.officePhone.isNotEmpty
                                              ? AppStore.officePhone
                                              : 'غير محدد',
                                          isDark: isDark,
                                        ),
                                      ],
                                    ),
                            ),
                            const SizedBox(height: 16),
                            _profileSectionTitle(
                              'أمان الحساب',
                              Icons.security_rounded,
                              isDark,
                            ),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 220),
                              transitionBuilder: (child, animation) =>
                                  SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0, 0.14),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: FadeTransition(
                                      opacity: animation,
                                      child: child,
                                    ),
                                  ),
                              child: showPasswordFields
                                  ? Container(
                                      key: const ValueKey('password_fields'),
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF1F2937)
                                            : const Color(0xFFF8FAFC),
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                          color: isDark
                                              ? Colors.white.withValues(
                                                  alpha: 0.08,
                                                )
                                              : Colors.green.shade100,
                                        ),
                                      ),
                                      child: Column(
                                        children: [
                                          Text(
                                            'تغيير كلمة المرور',
                                            style: TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w800,
                                              color: isDark
                                                  ? const Color(0xFFE2E8F0)
                                                  : const Color(0xFF172033),
                                            ),
                                          ),
                                          const SizedBox(height: 10),
                                          _profileTextField(
                                            controller:
                                                currentPasswordController,
                                            label: 'كلمة المرور الحالية',
                                            icon: Icons.lock_outline_rounded,
                                            isDark: isDark,
                                            obscureText: true,
                                          ),
                                          const SizedBox(height: 12),
                                          _profileTextField(
                                            controller: passwordController,
                                            label: 'كلمة المرور الجديدة',
                                            icon: Icons.lock_outline_rounded,
                                            isDark: isDark,
                                            obscureText: true,
                                          ),
                                          const SizedBox(height: 12),
                                          _profileTextField(
                                            controller:
                                                confirmPasswordController,
                                            label: 'تأكيد كلمة المرور',
                                            icon: Icons.lock_reset_rounded,
                                            isDark: isDark,
                                            obscureText: true,
                                          ),
                                        ],
                                      ),
                                    )
                                  : const SizedBox.shrink(
                                      key: ValueKey('no_password_fields'),
                                    ),
                            ),
                            const SizedBox(height: 18),
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: () {
                                      setSheet(
                                        () => showPasswordFields =
                                            !showPasswordFields,
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.lock_outline_rounded,
                                    ),
                                    label: Text(
                                      showPasswordFields
                                          ? 'إخفاء كلمة المرور'
                                          : 'تغيير كلمة المرور',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: FilledButton.icon(
                                    onPressed: isSaving
                                        ? null
                                        : () async {
                                            final enteredName = nameController
                                                .text
                                                .trim();
                                            final enteredEmail = emailController
                                                .text
                                                .trim();
                                            final enteredPhone = phoneController
                                                .text
                                                .trim();

                                            if (!isEditing &&
                                                !showPasswordFields) {
                                              setSheet(() => isEditing = true);
                                              return;
                                            }

                                            if (enteredName.isEmpty ||
                                                enteredEmail.isEmpty ||
                                                enteredPhone.isEmpty) {
                                              ScaffoldMessenger.of(
                                                sheetContext,
                                              ).showSnackBar(
                                                const SnackBar(
                                                  content: Text(
                                                    'يرجى ملء الاسم والإيميل ورقم الهاتف.',
                                                  ),
                                                ),
                                              );
                                              return;
                                            }

                                            final emailChanged =
                                                enteredEmail.toLowerCase() !=
                                                AppStore.agentEmail
                                                    .trim()
                                                    .toLowerCase();
                                            final newPassword =
                                                passwordController.text;
                                            final confirmPassword =
                                                confirmPasswordController.text;
                                            final passwordChanged =
                                                newPassword.isNotEmpty ||
                                                confirmPassword.isNotEmpty;

                                            if ((emailChanged ||
                                                    passwordChanged) &&
                                                currentPasswordController
                                                    .text
                                                    .isEmpty) {
                                              setSheet(
                                                () => showPasswordFields = true,
                                              );
                                              ScaffoldMessenger.of(
                                                sheetContext,
                                              ).showSnackBar(
                                                const SnackBar(
                                                  content: Text(
                                                    'أدخل كلمة المرور الحالية لتأكيد تغيير بيانات الدخول.',
                                                  ),
                                                ),
                                              );
                                              return;
                                            }

                                            if (passwordChanged) {
                                              if (newPassword.isEmpty ||
                                                  confirmPassword.isEmpty) {
                                                ScaffoldMessenger.of(
                                                  sheetContext,
                                                ).showSnackBar(
                                                  const SnackBar(
                                                    content: Text(
                                                      'يرجى إدخال كلمة المرور الجديدة وتأكيدها.',
                                                    ),
                                                  ),
                                                );
                                                return;
                                              }
                                              if (newPassword !=
                                                  confirmPassword) {
                                                ScaffoldMessenger.of(
                                                  sheetContext,
                                                ).showSnackBar(
                                                  const SnackBar(
                                                    content: Text(
                                                      'كلمتا المرور غير متطابقتين.',
                                                    ),
                                                  ),
                                                );
                                                return;
                                              }
                                            }

                                            setSheet(() => isSaving = true);
                                            try {
                                              final emailVerificationSent =
                                                  await AppStore.saveAgentProfile(
                                                    name: enteredName,
                                                    email: enteredEmail,
                                                    phone: enteredPhone,
                                                    currentPassword:
                                                        currentPasswordController
                                                            .text,
                                                    newPassword: newPassword,
                                                  );
                                              if (!mounted ||
                                                  !sheetContext.mounted) {
                                                return;
                                              }
                                              if (mounted) setState(() {});
                                              Navigator.pop(sheetContext);
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    emailVerificationSent
                                                        ? 'تم حفظ البيانات. تحقق من بريدك لتأكيد عنوان البريد الجديد.'
                                                        : 'تم حفظ بيانات الملف الشخصي بنجاح.',
                                                  ),
                                                ),
                                              );
                                            } on FirebaseAuthException catch (
                                              error
                                            ) {
                                              if (!sheetContext.mounted) return;
                                              final message = switch (error
                                                  .code) {
                                                'wrong-password' ||
                                                'invalid-credential' =>
                                                  'كلمة المرور الحالية غير صحيحة.',
                                                'email-already-in-use' =>
                                                  'هذا البريد الإلكتروني مستخدم بالفعل.',
                                                'invalid-email' =>
                                                  'صيغة البريد الإلكتروني غير صحيحة.',
                                                'requires-recent-login' =>
                                                  'انتهت صلاحية التحقق. سجل الخروج ثم الدخول وحاول مجددًا.',
                                                _ =>
                                                  'تعذر حفظ البيانات: ${error.message ?? error.code}',
                                              };
                                              ScaffoldMessenger.of(
                                                sheetContext,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(message),
                                                ),
                                              );
                                            } catch (error) {
                                              if (!sheetContext.mounted) return;
                                              final message =
                                                  error is StateError
                                                  ? error.message.toString()
                                                  : 'تعذر حفظ البيانات. تحقق من الاتصال وحاول مجددًا.';
                                              ScaffoldMessenger.of(
                                                sheetContext,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(message),
                                                ),
                                              );
                                            } finally {
                                              if (sheetContext.mounted) {
                                                setSheet(
                                                  () => isSaving = false,
                                                );
                                              }
                                            }
                                          },
                                    icon: isSaving
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(Icons.save_rounded),
                                    label: Text(
                                      isEditing || showPasswordFields
                                          ? 'حفظ'
                                          : 'تعديل الملف',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _profileInfoTile({
    required IconData icon,
    required String label,
    required String value,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1F2937) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.green.shade100,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xFF2E7D32).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: const Color(0xFF2E7D32), size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark
                        ? const Color(0xFF94A3B8)
                        : Colors.grey.shade600,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: isDark
                        ? const Color(0xFFE2E8F0)
                        : const Color(0xFF172033),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _profileSectionTitle(String title, IconData icon, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, size: 19, color: const Color(0xFF2E7D32)),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF172033),
            ),
          ),
        ],
      ),
    );
  }

  Widget _profileTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    required bool isDark,
    bool obscureText = false,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscureText,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, size: 18),
        filled: true,
        fillColor: isDark ? const Color(0xFF111827) : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.12)
                : Colors.grey.shade300,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.12)
                : Colors.grey.shade300,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0xFF2E7D32), width: 1.4),
        ),
      ),
    );
  }

  Widget _profileEditingForm({
    required bool isDark,
    required TextEditingController nameController,
    required TextEditingController emailController,
    required TextEditingController phoneController,
  }) {
    return Container(
      key: const ValueKey('profile_edit_form'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1F2937) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.green.shade100,
        ),
      ),
      child: Column(
        children: [
          _profileTextField(
            controller: nameController,
            label: 'الاسم الكامل',
            icon: Icons.person_rounded,
            isDark: isDark,
          ),
          const SizedBox(height: 12),
          _profileTextField(
            controller: emailController,
            label: 'البريد الإلكتروني',
            icon: Icons.email_rounded,
            isDark: isDark,
          ),
          const SizedBox(height: 12),
          _profileTextField(
            controller: phoneController,
            label: 'رقم الهاتف',
            icon: Icons.phone_rounded,
            isDark: isDark,
          ),
        ],
      ),
    );
  }

  void _coming(String title) {
    Navigator.pop(context);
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

  Widget _drawerTile({
    required IconData icon,
    required String title,
    VoidCallback? onTap,
    Widget? trailing,
    bool selected = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isLogout = title == 'تسجيل الخروج';
    final foreground = isLogout
        ? const Color(0xFFF5222D)
        : selected
        ? Colors.white
        : (isDark ? const Color(0xFFE2E8F0) : const Color(0xFF34435E));
    return Container(
      height: 68,
      decoration: BoxDecoration(
        gradient: selected
            ? const LinearGradient(
                colors: [Color(0xFF339447), Color(0xFF1B5E20)],
              )
            : null,
        border: selected
            ? null
            : Border(
                bottom: BorderSide(
                  color: isDark
                      ? const Color(0xFF263449)
                      : const Color(0xFFE8ECF2),
                ),
              ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 22),
        leading: Icon(icon, color: foreground, size: 27),
        title: Text(
          title,
          style: TextStyle(
            color: foreground,
            fontSize: 18,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
        trailing:
            trailing ??
            (selected || isLogout
                ? null
                : Icon(
                    Icons.chevron_left_rounded,
                    color: foreground,
                    size: 25,
                  )),
        onTap: onTap,
      ),
    );
  }

  Widget _subTile(String title, VoidCallback onTap) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ListTile(
      minTileHeight: 52,
      contentPadding: const EdgeInsets.only(right: 68, left: 22),
      leading: Container(
        width: 6,
        height: 6,
        decoration: const BoxDecoration(
          color: Color(0xFF2E7D32),
          shape: BoxShape.circle,
        ),
      ),
      title: Text(
        title,
        style: TextStyle(
          color: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF52617A),
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      trailing: Icon(
        Icons.chevron_left_rounded,
        size: 20,
        color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF66758D),
      ),
      onTap: onTap,
    );
  }

  Widget _subscriptionDrawerCard() {
    AppStore.refreshSubscriptionStatus();
    final isPlanActive = AppStore.subscriptionStatus == 'active';
    final statusColor = isPlanActive
        ? Colors.green.shade700
        : Colors.red.shade700;
    final planLabel = AppStore.subscriptionPlanLabel.isNotEmpty
        ? AppStore.subscriptionPlanLabel
        : 'لا توجد باقة';
    final statusText = isPlanActive ? 'نشط' : 'منتهي';
    final endDateText = AppStore.subscriptionEndsAt != null
        ? _dashboardDateText(AppStore.subscriptionEndsAt!.toLocal())
        : '—';
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF334155) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border(left: BorderSide(color: statusColor, width: 4)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'اشتراكك',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: isDark ? const Color(0xFFA5B4FC) : Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            planLabel,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF29323A),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'تاريخ الانتهاء: $endDateText',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: isDark ? const Color(0xFF94A3B8) : Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Icon(Icons.circle_rounded, size: 8, color: statusColor),
              const SizedBox(width: 6),
              Text(
                statusText,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: statusColor,
                ),
              ),
            ],
          ),
          if (widget.isAgentMode) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(context);
                  _openRenewal();
                },
                icon: const Icon(Icons.autorenew_rounded, size: 18),
                label: const Text('تجديد الاشتراك'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _mainDrawer() {
    AppStore.refreshSubscriptionStatus();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isSubscriptionActive = AppStore.subscriptionStatus == 'active';
    final subscriptionStatusColor = isSubscriptionActive
        ? const Color(0xFF22A447)
        : const Color(0xFFF5222D);
    return Drawer(
      width: min(MediaQuery.sizeOf(context).width * 0.82, 410),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(22),
          bottomLeft: Radius.circular(22),
        ),
      ),
      backgroundColor: isDark ? const Color(0xFF0F172A) : Colors.white,
      child: SafeArea(
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: Theme(
            data: Theme.of(context).copyWith(
              dividerColor: Colors.transparent,
              expansionTileTheme: ExpansionTileThemeData(
                tilePadding: const EdgeInsets.symmetric(horizontal: 22),
                childrenPadding: EdgeInsets.zero,
                iconColor: isDark
                    ? const Color(0xFFA5B4FC)
                    : const Color(0xFF34435E),
                collapsedIconColor: isDark
                    ? const Color(0xFFA5B4FC)
                    : const Color(0xFF34435E),
                textColor: isDark
                    ? const Color(0xFFE2E8F0)
                    : const Color(0xFF34435E),
                collapsedTextColor: isDark
                    ? const Color(0xFFE2E8F0)
                    : const Color(0xFF34435E),
                backgroundColor: isDark
                    ? const Color(0xFF152035)
                    : const Color(0xFFF8FAFD),
                collapsedBackgroundColor: Colors.transparent,
                shape: Border(
                  bottom: BorderSide(
                    color: isDark
                        ? const Color(0xFF263449)
                        : const Color(0xFFE8ECF2),
                  ),
                ),
                collapsedShape: Border(
                  bottom: BorderSide(
                    color: isDark
                        ? const Color(0xFF263449)
                        : const Color(0xFFE8ECF2),
                  ),
                ),
              ),
            ),
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(22, 22, 22, 14),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1E293B) : Colors.white,
                    image: const DecorationImage(
                      image: AssetImage(
                        'assets/reference/NetAgent_Glossy_Green_3D.png',
                      ),
                      fit: BoxFit.cover,
                      opacity: 0.16,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 72,
                            height: 72,
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF263449)
                                  : Colors.white,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: isDark
                                    ? const Color(0xFF3B4B64)
                                    : const Color(0xFFE8ECF2),
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x15172B4D),
                                  blurRadius: 14,
                                  offset: Offset(0, 5),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.wifi_tethering_rounded,
                              color: Color(0xFF2E7D32),
                              size: 38,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  AppStore.agentName.isNotEmpty
                                      ? AppStore.agentName
                                      : (AppStore.officeName.isNotEmpty
                                            ? AppStore.officeName
                                            : 'وكيل نت'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFFE2E8F0)
                                        : const Color(0xFF202A3A),
                                    fontSize: 22,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'مرحباً بك',
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFF94A3B8)
                                        : const Color(0xFF7B879B),
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Row(
                                  children: [
                                    Container(
                                      width: 9,
                                      height: 9,
                                      decoration: BoxDecoration(
                                        color: subscriptionStatusColor,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Text(
                                      isSubscriptionActive ? 'نشط' : 'منتهي',
                                      style: TextStyle(
                                        color: subscriptionStatusColor,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      _subscriptionDrawerCard(),
                    ],
                  ),
                ),
                _drawerTile(
                  icon: Icons.speed_rounded,
                  title: 'الرئيسية',
                  selected: true,
                  onTap: () => Navigator.pop(context),
                ),
                _drawerTile(
                  icon: Icons.person_rounded,
                  title: 'الملف الشخصي',
                  onTap: () {
                    Navigator.pop(context);
                    _showProfileDialog();
                  },
                ),
                if (_cardsAccount != null)
                  _drawerTile(
                    icon: Icons.credit_card_rounded,
                    title: 'الكروت',
                    onTap: _openCards,
                  ),
                ExpansionTile(
                  leading: Icon(
                    Icons.groups_rounded,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFA5B4FC)
                        : Colors.blueGrey.shade700,
                  ),
                  iconColor: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  collapsedIconColor:
                      Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  title: Text(
                    'المشتركين',
                    style: TextStyle(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFFE2E8F0)
                          : const Color(0xFF1F2937),
                      fontSize: 18,
                    ),
                  ),
                  children: [
                    _subTile('قائمة المشتركين', () => open('all')),
                    _subTile('المتصلين', () => open('active')),
                  ],
                ),
                if (!widget.isAgentMode)
                  _drawerTile(
                    icon: Icons.admin_panel_settings_rounded,
                    title: 'مدراء',
                    onTap: () => _coming('مدراء'),
                  ),
                ExpansionTile(
                  leading: Icon(
                    Icons.extension_rounded,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFA5B4FC)
                        : Colors.blueGrey.shade700,
                  ),
                  iconColor: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  collapsedIconColor:
                      Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  title: Text(
                    'الباقات',
                    style: TextStyle(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFFE2E8F0)
                          : const Color(0xFF1F2937),
                      fontSize: 18,
                    ),
                  ),
                  children: [
                    _subTile('جدول الاسعار', () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const PackagesScreen(),
                        ),
                      );
                    }),
                  ],
                ),
                ExpansionTile(
                  leading: Icon(
                    Icons.request_page_rounded,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFA5B4FC)
                        : Colors.blueGrey.shade700,
                  ),
                  iconColor: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  collapsedIconColor:
                      Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  title: Text(
                    'الحسابات',
                    style: TextStyle(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFFE2E8F0)
                          : const Color(0xFF1F2937),
                      fontSize: 18,
                    ),
                  ),
                  children: [
                    _subTile('فواتير المشتركين', () => open('debts')),
                    _subTile('اصدار فاتورة', () => _coming('اصدار فاتورة')),
                  ],
                ),
                _drawerTile(
                  icon: Icons.calculate_rounded,
                  title: 'التقارير الحسابية',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const AccountingReportsScreen(),
                      ),
                    );
                  },
                ),
                ExpansionTile(
                  leading: Icon(
                    Icons.list_alt_rounded,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFA5B4FC)
                        : Colors.blueGrey.shade700,
                  ),
                  iconColor: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  collapsedIconColor:
                      Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  title: Text(
                    'تقارير',
                    style: TextStyle(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFFE2E8F0)
                          : const Color(0xFF1F2937),
                      fontSize: 18,
                    ),
                  ),
                  children: [
                    _subTile('المشتركين الفعالين', () => open('active')),
                    _subTile('المنتهي اشتراكهم', () => open('expired')),
                    _subTile('المهام اليومية', () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const TodayTasksScreen(),
                        ),
                      );
                    }),
                    _subTile('الديون', () {
                      Navigator.pop(context);
                      _openDebtsTable();
                    }),
                  ],
                ),
                ExpansionTile(
                  leading: Icon(
                    Icons.history_rounded,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFA5B4FC)
                        : Colors.blueGrey.shade700,
                  ),
                  iconColor: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  collapsedIconColor:
                      Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFFA5B4FC)
                      : Colors.blueGrey.shade700,
                  title: Text(
                    'Log',
                    style: TextStyle(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFFE2E8F0)
                          : const Color(0xFF1F2937),
                      fontSize: 18,
                    ),
                  ),
                  children: [
                    _subTile('سجل العمليات', () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const ActivityLogScreen(),
                        ),
                      );
                    }),
                  ],
                ),
                _drawerTile(
                  icon: Icons.cloud_sync_rounded,
                  title: 'ربط SAS Radius',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const SasSettingsScreen(),
                      ),
                    );
                  },
                ),
                if (!widget.isAgentMode)
                  _drawerTile(
                    icon: Icons.assignment_turned_in_rounded,
                    title: 'طلبات الاشتراك',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              const SubscriptionRequestsAdminScreen(),
                        ),
                      );
                    },
                  ),
                // «مشترك نت»: لكل الوكلاء (فُتحت بعد نجاح التجربة 2026-11-15).
                ValueListenableBuilder<int>(
                  valueListenable: SubscriberPortalSync.instance.openRequests,
                  builder: (context, open, _) => _drawerTile(
                    icon: Icons.phone_iphone_rounded,
                    title: 'طلبات مشترك نت',
                    trailing: open > 0 ? Badge(label: Text('$open')) : null,
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              const SubscriberPortalRequestsScreen(),
                        ),
                      );
                    },
                  ),
                ),
                if (!widget.isAgentMode)
                  _drawerTile(
                    icon: Icons.sell_rounded,
                    title: 'الأسعار وبيانات الدفع',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const PlanPricesAdminScreen(),
                        ),
                      );
                    },
                  ),
                _drawerTile(
                  icon: Icons.speed_rounded,
                  title: 'بيانات SAS المباشرة',
                  onTap: () async {
                    Navigator.pop(context);
                    final settings = await pickSasAccount(
                      context,
                      title: 'بيانات أي ساس؟',
                    );
                    if (settings == null || !context.mounted) return;
                    showDialog(
                      context: context,
                      barrierDismissible: false,
                      builder: (_) =>
                          const Center(child: CircularProgressIndicator()),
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
                          for (final k in [
                            'data',
                            'value',
                            'count',
                            'result',
                          ]) {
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
                            title: Text(
                              'بيانات SAS المباشرة — ${settings.displayName}',
                            ),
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
                                    trailing: Text(
                                      val('users_expiring_in_3_days'),
                                    ),
                                  ),
                                  ListTile(
                                    title: const Text('ينتهون اليوم'),
                                    trailing: Text(val('users_expiring_today')),
                                  ),
                                  ListTile(
                                    title: const Text('الرصيد'),
                                    trailing: Text(
                                      _formatSasBalanceText(val('balance')),
                                    ),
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
                          SnackBar(
                            content: Text('تعذر جلب Dashboard من SAS: $e'),
                          ),
                        );
                      }
                    }
                  },
                ),
                _drawerTile(
                  icon: Icons.insights_rounded,
                  title: 'تقارير سريعة',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const QuickReportsScreen(),
                      ),
                    );
                  },
                ),
                _drawerTile(
                  icon: Icons.contrast_rounded,
                  title: 'تغيير المظهر',
                  onTap: () {
                    Navigator.pop(context);
                    AppStore.toggleTheme();
                    setState(() {});
                  },
                ),
                _drawerTile(
                  icon: Icons.info_rounded,
                  title: 'حول التطبيق',
                  onTap: () async {
                    Navigator.pop(context);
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
                                child: SelectableText(
                                  'للتواصل والدعم اتصل على: 07731163883',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
                _drawerTile(
                  icon: Icons.logout_rounded,
                  title: 'تسجيل الخروج',
                  onTap: () async {
                    await AgentPush.instance.stop();
                    await AppStore.clearForAccountSwitch(clearStorage: false);
                    await FirebaseAuth.instance.signOut();
                    if (!mounted) return;
                    Navigator.of(context).pushAndRemoveUntil(
                      MaterialPageRoute(builder: (_) => LoginScreen()),
                      (route) => false,
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openDebtsTable() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const DebtsTableScreen()),
    );
    if (mounted) setState(() {});
  }

  int get _expiring3Days {
    final now = DateTime.now();
    return AppStore.subscribers.where((s) {
      if (s.disabled || s.expired) return false;
      return s.endsWithinDays(3, now);
    }).length;
  }

  /// السحب للأسفل: مزامنة فورية دون انتظار المهلة، مع النتيجة.
  Future<void> _syncSubscribersFromDashboard() async {
    _pulling = true;
    try {
      final result = await SasAutoSync.instance.trigger(force: true);
      // السحب يعرض نتيجته بنفسه، فلا تتكرر رسالة الخطأ من المستمع.
      SasAutoSync.instance.claimErrorNotice();
      if (result == null) {
        final error = SasAutoSync.instance.error.value;
        if (error != null) throw Exception(error);
        return;
      }
      if (result.accounts == 0) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('أكمل إعدادات ربط SAS أولاً')),
          );
        }
        return;
      }
      if (result.stale) return;
      if (result.allFailed) throw Exception(result.failures.values.first);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تمت المزامنة — ${result.summary}')),
        );
        setState(() {});
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('خطأ المزامنة: $e')));
      }
    } finally {
      _pulling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final active = AppStore.subscribers.where((s) => s.isActive).length;
    final expired = AppStore.subscribers.where((s) => s.expired).length;
    final daySummary = AppStore.summaryOfDay(_dashboardDate);
    final renewalNotice = AppStore.renewalNotice(DateTime.now());
    final alertsCount = AppNotifications.unreadCount(
      AppNotifications.current(),
      seenAt: _notificationsSeenAt,
      now: DateTime.now(),
    );
    final latestSubscribers = List<Subscriber>.from(AppStore.subscribers)
      ..sort((a, b) => b.startDate.compareTo(a.startDate));

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: isDark
            ? const Color(0xFF0F172A)
            : const Color(0xFFF1F8F3),
        drawer: _mainDrawer(),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0B5D2E),
          foregroundColor: Colors.white,
          elevation: 3,
          shadowColor: const Color(0x330F5D2A),
          toolbarHeight: 84,
          clipBehavior: Clip.antiAlias,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(bottom: Radius.circular(26)),
          ),
          flexibleSpace: SizedBox.expand(
            child: Image.asset(
              _referenceAssetPath('assets/dashboard/waves.jpg'),
              fit: BoxFit.cover,
            ),
          ),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'وكيل نت',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: screenWidth < 400 ? 22 : 25,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      AppStore.effectiveAgentName.isEmpty
                          ? 'وكيل لخدمات الإنترنت'
                          : AppStore.effectiveAgentName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ShaderMask(
                shaderCallback: (bounds) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFE8FFE9), Color(0xFF4CD964)],
                ).createShader(bounds),
                child: const Icon(
                  Icons.wifi_rounded,
                  color: Colors.white,
                  size: 44,
                ),
              ),
            ],
          ),
          centerTitle: true,
          // المزامنة تلقائية: خط رفيع أثناءها بدل الزر.
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(3),
            child: SasAutoSyncBar(),
          ),
          leading: Builder(
            builder: (ctx) => IconButton(
              tooltip: 'القائمة الرئيسية',
              onPressed: () => Scaffold.of(ctx).openDrawer(),
              icon: const Icon(Icons.menu_rounded, size: 30),
            ),
          ),
          actions: [
            Stack(
              alignment: Alignment.center,
              children: [
                IconButton(
                  tooltip: 'الإشعارات',
                  onPressed: _openNotifications,
                  icon: const Icon(Icons.notifications_none_rounded, size: 27),
                ),
                if (alertsCount > 0)
                  Positioned(
                    top: 20,
                    left: 6,
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 17,
                        minHeight: 17,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE53935),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: Text(
                        alertsCount > 99 ? '99+' : '$alertsCount',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 6),
          ],
        ),
        bottomNavigationBar: DashboardBottomBar(
          onSelected: _onBottomNavigation,
        ),
        body: RefreshIndicator(
          onRefresh: _syncSubscribersFromDashboard,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final horizontalPadding = constraints.maxWidth < 600
                  ? 12.0
                  : 24.0;
              return SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  constraints.maxWidth < 600 ? 6 : 14,
                  horizontalPadding,
                  28,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 920),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.isAgentMode && renewalNotice != null)
                          _renewalBanner(renewalNotice),
                        _todayReportCard(daySummary),
                        const SizedBox(height: 12),
                        _subscribersOverview(
                          total: AppStore.subscribers.length,
                          active: active,
                          expired: expired,
                        ),
                        const SizedBox(height: 16),
                        _sectionTitle('الوصول السريع', Icons.bolt_rounded),
                        const SizedBox(height: 8),
                        ListenableBuilder(
                          listenable: Listenable.merge([
                            AppStore.chatMessagesChange,
                            SubscriberPortalSync.instance.openRequests,
                          ]),
                          builder: (context, _) => _quickActionsGrid(),
                        ),
                        const SizedBox(height: 16),
                        _financialStatus(daySummary),
                        const SizedBox(height: 12),
                        _sasInformationSection(),
                        const SizedBox(height: 16),
                        _latestSubscribersSection(
                          latestSubscribers.take(4).toList(),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  String _dashboardDateText(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';

  String _money(double amount) => moneyText(amount);

  String _formatSasBalanceText(String raw) {
    final n = double.tryParse(raw.replaceAll(RegExp(r'[^0-9.]'), ''));
    if (n == null || !n.isFinite) return raw;
    return moneyText(n);
  }

  Future<void> _pickDashboardDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dashboardDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) setState(() => _dashboardDate = picked);
  }

  Future<void> _pushDashboard(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (mounted) setState(() {});
  }

  void _onBottomNavigation(int index) {
    switch (index) {
      case 1:
        _pushDashboard(const SubscribersScreen());
      case 2:
        _pushDashboard(const AddSubscriberScreen());
      case 3:
        _pushDashboard(const PurchasesHomeScreen());
      case 4:
        _pushDashboard(const SettingsScreen());
    }
  }

  String _dashboardIcon(String name) => 'assets/dashboard/$name.png';

  /// تايلات الوصول السريع التي تستعمل أيقونة Material بدل صورة PNG؛
  /// المفتاح هو حقل الأيقونة في مدخلة التايل.
  static const Map<String, IconData> _materialTileIcons = {
    'router_rounded': Icons.router_rounded,
  };

  Widget _todayReportCard(DailyTaskSummary summary) {
    final radius = BorderRadius.circular(22);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: () => _pushDashboard(const TodayTasksScreen()),
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: const Color(0xFF2FAE63)),
            image: DecorationImage(
              image: AssetImage(
                _referenceAssetPath('assets/dashboard/waves.jpg'),
              ),
              fit: BoxFit.cover,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x330B5D2E),
                blurRadius: 14,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final walletWidth = (constraints.maxWidth * 0.38).clamp(
                110.0,
                190.0,
              );
              return Padding(
                padding: const EdgeInsets.fromLTRB(10, 14, 16, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          InkWell(
                            onTap: _pickDashboardDate,
                            borderRadius: BorderRadius.circular(10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.calendar_month_rounded,
                                  color: Colors.white,
                                  size: 30,
                                ),
                                const SizedBox(width: 8),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'تقرير اليوم',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    Text(
                                      _dashboardDateText(_dashboardDate),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            'إجمالي النقد الواصل خلال اليوم',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                            ),
                          ),
                          const SizedBox(height: 2),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              _money(summary.totalCollected),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 30,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.45),
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.bar_chart_rounded,
                                  color: Colors.white,
                                  size: 16,
                                ),
                                SizedBox(width: 6),
                                Text(
                                  'تفاصيل التقرير',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_left_rounded,
                                  color: Colors.white,
                                  size: 18,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Image.asset(
                      _referenceAssetPath('assets/dashboard/wallet.png'),
                      width: walletWidth,
                      fit: BoxFit.contain,
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _subscribersOverview({
    required int total,
    required int active,
    required int expired,
  }) {
    final cards = <(String, int, String, Color, String?)>[
      (
        'إجمالي المشتركين',
        total,
        'subscribers_count',
        const Color(0xFF1565C0),
        null,
      ),
      (
        'المشتركين الفعالين',
        active,
        'active_subscribers',
        const Color(0xFF1B8A4B),
        'active',
      ),
      (
        'تنتهي خلال 3 أيام',
        _expiring3Days,
        'expiring_3_days',
        const Color(0xFFE67E00),
        'expiring3Days',
      ),
      (
        'المنتهية',
        expired,
        'expired_subscriptions',
        const Color(0xFFD32F2F),
        'expired',
      ),
    ];
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: DashboardStatCard(
                label: cards[i].$1,
                value: '${cards[i].$2}',
                assetName: _dashboardIcon(cards[i].$3),
                color: cards[i].$4,
                onTap: () => _pushDashboard(
                  cards[i].$5 == null
                      ? const SubscribersScreen()
                      : SubscribersScreen(filter: cards[i].$5!),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dashboardPanel({
    required String title,
    required String assetName,
    required Widget child,
    Widget? trailing,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? const [Color(0xFF17352B), Color(0xFF16233A)]
              : const [Color(0xFFDFF3E5), Color(0xFFF3FAF5)],
        ),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : const Color(0xFFD3E8D9),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Image.asset(
                _referenceAssetPath(assetName),
                width: 32,
                height: 32,
                fit: BoxFit.contain,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }

  Widget _financialStatus(DailyTaskSummary summary) {
    return _dashboardPanel(
      title: 'الحالة المالية',
      assetName: _dashboardIcon('balance'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: DashboardStatCard(
                    label: 'حالات التفعيل',
                    value: '${summary.activationCases}',
                    assetName: _dashboardIcon('activation_status'),
                    color: const Color(0xFF1B8A4B),
                    tinted: false,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: DashboardStatCard(
                    label: 'الواصل من التسديد',
                    value: _money(summary.debtPaymentsCollected),
                    caption: 'حالات التسديد: ${summary.debtPaymentCases}',
                    assetName: _dashboardIcon('payment_contact'),
                    color: const Color(0xFFE67E00),
                    tinted: false,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: DashboardStatCard(
                    label: 'الواصل من التفعيل',
                    value: _money(summary.activationCollected),
                    assetName: _dashboardIcon('wallet'),
                    color: const Color(0xFF1B8A4B),
                    tinted: false,
                  ),
                ),
              ],
            ),
          ),
          if (summary.otherCollected > 0.0001) ...[
            const SizedBox(height: 6),
            Text(
              'واصل آخر: ${_money(summary.otherCollected)}',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _referenceAssetPath(String path) => dashboardReferenceAssetPath(path);

  Widget _sectionTitle(String title, IconData icon) {
    return DashboardSectionTitle(title: title, icon: icon);
  }

  Widget _quickActionsGrid() {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final chatUnreadCount = AppStore.unreadChatCount;
    final supportCount = SubscriberPortalSync.instance.openRequests.value;
    final actions = <(String, String, Color, VoidCallback)>[
      (
        'تسديد الديون',
        'debt_payment',
        const Color(0xFFE53935),
        _openDebtsTable,
      ),
      (
        'مشترك جديد',
        'new_subscriber',
        const Color(0xFF22A447),
        () => _pushDashboard(const AddSubscriberScreen()),
      ),
      (
        'المهام اليومية',
        'daily_tasks',
        const Color(0xFF0877F9),
        () => _pushDashboard(const TodayTasksScreen()),
      ),
      (
        'الدردشة',
        'chat',
        const Color(0xFFF57C00),
        () => _pushDashboard(const ChatScreen()),
      ),
      (
        'واتساب',
        'whatsapp',
        const Color(0xFF22B14C),
        () => _pushDashboard(const WhatsAppLinkingScreen()),
      ),
      (
        'التقارير الحسابية',
        'reports',
        const Color(0xFF1B7F5C),
        () => _pushDashboard(const AccountingReportsScreen()),
      ),
      (
        'فحص الاتصال',
        'ping',
        const Color(0xFF00897B),
        () => _pushDashboard(const PingScreen()),
      ),
      (
        'اختبار السرعة',
        'speed_test',
        const Color(0xFF1261A6),
        () => _pushDashboard(const SpeedTestScreen()),
      ),
      // أيقونة Material (router_rounded) بدل صورة PNG — انظر _materialTileIcons.
      (
        'قائمة الأجهزة',
        'router_rounded',
        const Color(0xFF3F51B5),
        () => _pushDashboard(const DevicesMonitorScreen()),
      ),
      // طلبات مشترك نت وتذاكره، يفتح على تبويب الدعم.
      (
        'الدعم الفني',
        'support',
        const Color(0xFF2E7D32),
        () =>
            _pushDashboard(const SubscriberPortalRequestsScreen(initialTab: 1)),
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 720 ? 8 : 4;
        final width = (constraints.maxWidth - (columns - 1) * 8) / columns;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final action in actions)
              _quickTile(
                action,
                switch (action.$1) {
                  'الدردشة' => chatUnreadCount,
                  'الدعم الفني' => supportCount,
                  _ => 0,
                },
                width,
                colors,
                isDark,
              ),
          ],
        );
      },
    );
  }

  Widget _quickTile(
    (String, String, Color, VoidCallback) action,
    int badgeCount,
    double width,
    ColorScheme colors,
    bool isDark,
  ) {
    return SizedBox(
      width: width,
      child: InkWell(
        onTap: action.$4,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          constraints: const BoxConstraints(minHeight: 102),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E293B) : const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : const Color(0xFFE3EDE5),
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x140B5D2E),
                blurRadius: 8,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // أيقونات تستعمل عائلة Material (لا صورة PNG لها) تُعرَض
                  // كأيقونة ملوّنة بلون التايل؛ البقية صور من assets/dashboard.
                  if (_materialTileIcons[action.$2] case final iconData?)
                    Icon(iconData, size: 42, color: action.$3)
                  else
                    Image.asset(
                      _referenceAssetPath(_dashboardIcon(action.$2)),
                      width: 42,
                      height: 42,
                      fit: BoxFit.contain,
                    ),
                  const SizedBox(height: 6),
                  Text(
                    action.$1,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              if (badgeCount > 0)
                Positioned(
                  top: -4,
                  right: -4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    constraints: const BoxConstraints(minWidth: 22),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD32F2F),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                    child: Text(
                      badgeCount > 99 ? '99+' : '$badgeCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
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

  Widget _sasInformationSection() {
    final wallets = providerWallets ?? const ProviderWallets([]);

    return _dashboardPanel(
      title: 'الرصيد',
      assetName: _dashboardIcon('balance'),
      trailing: IconButton(
        tooltip: 'تحديث الأرصدة',
        visualDensity: VisualDensity.compact,
        onPressed: sasWalletLoading ? null : _loadSasWallet,
        icon: sasWalletLoading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.refresh_rounded, size: 20),
      ),
      child: ProviderWalletsView(
        wallets: wallets,
        loading: sasWalletLoading,
      ),
    );
  }

  Widget _notificationState(String title, String subtitle, bool enabled) {
    final color = enabled ? const Color(0xFF159447) : const Color(0xFF7A8798);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
      child: Row(
        children: [
          Icon(
            enabled ? Icons.check_circle_rounded : Icons.remove_circle_rounded,
            color: color,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF68778B),
                    fontSize: 9.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _latestSubscribersSection(List<Subscriber> subscribers) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _sectionTitle('آخر المشتركين', Icons.group_rounded),
            ),
            TextButton.icon(
              onPressed: () => _pushDashboard(const SubscribersScreen()),
              icon: const Icon(Icons.arrow_back_rounded, size: 16),
              label: const Text('عرض جميع المشتركين'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF1E293B)
                : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: Theme.of(context).brightness == Brightness.dark
                  ? Colors.white.withValues(alpha: 0.08)
                  : const Color(0xFFE3EDE5),
            ),
          ),
          child: subscribers.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(28),
                  child: Text(
                    'لا يوجد مشتركون حتى الآن',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF718096)),
                  ),
                )
              : Column(
                  children: [
                    for (var i = 0; i < subscribers.length; i++) ...[
                      _latestSubscriberRow(subscribers[i]),
                      if (i < subscribers.length - 1)
                        const Divider(height: 1, indent: 12, endIndent: 12),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _latestSubscriberRow(Subscriber subscriber) {
    final bool isExpired = subscriber.expired;
    final bool isExpiring = !isExpired && subscriber.endsWithinDays(3);
    final color = isExpired
        ? const Color(0xFFE53935)
        : isExpiring
        ? const Color(0xFFF57C00)
        : const Color(0xFF22A447);
    final status = isExpired ? 'منتهي' : (isExpiring ? 'قريب الانتهاء' : 'نشط');
    final avatarText = subscriber.name.trim().isEmpty
        ? 'م'
        : subscriber.name.trim()[0];

    return InkWell(
      onTap: () =>
          _pushDashboard(SubscriberDetailsScreen(subscriber: subscriber)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          children: [
            CircleAvatar(
              radius: 19,
              backgroundColor: color,
              child: Text(
                avatarText,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    subscriber.name.trim().isEmpty
                        ? subscriber.user
                        : subscriber.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 12,
                    runSpacing: 3,
                    children: [
                      _subscriberMeta(
                        Icons.language_rounded,
                        subscriber.ip.trim().isEmpty ? '—' : subscriber.ip,
                      ),
                      _subscriberMeta(
                        Icons.event_rounded,
                        _dashboardDateText(subscriber.endDate),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    status,
                    style: TextStyle(
                      color: color,
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  isExpired ? 'منتهي' : remainingTimeText(subscriber.endDate),
                  style: TextStyle(
                    color: color,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _subscriberMeta(IconData icon, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: const Color(0xFF718096)),
        const SizedBox(width: 3),
        Text(
          value,
          style: const TextStyle(color: Color(0xFF718096), fontSize: 9.5),
        ),
      ],
    );
  }

  Widget _quickActionCard(
    IconData icon,
    String title,
    Color color,
    VoidCallback onTap,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final greenTone = const Color(0xFF2E7D32);
    final accent = color == greenTone ? greenTone : color;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              accent.withValues(alpha: 0.18),
              accent.withValues(alpha: 0.08),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: accent.withValues(alpha: isDark ? 0.38 : 0.22),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: accent.withValues(alpha: 0.16),
              blurRadius: 12,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: accent, size: 18),
              ),
              const SizedBox(width: 10),
              Text(
                title,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: isDark
                      ? const Color(0xFFE2E8F0)
                      : const Color(0xFF1F2937),
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _balance() {
    final c = TextEditingController(text: AppStore.balance.toStringAsFixed(0));
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حالة الرصيد'),
          content: TextField(
            controller: c,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'الرصيد الحالي',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () async {
                AppStore.balance = double.tryParse(c.text) ?? 0;
                await AppStore.save();
                if (ctx.mounted) Navigator.pop(ctx);
                setState(() {});
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }

  void _points() {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('النقاط التشجيعية'),
            content: SizedBox(
              width: double.maxFinite,
              height: 360,
              child: AppStore.subscribers.isEmpty
                  ? const Center(child: Text('لا يوجد مشتركون'))
                  : ListView(
                      children: AppStore.subscribers
                          .map(
                            (s) => Card(
                              child: ListTile(
                                title: Text(s.name),
                                subtitle: Text('النقاط: ${s.points}'),
                                trailing: FilledButton.tonalIcon(
                                  onPressed: s.points <= 0
                                      ? null
                                      : () async {
                                          s.points--;
                                          final base =
                                              s.endDate.isAfter(DateTime.now())
                                              ? s.endDate
                                              : DateTime.now();
                                          s.endDate = base.add(
                                            const Duration(days: 1),
                                          );
                                          await AppStore.save();
                                          setLocal(() {});
                                          if (mounted) setState(() {});
                                        },
                                  icon: const Icon(Icons.redeem_rounded, size: 18),
                                  label: const Text('تمديد يوم'),
                                ),
                              ),
                            ),
                          )
                          .toList(),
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
      ),
    );
  }
}

class DebtsTableScreen extends StatefulWidget {
  const DebtsTableScreen({super.key});

  @override
  State<DebtsTableScreen> createState() => _DebtsTableScreenState();
}

class _DebtsTableScreenState extends State<DebtsTableScreen> {
  String _sasProfile(Subscriber s) {
    for (final key in const [
      'profile_name',
      'profile',
      'service_profile',
      'active_profile',
    ]) {
      final v = s.sasData[key];
      if (v != null && v.toString().trim().isNotEmpty) {
        return v.toString().trim();
      }
    }
    return s.type.trim().isEmpty ? '—' : s.type;
  }

  final TextEditingController _debtSearchC = TextEditingController();
  final ScrollController _verticalScrollController = ScrollController();
  String _debtQuery = '';
  String _debtSortBy = 'largest';

  @override
  void dispose() {
    _debtSearchC.dispose();
    _verticalScrollController.dispose();
    super.dispose();
  }

  String _date(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  String _normalizePhone(String phone) {
    var n = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (n.startsWith('0')) n = '964${n.substring(1)}';
    return n;
  }

  double? _parseAmount(String raw) {
    final normalized = raw
        .trim()
        .replaceAll(',', '')
        .replaceAll(' ', '')
        .replaceAll('٠', '0')
        .replaceAll('١', '1')
        .replaceAll('٢', '2')
        .replaceAll('٣', '3')
        .replaceAll('٤', '4')
        .replaceAll('٥', '5')
        .replaceAll('٦', '6')
        .replaceAll('٧', '7')
        .replaceAll('٨', '8')
        .replaceAll('٩', '9')
        .replaceAll('٫', '.')
        .replaceAll('٬', '');
    if (normalized.isEmpty) return null;
    return double.tryParse(normalized);
  }

  Future<void> _recordLedgerTransaction({
    required Subscriber subscriber,
    required FinancialTransactionType type,
    required double amount,
    required DateTime date,
    required String referenceId,
    required String note,
  }) async {
    try {
      await SubscriberFinancialLedger().addTransaction(
        subscriberId: subscriber.subscriberId,
        date: date,
        type: type,
        amount: amount,
        referenceId: referenceId,
        note: note,
      );
    } catch (error) {
      debugPrint('Financial ledger write failed: $error');
    }
  }

  Future<void> _editDebt(Subscriber s) async {
    if (AppStore.rolloverMonthlyBalances()) await AppStore.save();
    final dialogBillingMonthKey = s.billingMonthKey;
    final oldPrice = s.price;
    final oldPaid = s.paid;
    final oldRemaining = s.remaining;
    final priceC = TextEditingController(text: s.price.toStringAsFixed(0));
    final paidC = TextEditingController(text: s.paid.toStringAsFixed(0));
    final remainingC = TextEditingController(
      text: s.currentMonthRemaining.toStringAsFixed(0),
    );
    DateTime activationDate = s.startDate;
    String paymentDate = s.paymentDate;
    bool payNow = false;
    String lastEditedField = 'paid';

    bool syncingFields = false;
    void syncFromPaid() {
      if (syncingFields) return;
      syncingFields = true;
      final price = _parseAmount(priceC.text.trim()) ?? 0;
      final paid = (_parseAmount(paidC.text.trim()) ?? 0).clamp(
        0,
        double.infinity,
      );
      final remaining = (price - paid).clamp(0, double.infinity).toDouble();
      remainingC.text = remaining.toStringAsFixed(0);
      syncingFields = false;
    }

    void syncFromRemaining() {
      if (syncingFields) return;
      syncingFields = true;
      final price = _parseAmount(priceC.text.trim()) ?? 0;
      final remaining = (_parseAmount(remainingC.text.trim()) ?? 0).clamp(
        0,
        double.infinity,
      );
      final paid = (price - remaining).clamp(0, price).toDouble();
      paidC.text = paid.toStringAsFixed(0);
      syncingFields = false;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('تعديل دين ${s.name}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: priceC,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) {
                    setLocal(() {
                      if (lastEditedField == 'remaining') {
                        syncFromRemaining();
                      } else {
                        syncFromPaid();
                      }
                    });
                  },
                  decoration: const InputDecoration(
                    labelText: 'مبلغ الاشتراك',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'الدين المرحّل: ${moneyText(s.carriedDebt)}',
                  style: TextStyle(color: Colors.orange.shade800),
                ),
                Text(
                  'إجمالي المتبقي: ${moneyText((s.carriedDebt + (_parseAmount(remainingC.text.trim()) ?? s.currentMonthRemaining)))}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: paidC,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) {
                    setLocal(() {
                      lastEditedField = 'paid';
                      syncFromPaid();
                    });
                  },
                  decoration: const InputDecoration(
                    labelText: 'الواصل لهذا الشهر',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: remainingC,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) {
                    setLocal(() {
                      lastEditedField = 'remaining';
                      syncFromRemaining();
                    });
                  },
                  decoration: const InputDecoration(
                    labelText: 'متبقي هذا الشهر',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                ListTile(
                  shape: RoundedRectangleBorder(
                    side: const BorderSide(color: Color(0xFFBDBDBD)),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  title: const Text('تاريخ التفعيل'),
                  subtitle: Text(_date(activationDate)),
                  trailing: const Icon(Icons.event_rounded),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: ctx,
                      initialDate: activationDate,
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) setLocal(() => activationDate = d);
                  },
                ),
                const SizedBox(height: 12),
                ListTile(
                  shape: RoundedRectangleBorder(
                    side: const BorderSide(color: Color(0xFFBDBDBD)),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  title: const Text('تاريخ التسديد'),
                  subtitle: Text(
                    paymentDate.isEmpty ? 'غير مسدد' : paymentDate,
                  ),
                  trailing: const Icon(Icons.event_available_rounded),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () {
                    paidC.text = priceC.text.trim();
                    remainingC.text = '0';
                    paymentDate = _date(DateTime.now());
                    payNow = true;
                    Navigator.pop(ctx, true);
                  },
                  icon: const Icon(Icons.payments_rounded),
                  label: const Text('تسديد الآن'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );

    if (ok == true) {
      if (s.billingMonthKey != dialogBillingMonthKey) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'بدأ شهر جديد أثناء التعديل؛ افتح شاشة الدين مجدداً',
              ),
            ),
          );
        }
        return;
      }
      final parsedPrice = _parseAmount(priceC.text.trim());
      final parsedPaid = _parseAmount(paidC.text.trim());
      final parsedRemaining = _parseAmount(remainingC.text.trim());
      if (parsedPrice == null ||
          parsedPaid == null ||
          parsedRemaining == null ||
          parsedPrice < 0 ||
          parsedPaid < 0 ||
          parsedRemaining < 0 ||
          parsedPaid > parsedPrice ||
          parsedRemaining > parsedPrice) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('تحقق من مبالغ الاشتراك والواصل')),
          );
        }
        return;
      }

      s.startDate = activationDate;

      final now = DateTime.now();
      final targetPaid = payNow
          ? parsedPrice
          : (lastEditedField == 'remaining'
                ? (parsedPrice - parsedRemaining)
                      .clamp(0, parsedPrice)
                      .toDouble()
                : parsedPaid.clamp(0, parsedPrice).toDouble());

      final adjustment = s.adjustDebtAmounts(
        subscriptionAmount: parsedPrice,
        paidAmount: targetPaid,
        at: now,
      );
      final delta = adjustment.paymentDelta;
      final subscriptionDelta = adjustment.subscriptionDelta;
      final addedDebt = adjustment.addedDebt;
      final unpaidDebt = adjustment.unpaidAddedDebt;
      final reducedDebt = adjustment.reducedDebt;
      InvoiceRecord? invoice;

      if (delta.abs() > 0.0001) {
        if (delta > 0) {
          final receiptNumber = await AppStore.issueReceiptNumber(
            persist: false,
          );
          invoice = s.registerInvoiceFromPayment(
            receiptNumber: receiptNumber,
            amount: delta,
            at: now,
            note: payNow ? 'فاتورة تسديد كامل' : 'فاتورة تعديل زيادة الواصل',
          );
        }
        final entryCollection = adjustment.appliedToCurrentCharge;
        final debtRepayment = adjustment.appliedToCarriedDebt;
        if (entryCollection > 0.0001) {
          await AppStore.addDailyTaskEvent(
            DailyTaskEvent(
              type: DailyTaskEvent.debtEntryCollectionType,
              subscriberUser: s.user,
              subscriberName: s.name,
              at: now,
              amount: entryCollection,
              remainingAfter: s.remaining,
              note: 'واصل من مبلغ الاشتراك الجديد',
            ),
            persist: false,
          );
        }
        if (debtRepayment > 0.0001) {
          await AppStore.addDailyTaskEvent(
            DailyTaskEvent(
              type: 'debt_payment',
              subscriberUser: s.user,
              subscriberName: s.name,
              at: now,
              amount: debtRepayment,
              remainingAfter: s.remaining,
              note: s.remaining <= 0.0001
                  ? 'تسديد كامل من قائمة الديون'
                  : 'تسديد جزئي من قائمة الديون',
            ),
            persist: false,
          );
        }
        if (delta > 0) paymentDate = _date(now);
      }
      if (unpaidDebt > 0.0001) {
        await AppStore.addDailyTaskEvent(
          DailyTaskEvent(
            type: 'debt_added',
            subscriberUser: s.user,
            subscriberName: s.name,
            at: now,
            amount: unpaidDebt,
            remainingAfter: s.remaining,
            note: 'المتبقي من مبلغ الاشتراك',
          ),
          persist: false,
        );
      }
      if (reducedDebt > 0.0001) {
        await AppStore.addDailyTaskEvent(
          DailyTaskEvent(
            type: DailyTaskEvent.debtRemovedType,
            subscriberUser: s.user,
            subscriberName: s.name,
            at: now,
            amount: reducedDebt,
            remainingAfter: s.remaining,
            note: 'تخفيض مبلغ الاشتراك',
          ),
          persist: false,
        );
      }
      if (s.paid <= 0 && delta <= 0.0001) {
        paymentDate = '';
      }
      s.paymentDate = paymentDate;
      if ((oldPrice - s.price).abs() > 0.0001 ||
          (oldPaid - s.paid).abs() > 0.0001 ||
          (oldRemaining - s.remaining).abs() > 0.0001) {
        final operationDate = _date(now);
        final editDetails = <String>[];
        if (unpaidDebt > 0.0001) {
          editDetails.add(
            'بتاريخ $operationDate تم إضافة مبلغ دين ${moneyText(unpaidDebt)}',
          );
        }
        if (reducedDebt > 0.0001) {
          editDetails.add(
            'بتاريخ $operationDate تم تخفيض مبلغ الاشتراك ${moneyText(reducedDebt)}',
          );
        }
        if (delta > 0.0001) {
          editDetails.add(
            'بتاريخ $operationDate تم تسديد مبلغ ${moneyText(delta)}',
          );
        } else if (delta < -0.0001) {
          editDetails.add(
            'بتاريخ $operationDate تم تخفيض الواصل بمبلغ ${moneyText(delta.abs())}',
          );
        }
        if (editDetails.isEmpty) {
          editDetails.add(
            'بتاريخ $operationDate تم تعديل مبلغ الاشتراك إلى ${moneyText(s.price)}',
          );
        }
        await AppStore.addDailyTaskEvent(
          DailyTaskEvent(
            type: DailyTaskEvent.debtEditType,
            subscriberUser: s.user,
            subscriberName: s.name,
            at: now,
            amount: subscriptionDelta,
            remainingAfter: s.remaining,
            note: editDetails.join(' | '),
          ),
          persist: false,
        );
      }
      await AppStore.save();
      if (delta > 0.0001) {
        await _recordLedgerTransaction(
          subscriber: s,
          type: FinancialTransactionType.payment,
          amount: delta,
          date: now,
          referenceId: 'payment-receipt:${invoice!.receiptNumber}',
          note: invoice.note,
        );
      } else if (delta < -0.0001) {
        await _recordLedgerTransaction(
          subscriber: s,
          type: FinancialTransactionType.adjustment,
          amount: delta,
          date: now,
          referenceId:
              'payment-correction:${s.subscriberId}:${now.toUtc().toIso8601String()}',
          note: 'تصحيح تخفيض الواصل من الديون',
        );
      }
      if (addedDebt > 0.0001) {
        await _recordLedgerTransaction(
          subscriber: s,
          type: FinancialTransactionType.debt,
          amount: addedDebt,
          date: now,
          referenceId:
              'debt-edit:${s.subscriberId}:${now.toUtc().toIso8601String()}',
          note: 'إضافة مبلغ من تعديل الديون',
        );
      }
      if (reducedDebt > 0.0001) {
        await _recordLedgerTransaction(
          subscriber: s,
          type: FinancialTransactionType.adjustment,
          amount: -reducedDebt,
          date: now,
          referenceId:
              'debt-reduction:${s.subscriberId}:${now.toUtc().toIso8601String()}',
          note: 'تخفيض مبلغ الاشتراك',
        );
      }
      if (mounted) setState(() {});
      if (mounted) {
        final afterPaid = s.paid;
        final afterRemaining = s.remaining;
        final syncWarning = AppStore.lastSaveSyncError == null
            ? ''
            : ' | حُفظ محلياً وتعذرت المزامنة';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'تم الحفظ: الواصل ${oldPaid.toStringAsFixed(0)} -> ${afterPaid.toStringAsFixed(0)} | '
              'المتبقي ${oldRemaining.toStringAsFixed(0)} -> ${afterRemaining.toStringAsFixed(0)}$syncWarning',
            ),
          ),
        );
      }
      if (payNow && invoice != null && mounted) {
        await _openReceipt(s, invoice: invoice);
      }
    }
  }

  Future<void> _addDebtAmount(Subscriber s) async {
    final amountController = TextEditingController();
    final amount = await showDialog<double>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('إضافة مبلغ - ${s.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('مبلغ الاشتراك: ${moneyText(s.price)}'),
              Text('واصل الشهر الحالي: ${moneyText(s.paid)}'),
              if (s.carriedDebt > 0.0001)
                Text(
                  'الدين المرحّل: ${moneyText(s.carriedDebt)}',
                  style: TextStyle(color: Colors.orange.shade800),
                ),
              Text(
                'المتبقي: ${moneyText(s.remaining)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: amountController,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'المبلغ المراد إضافته',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                ctx,
                _parseAmount(amountController.text.trim()),
              ),
              child: const Text('إضافة'),
            ),
          ],
        ),
      ),
    );
    if (amount == null) return;
    if (!amount.isFinite || amount <= 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('أدخل مبلغاً صحيحاً أكبر من صفر')),
        );
      }
      return;
    }

    final now = DateTime.now();
    s.price += amount;
    s.normalizeDebtFields();
    await AppStore.addDailyTaskEvent(
      DailyTaskEvent(
        type: 'debt_added',
        subscriberUser: s.user,
        subscriberName: s.name,
        at: now,
        amount: amount,
        remainingAfter: s.remaining,
        note: 'إضافة مبلغ من قائمة الديون',
      ),
      persist: false,
    );
    await AppStore.save();
    await _recordLedgerTransaction(
      subscriber: s,
      type: FinancialTransactionType.debt,
      amount: amount,
      date: now,
      referenceId:
          'debt-add:${s.subscriberId}:${now.toUtc().toIso8601String()}',
      note: 'إضافة مبلغ من قائمة الديون',
    );
    if (!mounted) return;
    setState(() {});
    final syncWarning = AppStore.lastSaveSyncError == null
        ? ''
        : ' | حُفظ محلياً وتعذرت المزامنة';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'تمت إضافة ${moneyText(amount)} | '
          'المتبقي ${moneyText(s.remaining)}$syncWarning',
        ),
      ),
    );
  }

  Future<void> _partialPayment(Subscriber s) async {
    await recordPartialPayment(context, s);
    if (mounted) setState(() {});
  }

  Future<void> _showPaymentHistory(Subscriber s) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('سجل دفعات ${s.name}'),
          content: SizedBox(
            width: 430,
            child: s.payments.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'لا توجد دفعات مسجلة بعد',
                      textAlign: TextAlign.center,
                    ),
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: s.payments.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final p = s.payments.reversed.toList()[i];
                      final d = p.at;
                      final stamp =
                          '${_date(d)}  ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
                      return ListTile(
                        leading: const CircleAvatar(
                          child: Icon(Icons.payments_rounded),
                        ),
                        title: Text(
                          moneyText(p.amount),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          '$stamp${p.note.isEmpty ? '' : ' • ${p.note}'}',
                        ),
                      );
                    },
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
  }

  Future<void> _sendReminder(Subscriber s) async {
    final n = RenderWhatsAppService.normalizePhone(s.phone);
    if (n.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('لا يوجد رقم هاتف لهذا المشترك')),
        );
      }
      return;
    }

    final result =
        await WhatsAppNotificationDispatcher(
          provider: WhatsAppNotificationDispatcher.configuredProvider,
        ).notifyDebtReminder(
          s,
          remainingBalance: s.remaining,
          eventId:
              'manual_${DateTime.now().toUtc().toIso8601String().substring(0, 10)}_${s.subscriberId}_${s.remaining.toStringAsFixed(0)}',
        );

    if (!mounted) return;
    if (!result.success) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل إرسال واتساب: ${result.friendlyError}')),
      );
      return;
    }

    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('تم الإرسال بنجاح')));
  }

  bool get _isAdmin =>
      FirebaseAuth.instance.currentUser?.uid == UserRoleService.trustedAdminUid;

  Future<void> _exportDebtExcel(List<Subscriber> debts) async {
    if (!_isAdmin) return;
    try {
      final excel = xls.Excel.createExcel();
      final sheet = excel['الديون'];
      final defaultSheet = excel.getDefaultSheet();
      if (defaultSheet != null && defaultSheet != 'الديون') {
        excel.delete(defaultSheet);
      }

      final headers = [
        'رقم',
        'اسم المشترك',
        'اليوزر',
        'الهاتف',
        'الباقة',
        'الواصل',
        'المتبقي',
        'تاريخ التفعيل',
        'تاريخ التسديد',
      ];

      sheet.appendRow(headers.map((v) => xls.TextCellValue(v)).toList());

      for (var i = 0; i < debts.length; i++) {
        final s = debts[i];
        sheet.appendRow([
          xls.IntCellValue(i + 1),
          xls.TextCellValue(s.name),
          xls.TextCellValue(s.user),
          xls.TextCellValue(s.phone),
          xls.TextCellValue(_sasProfile(s)),
          xls.DoubleCellValue(s.paid),
          xls.DoubleCellValue(s.remaining),
          xls.TextCellValue(_date(s.startDate)),
          xls.TextCellValue(s.paymentDate.isEmpty ? 'غير مسدد' : s.paymentDate),
        ]);
      }

      final encoded = excel.encode();
      if (encoded == null) {
        throw Exception('تعذر إنشاء ملف Excel');
      }

      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
          '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final fileName = 'وكيل-نت_Debts_$stamp';

      final savedPath = await FileSaver.instance.saveFile(
        name: fileName,
        bytes: Uint8List.fromList(encoded),
        fileExtension: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            savedPath.isEmpty
                ? 'تم حفظ ملف Excel بنجاح'
                : 'تم حفظ ملف Excel بنجاح:\n$savedPath',
          ),
          duration: const Duration(seconds: 6),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تعذر تصدير ملف Excel: $e')));
    }
  }

  Future<void> _importDebtExcel(List<Subscriber> currentDebts) async {
    if (!_isAdmin) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx', 'xls'],
        dialogTitle: 'اختر ملف الديون',
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('ملف فارغ')));
        return;
      }

      final excel = xls.Excel.decodeBytes(bytes);
      final sheetName = excel.getDefaultSheet();
      if (sheetName == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تعذر قراءة ملف Excel')));
        return;
      }
      final sheet = excel[sheetName];
      final rows = sheet.rows;
      if (rows.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('ملف Excel فارغ')));
        return;
      }

      final header = rows.first
          .map((c) => (c?.value ?? '').toString().trim())
          .toList();
      final requiredHeaders = [
        'رقم',
        'اسم المشترك',
        'اليوزر',
        'الهاتف',
        'الباقة',
        'الواصل',
        'المتبقي',
        'تاريخ التفعيل',
        'تاريخ التسديد',
      ];
      for (final h in requiredHeaders) {
        if (!header.contains(h)) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('رأس الملف غير متطابق: $h مفقود')),
          );
          return;
        }
      }

      final nameIdx = header.indexOf('اسم المشترك');
      final userIdx = header.indexOf('اليوزر');
      final phoneIdx = header.indexOf('الهاتف');
      final packageIdx = header.indexOf('الباقة');
      final paidIdx = header.indexOf('الواصل');
      final remainingIdx = header.indexOf('المتبقي');
      final startDateIdx = header.indexOf('تاريخ التفعيل');
      final paymentDateIdx = header.indexOf('تاريخ التسديد');

      final imported = <Map<String, dynamic>>[];
      for (var i = 1; i < rows.length; i++) {
        final row = rows[i];
        final name = (row.length > nameIdx ? row[nameIdx]?.value : '')
            .toString()
            .trim();
        final user = (row.length > userIdx ? row[userIdx]?.value : '')
            .toString()
            .trim();
        final phone = (row.length > phoneIdx ? row[phoneIdx]?.value : '')
            .toString()
            .trim();
        final packageName =
            (row.length > packageIdx ? row[packageIdx]?.value : '')
                .toString()
                .trim();
        final paidRaw = (row.length > paidIdx ? row[paidIdx]?.value : '')
            .toString()
            .trim();
        final remainingRaw =
            (row.length > remainingIdx ? row[remainingIdx]?.value : '')
                .toString()
                .trim();
        final startDateRaw =
            (row.length > startDateIdx ? row[startDateIdx]?.value : '')
                .toString()
                .trim();
        final paymentDate =
            (row.length > paymentDateIdx ? row[paymentDateIdx]?.value : '')
                .toString()
                .trim();

        double? parseAmount(String raw) {
          final normalized = raw
              .trim()
              .replaceAll(',', '')
              .replaceAll(' ', '')
              .replaceAll('٠', '0')
              .replaceAll('١', '1')
              .replaceAll('٢', '2')
              .replaceAll('٣', '3')
              .replaceAll('٤', '4')
              .replaceAll('٥', '5')
              .replaceAll('٦', '6')
              .replaceAll('٧', '7')
              .replaceAll('٨', '8')
              .replaceAll('٩', '9')
              .replaceAll('٫', '.')
              .replaceAll('٬', '');
          if (normalized.isEmpty) return null;
          return double.tryParse(normalized);
        }

        final paid = parseAmount(paidRaw) ?? 0.0;
        final remaining = parseAmount(remainingRaw) ?? 0.0;
        DateTime? startDate;
        final parts = startDateRaw.split(RegExp(r'[\/\-]'));
        if (parts.length == 3) {
          final year = int.tryParse(parts[0]) ?? 0;
          final month = int.tryParse(parts[1]) ?? 0;
          final day = int.tryParse(parts[2]) ?? 0;
          if (year > 2000 &&
              month >= 1 &&
              month <= 12 &&
              day >= 1 &&
              day <= 31) {
            startDate = DateTime(year, month, day);
          }
        }

        imported.add({
          'name': name,
          'user': user,
          'phone': phone,
          'packageName': packageName,
          'paid': paid,
          'remaining': remaining,
          'startDate': startDate,
          'paymentDate': paymentDate.isEmpty ? 'غير مسدد' : paymentDate,
        });
      }

      if (imported.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('لا توجد بيانات صالحة في الملف')),
        );
        return;
      }

      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('تأكيد الاستيراد'),
          content: Text(
            'سيتم استيراد ${imported.length} سجل من ملف Excel. هل تريد المتابعة؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('استيراد'),
            ),
          ],
        ),
      );
      if (confirm != true) return;

      int matched = 0;
      for (final importedSub in imported) {
        final matchedSub = AppStore.subscribers.where((s) {
          if (importedSub['name'] != null &&
              importedSub['name'].toString().isNotEmpty &&
              s.name.trim().toLowerCase() ==
                  importedSub['name'].toString().trim().toLowerCase()) {
            return true;
          }
          if (importedSub['user'] != null &&
              importedSub['user'].toString().isNotEmpty &&
              s.user.trim().toLowerCase() ==
                  importedSub['user'].toString().trim().toLowerCase()) {
            return true;
          }
          if (importedSub['phone'] != null &&
              importedSub['phone'].toString().isNotEmpty &&
              s.phone.trim() == importedSub['phone'].toString().trim()) {
            return true;
          }
          return false;
        }).firstOrNull;

        if (matchedSub != null) {
          matchedSub.paid = importedSub['paid'] as double;
          matchedSub.price =
              matchedSub.paid + (importedSub['remaining'] as double);
          matchedSub.paymentDate = importedSub['paymentDate'] as String;
          final startDate = importedSub['startDate'] as DateTime?;
          if (startDate != null && startDate.year > 2000) {
            matchedSub.startDate = startDate;
          }
          matched++;
        }
      }

      await AppStore.save();
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تم استيراد $matched سجل من أصل ${imported.length}'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تعذر استيراد ملف Excel: $e')));
    }
  }

  Future<void> _openReceipt(Subscriber s, {InvoiceRecord? invoice}) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReceiptScreen(subscriber: s, invoice: invoice),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final q = _debtQuery.trim().toLowerCase();
    final green = const Color(0xFF2E7D32);
    final greenSoft = const Color(0xFFD8F3DC);
    final debtorsCount = AppStore.subscribers
        .where((s) => s.remaining > 0.0001)
        .length;

    final debts =
        AppStore.subscribers.where((s) {
          final matchesSearch =
              q.isEmpty ||
              s.name.toLowerCase().contains(q) ||
              s.user.toLowerCase().contains(q) ||
              s.phone.contains(q) ||
              s.type.toLowerCase().contains(q) ||
              s.packageDisplay.toLowerCase().contains(q) ||
              _sasProfile(s).toLowerCase().contains(q);
          return matchesSearch && s.remaining > 0.0001;
        }).toList()..sort(
          (a, b) => a.name.trim().toLowerCase().compareTo(
            b.name.trim().toLowerCase(),
          ),
        );

    final sortedDebts = List<Subscriber>.from(debts);
    final debtSince = <Subscriber, DateTime>{
      for (final s in sortedDebts)
        s: AppStore.debtBreakdown(s).since ?? s.startDate,
    };
    sortedDebts.sort((a, b) {
      switch (_debtSortBy) {
        case 'oldest':
          return debtSince[a]!.compareTo(debtSince[b]!);
        case 'name':
          return a.name.trim().toLowerCase().compareTo(
            b.name.trim().toLowerCase(),
          );
        default:
          return b.remaining.compareTo(a.remaining);
      }
    });
    final totalRemaining = sortedDebts.fold<double>(
      0,
      (total, subscriber) => total + subscriber.remaining,
    );

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('الديون والحسابات'),
          backgroundColor: Colors.transparent,
          elevation: 0,
          flexibleSpace: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Color(0xFF2E7D32)),
              Image.asset(
                'assets/reference/NetAgent_Glossy_Green_3D.png',
                fit: BoxFit.cover,
                alignment: Alignment.center,
              ),
            ],
          ),
          // نقل الديون بين الحسابات عبر Excel للمدير فقط، حتى لا تُنقل بيانات
          // وكيل إلى حساب جديد يستفيد من الباقة المجانية.
          actions: [
            if (_isAdmin) ...[
              IconButton(
                tooltip: 'استيراد Excel',
                icon: const Icon(Icons.upload_file_rounded),
                onPressed: () => _importDebtExcel(sortedDebts),
              ),
              IconButton(
                tooltip: 'تصدير Excel',
                icon: const Icon(Icons.download_rounded),
                onPressed: () => _exportDebtExcel(sortedDebts),
              ),
            ],
          ],
        ),
        body: Scrollbar(
          controller: _verticalScrollController,
          thumbVisibility: true,
          child: ListView(
            controller: _verticalScrollController,
            padding: EdgeInsets.zero,
            children: [
              Container(
                margin: const EdgeInsets.fromLTRB(12, 16, 12, 12),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: const Color(0xFF12372A),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Wrap(
                  spacing: 24,
                  runSpacing: 14,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'نظرة عامة على الديون',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'إجمالي الدين',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          moneyText(totalRemaining),
                          style: const TextStyle(
                            color: Color(0xFFFFB4AB),
                            fontSize: 28,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                        ),
                      ),
                      child: Text(
                        '$debtorsCount مشترك مديون',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: TextField(
                  controller: _debtSearchC,
                  onChanged: (v) => setState(() => _debtQuery = v),
                  decoration: InputDecoration(
                    hintText: 'بحث بالاسم أو اليوزر أو الهاتف أو الباقة...',
                    prefixIcon: Icon(Icons.search_rounded, color: green),
                    suffixIcon: _debtQuery.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () {
                              _debtSearchC.clear();
                              setState(() => _debtQuery = '');
                            },
                            icon: Icon(Icons.close_rounded, color: green),
                          ),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(
                        color: green.withValues(alpha: 0.35),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(
                        color: green.withValues(alpha: 0.35),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: green, width: 2),
                    ),
                    isDense: true,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Row(
                  children:
                      const {
                        'largest': 'الأكبر',
                        'oldest': 'الأقدم',
                        'name': 'الاسم',
                      }.entries.map((sort) {
                        return Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: ChoiceChip(
                              label: SizedBox(
                                width: double.infinity,
                                child: Text(
                                  sort.value,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              selected: _debtSortBy == sort.key,
                              selectedColor: greenSoft,
                              checkmarkColor: green,
                              labelStyle: TextStyle(
                                color: _debtSortBy == sort.key ? green : null,
                              ),
                              onSelected: (_) =>
                                  setState(() => _debtSortBy = sort.key),
                            ),
                          ),
                        );
                      }).toList(),
                ),
              ),
              if (sortedDebts.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: const Center(child: Text('لا توجد ديون مطابقة')),
                )
              else
                ...sortedDebts.map(_debtCard),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openDebtSubscriber(Subscriber subscriber) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SubscriberDetailsScreen(
          subscriber: subscriber,
          onEditDebt: _editDebt,
          onAddDebtAmount: _addDebtAmount,
          onPartialDebtPayment: _partialPayment,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  String _debtDetails(Subscriber subscriber) {
    final breakdown = AppStore.debtBreakdown(subscriber);
    final days = DateTime.now()
        .difference(breakdown.since ?? subscriber.startDate)
        .inDays;
    final source = breakdown.hasSubscription && breakdown.hasPurchases
        ? 'اشتراك ومشتريات'
        : breakdown.hasPurchases
        ? 'مشتريات'
        : 'اشتراك';
    final age = days <= 0 ? 'اليوم' : 'منذ $days يوماً';
    return '${_sasProfile(subscriber)} • $age • $source';
  }

  Widget _debtCard(Subscriber subscriber) {
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => _openDebtSubscriber(subscriber),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          subscriber.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _debtDetails(subscriber),
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  moneyText(subscriber.remaining),
                  style: const TextStyle(
                    color: Color(0xFFC2413B),
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => _partialPayment(subscriber),
                  icon: const Icon(Icons.payments_rounded, size: 18),
                  label: const Text('تسديد'),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => _addManualEntry(subscriber),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('إضافة'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _sendReminder(subscriber),
                  icon: const Icon(Icons.notifications_active_rounded, size: 18),
                  label: const Text('تذكير'),
                ),
                IconButton(
                  tooltip: 'وصل',
                  onPressed: () => _openReceipt(subscriber),
                  icon: const Icon(Icons.print_rounded, color: Colors.blue),
                ),
                DebtOperationsMenu(
                  subscriber: subscriber,
                  onEdit: _editDebt,
                  onAddAmount: _addManualEntry,
                  onPartialPayment: _partialPayment,
                  onCorrectCarriedDebt: _correctCarriedDebt,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _correctCarriedDebt(Subscriber subscriber) async {
    await recordCarriedDebtCorrection(context, subscriber);
    if (mounted) setState(() {});
  }

  Future<void> _addManualEntry(Subscriber subscriber) async {
    await recordManualEntry(context, subscriber);
    if (mounted) setState(() {});
  }
}
