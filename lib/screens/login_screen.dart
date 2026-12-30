import 'dart:async';

import 'package:flutter/material.dart';
import 'dashboard_screen.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models.dart';
import '../earthlink_mobile_service.dart';
import '../fiberx_service.dart';
import '../sas_project_national_service.dart';
import '../sas_sync_service.dart';
import '../services/app_startup.dart';
import '../services/login_help.dart';
import '../services/onboarding_gate.dart';
import '../services/payment_request_service.dart';
import '../services/trial_guard_service.dart';
import '../services/user_role_service.dart';
import '../theme/app_design.dart';
import 'sas_onboarding_screen.dart';

class LoginScreen extends StatefulWidget {
  final bool forceExpiredMode;
  final String expiredUid;
  final String expiredEmail;
  final String expiredName;
  final String expiredPhone;
  final String expiredRole;
  final String expiredGovernorate;
  final String expiredRegion;
  final String expiredAddress;

  const LoginScreen({
    super.key,
    this.forceExpiredMode = false,
    this.expiredUid = '',
    this.expiredEmail = '',
    this.expiredName = '',
    this.expiredPhone = '',
    this.expiredRole = 'agent',
    this.expiredGovernorate = '',
    this.expiredRegion = '',
    this.expiredAddress = '',
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _obscurePassword = true;
  bool _rememberMe = false;
  bool _isLoading = false;
  bool _isRenewActionBusy = false;
  ExpiredAccountData? _expiredAccount;
  Timer? _emailProbeDebounce;
  bool _pendingScreenOpening = false;

  /// أثناء فحص الجلسة المحفوظة تظهر شاشة انتظار بدل نموذج الدخول، فلا يظهر
  /// النموذج لحظة ثم يختفي عند الدخول التلقائي.
  bool _resuming = true;

  void _stopResuming() {
    if (mounted && _resuming) setState(() => _resuming = false);
  }

  static const String _rememberMeKey = LoginPrefs.rememberMe;
  static const String _savedEmailKey = LoginPrefs.savedEmail;
  static const String _lastSignedInEmailKey = LoginPrefs.lastSignedInEmail;

  @override
  void initState() {
    super.initState();
    _usernameController.addListener(_onEmailChanged);
    if (widget.forceExpiredMode && widget.expiredUid.trim().isNotEmpty) {
      _expiredAccount = ExpiredAccountData(
        uid: widget.expiredUid.trim(),
        email: widget.expiredEmail.trim().toLowerCase(),
        name: widget.expiredName.trim(),
        phone: widget.expiredPhone.trim(),
        role: widget.expiredRole.trim().isEmpty
            ? 'agent'
            : widget.expiredRole.trim(),
        governorate: widget.expiredGovernorate.trim(),
        region: widget.expiredRegion.trim(),
        address: widget.expiredAddress.trim(),
      );
      if (_expiredAccount!.email.isNotEmpty) {
        _usernameController.text = _expiredAccount!.email;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_expiredAccount != null) {
          _openPendingRenewalIfExists(account: _expiredAccount!);
        }
      });
    }
    _checkRememberMe();
  }

  void _onEmailChanged() {
    final email = _usernameController.text.trim().toLowerCase();
    if (_expiredAccount != null && email != _expiredAccount!.email) {
      if (mounted) setState(() => _expiredAccount = null);
    }
    _emailProbeDebounce?.cancel();
    if (email.isEmpty || !email.contains('@')) return;
    _emailProbeDebounce = Timer(const Duration(milliseconds: 450), () async {
      final info = await _findExpiredAccountByEmail(email);
      if (!mounted) return;
      final currentEmail = _usernameController.text.trim().toLowerCase();
      if (currentEmail != email) return;
      if (info != null) {
        setState(() => _expiredAccount = info);
      }
    });
  }

  Future<void> _checkRememberMe() async {
    try {
      await _checkSavedSession();
    } catch (e) {
      debugPrint('saved session check failed: $e');
      _stopResuming();
    }
  }

  Future<void> _checkSavedSession() async {
    final prefs = await SharedPreferences.getInstance();
    await AppStartup.ready;
    final rememberMe = prefs.getBool(_rememberMeKey) ?? false;
    final savedEmail = prefs.getString(_savedEmailKey) ?? '';
    final lastSignedInEmail = prefs.getString(_lastSignedInEmailKey) ?? '';
    final savedPassword = await loadSavedPassword(prefs);

    final preferredEmail = savedEmail.isNotEmpty
        ? savedEmail
        : lastSignedInEmail;
    if (preferredEmail.isNotEmpty) {
      _usernameController.text = preferredEmail;
    }
    _rememberMe = rememberMe;
    if (savedPassword != null) _passwordController.text = savedPassword;
    if (mounted) setState(() {});

    final withinGrace = LoginGrace.isFresh(prefs);
    if ((rememberMe || withinGrace) &&
        FirebaseAuth.instance.currentUser != null &&
        mounted) {
      await _loadAgentData();
      if (!mounted) return;
      await _openHomeForCurrentUser();
      // لم يُفتح شيء (حساب منتهٍ مثلاً): يظهر نموذج الدخول.
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
        _stopResuming();
      }
      return;
    }
    _stopResuming();

    if (preferredEmail.isNotEmpty && mounted) {
      final account = await _findExpiredAccountByEmail(preferredEmail);
      if (account != null && mounted) {
        setState(() => _expiredAccount = account);
        await _openPendingRenewalIfExists(account: account);
      }
    }
  }

  Future<void> _openHomeForCurrentUser() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final role = await UserRoleService.resolveRole(uid: uid);
    AppStore.refreshSubscriptionStatus();
    if (role == UserRoleService.agentRole && AppStore.isSubscriptionBlocked) {
      await _enforceExpiredAccessForCurrentSession();
      return;
    }
    // الباقة المجانية: لا دخول قبل ربط الساس وأول مزامنة ناجحة (لمرة واحدة).
    if (role == UserRoleService.agentRole &&
        await OnboardingGate.isTrialOnboardingRequired()) {
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const SasOnboardingScreen()),
      );
      return;
    }
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (context) =>
            DashboardScreen(isAgentMode: role == UserRoleService.agentRole),
      ),
    );
  }

  /// تحميل بيانات الوكيل من Firebase وبدء المزامنة
  Future<void> _loadAgentData() async {
    try {
      // إعادة تحميل البيانات من Firebase (إذا المستخدم مسجل)
      try {
        await AppStore.load().timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint('Agent data load did not finish: $e');
      }

      // المزامنة اللحظية تكمل التأكيد إذا تأخر التحميل الأول
      AppStore.startRealtimeSync();
      AppStore.startChatSync();

      // مزامنة SAS بالخلفية
      Future<void>(() async {
        await TrialGuardService.claimExistingPhone();
        try {
          final result = await SasSyncService.syncAll(
            perAccount: const Duration(seconds: 25),
          );
          if (result.accounts > 0 && !result.allFailed) {
            AppStore.lastSasSync = DateTime.now();
            await AppStore.save();
          }
        } catch (_) {
          // فشل المزامنة لا يمنع فتح التطبيق
        }
        // FTTH بعد SAS لا معه، حتى لا تتعارض كتابتهما على قائمة المشتركين.
        try {
          await SasProjectNationalService.syncSaved().timeout(
            const Duration(minutes: 3),
          );
        } catch (error) {
          debugPrint('[FTTH SAS] startup sync failed: $error');
        }
        // إيرثلنك بعدهما، لنفس السبب (كتابة متسلسلة على قائمة المشتركين).
        try {
          await EarthlinkMobileService.syncSaved().timeout(
            const Duration(minutes: 3),
          );
        } catch (error) {
          debugPrint('[Earthlink] startup sync failed: $error');
        }
        // فايبر اكس أخيراً، لنفس السبب (كتابة متسلسلة على قائمة المشتركين).
        try {
          await FiberXService.syncSaved().timeout(const Duration(minutes: 3));
        } catch (error) {
          debugPrint('[FiberX] startup sync failed: $error');
        }
      });
    } catch (e) {
      debugPrint('Agent data load error: $e');
    }
  }

  @override
  void dispose() {
    _emailProbeDebounce?.cancel();
    _usernameController.removeListener(_onEmailChanged);
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<ExpiredAccountData?> _findExpiredAccountByEmail(String email) async {
    final normalized = email.trim().toLowerCase();
    if (normalized.isEmpty) return null;

    final user = FirebaseAuth.instance.currentUser;
    if (user == null ||
        user.email?.trim().toLowerCase() != normalized ||
        user.uid == UserRoleService.trustedAdminUid) {
      return null;
    }

    final snapshot = await FirebaseDatabase.instance
        .ref('agents/${user.uid}')
        .get();
    if (snapshot.value is! Map) return null;
    final node = Map<String, dynamic>.from(snapshot.value as Map);
    final profile = node['profile'] is Map
        ? Map<String, dynamic>.from(node['profile'] as Map)
        : <String, dynamic>{};
    final subscription = node['subscription'] is Map
        ? Map<String, dynamic>.from(node['subscription'] as Map)
        : <String, dynamic>{};
    final status = (subscription['status'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final endDateRaw = subscription['endDate'];
    final endDate = endDateRaw is num
        ? DateTime.fromMillisecondsSinceEpoch(endDateRaw.toInt(), isUtc: true)
        : DateTime.tryParse((endDateRaw ?? '').toString().trim())?.toUtc();
    final now = DateTime.now().toUtc();
    final isActive =
        status == 'active' && endDate != null && endDate.isAfter(now);
    if (isActive) return null;

    return ExpiredAccountData(
      uid: user.uid,
      email: normalized,
      name: (profile['name'] ?? '').toString().trim(),
      phone: (profile['phone'] ?? '').toString().trim(),
      role: (profile['role'] ?? 'agent').toString().trim(),
      governorate: (profile['governorate'] ?? '').toString().trim(),
      region: (profile['region'] ?? '').toString().trim(),
      address: (profile['address'] ?? '').toString().trim(),
    );
  }

  Future<void> _enforceExpiredAccessForCurrentSession() async {
    final user = FirebaseAuth.instance.currentUser;
    final fallbackEmail = _usernameController.text.trim().toLowerCase();
    final expired = await _findExpiredAccountByEmail(
      (user?.email ?? fallbackEmail).trim().toLowerCase(),
    );
    await AppStore.clearForAccountSwitch(clearStorage: false);
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _expiredAccount = expired;
      if (_expiredAccount != null && _expiredAccount!.email.isNotEmpty) {
        _usernameController.text = _expiredAccount!.email;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('انتهى اشتراكك، يرجى تجديد الاشتراك.')),
    );
    if (_expiredAccount != null) {
      await _openPendingRenewalIfExists(account: _expiredAccount!);
    }
  }

  Future<void> _openPendingRenewalIfExists({
    required ExpiredAccountData account,
  }) async {
    if (!mounted || _pendingScreenOpening) return;
    _pendingScreenOpening = true;
    try {
      final latest =
          await PaymentRequestService.findLatestRenewalRequestForAccount(
            uid: account.uid,
            email: account.email,
          );
      if (!mounted || latest == null || !latest.isPending) return;
      _navigateToRenewalStatusScreen(
        account: account,
        successNotice:
            'تم إرسال طلب تجديد الاشتراك بنجاح.\nيرجى انتظار موافقة الإدارة.',
      );
    } finally {
      _pendingScreenOpening = false;
    }
  }

  void _navigateToRenewalStatusScreen({
    required ExpiredAccountData account,
    String? successNotice,
  }) {
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => RenewalRequestStatusScreen(
          account: account,
          successNotice: successNotice,
        ),
      ),
      (route) => false,
    );
  }

  Future<void> _submitRenewalRequest({
    required ExpiredAccountData account,
    required String selectedPlan,
    required String transferNumber,
    required XFile? receiptFile,
  }) async {
    if (!await _ensureRenewalAccountAuthenticated(context, account)) return;
    final pending =
        await PaymentRequestService.findLatestRenewalRequestForAccount(
          uid: account.uid,
          email: account.email,
        );
    if (pending != null && pending.isPending) {
      _navigateToRenewalStatusScreen(
        account: account,
        successNotice:
            'طلب التجديد الحالي قيد المراجعة.\nيرجى انتظار موافقة الإدارة.',
      );
      return;
    }

    final requestId = await PaymentRequestService.createRequest(
      uid: account.uid,
      phone: account.phone,
      email: account.email,
      agentName: account.name,
      governorate: account.governorate,
      region: account.region,
      address: account.address,
      selectedPlan: selectedPlan,
      amount: PaymentPlanCatalog.amount(selectedPlan),
      paymentMethod: 'Qi Card',
      transferNumber: transferNumber,
      isRenewal: true,
      renewalForUid: account.uid,
    );

    if (receiptFile != null && mounted) {
      await _attachReceiptWithRetry(context, requestId, receiptFile);
    }

    if (mounted) await _returnToLoginAfterRenewal(context);
  }

  Future<void> _openRenewSubscriptionFlow() async {
    final email = _usernameController.text.trim().toLowerCase();
    var account = _expiredAccount;
    if (account == null) {
      account = await _findExpiredAccountByEmail(email);
      if (account != null && mounted) {
        setState(() => _expiredAccount = account);
      }
    }
    if (account == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('هذا الحساب غير منتهي أو غير موجود.')),
      );
      return;
    }

    final pending =
        await PaymentRequestService.findLatestRenewalRequestForAccount(
          uid: account.uid,
          email: account.email,
        );
    if (pending != null && pending.isPending) {
      _navigateToRenewalStatusScreen(
        account: account,
        successNotice:
            'طلب التجديد الحالي قيد المراجعة.\nيرجى انتظار موافقة الإدارة.',
      );
      return;
    }

    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SubscriptionPlansScreen(
          renewalAccount: account,
          onRenewSubmit: (plan, transferNumber, receiptFile) async {
            await _submitRenewalRequest(
              account: account!,
              selectedPlan: plan,
              transferNumber: transferNumber,
              receiptFile: receiptFile,
            );
          },
        ),
      ),
    );
  }

  Future<void> _submitLogin() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() => _isLoading = true);

    try {
      final email = normalizeLoginEmail(_usernameController.text);
      final password = _passwordController.text;

      final credential = await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      final signedInUser = credential.user;
      if (signedInUser == null) {
        throw StateError(
          'Firebase Authentication did not return a signed-in user.',
        );
      }

      if (signedInUser.uid != UserRoleService.trustedAdminUid) {
        final profileSnapshot = await FirebaseDatabase.instance
            .ref('agents/${signedInUser.uid}/profile')
            .get();
        final profile = profileSnapshot.value is Map
            ? Map<String, dynamic>.from(profileSnapshot.value as Map)
            : <String, dynamic>{};
        if ((profile['role'] ?? '').toString() != UserRoleService.agentRole) {
          await FirebaseAuth.instance.signOut();
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('حسابك بانتظار موافقة الإدارة قبل تسجيل الدخول.'),
            ),
          );
          return;
        }
      }

      final expired = await _findExpiredAccountByEmail(email);
      if (expired != null) {
        if (mounted) {
          setState(() => _expiredAccount = expired);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('انتهى اشتراكك، يرجى تجديد الاشتراك.'),
            ),
          );
          await _enforceExpiredAccessForCurrentSession();
        }
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      await saveLoginPreferences(
        prefs,
        email: email,
        password: password,
        remember: _rememberMe,
      );

      // تحميل بيانات الوكيل بعد تسجيل الدخول
      await _loadAgentData();

      if (!mounted) return;
      await _openHomeForCurrentUser();
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(loginErrorMessage(e))));
    } catch (e) {
      // قراءة ملف الوكيل بعد الدخول قد تفشل (إنترنت ضعيف)، فلا يبقى الوكيل
      // داخلاً نصف دخول دون رسالة.
      debugPrint('login failed after sign-in: $e');
      try {
        await FirebaseAuth.instance.signOut();
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تعذر إكمال الدخول، تأكد من الإنترنت وأعد المحاولة'),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    if (_resuming) {
      return const Scaffold(
        key: ValueKey('login-resuming'),
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                const Color(0xFFE7F4EE).withValues(alpha: 0.85),
                colorScheme.surface,
              ],
            ),
          ),
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 24,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 430),
                  child: Card(
                    elevation: 0,
                    color: colorScheme.surface,
                    surfaceTintColor: colorScheme.surfaceTint,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 86,
                              height: 86,
                              decoration: BoxDecoration(
                                color: const Color(0xFFD8F3DC),
                                borderRadius: BorderRadius.circular(28),
                              ),
                              child: Icon(
                                Icons.router_rounded,
                                size: 40,
                                color: AppColors.emerald,
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              'وكيل نت',
                              style: textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: colorScheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'إدارة مشتركي الإنترنت',
                              style: textTheme.bodyLarge?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 28),
                            TextFormField(
                              controller: _usernameController,
                              keyboardType: TextInputType.emailAddress,
                              textDirection: TextDirection.ltr,
                              autocorrect: false,
                              enableSuggestions: false,
                              autofillHints: const [AutofillHints.email],
                              decoration: InputDecoration(
                                labelText: 'البريد الإلكتروني',
                                hintText: 'name@gmail.com',
                                errorMaxLines: 3,
                                prefixIcon: const Icon(
                                  Icons.email_rounded,
                                  color: AppColors.emerald,
                                ),
                                filled: true,
                                fillColor: colorScheme.surfaceContainerHighest
                                    .withValues(alpha: 0.45),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                    color: AppColors.mintSoft,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: const BorderSide(
                                    color: AppColors.emerald,
                                    width: 1.8,
                                  ),
                                ),
                              ),
                              validator: validateLoginEmail,
                            ),
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _passwordController,
                              obscureText: _obscurePassword,
                              // كلمة المرور حروف لاتينية: تُكتب من اليسار كالبريد.
                              textAlign: TextAlign.left,
                              textDirection: TextDirection.ltr,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: InputDecoration(
                                labelText: 'كلمة المرور',
                                hintText: 'أدخل كلمة المرور',
                                prefixIcon: const Icon(
                                  Icons.lock_rounded,
                                  color: AppColors.emerald,
                                ),
                                suffixIcon: IconButton(
                                  onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword,
                                  ),
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_rounded
                                        : Icons.visibility_off_rounded,
                                    color: AppColors.emerald,
                                  ),
                                ),
                                filled: true,
                                fillColor: colorScheme.surfaceContainerHighest
                                    .withValues(alpha: 0.45),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                    color: AppColors.mintSoft,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: const BorderSide(
                                    color: AppColors.emerald,
                                    width: 1.8,
                                  ),
                                ),
                              ),
                              validator: (value) {
                                if (value == null || value.isEmpty) {
                                  return 'يرجى إدخال كلمة المرور';
                                }
                                return null;
                              },
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Checkbox(
                                      value: _rememberMe,
                                      onChanged: (value) {
                                        setState(
                                          () => _rememberMe = value ?? false,
                                        );
                                        if (!(_rememberMe)) {
                                          SharedPreferences.getInstance().then((
                                            prefs,
                                          ) async {
                                            await prefs.setBool(
                                              _rememberMeKey,
                                              false,
                                            );
                                            await prefs.remove(_savedEmailKey);
                                            await forgetSavedPassword();
                                          });
                                        }
                                      },
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    Text('تذكرني', style: textTheme.bodyMedium),
                                  ],
                                ),
                                TextButton(
                                  onPressed: () => showForgotPasswordDialog(
                                    context,
                                    initialEmail: _usernameController.text,
                                  ),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                  ),
                                  child: const Text('نسيت كلمة المرور؟'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            if (_expiredAccount != null) ...[
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFEBEE),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: const Color(0xFFEF9A9A),
                                  ),
                                ),
                                child: const Text(
                                  'انتهى اشتراكك، يرجى تجديد الاشتراك.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Color(0xFFC62828),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                height: 56,
                                child: FilledButton.icon(
                                  onPressed: _isRenewActionBusy
                                      ? null
                                      : () async {
                                          setState(
                                            () => _isRenewActionBusy = true,
                                          );
                                          try {
                                            await _openRenewSubscriptionFlow();
                                          } finally {
                                            if (mounted) {
                                              setState(
                                                () =>
                                                    _isRenewActionBusy = false,
                                              );
                                            }
                                          }
                                        },
                                  style: FilledButton.styleFrom(
                                    backgroundColor: AppColors.emerald,
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                  ),
                                  icon: _isRenewActionBusy
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Icon(Icons.restart_alt_rounded),
                                  label: Text(
                                    _isRenewActionBusy
                                        ? 'يرجى الانتظار...'
                                        : 'تجديد الاشتراك',
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ] else
                              SizedBox(
                                width: double.infinity,
                                height: 56,
                                child: FilledButton(
                                  onPressed: _isLoading ? null : _submitLogin,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: AppColors.emerald,
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                  ),
                                  child: _isLoading
                                      ? const SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.5,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Text(
                                          'دخول',
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                ),
                              ),
                            const SizedBox(height: 10),
                            TextButton(
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (context) =>
                                        const SubscriptionPlansScreen(),
                                  ),
                                );
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.emerald,
                              ),
                              child: const Text('الاشتراك وإنشاء الحساب'),
                            ),
                            TextButton.icon(
                              onPressed: () async {
                                final opened = await launchUrl(
                                  supportWhatsappUri(),
                                  mode: LaunchMode.externalApplication,
                                ).catchError((_) => false);
                                if (!opened && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'تعذر فتح واتساب، راسل الدعم على '
                                        '$supportWhatsappPhone',
                                      ),
                                    ),
                                  );
                                }
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF1E9E55),
                              ),
                              icon: const Icon(Icons.chat_rounded, size: 18),
                              label: const Text('مشكلة بالدخول؟ راسل الدعم'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RegisterScreen extends StatefulWidget {
  final String selectedPlan;
  final String transferNumber;
  final XFile? receiptFile;
  const RegisterScreen({
    super.key,
    required this.selectedPlan,
    required this.transferNumber,
    this.receiptFile,
  });

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _fullNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _isLoading = false;
  late String _selectedPlan;
  late String _transferNumber;
  XFile? _receiptFile;

  @override
  void initState() {
    super.initState();
    _selectedPlan = PaymentPlanCatalog.normalize(widget.selectedPlan);
    _transferNumber = widget.transferNumber;
    _receiptFile = widget.receiptFile;
  }

  Future<User> _getRegistrationUser({
    required String email,
    required String password,
  }) async {
    final auth = FirebaseAuth.instance;
    final currentUser = auth.currentUser;
    if (currentUser != null) {
      if (currentUser.email?.trim().toLowerCase() == email) return currentUser;
      // جلسة قديمة لحساب آخر بقيت على الجهاز (دخول سابق أو محاولة لم تكتمل).
      // شاشة الاشتراك لا تتيح تسجيل الخروج، فتُنهى هنا قبل إنشاء الحساب الجديد.
      await AppStore.clearForAccountSwitch(clearStorage: false);
      await auth.signOut();
    }

    try {
      final credential = await auth.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw StateError('تعذر إنشاء الحساب، حاول مرة أخرى');
      }
      return user;
    } on FirebaseAuthException catch (error) {
      if (error.code != 'email-already-in-use') rethrow;
      // حساب دخول سابق بالبريد نفسه (مثل وكيل حذفت الإدارة بياناته): لا يُدخل
      // إلا بكلمة مروره القديمة، فتوضّح الرسالة ذلك بدل «تعذر الاتصال».
      final UserCredential credential;
      try {
        credential = await auth.signInWithEmailAndPassword(
          email: email,
          password: password,
        );
      } on FirebaseAuthException catch (signInError) {
        throw StateError(
          registrationErrorMessage(signInError, emailExisted: true),
        );
      }
      final user = credential.user;
      if (user == null || user.email?.trim().toLowerCase() != email) {
        await auth.signOut();
        throw StateError('تعذر التحقق من هذا الحساب');
      }
      return user;
    }
  }

  Future<void> _submitPaidSubscriptionRequest() async {
    final problem = validateRegistration(
      name: _fullNameController.text,
      phone: _phoneController.text,
      email: _emailController.text,
      password: _passwordController.text,
      confirm: _confirmPasswordController.text,
    );
    if (problem != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(problem)));
      return;
    }

    setState(() => _isLoading = true);

    try {
      final email = normalizeLoginEmail(_emailController.text);
      final user = await _getRegistrationUser(
        email: email,
        password: _passwordController.text,
      );

      final String notice;
      final openRequest = await PaymentRequestService.findOpenRequest(user.uid);
      if (openRequest != null) {
        if (!openRequest.hasReceipt && _receiptFile != null && mounted) {
          await _attachReceiptWithRetry(
            context,
            openRequest.requestId,
            _receiptFile!,
          );
        }
        notice =
            'لديك طلب اشتراك قيد المراجعة، لذلك لم يُرسل طلب جديد. يرجى انتظار موافقة الإدارة.';
      } else if (_selectedPlan == PaymentPlanCatalog.free15Days) {
        await PaymentRequestService.activateFreeTrial(
          agentName: _fullNameController.text.trim(),
          phone: _phoneController.text.trim(),
        );
        notice =
            'تم تفعيل الباقة المجانية لمدة 15 يوماً. يمكنك تسجيل الدخول الآن.';
      } else {
        final requestId = await PaymentRequestService.createRequest(
          uid: user.uid,
          phone: _phoneController.text.trim(),
          email: email,
          agentName: _fullNameController.text.trim(),
          selectedPlan: _selectedPlan,
          amount: PaymentPlanCatalog.amount(_selectedPlan),
          paymentMethod: 'Qi Card',
          transferNumber: _transferNumber,
        );

        if (_receiptFile != null && mounted) {
          await _attachReceiptWithRetry(context, requestId, _receiptFile!);
        }
        notice =
            'تم إرسال طلب الاشتراك بنجاح، وهو الآن بانتظار موافقة الإدارة.';
      }
      await FirebaseAuth.instance.signOut();

      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            content: Text(notice),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('موافق'),
              ),
            ],
          ),
        ),
      );

      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'فشل إرسال الطلب: ${e is FirebaseAuthException ? registrationErrorMessage(e) : errorText(e)}',
          ),
          duration: const Duration(seconds: 8),
        ),
      );
    } finally {
      if (mounted && _isLoading) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  String _planLabel(String value) {
    switch (value.trim()) {
      case 'trial':
      case 'free_15_days':
        return 'تجريبي 15 يوم';
      case '3m':
      case 'three_months':
        return '3 أشهر';
      case '6m':
      case 'six_months':
        return '6 أشهر';
      case '1y':
      case 'one_year':
        return 'سنة';
      default:
        return 'تجريبي 15 يوم';
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        appBar: AppBar(
          title: const Text('إنشاء حساب الاشتراك'),
          centerTitle: true,
          elevation: 0,
          backgroundColor: Colors.transparent,
          foregroundColor: colorScheme.onSurface,
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 500),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        gradient: LinearGradient(
                          colors: [const Color(0xFF1E88E5), AppColors.emerald],
                          begin: Alignment.topRight,
                          end: Alignment.bottomLeft,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const Icon(
                              Icons.person_add_alt_1_rounded,
                              color: Colors.white,
                              size: 24,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'إنشاء حساب الاشتراك',
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'بعد اختيار الباقة، أدخل بياناتك ثم أرسل طلب الاشتراك للمراجعة.',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.9),
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    _sectionCard(
                      title: 'المعلومات الشخصية',
                      icon: Icons.person_rounded,
                      child: Column(
                        children: [
                          _styledField(
                            controller: _fullNameController,
                            label: 'الاسم الكامل',
                            icon: Icons.person_rounded,
                          ),
                          const SizedBox(height: 12),
                          _styledField(
                            controller: _phoneController,
                            label: 'رقم الموبايل',
                            icon: Icons.phone_android_rounded,
                            keyboardType: TextInputType.phone,
                          ),
                          const SizedBox(height: 12),
                          _styledField(
                            controller: _emailController,
                            label: 'البريد الإلكتروني',
                            icon: Icons.email_rounded,
                            keyboardType: TextInputType.emailAddress,
                            latin: true,
                          ),
                          const SizedBox(height: 12),
                          _styledField(
                            controller: _passwordController,
                            label: 'كلمة المرور',
                            icon: Icons.lock_rounded,
                            obscureText: true,
                            latin: true,
                          ),
                          const SizedBox(height: 12),
                          _styledField(
                            controller: _confirmPasswordController,
                            label: 'تأكيد كلمة المرور',
                            icon: Icons.lock_reset_rounded,
                            obscureText: true,
                            latin: true,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE7F4EE),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFFC8E6C9)),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.payment_rounded,
                            color: AppColors.emerald,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'الباقة المختارة: ${_planLabel(_selectedPlan)}',
                              style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: () {
                        Navigator.pushReplacement(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const SubscriptionPlansScreen(),
                          ),
                        );
                      },
                      child: const Text('تغيير الباقة'),
                    ),
                    const SizedBox(height: 20),
                    SizedBox(
                      width: double.infinity,
                      height: 56,
                      child: FilledButton.icon(
                        onPressed: _isLoading
                            ? null
                            : _submitPaidSubscriptionRequest,
                        icon: _isLoading
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.send_rounded),
                        label: Text(
                          _isLoading ? 'جاري الإرسال...' : 'إرسال طلب الاشتراك',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.emerald,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required Widget child,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: colorScheme.primary, size: 20),
              ),
              const SizedBox(width: 10),
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: colorScheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _styledField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    bool obscureText = false,
    TextInputType keyboardType = TextInputType.text,
    bool latin = false,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscureText,
      keyboardType: keyboardType,
      // البريد يُكتب من اليسار وبلا تصحيح تلقائي حتى لا تغيّره لوحة المفاتيح.
      textDirection: latin ? TextDirection.ltr : null,
      autocorrect: !latin,
      enableSuggestions: !latin,
      textAlign: latin ? TextAlign.left : TextAlign.right,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        filled: true,
        fillColor: Theme.of(context).colorScheme.surfaceContainerHighest,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0xFFE5EAF0)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.emerald, width: 1.4),
        ),
      ),
    );
  }
}

class ExpiredAccountData {
  ExpiredAccountData({
    required this.uid,
    required this.email,
    required this.name,
    required this.phone,
    required this.role,
    required this.governorate,
    required this.region,
    required this.address,
  });

  final String uid;
  final String email;
  final String name;
  final String phone;
  final String role;
  final String governorate;
  final String region;
  final String address;
}

/// الوكيل المنتهي لا يستطيع فعل شيء حتى تُقبل طلبه، فيعود إلى تسجيل الدخول.
Future<void> _returnToLoginAfterRenewal(BuildContext context) async {
  await FirebaseAuth.instance.signOut();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        content: const Text(
          'تم إرسال طلب تجديد الاشتراك بنجاح، وهو الآن بانتظار موافقة الإدارة.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('موافق'),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted) return;
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const LoginScreen()),
    (route) => false,
  );
}

/// الطلب مسجل مسبقاً، فلا تُفقد بياناته إذا اختار الوكيل المتابعة دون وصل.
Future<void> _attachReceiptWithRetry(
  BuildContext context,
  String requestId,
  XFile file,
) async {
  while (context.mounted) {
    final attached = await PaymentRequestService.attachReceipt(
      requestId: requestId,
      file: file,
    );
    if (attached || !context.mounted) return;
    final retry = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('لم يُرفع الوصل'),
          content: const Text(
            'وصل طلبك إلى الإدارة دون صورة الوصل. '
            'تأكد من الإنترنت وأعد المحاولة.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('متابعة دون وصل'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      ),
    );
    if (retry != true) return;
  }
}

Future<bool> _ensureRenewalAccountAuthenticated(
  BuildContext context,
  ExpiredAccountData account,
) async {
  final currentUser = FirebaseAuth.instance.currentUser;
  if (currentUser?.uid == account.uid) return true;
  if (currentUser != null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('سجّل الخروج من الحساب الحالي قبل طلب تجديد حساب آخر.'),
      ),
    );
    return false;
  }

  final passwordController = TextEditingController();
  final password = await showDialog<String>(
    context: context,
    builder: (dialogContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تأكيد ملكية الحساب'),
        content: TextField(
          controller: passwordController,
          obscureText: true,
          autofocus: true,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
          decoration: const InputDecoration(
            labelText: 'كلمة مرور الحساب',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(passwordController.text),
            child: const Text('متابعة'),
          ),
        ],
      ),
    ),
  );
  passwordController.dispose();
  if (password == null || password.isEmpty) return false;

  try {
    final credential = await FirebaseAuth.instance.signInWithEmailAndPassword(
      email: account.email,
      password: password,
    );
    if (credential.user?.uid == account.uid) return true;
    await FirebaseAuth.instance.signOut();
    throw StateError('الحساب لا يطابق حساب التجديد');
  } on FirebaseAuthException catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'تعذر التحقق من الحساب: ${error.message ?? error.code}',
          ),
        ),
      );
    }
    return false;
  }
}

class RenewalRequestStatusScreen extends StatefulWidget {
  const RenewalRequestStatusScreen({
    super.key,
    required this.account,
    this.successNotice,
    this.fromDashboard = false,
  });

  final ExpiredAccountData account;
  final String? successNotice;

  /// الوكيل داخل التطبيق: طلب قديم مقبول لا يعيده إلى تسجيل الدخول.
  final bool fromDashboard;

  @override
  State<RenewalRequestStatusScreen> createState() =>
      _RenewalRequestStatusScreenState();
}

class _RenewalRequestStatusScreenState
    extends State<RenewalRequestStatusScreen> {
  bool _navigatedAfterApproval = false;
  bool _isSubmittingNew = false;

  Future<void> _submitNewRenewalRequest({
    required String selectedPlan,
    required String transferNumber,
    required XFile? receiptFile,
  }) async {
    if (!await _ensureRenewalAccountAuthenticated(context, widget.account)) {
      return;
    }
    final pending =
        await PaymentRequestService.findLatestRenewalRequestForAccount(
          uid: widget.account.uid,
          email: widget.account.email,
        );
    if (pending != null && pending.isPending) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('يوجد طلب تجديد قيد المراجعة بالفعل.')),
      );
      return;
    }

    final requestId = await PaymentRequestService.createRequest(
      uid: widget.account.uid,
      phone: widget.account.phone,
      email: widget.account.email,
      agentName: widget.account.name,
      governorate: widget.account.governorate,
      region: widget.account.region,
      address: widget.account.address,
      selectedPlan: selectedPlan,
      amount: PaymentPlanCatalog.amount(selectedPlan),
      paymentMethod: 'Qi Card',
      transferNumber: transferNumber,
      isRenewal: true,
      renewalForUid: widget.account.uid,
    );

    if (receiptFile != null && mounted) {
      await _attachReceiptWithRetry(context, requestId, receiptFile);
    }

    if (!mounted) return;
    if (!widget.fromDashboard) {
      await _returnToLoginAfterRenewal(context);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'تم إرسال طلب تجديد الاشتراك بنجاح. يرجى انتظار موافقة الإدارة.',
        ),
      ),
    );
    setState(() {});
  }

  void _openNewRenewalFlow() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SubscriptionPlansScreen(
          renewalAccount: widget.account,
          onRenewSubmit: (plan, transferNumber, receiptFile) async {
            await _submitNewRenewalRequest(
              selectedPlan: plan,
              transferNumber: transferNumber,
              receiptFile: receiptFile,
            );
            if (mounted && widget.fromDashboard) {
              Navigator.of(context).pop();
            }
          },
        ),
      ),
    );
  }

  void _handleApprovedOnce() {
    if (_navigatedAfterApproval || !mounted) return;
    _navigatedAfterApproval = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تمت الموافقة على تجديد اشتراكك. يمكنك تسجيل الدخول الآن.',
          ),
        ),
      );
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('حالة طلب التجديد'),
          centerTitle: true,
        ),
        body: StreamBuilder<RenewalRequestState?>(
          stream: PaymentRequestService.watchLatestRenewalRequestForAccount(
            uid: widget.account.uid,
            email: widget.account.email,
          ),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            final state = snapshot.data;
            final isPending = state?.isPending ?? false;
            final isRejected = state?.isRejected ?? false;
            final rejectedReason = (state?.rejectionReason ?? '').trim();
            if (state?.isApproved == true && !widget.fromDashboard) {
              _handleApprovedOnce();
            }

            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Card(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Icon(
                            isPending
                                ? Icons.hourglass_top_rounded
                                : (isRejected
                                      ? Icons.cancel_rounded
                                      : Icons.info_rounded),
                            size: 58,
                            color: isPending
                                ? const Color(0xFF1565C0)
                                : (isRejected
                                      ? const Color(0xFFC62828)
                                      : colorScheme.primary),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            isPending
                                ? 'تم إرسال طلب تجديد الاشتراك بنجاح.'
                                : (isRejected
                                      ? 'تم رفض طلب التجديد.'
                                      : 'لا يوجد طلب تجديد قيد المراجعة حالياً.'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            isPending
                                ? 'يرجى انتظار موافقة الإدارة.'
                                : (isRejected
                                      ? (rejectedReason.isEmpty
                                            ? 'يمكنك إرسال طلب جديد.'
                                            : 'سبب الرفض: $rejectedReason')
                                      : 'يمكنك إرسال طلب تجديد جديد.'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (widget.successNotice != null &&
                              widget.successNotice!.trim().isNotEmpty &&
                              isPending) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE7F4EE),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: const Color(0xFFA5D6A7),
                                ),
                              ),
                              child: Text(
                                widget.successNotice!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.emerald,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 18),
                          FilledButton.icon(
                            onPressed: isPending || _isSubmittingNew
                                ? null
                                : () async {
                                    setState(() => _isSubmittingNew = true);
                                    try {
                                      _openNewRenewalFlow();
                                    } finally {
                                      if (mounted) {
                                        setState(
                                          () => _isSubmittingNew = false,
                                        );
                                      }
                                    }
                                  },
                            icon: _isSubmittingNew
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.restart_alt_rounded),
                            label: Text(
                              isPending ? 'بانتظار الموافقة' : 'إرسال طلب جديد',
                            ),
                          ),
                          if (!widget.fromDashboard) ...[
                            const SizedBox(height: 8),
                            OutlinedButton(
                              onPressed: () {
                                Navigator.of(context).pushAndRemoveUntil(
                                  MaterialPageRoute(
                                    builder: (_) => LoginScreen(
                                      forceExpiredMode: true,
                                      expiredUid: widget.account.uid,
                                      expiredEmail: widget.account.email,
                                      expiredName: widget.account.name,
                                      expiredPhone: widget.account.phone,
                                      expiredRole: widget.account.role,
                                      expiredGovernorate:
                                          widget.account.governorate,
                                      expiredRegion: widget.account.region,
                                      expiredAddress: widget.account.address,
                                    ),
                                  ),
                                  (route) => false,
                                );
                              },
                              child: const Text('العودة إلى تسجيل الدخول'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class SubscriptionPlansScreen extends StatefulWidget {
  final ExpiredAccountData? renewalAccount;
  final Future<void> Function(
    String plan,
    String transferNumber,
    XFile? receiptFile,
  )?
  onRenewSubmit;

  const SubscriptionPlansScreen({
    super.key,
    this.renewalAccount,
    this.onRenewSubmit,
  });

  @override
  State<SubscriptionPlansScreen> createState() =>
      _SubscriptionPlansScreenState();
}

class _SubscriptionPlansScreenState extends State<SubscriptionPlansScreen> {
  late Future<void> _prices = PaymentPlanCatalog.loadPrices();

  String _planLabel(String value) {
    switch (PaymentPlanCatalog.normalize(value)) {
      case PaymentPlanCatalog.free15Days:
        return 'مجاني 15 يوم';
      case PaymentPlanCatalog.threeMonths:
        return '3 أشهر';
      case PaymentPlanCatalog.sixMonths:
        return '6 أشهر';
      case PaymentPlanCatalog.oneYear:
        return 'سنة';
      default:
        return 'مجاني 15 يوم';
    }
  }

  String _planPrice(String value) {
    final amount = PaymentPlanCatalog.amount(value);
    if (amount.isEmpty) return 'غير محدد';
    if (amount == 'مجاني') return amount;
    final grouped = amount.replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+$)'),
      (_) => ',',
    );
    return '$grouped دينار';
  }

  void _openRegistration(BuildContext context, String plan) {
    if (plan == PaymentPlanCatalog.free15Days) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              RegisterScreen(selectedPlan: plan, transferNumber: ''),
        ),
      );
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MasterAccountScreen(
          planLabel: _planLabel(plan),
          planPrice: _planPrice(plan),
          onContinue:
              ({required String transferNumber, XFile? receiptFile}) async {
                if (widget.renewalAccount != null &&
                    widget.onRenewSubmit != null) {
                  await widget.onRenewSubmit!(
                    plan,
                    transferNumber,
                    receiptFile,
                  );
                  return;
                }
                Navigator.pushReplacement(
                  context,
                  MaterialPageRoute(
                    builder: (_) => RegisterScreen(
                      selectedPlan: plan,
                      transferNumber: transferNumber,
                      receiptFile: receiptFile,
                    ),
                  ),
                );
              },
        ),
      ),
    );
  }

  Widget _planTile(
    BuildContext context, {
    required String plan,
    required String title,
    required String subtitle,
    required Color accent,
  }) {
    final price = _planPrice(plan);
    return InkWell(
      onTap: PaymentPlanCatalog.amount(plan).isEmpty
          ? null
          : () => _openRegistration(context, plan),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: accent.withValues(alpha: 0.25)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(Icons.workspace_premium_rounded, color: accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(
              price,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: accent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        appBar: AppBar(
          title: const Text('الاشتراكات'),
          centerTitle: true,
          elevation: 0,
          backgroundColor: Colors.transparent,
          foregroundColor: colorScheme.onSurface,
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 500),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        gradient: const LinearGradient(
                          colors: [Color(0xFF1E88E5), AppColors.emerald],
                          begin: Alignment.topRight,
                          end: Alignment.bottomLeft,
                        ),
                      ),
                      child: const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'اختر الباقة المناسبة',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'بعد اختيار الباقة تنتقل مباشرة إلى صفحة إنشاء الحساب.',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    FutureBuilder<void>(
                      future: _prices,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const Padding(
                            padding: EdgeInsets.all(24),
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (snapshot.hasError) ...[
                              const Text(
                                'تعذر جلب أسعار الباقات',
                                textAlign: TextAlign.center,
                              ),
                              TextButton(
                                onPressed: () => setState(
                                  () =>
                                      _prices = PaymentPlanCatalog.loadPrices(),
                                ),
                                child: const Text('إعادة المحاولة'),
                              ),
                            ],
                            // التجربة المجانية للحسابات الجديدة فقط.
                            if (widget.renewalAccount == null)
                              _planTile(
                                context,
                                plan: PaymentPlanCatalog.free15Days,
                                title: 'مجاني 15 يوم',
                                subtitle: 'تجربة أولية',
                                accent: AppColors.emerald,
                              ),
                            _planTile(
                              context,
                              plan: PaymentPlanCatalog.threeMonths,
                              title: '3 أشهر',
                              subtitle: 'اشتراك مدفوع',
                              accent: const Color(0xFF1565C0),
                            ),
                            _planTile(
                              context,
                              plan: PaymentPlanCatalog.sixMonths,
                              title: '6 أشهر',
                              subtitle: 'اشتراك مدفوع',
                              accent: const Color(0xFF00897B),
                            ),
                            _planTile(
                              context,
                              plan: PaymentPlanCatalog.oneYear,
                              title: 'سنة',
                              subtitle: 'اشتراك مدفوع',
                              accent: const Color(0xFF8E24AA),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MasterAccountScreen extends StatefulWidget {
  final String planLabel;
  final String planPrice;
  final Future<void> Function({
    required String transferNumber,
    XFile? receiptFile,
  })
  onContinue;

  const MasterAccountScreen({
    super.key,
    required this.planLabel,
    required this.planPrice,
    required this.onContinue,
  });

  @override
  State<MasterAccountScreen> createState() => _MasterAccountScreenState();
}

class _MasterAccountScreenState extends State<MasterAccountScreen> {
  final TextEditingController _transferController = TextEditingController();
  XFile? _receiptFile;
  bool _isSubmitting = false;
  final ImagePicker _picker = ImagePicker();

  @override
  void dispose() {
    _transferController.dispose();
    super.dispose();
  }

  Future<void> _pickReceipt() async {
    final file = await _picker.pickImage(source: ImageSource.gallery);
    if (file != null) {
      setState(() => _receiptFile = file);
    }
  }

  Future<void> _handleContinue() async {
    if (_transferController.text.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('يرجى إدخال رقم التحويل')));
      return;
    }
    if (PaymentRequestService.receiptUploadsEnabled && _receiptFile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('يرجى إرفاق صورة وصل الدفع')),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      await widget.onContinue(
        transferNumber: _transferController.text.trim(),
        receiptFile: _receiptFile,
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        appBar: AppBar(
          title: const Text('حساب الماستر'),
          centerTitle: true,
          backgroundColor: Colors.transparent,
          elevation: 0,
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        gradient: LinearGradient(
                          colors: [const Color(0xFF1565C0), AppColors.emerald],
                          begin: Alignment.topRight,
                          end: Alignment.bottomLeft,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08),
                            blurRadius: 14,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 50,
                                height: 50,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(15),
                                ),
                                child: const Icon(
                                  Icons.account_balance_wallet_rounded,
                                  color: Colors.white,
                                  size: 25,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'إكمال الاشتراك المدفوع',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.white,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'إرسال بيانات الدفع لمراجعة الإدارة',
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: 0.9,
                                        ),
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.security_rounded,
                                  color: Colors.white,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'لن يتم إنشاء الحساب أو تفعيل الاشتراك إلا بعد موافقة المدير.',
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                        alpha: 0.94,
                                      ),
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colorScheme.surface,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.04),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'تفاصيل الباقة',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 12),
                          _infoRow(title: 'الباقة', value: widget.planLabel),
                          _infoRow(title: 'السعر', value: widget.planPrice),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: colorScheme.outlineVariant,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.account_balance_wallet_rounded,
                                      color: Color(0xFF1565C0),
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'معلومات الدفع للماستر',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w800,
                                        color: colorScheme.onSurface,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'الطريقة: تحويل/ماستر',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                if (PaymentPlanCatalog.accountNumber.isNotEmpty)
                                  SelectableText(
                                    'رقم الحساب: ${PaymentPlanCatalog.accountNumber}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                if (PaymentPlanCatalog.cardNumber.isNotEmpty)
                                  SelectableText(
                                    'رقم البطاقة: ${PaymentPlanCatalog.cardNumber}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                const SizedBox(height: 4),
                                Text(
                                  'المبلغ المستحق: ${widget.planPrice}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'الحالة: pending حتى موافقة المدير',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer.withValues(
                                alpha: 0.35,
                              ),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.info_rounded,
                                  color: AppColors.emerald,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'سيتم إنشاء الحساب لأول مرة عند الموافقة فقط.',
                                    style: TextStyle(
                                      color: colorScheme.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: colorScheme.outlineVariant),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'معلومات الدفع',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: _transferController,
                            textAlign: TextAlign.right,
                            decoration: const InputDecoration(
                              labelText: 'رقم التحويل',
                              border: OutlineInputBorder(),
                              prefixIcon: Icon(
                                Icons.account_balance_wallet_rounded,
                              ),
                            ),
                          ),
                          if (PaymentRequestService.receiptUploadsEnabled) ...[
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: _pickReceipt,
                              icon: const Icon(Icons.attach_file_rounded),
                              label: Text(
                                _receiptFile == null
                                    ? 'إرفاق إيصال'
                                    : 'تم اختيار إيصال',
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(Icons.arrow_back_ios_new_rounded),
                            label: const Text('رجوع'),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _isSubmitting ? null : _handleContinue,
                            icon: _isSubmitting
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(
                                    Icons.check_circle_outline_rounded,
                                  ),
                            label: Text(
                              _isSubmitting ? 'جاري الإرسال...' : 'تأكيد الدفع',
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.emerald,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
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
  }

  Widget _infoRow({required String title, required String value}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          Text(
            value,
            style: const TextStyle(
              color: AppColors.emerald,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
