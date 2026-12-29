import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'sas_sync_service.dart';
import 'services/trial_guard_service.dart';

class SasProjectNationalSettings {
  const SasProjectNationalSettings({
    required this.username,
    required this.password,
    this.baseUrl = 'https://admin.ftth.iq',
    this.clientApp = '53d57a7f-3f89-4e9d-873b-3d071bc6dd9f',
    this.userRole = '0',
    this.accountId = '',
    this.label = '',
  });

  final String username;
  final String password;
  final String baseUrl;
  final String clientApp;
  final String userRole;

  /// فارغ للحساب الأساسي؛ للحسابات الإضافية معرّف ثابت يُحفظ على مشتركيها.
  final String accountId;
  final String label;

  bool get isPrimary => accountId.isEmpty;

  String get displayName => label.trim().isNotEmpty
      ? label.trim()
      : (isPrimary ? 'المشروع الوطني' : username);

  static const _baseUrlKey = 'ftth_sas_base_url';
  static const _usernameKey = 'ftth_sas_username';
  static const _passwordKey = 'ftth_sas_password';
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();

  /// تُحفظ في حساب الوكيل كما تُحفظ إعدادات SAS، فتبقى بعد إعادة التثبيت
  /// أو على جهاز آخر. المسار agents/{uid}/ftth_sas تسمح به قواعد Firebase.
  static DatabaseReference? _remoteRef() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null
        ? null
        : FirebaseDatabase.instance.ref('agents/$uid/ftth_sas');
  }

  /// يرجع false إن لم تكن في Firebase إعدادات كاملة.
  static Future<bool> _pullFromFirebase(SharedPreferences prefs) async {
    final ref = _remoteRef();
    if (ref == null) return true;
    final value = (await ref.get().timeout(const Duration(seconds: 5))).value;
    if (value is! Map) return false;
    final username = (value['username'] ?? '').toString().trim();
    if (username.isEmpty) return false;
    final baseUrl = (value['baseUrl'] ?? '').toString().trim();
    if (baseUrl.isNotEmpty) await prefs.setString(_baseUrlKey, baseUrl);
    await prefs.setString(_usernameKey, username);
    // كلمة مرور قديمة في السحابة تملأ الجهاز الجديد فقط، ولا تستبدل ما
    // أدخله الوكيل هنا. الجديدة لا تُرفع أصلاً.
    final password = (value['password'] ?? '').toString();
    if (password.isNotEmpty && (await _loadLocal(prefs)).password.isEmpty) {
      await _storePassword(prefs, password);
    }
    return true;
  }

  static Future<void> _storePassword(
    SharedPreferences prefs,
    String password,
  ) async {
    try {
      await _secureStorage.write(key: _passwordKey, value: password);
      await prefs.remove(_passwordKey);
    } catch (_) {
      await prefs.setString(_passwordKey, password);
    }
  }

  static Future<SasProjectNationalSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    var foundRemote = true;
    try {
      foundRemote = await _pullFromFirebase(prefs);
    } catch (error) {
      // بلا إنترنت تُستخدم النسخة المحفوظة على الجهاز.
      debugPrint('[FTTH SAS] settings pull failed: $error');
    }
    final settings = await _loadLocal(prefs);
    // إعدادات حُفظت على الجهاز قبل الحفظ في الحساب تُرفع مرة واحدة.
    if (!foundRemote && settings.isComplete) await settings.save();
    return settings;
  }

  static Future<SasProjectNationalSettings> _loadLocal(
    SharedPreferences prefs,
  ) async {
    String password = '';
    try {
      password = await _secureStorage.read(key: _passwordKey) ?? '';
    } catch (_) {
      password = prefs.getString(_passwordKey) ?? '';
    }
    return SasProjectNationalSettings(
      baseUrl: prefs.getString(_baseUrlKey) ?? 'https://admin.ftth.iq',
      username: prefs.getString(_usernameKey) ?? '',
      password: password,
    );
  }

  // ---- تعدّد حسابات FTTH: كلها على نفس admin.ftth.iq بتسجيلات دخول مختلفة ----
  // يحاكي نمط ساسات RADIUS الإضافية. الأساسي يبقى في مفاتيح ftth_sas_* القديمة.

  static const _extrasKey = 'ftth_sas_accounts';
  static String _extraPassKey(String id) => 'ftth_sas_extra_pass_$id';
  static String newAccountId() =>
      'ftth${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';

  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// أسماء الحسابات لعرضها على بطاقات المشتركين دون انتظار الشبكة.
  static final Map<String, String> labels = {};
  static void _rememberLabels(List<SasProjectNationalSettings> extras) {
    labels
      ..removeWhere((key, _) => key.isNotEmpty)
      ..addEntries(extras.map((a) => MapEntry(a.accountId, a.displayName)));
  }

  /// الأساسي (إن كان مربوطاً باليوزر) ثم الإضافية. قد يكون بعضها needsPassword
  /// (مربوط بلا كلمة مرور على هذا الجهاز)؛ المزامنة والرصيد يفلتران isComplete.
  static Future<List<SasProjectNationalSettings>> loadAll() async {
    final primary = await load();
    return [
      if (primary.username.trim().isNotEmpty) primary,
      ...await loadExtras(),
    ];
  }

  /// إعدادات الحساب الذي يتبعه المشترك (sasData['ftth_account']).
  static Future<SasProjectNationalSettings> forSubscriber(Subscriber s) =>
      forAccount('${s.sasData['ftth_account'] ?? ''}'.trim());

  static Future<SasProjectNationalSettings> forAccount(String accountId) async {
    if (accountId.trim().isEmpty) return load();
    for (final a in await loadExtras()) {
      if (a.accountId == accountId) return a;
    }
    // الحساب لم يعد مربوطاً: نرجع الأساسي حتى لا ينكسر تفعيل مشترك قديم.
    return load();
  }

  static Future<String> _readExtraPassword(
    SharedPreferences p,
    String id,
  ) async {
    try {
      final v = await _secureStorage.read(key: _extraPassKey(id));
      if (v != null && v.isNotEmpty) return v;
    } catch (_) {}
    return p.getString(_extraPassKey(id)) ?? '';
  }

  static Future<void> _writeExtraPassword(
    SharedPreferences p,
    String id,
    String password,
  ) async {
    try {
      await _secureStorage.write(key: _extraPassKey(id), value: password);
    } catch (_) {
      await p.setString(_extraPassKey(id), password);
    }
  }

  static SasProjectNationalSettings? _extraFrom(
    String id,
    dynamic value,
    String password,
  ) {
    if (value is! Map || id.trim().isEmpty) return null;
    final user = '${value['username'] ?? ''}'.trim();
    if (user.isEmpty) return null;
    final baseUrl = '${value['baseUrl'] ?? ''}'.trim();
    return SasProjectNationalSettings(
      accountId: id,
      label: '${value['label'] ?? ''}'.trim(),
      username: user,
      password: password,
      baseUrl: baseUrl.isNotEmpty ? baseUrl : 'https://admin.ftth.iq',
    );
  }

  /// الحسابات الإضافية: من Firebase إن أمكن، وإلا نسخة الجهاز.
  static Future<List<SasProjectNationalSettings>> loadExtras() async {
    final p = await SharedPreferences.getInstance();
    Map<String, dynamic> stored = {};
    try {
      final raw = p.getString(_extrasKey);
      if (raw != null) stored = Map<String, dynamic>.from(jsonDecode(raw));
    } catch (_) {}

    final uid = _uid;
    if (uid != null) {
      try {
        final snapshot = await FirebaseDatabase.instance
            .ref('agents/$uid/ftth_sas_accounts')
            .get()
            .timeout(const Duration(seconds: 5));
        final value = snapshot.value;
        if (value is Map) {
          final remote = <String, dynamic>{};
          for (final entry in value.entries) {
            if (entry.value is! Map) continue;
            final account = Map<String, dynamic>.from(entry.value as Map);
            final password = '${account.remove('password') ?? ''}';
            // نسخة السحابة القديمة تملأ الجهاز الجديد فقط، ولا تستبدل كلمة
            // مرور أدخلها الوكيل هنا.
            if (password.isNotEmpty &&
                (await _readExtraPassword(p, '${entry.key}')).isEmpty) {
              await _writeExtraPassword(p, '${entry.key}', password);
            }
            remote['${entry.key}'] = account;
          }
          stored = remote;
          await p.setString(_extrasKey, jsonEncode(stored));
        }
      } catch (e) {
        debugPrint('[FTTH SAS] extras pull failed (using device copy): $e');
      }
    }

    final result = <SasProjectNationalSettings>[];
    for (final entry in stored.entries) {
      final account = _extraFrom(
        entry.key,
        entry.value,
        await _readExtraPassword(p, entry.key),
      );
      if (account != null) result.add(account);
    }
    result.sort((a, b) => a.accountId.compareTo(b.accountId));
    _rememberLabels(result);
    return result;
  }

  Map<String, dynamic> _extraJson() => {
    'label': label.trim(),
    'username': username.trim(),
    'baseUrl': baseUrl.trim(),
  };

  /// يحفظ حساب FTTH إضافياً (كلمة المرور على الجهاز فقط).
  Future<void> saveExtra() async {
    if (isPrimary) throw StateError('هذا هو الحساب الأساسي');
    if (username.trim().isEmpty) throw StateError('أدخل يوزر حساب FTTH');
    final uid = _uid;
    if (uid != null) {
      await FirebaseDatabase.instance
          .ref('agents/$uid/ftth_sas_accounts/$accountId')
          .update({
            'label': label.trim(),
            'username': username.trim(),
            'baseUrl': baseUrl.trim(),
            'updatedAt': ServerValue.timestamp,
          })
          .timeout(const Duration(seconds: 8));
    }
    final p = await SharedPreferences.getInstance();
    Map<String, dynamic> stored = {};
    try {
      final raw = p.getString(_extrasKey);
      if (raw != null) stored = Map<String, dynamic>.from(jsonDecode(raw));
    } catch (_) {}
    stored[accountId] = _extraJson();
    await p.setString(_extrasKey, jsonEncode(stored));
    await _writeExtraPassword(p, accountId, password);
    labels[accountId] = displayName;
  }

  static Future<void> removeExtra(String accountId) async {
    if (accountId.trim().isEmpty) return;
    final uid = _uid;
    if (uid != null) {
      await FirebaseDatabase.instance
          .ref('agents/$uid/ftth_sas_accounts/$accountId')
          .remove()
          .timeout(const Duration(seconds: 8));
    }
    final p = await SharedPreferences.getInstance();
    try {
      final raw = p.getString(_extrasKey);
      if (raw != null) {
        final stored = Map<String, dynamic>.from(jsonDecode(raw))
          ..remove(accountId);
        await p.setString(_extrasKey, jsonEncode(stored));
      }
    } catch (_) {}
    try {
      await _secureStorage.delete(key: _extraPassKey(accountId));
    } catch (_) {}
    await p.remove(_extraPassKey(accountId));
    labels.remove(accountId);
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_baseUrlKey, baseUrl.trim());
    await prefs.setString(_usernameKey, username.trim());
    await _storePassword(prefs, password);
    try {
      // كلمة المرور على الجهاز فقط، في التخزين الآمن.
      await _remoteRef()
          ?.update({
            'baseUrl': baseUrl.trim(),
            'username': username.trim(),
            'updatedAt': ServerValue.timestamp,
          })
          .timeout(const Duration(seconds: 8));
    } catch (error) {
      debugPrint('[FTTH SAS] settings save to Firebase failed: $error');
    }
  }

  bool get isComplete => username.trim().isNotEmpty && password.isNotEmpty;

  /// الحساب مربوط لكن كلمة المرور لم تُدخل على هذا الجهاز.
  bool get needsPassword => username.trim().isNotEmpty && password.isEmpty;

  /// يفصل حساب المشروع الوطني: يمسح الإعدادات محلياً ومن Firebase.
  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_baseUrlKey);
    await prefs.remove(_usernameKey);
    await prefs.remove(_passwordKey);
    try {
      await _secureStorage.delete(key: _passwordKey);
    } catch (_) {}
    try {
      await _remoteRef()?.remove().timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  static const missingPasswordMessage =
      'أدخل كلمة مرور ساس المشروع الوطني على هذا الجهاز ثم احفظ. '
      'تُحفظ على الجهاز فقط.';
}

class SasProjectNationalData {
  const SasProjectNationalData({
    required this.customers,
    required this.subscriptions,
    required this.sessions,
  });

  final List<Map<String, dynamic>> customers;
  final List<Map<String, dynamic>> subscriptions;
  final List<Map<String, dynamic>> sessions;
}

class SasProjectNationalSyncResult {
  const SasProjectNationalSyncResult({
    required this.read,
    required this.added,
    required this.updated,
  });

  final int read;
  final int added;
  final int updated;
}

/// طرق الدفع التي يعرضها موقع FTTH عند تجديد الاشتراك.
enum FtthPaymentMethod {
  card('الماستر (بطاقة Tabadul)'),
  customerWallet('رصيد المشترك'),
  partnerWallet('رصيد الوكيل');

  const FtthPaymentMethod(this.label);
  final String label;

  /// جميع الطرق متاحة؛ حمولة رصيد الوكيل أُكِّدت من HAR الموقع (walletSource: Partner).
  bool get available => true;

  /// الدفع بالمحفظة يفعّل مباشرة، والبطاقة تنتظر إكمال الدفع خارج التطبيق.
  bool get waitsForPayment => this == FtthPaymentMethod.card;

  static FtthPaymentMethod? fromName(String? name) {
    for (final method in values) {
      if (method.name == name) return method;
    }
    return null;
  }
}

/// بيانات الاشتراك كما يقرؤها موقع FTTH قبل التجديد.
class FtthSubscriptionDetail {
  const FtthSubscriptionDetail({
    required this.subscriptionId,
    required this.customerId,
    required this.partnerId,
    required this.bundleId,
    required this.services,
    required this.commitmentPeriodValue,
    required this.expiresAt,
  });

  final String subscriptionId;
  final String customerId;
  final String partnerId;
  final String bundleId;
  final List<Map<String, String>> services;
  final int commitmentPeriodValue;
  final DateTime? expiresAt;

  bool get expired =>
      expiresAt == null || !expiresAt!.isAfter(DateTime.now().toUtc());

  /// الخطة الأساسية الحالية، وقد تكون خطة قديمة لم تعد تُباع مثل FIBER 40.
  String get basePlanId =>
      services
          .firstWhere(
            (s) => s['type'] == 'Base',
            orElse: () => const {},
          )['value']
          ?.toString() ??
      '';

  factory FtthSubscriptionDetail.fromModel(
    String subscriptionId,
    Map<String, dynamic> model,
  ) {
    String idOf(dynamic node) =>
        node is Map ? (node['id'] ?? '').toString().trim() : '';
    final applicable = model['applicableSubscription'];
    final variants = applicable is Map ? applicable['variants'] : null;
    final services = <Map<String, String>>[
      if (variants is List)
        for (final variant in variants.whereType<Map>())
          if (idOf(variant).isNotEmpty && variant['type'] is Map)
            {
              'value': idOf(variant),
              'type': (variant['type']['displayValue'] ?? '').toString(),
            },
    ];
    return FtthSubscriptionDetail(
      subscriptionId: subscriptionId,
      customerId: idOf(model['customer']),
      partnerId: idOf(model['partner']),
      bundleId: applicable is Map
          ? (applicable['bundleId'] ?? '').toString().trim()
          : '',
      services: services,
      commitmentPeriodValue:
          int.tryParse('${model['commitmentPeriodValue'] ?? ''}') ?? 1,
      expiresAt: SasProjectNationalService._parseDate(model['expiredAt']),
    );
  }
}

/// خطة يبيعها FTTH الآن، كما تعرضها خطوة اختيار الباقة في الموقع.
class FtthPlan {
  const FtthPlan({
    required this.basePlanId,
    required this.bundleId,
    required this.name,
    required this.speed,
    required this.vasIds,
  });

  final String basePlanId;
  final String bundleId;
  final String name;
  final String speed;

  /// الخدمات الإضافية المسموحة مع هذه الخطة لهذا الاشتراك.
  final Set<String> vasIds;

  String get label => speed.isEmpty ? name : '$name — $speed';

  static FtthPlan? fromJson(dynamic json) {
    if (json is! Map) return null;
    final id = (json['basePlanId'] ?? '').toString().trim();
    final bundleId = (json['bundleId'] ?? '').toString().trim();
    if (id.isEmpty || bundleId.isEmpty) return null;
    final variants = json['variants'];
    return FtthPlan(
      basePlanId: id,
      bundleId: bundleId,
      name: (json['planName'] ?? id).toString(),
      speed: (json['speed'] ?? '').toString(),
      vasIds: {
        if (variants is List)
          for (final v in variants.whereType<Map>())
            if (v['type'] is Map && v['type']['displayValue'] == 'Vas')
              (v['id'] ?? '').toString(),
      },
    );
  }
}

/// ما سيُطلب من FTTH: الخطة والخدمات وعدد الأشهر، وهل هو تجديد أم تغيير.
class FtthRenewalOrder {
  const FtthRenewalOrder({
    required this.bundleId,
    required this.basePlanId,
    required this.services,
    required this.commitmentPeriodValue,
    required this.renew,
  });

  final String bundleId;
  final String basePlanId;
  final List<Map<String, String>> services;
  final int commitmentPeriodValue;

  /// موقع FTTH يجدد بنفس الخطة إن سمح الاشتراك بالتجديد، وإلا يطلب "تغيير".
  final bool renew;

  String get planOperationType => renew ? 'Renew' : 'Change';

  factory FtthRenewalOrder.current(FtthSubscriptionDetail detail) =>
      FtthRenewalOrder(
        bundleId: detail.bundleId,
        basePlanId: detail.basePlanId,
        services: detail.services,
        commitmentPeriodValue: detail.commitmentPeriodValue,
        renew: true,
      );
}

/// ما يحتاجه الوكيل لاختيار الخطة والمدة وطريقة التفعيل.
class FtthActivationQuote {
  const FtthActivationQuote({
    required this.detail,
    required this.price,
    required this.partnerBalance,
    required this.customerBalance,
    this.selectedOrder,
    this.plans = const [],
    this.commitmentPeriods = const [],
    this.renewAllowed,
  });

  final FtthSubscriptionDetail detail;
  final double price;
  final double? partnerBalance;
  final double? customerBalance;

  /// الطلب الذي حُسب له السعر؛ null يعني الخطة الحالية كما هي.
  final FtthRenewalOrder? selectedOrder;
  final List<FtthPlan> plans;
  final List<int> commitmentPeriods;

  /// null حين تعذرت قراءة الإجراءات المسموحة من FTTH.
  final bool? renewAllowed;

  FtthRenewalOrder get order =>
      selectedOrder ?? FtthRenewalOrder.current(detail);

  /// الخطة الحالية إن كانت ما تزال تُباع، وإلا BASIC أو أول خطة متاحة.
  FtthPlan? get defaultPlan {
    for (final id in [detail.basePlanId, 'BASIC']) {
      for (final plan in plans) {
        if (plan.basePlanId == id) return plan;
      }
    }
    return plans.isEmpty ? null : plans.first;
  }

  bool get currentPlanSold =>
      plans.isEmpty || plans.any((p) => p.basePlanId == detail.basePlanId);

  int get defaultPeriod {
    if (commitmentPeriods.isEmpty ||
        commitmentPeriods.contains(detail.commitmentPeriodValue)) {
      return detail.commitmentPeriodValue;
    }
    return commitmentPeriods.contains(1) ? 1 : commitmentPeriods.first;
  }

  /// يبني الطلب كما يبنيه موقع FTTH: الخطة الأساسية ثم الخدمات الإضافية
  /// الحالية التي تسمح بها الخطة المختارة.
  FtthRenewalOrder orderFor(FtthPlan? plan, int months) {
    if (plan == null) {
      final current = FtthRenewalOrder.current(detail);
      return FtthRenewalOrder(
        bundleId: current.bundleId,
        basePlanId: current.basePlanId,
        services: current.services,
        commitmentPeriodValue: months,
        renew: renewAllowed != false,
      );
    }
    return FtthRenewalOrder(
      bundleId: plan.bundleId,
      basePlanId: plan.basePlanId,
      services: [
        {'value': plan.basePlanId, 'type': 'Base'},
        for (final service in detail.services)
          if (service['type'] == 'Vas' &&
              plan.vasIds.contains(service['value']))
            service,
      ],
      commitmentPeriodValue: months,
      // نفس الخطة تجديد ولو تغيّر عدد الأشهر، فيُمدَّد المشترك الفعّال بدل
      // أن تُستبدل خطته.
      renew:
          renewAllowed != false &&
          plan.basePlanId == detail.basePlanId &&
          plan.bundleId == detail.bundleId,
    );
  }

  FtthActivationQuote withOrder(FtthRenewalOrder order, double price) =>
      FtthActivationQuote(
        detail: detail,
        price: price,
        partnerBalance: partnerBalance,
        customerBalance: customerBalance,
        selectedOrder: order,
        plans: plans,
        commitmentPeriods: commitmentPeriods,
        renewAllowed: renewAllowed,
      );

  FtthActivationQuote withCustomerBalance(double? balance) =>
      FtthActivationQuote(
        detail: detail,
        price: price,
        partnerBalance: partnerBalance,
        customerBalance: balance,
        selectedOrder: selectedOrder,
        plans: plans,
        commitmentPeriods: commitmentPeriods,
        renewAllowed: renewAllowed,
      );

  double? balanceFor(FtthPaymentMethod method) => switch (method) {
    FtthPaymentMethod.card => null,
    FtthPaymentMethod.customerWallet => customerBalance,
    FtthPaymentMethod.partnerWallet => partnerBalance,
  };

  bool canUse(FtthPaymentMethod method) {
    if (!method.available) return false;
    final balance = balanceFor(method);
    return balance == null && method == FtthPaymentMethod.card ||
        balance != null && balance + 0.0001 >= price;
  }
}

class FtthActivationResult {
  const FtthActivationResult({
    required this.method,
    required this.paymentUrl,
    required this.orderNumber,
  });

  final FtthPaymentMethod method;
  final String paymentUrl;
  final String orderNumber;
}

/// طلب تجديد أُرسل ولم يتأكد تغيّر الاشتراك بعد، فلا يُرسل غيره حتى يُحسم.
class FtthPendingActivation {
  const FtthPendingActivation({
    required this.method,
    required this.price,
    required this.previousExpiresAt,
    required this.createdAt,
    this.paymentUrl = '',
    this.orderNumber = '',
  });

  final FtthPaymentMethod method;
  final double price;
  final DateTime? previousExpiresAt;
  final DateTime createdAt;
  final String paymentUrl;
  final String orderNumber;

  /// يتأكد التجديد حين يصبح تاريخ الانتهاء أبعد مما كان عند الإرسال.
  bool confirmedBy(FtthSubscriptionDetail detail) {
    final now = detail.expiresAt;
    if (now == null) return false;
    final before = previousExpiresAt;
    return before == null
        ? now.isAfter(createdAt.toUtc())
        : now.isAfter(before);
  }

  Map<String, dynamic> toJson() => {
    'method': method.name,
    'price': price,
    'previousExpiresAt': previousExpiresAt?.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'paymentUrl': paymentUrl,
    'orderNumber': orderNumber,
  };

  static FtthPendingActivation? fromJson(dynamic json) {
    if (json is! Map) return null;
    final method = FtthPaymentMethod.fromName(json['method']?.toString());
    final createdAt = SasProjectNationalService._parseDate(json['createdAt']);
    if (method == null || createdAt == null) return null;
    return FtthPendingActivation(
      method: method,
      price: SasProjectNationalService._asDouble(json['price']) ?? 0,
      previousExpiresAt: SasProjectNationalService._parseDate(
        json['previousExpiresAt'],
      ),
      createdAt: createdAt.toLocal(),
      paymentUrl: (json['paymentUrl'] ?? '').toString(),
      orderNumber: (json['orderNumber'] ?? '').toString(),
    );
  }
}

class SasProjectNationalService {
  SasProjectNationalService(this.settings, {http.Client? client})
    : _client = client ?? http.Client(),
      _baseUrl = _normalizeBaseUrl(settings.baseUrl);

  final SasProjectNationalSettings settings;
  final http.Client _client;
  final String _baseUrl;
  String? _accessToken;
  String? _refreshToken;

  void _log(String message) {
    debugPrint('[FTTH SAS] $message');
  }

  /// مفاتيح يكتبها التطبيق في sasData ولا تأتي من FTTH، فتبقى عند المزامنة.
  static const pendingActivationKey = 'ftth_pending_activation';
  static const localSasKeys = [
    pendingActivationKey,
    'local_activation_date',
    'activation_date',
  ];

  bool get isAuthenticated => _accessToken?.isNotEmpty == true;
  String? get accessToken => _accessToken;
  String? get refreshToken => _refreshToken;

  static String _normalizeBaseUrl(String value) {
    final normalized = value.trim().replaceFirst(RegExp(r'/+$'), '');
    if (normalized.isEmpty) {
      throw ArgumentError.value(value, 'baseUrl', 'Base URL cannot be empty');
    }
    final uri = Uri.parse(normalized);
    if (uri.scheme != 'https' || uri.host.isEmpty) {
      throw ArgumentError.value(
        value,
        'baseUrl',
        'Base URL must be an HTTPS URL',
      );
    }
    return normalized;
  }

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final cleanPath = path.startsWith('/') ? path : '/$path';
    return Uri.parse('$_baseUrl$cleanPath').replace(queryParameters: query);
  }

  Map<String, String> _headers({bool authenticated = true}) {
    return {
      'Accept': 'application/json, text/plain, */*',
      'X-Client-App': settings.clientApp,
      'X-User-Role': settings.userRole,
      if (authenticated && isAuthenticated)
        'Authorization': 'Bearer $_accessToken',
    };
  }

  /// المتصفح يرفض الطلب إذا لم يسمح موقع FTTH بقراءته من موقعنا (CORS).
  /// يظهر الخطأ عندها كخطأ اتصال بلا رمز حالة.
  static const webUnsupportedMessage =
      'المتصفح منع الاتصال بموقع FTTH. '
      'استخدم تطبيق أندرويد للمزامنة والتفعيل.';

  /// طلب كتابة قد يكون نُفّذ في FTTH ثم منع المتصفح قراءة رده.
  static const webUnreadableWriteMessage =
      'لم يستطع المتصفح قراءة رد FTTH، وقد تكون العملية نُفّذت. '
      'لا تُعد المحاولة قبل مزامنة FTTH والتأكد من حالة المشترك.';

  /// على الويب: خطأ الاتصال يعني غالباً منع المتصفح، فنشرح ذلك للوكيل.
  static Future<http.Response> _webGuard(
    Future<http.Response> Function() request, {
    required bool write,
  }) async {
    if (!kIsWeb) return request();
    try {
      return await request();
    } on http.ClientException {
      throw SasProjectNationalException(
        write ? webUnreadableWriteMessage : webUnsupportedMessage,
      );
    }
  }

  Future<void> login() async {
    if (settings.password.isEmpty) {
      throw const SasProjectNationalException(
        SasProjectNationalSettings.missingPasswordMessage,
      );
    }
    _log('login start: POST /api/auth/Contractor/token');
    final response = await _webGuard(
      write: false,
      () => _client
          .post(
            _uri('/api/auth/Contractor/token'),
            headers: {
              'Accept': 'application/json, text/plain, */*',
              'Content-Type': 'application/x-www-form-urlencoded',
              'X-Client-App': settings.clientApp,
              'X-User-Role': settings.userRole,
            },
            body: {
              'grant_type': 'password',
              'scope': 'openid profile',
              'client_id': '',
              'username': settings.username.trim(),
              'password': settings.password,
            },
          )
          .timeout(const Duration(seconds: 45)),
    );

    _log('login response: HTTP ${response.statusCode}');
    final data = _decodeObject(response, 'FTTH login');
    final accessToken = (data['access_token'] ?? data['token'] ?? '')
        .toString()
        .trim();
    if (accessToken.isEmpty) {
      throw SasProjectNationalException(
        'FTTH login response did not contain an access token',
        statusCode: response.statusCode,
      );
    }
    _accessToken = accessToken;
    _refreshToken = data['refresh_token']?.toString();
    _log('login success: access token received');
  }

  /// مزامنة بالإعدادات المحفوظة، تُستدعى عند فتح التطبيق. لا تفعل شيئاً إن
  /// لم تُضبط الإعدادات بعد.
  /// يزامن كل حسابات FTTH المربوطة (الأساسي + الإضافية). يجمع النتائج؛ وإن
  /// فشلت كلها يرمي آخر خطأ ليظهر للوكيل، وإلا يتجاوز الحساب الفاشل.
  static Future<SasProjectNationalSyncResult?> syncSaved() async {
    final usable = (await SasProjectNationalSettings.loadAll())
        .where((a) => a.isComplete)
        .toList();
    if (usable.isEmpty) return null;
    var read = 0, added = 0, updated = 0;
    var any = false;
    Object? lastError;
    for (final settings in usable) {
      final service = SasProjectNationalService(settings);
      try {
        final result = await service.syncSubscribers(
          data: await service.fetchSubscriberData(),
        );
        read += result.read;
        added += result.added;
        updated += result.updated;
        any = true;
      } catch (e) {
        lastError = e;
        debugPrint('[FTTH SAS] sync account "${settings.accountId}" failed: $e');
      } finally {
        service.dispose();
      }
    }
    if (!any) {
      if (lastError != null) throw lastError;
      return null;
    }
    return SasProjectNationalSyncResult(
      read: read,
      added: added,
      updated: updated,
    );
  }

  Future<SasProjectNationalData> fetchSubscriberData({
    int pageSize = 100,
  }) async {
    _log('sync start');
    final customers = await fetchCustomers(pageSize: pageSize);
    _log('customers loaded: ${customers.length}');
    final subscriptions = await fetchSubscriptions(pageSize: pageSize);
    _log('subscriptions loaded: ${subscriptions.length}');
    final sessions = await fetchSessions(pageSize: pageSize);
    _log('sessions loaded: ${sessions.length}');
    return SasProjectNationalData(
      customers: customers,
      subscriptions: subscriptions,
      sessions: sessions,
    );
  }

  Future<SasProjectNationalSyncResult> syncSubscribers({
    SasProjectNationalData? data,
  }) async {
    await TrialGuardService.ensureFtthAllowed(settings.username);
    final snapshot = data ?? await fetchSubscriberData();
    final customersById = <String, Map<String, dynamic>>{};
    for (final customer in snapshot.customers) {
      final self = customer['self'];
      if (self is Map && self['id'] != null) {
        customersById[self['id'].toString()] = customer;
      }
    }

    var added = 0;
    var updated = 0;
    for (final subscription in snapshot.subscriptions) {
      final customerRef = subscription['customer'];
      final customerId = customerRef is Map
          ? (customerRef['id'] ?? '').toString()
          : '';
      final customer = customersById[customerId] ?? const <String, dynamic>{};
      final primaryContact = customer['primaryContact'];
      final self = customer['self'];
      final customerName = customerRef is Map
          ? (customerRef['displayValue'] ?? '').toString()
          : '';
      final name = customerName.isNotEmpty
          ? customerName
          : self is Map
          ? (self['displayValue'] ?? '').toString()
          : '';
      final username = (subscription['username'] ?? '').toString().trim();
      final subscriptionId =
          (subscription['self'] is Map
                  ? subscription['self']['id']
                  : subscription['id'])
              ?.toString()
              .trim();
      final startDate = _parseDate(subscription['startedAt']) ?? DateTime.now();
      final endDate = _parseDate(subscription['expires']) ?? startDate;
      final bundle = subscription['bundle'];
      final type = bundle is Map
          ? (bundle['displayValue'] ?? bundle['id'] ?? '').toString()
          : '';
      final activeSession = subscription['activeSession'];
      final ip = activeSession is Map
          ? (activeSession['ipAddress'] ?? '').toString()
          : (subscription['ipAddress'] ?? '').toString();
      final online = subscription['hasActiveSession'] == true;
      final phone = primaryContact is Map
          ? (primaryContact['mobile'] ??
                    primaryContact['phone'] ??
                    primaryContact['secondaryPhone'] ??
                    '')
                .toString()
          : '';
      final user = username.isNotEmpty
          ? username
          : (customerId.isNotEmpty ? customerId : name);
      if (user.trim().isEmpty) continue;

      final sasData = <String, dynamic>{
        'provider': 'ساس المشروع الوطني',
        // أي حساب FTTH يتبعه هذا المشترك (فارغ = الأساسي)، لتوجيه التفعيل
        // والتمديد وقراءة المحفظة لكل حساب على حدة.
        'ftth_account': settings.accountId,
        'customer_id': customerId,
        'subscription_id': subscriptionId ?? '',
        'status': subscription['status'],
        'bundle': bundle,
        'startedAt': subscription['startedAt'],
        'expires': subscription['expires'],
        'activeSession': activeSession,
        'rawCustomer': customer,
        'rawSubscription': subscription,
      };
      final next = Subscriber(
        user: user,
        name: name,
        phone: phone,
        address: '',
        ip: ip,
        type: type,
        price: 0,
        startDate: startDate,
        endDate: endDate,
        active: subscription['status']?.toString().toLowerCase() == 'active',
        source: 'ftth',
        sasId: subscriptionId ?? customerId,
        sasOnline: online,
        sasData: sasData,
      );

      final index = AppStore.subscribers.indexWhere(
        (item) =>
            item.source == 'ftth' &&
            item.sasId.isNotEmpty &&
            item.sasId == next.sasId,
      );
      if (index < 0) {
        AppStore.subscribers.add(next);
        added++;
      } else {
        applyRemote(AppStore.subscribers[index], next);
        updated++;
      }
    }
    await AppStore.save();
    _log('app sync complete: added=$added updated=$updated');
    return SasProjectNationalSyncResult(
      read: snapshot.subscriptions.length,
      added: added,
      updated: updated,
    );
  }

  /// يطبّق اشتراك FTTH المجلوب على المشترك المحفوظ. يبقى يوم التفعيل من
  /// التطبيق بداية الاشتراك ما لم يأتِ من FTTH تاريخ أحدث منه.
  static void applyRemote(Subscriber existing, Subscriber next) {
    existing
      ..user = next.user
      ..name = next.name
      ..phone = next.phone
      ..ip = next.ip
      ..type = next.type
      ..startDate = SasSyncService.resolveStartDateForSync(
        existing: existing,
        remoteStartDate: next.startDate,
      )
      ..endDate = next.endDate
      ..active = next.active
      ..disabled = next.disabled
      ..sasOnline = next.sasOnline
      ..sasData = {
        for (final key in localSasKeys)
          if (existing.sasData.containsKey(key)) key: existing.sasData[key],
        ...next.sasData,
      };
  }

  static DateTime? _parseDate(dynamic value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : DateTime.tryParse(text);
  }

  Future<List<Map<String, dynamic>>> fetchCustomers({int pageSize = 100}) {
    return _fetchPage('/api/customers', pageSize: pageSize);
  }

  Future<List<Map<String, dynamic>>> fetchSubscriptions({
    int pageSize = 100,
  }) async {
    final all = <String, Map<String, dynamic>>{};
    for (final status in ['Active', 'Expired']) {
      final rows = await _fetchPage(
        '/api/subscriptions',
        pageSize: pageSize,
        status: status,
      );
      for (final row in rows) {
        final self = row['self'];
        final id = self is Map ? self['id']?.toString() : row['id']?.toString();
        all[id ?? '${all.length}'] = row;
      }
    }
    return all.values.toList();
  }

  Future<List<Map<String, dynamic>>> fetchSessions({int pageSize = 100}) {
    return _fetchPage('/api/sessions', pageSize: pageSize);
  }

  Future<FtthSubscriptionDetail> fetchSubscription({
    required String subscriptionId,
    required String customerId,
  }) async {
    final id = subscriptionId.trim();
    if (id.isEmpty) {
      throw const SasProjectNationalException('معرّف اشتراك FTTH غير موجود');
    }
    final data = await _getJson(
      '/api/subscriptions/$id',
      query: {if (customerId.trim().isNotEmpty) 'customerId': customerId},
    );
    final model = data is Map ? data['model'] : null;
    if (model is! Map) {
      throw const SasProjectNationalException(
        'لم يرجع موقع FTTH بيانات الاشتراك',
      );
    }
    final detail = FtthSubscriptionDetail.fromModel(
      id,
      Map<String, dynamic>.from(model),
    );
    if (detail.bundleId.isEmpty || detail.services.isEmpty) {
      throw const SasProjectNationalException(
        'لم يرجع موقع FTTH باقة الاشتراك أو خدماته',
      );
    }
    return detail;
  }

  /// السعر الذي سيخصمه FTTH، بعد العروض، كما تحسبه صفحة التجديد.
  Future<double> calculatePrice(
    FtthSubscriptionDetail detail, {
    FtthRenewalOrder? order,
  }) async {
    final o = order ?? FtthRenewalOrder.current(detail);
    final data = await _getJson(
      '/api/subscriptions/calculate-price',
      query: {
        'bundleId': o.bundleId,
        'commitmentPeriodValue': '${o.commitmentPeriodValue}',
        'planOperationType': o.planOperationType,
        'subscriptionId': detail.subscriptionId,
        'services': [for (final service in o.services) jsonEncode(service)],
        'salesType': '0',
      },
    );
    final model = data is Map ? data['model'] : null;
    final total = model is Map ? model['totalPrice'] : null;
    final price = total is Map ? _asDouble(total['value']) : null;
    if (price == null || price <= 0) {
      throw const SasProjectNationalException('لم يرجع موقع FTTH سعر التجديد');
    }
    return price;
  }

  /// الخطط وفترات الالتزام التي يعرضها FTTH لهذا الاشتراك.
  Future<({List<FtthPlan> plans, List<int> periods})> fetchPlans(
    String subscriptionId,
  ) async {
    final data = await _getJson(
      '/api/plans/bundles',
      query: {'includePrices': 'false', 'subscriptionId': subscriptionId},
    );
    final plans = <FtthPlan>[];
    final periods = <int>{};
    for (final item in _extractRows(data)) {
      final subs = item['applicableSubscriptions'];
      if (subs is List) plans.addAll(subs.map(FtthPlan.fromJson).nonNulls);
      final months = item['commitmentPeriods'];
      if (months is List) {
        periods.addAll(months.map((m) => int.tryParse('$m')).nonNulls);
      }
    }
    return (plans: plans, periods: periods.toList()..sort());
  }

  /// هل يسمح FTTH بـ"تجديد" الاشتراك. الاشتراكات على خطط قديمة لا تسمح إلا
  /// بـ"تغيير" الخطة.
  Future<bool?> fetchRenewAllowed({
    required String subscriptionId,
    required String customerId,
  }) async {
    final data = await _getJson(
      '/api/subscriptions/allowed-actions',
      query: {
        'subscriptionIds': subscriptionId,
        if (customerId.trim().isNotEmpty) 'customerId': customerId,
      },
    );
    for (final item in _extractRows(data)) {
      if ('${item['subscriptionId']}' != subscriptionId) continue;
      final actions = item['allowedActions'];
      if (actions is! List) return null;
      return actions.whereType<Map>().any((a) => a['displayValue'] == 'Renew');
    }
    return null;
  }

  Future<double?> fetchPartnerBalance(String partnerId) =>
      _fetchBalance('/api/partners/${partnerId.trim()}/wallets/balance');

  /// رصيد محفظة الوكيل نفسه. رقم الوكيل يُقرأ من أول اشتراك في القائمة،
  /// كما يظهر في صفحة الاشتراكات بالموقع.
  Future<double?> fetchOwnPartnerBalance() async {
    final data = await _getJson(
      '/api/subscriptions',
      query: {'pageSize': '1', 'pageNumber': '1', 'hierarchyLevel': '0'},
    );
    for (final row in _extractRows(data)) {
      final partner = row['partner'];
      final id = partner is Map ? '${partner['id'] ?? ''}'.trim() : '';
      if (id.isNotEmpty) return fetchPartnerBalance(id);
    }
    return null;
  }

  Future<double?> fetchCustomerBalance(String customerId) =>
      _fetchBalance('/api/customers/${customerId.trim()}/wallets/balance');

  Future<double?> _fetchBalance(String path) async {
    final data = await _getJson(path);
    final model = data is Map ? data['model'] : null;
    return model is Map ? _asDouble(model['balance']) : null;
  }

  /// رمز كارت التعبئة بعد إزالة المسافات والشرطات وتحويل الأرقام العربية.
  static String normalizeCardPin(String pin) {
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    const persian = '۰۱۲۳۴۵۶۷۸۹';
    final buffer = StringBuffer();
    for (final ch in pin.split('')) {
      final a = arabic.indexOf(ch);
      final p = persian.indexOf(ch);
      if (a >= 0) {
        buffer.write(a);
      } else if (p >= 0) {
        buffer.write(p);
      } else if (RegExp(r'[0-9A-Za-z]').hasMatch(ch)) {
        buffer.write(ch);
      }
    }
    return buffer.toString();
  }

  /// يعبّئ محفظة المشترك برمز كارت، كما تفعل صفحة المشترك في FTTH، ثم يعيد
  /// الرصيد الجديد. يُرسل مرة واحدة فقط: الكارت يُستهلك عند نجاحه.
  Future<double?> topUpCustomerWallet({
    required String customerId,
    required String cardPin,
  }) async {
    final id = customerId.trim();
    final pin = normalizeCardPin(cardPin);
    if (id.isEmpty) {
      throw const SasProjectNationalException('رقم المشترك في FTTH غير معروف');
    }
    if (pin.length < 10) {
      throw const SasProjectNationalException('رمز الكارت غير مكتمل');
    }
    await _postJson(
      '/api/customers/$id/wallets/top-up',
      {'cardPin': pin, 'customerId': id},
      referer: '$_baseUrl/customer-details/$id/details/view',
    );
    return fetchCustomerBalance(id);
  }

  /// يجمع ما تحتاجه نافذة التفعيل. تعذر قراءة رصيد يعطّل خياره فقط.
  Future<FtthActivationQuote> fetchActivationQuote({
    required String subscriptionId,
    required String customerId,
  }) async {
    final detail = await fetchSubscription(
      subscriptionId: subscriptionId,
      customerId: customerId,
    );
    Future<T?> safely<T>(String what, Future<T?> Function() read) async {
      try {
        return await read();
      } catch (error) {
        _log('$what read failed: $error');
        return null;
      }
    }

    // تعذر قراءة الخطط أو الإجراءات لا يمنع التفعيل بنفس الخطة الحالية.
    final catalog = await safely(
      'plans',
      () => fetchPlans(detail.subscriptionId),
    );
    final renewAllowed = await safely(
      'allowed actions',
      () => fetchRenewAllowed(
        subscriptionId: detail.subscriptionId,
        customerId: detail.customerId.isNotEmpty
            ? detail.customerId
            : customerId,
      ),
    );
    final partnerBalance = detail.partnerId.isEmpty
        ? null
        : await safely(
            'partner balance',
            () => fetchPartnerBalance(detail.partnerId),
          );
    final customerBalance = detail.customerId.isEmpty
        ? null
        : await safely(
            'customer balance',
            () => fetchCustomerBalance(detail.customerId),
          );
    final base = FtthActivationQuote(
      detail: detail,
      price: 0,
      partnerBalance: partnerBalance,
      customerBalance: customerBalance,
      plans: catalog?.plans ?? const [],
      commitmentPeriods: catalog?.periods ?? const [],
      renewAllowed: renewAllowed,
    );
    final order = base.orderFor(base.defaultPlan, base.defaultPeriod);
    return base.withOrder(order, await calculatePrice(detail, order: order));
  }

  /// يرسل طلب التجديد مرة واحدة فقط، ولا يعيده تلقائياً عند الفشل أو انتهاء المهلة.
  Future<FtthActivationResult> activateSubscription({
    required FtthSubscriptionDetail detail,
    required double price,
    required FtthPaymentMethod method,
    FtthRenewalOrder? order,
  }) async {
    if (!method.available) {
      throw SasProjectNationalException('${method.label} غير متاح بعد');
    }
    final id = detail.subscriptionId;
    final o = order ?? FtthRenewalOrder.current(detail);
    final body = <String, dynamic>{
      'simulatedPrice': price,
      'bundleId': o.bundleId,
      'services': o.services,
      'commitmentPeriodValue': o.commitmentPeriodValue,
      'salesType': 0,
      'paymentDetails': switch (method) {
        FtthPaymentMethod.card => {
          'paymentMethod': 'Tabadul',
          'statusPageBaseUrl': paymentStatusPageUrl,
        },
        FtthPaymentMethod.customerWallet => {
          'paymentMethod': 'Wallet',
          'walletSource': 'Customer',
        },
        FtthPaymentMethod.partnerWallet => {
          'paymentMethod': 'Wallet',
          'walletSource': 'Partner',
        },
      },
      'changeType': 1,
    };

    final data = await _postJson(
      '/api/subscriptions/$id/change',
      body,
      referer:
          '$_baseUrl/subscriptions/item/$id/customer/${detail.customerId}/renew-subscription',
    );
    final map = data is Map ? data : const {};
    final paymentUrl = (map['paymentUrl'] ?? '').toString().trim();
    final orderNumber = (map['orderNumber'] ?? '').toString().trim();
    if (method.waitsForPayment && paymentUrl.isEmpty) {
      throw const SasProjectNationalException('لم يرجع موقع FTTH رابط الدفع');
    }
    return FtthActivationResult(
      method: method,
      paymentUrl: paymentUrl,
      orderNumber: orderNumber,
    );
  }

  /// صفحة FTTH التي تعيد إليها بوابة Tabadul بعد الدفع أو إلغائه.
  String get paymentStatusPageUrl => '$_baseUrl/page/tabadul-payment-status';

  /// يلغي طلب دفع بالبطاقة لم يُكمل.
  Future<void> cancelOrder(String orderNumber) async {
    await _postJson('/api/orders/cancel', {'orderNumber': orderNumber});
  }

  static double? _asDouble(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('${value ?? ''}');

  static const _maxPages = 200;

  Future<List<Map<String, dynamic>>> _fetchPage(
    String path, {
    required int pageSize,
    String? status,
  }) async {
    if (pageSize <= 0) {
      throw ArgumentError.value(pageSize, 'pageSize', 'Must be positive');
    }
    final all = <Map<String, dynamic>>[];
    for (var page = 1; page <= _maxPages; page++) {
      final data = await _getJson(
        path,
        query: {
          'pageSize': '$pageSize',
          'pageNumber': '$page',
          if (path == '/api/customers') ...{
            'sortCriteria.property': 'self.displayValue',
            'sortCriteria.direction': 'asc',
          },
          if (path == '/api/subscriptions') ...{
            'sortCriteria.property': 'expires',
            'sortCriteria.direction': 'asc',
            ...?status == null ? null : {'status': status},
            'hierarchyLevel': '0',
          },
          if (path == '/api/sessions') ...{
            'sortCriteria.property': 'username',
            'sortCriteria.direction': 'asc',
            'status': '1',
            'hierarchyLevel': '0',
          },
        },
      );
      final rows = _extractRows(data);
      all.addAll(rows);
      final total = data is Map ? int.tryParse('${data['totalCount']}') : null;
      if (rows.length < pageSize || (total != null && all.length >= total)) {
        break;
      }
    }
    return all;
  }

  Future<dynamic> _getJson(String path, {Map<String, dynamic>? query}) {
    return _send(
      'GET $path',
      () => _client.get(_uri(path, query), headers: _headers()),
      write: false,
    );
  }

  Future<dynamic> _postJson(
    String path,
    Map<String, dynamic> body, {
    String? referer,
  }) {
    return _send(
      'POST $path',
      () => _client.post(
        _uri(path),
        headers: {
          ..._headers(),
          'Content-Type': 'application/json',
          // المتصفح يمنع تعيين هذين الرأسين بنفسه.
          if (!kIsWeb) 'Origin': _baseUrl,
          if (!kIsWeb) 'Referer': ?referer,
        },
        body: jsonEncode(body),
      ),
    );
  }

  /// يسجل الدخول عند الحاجة. عند 401 يعيد الطلب مرة واحدة لأن الخادم رفضه
  /// قبل تنفيذه، فلا خطر من تكرار الخصم.
  Future<dynamic> _send(
    String operation,
    Future<http.Response> Function() request, {
    bool write = true,
  }) async {
    if (!isAuthenticated) await login();
    Future<http.Response> guarded() => _webGuard(
      () => request().timeout(const Duration(seconds: 45)),
      write: write,
    );
    var response = await guarded();
    _log('$operation response: HTTP ${response.statusCode}');
    if (response.statusCode == 401) {
      _accessToken = null;
      await login();
      response = await guarded();
      _log('$operation retry response: HTTP ${response.statusCode}');
    }
    if (response.statusCode >= 200 &&
        response.statusCode < 300 &&
        response.body.trim().isEmpty) {
      return null;
    }
    return _decode(response, operation);
  }

  static dynamic _decode(http.Response response, String operation) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final reason = _serverReason(response.body);
      throw SasProjectNationalException(
        '$operation failed with HTTP ${response.statusCode}'
        '${reason.isEmpty ? '' : ' — $reason'}',
        statusCode: response.statusCode,
        response: response.body.length > 300
            ? response.body.substring(0, 300)
            : response.body,
      );
    }

    dynamic data;
    try {
      data = jsonDecode(response.body);
    } catch (_) {
      throw SasProjectNationalException(
        '$operation returned invalid JSON',
        statusCode: response.statusCode,
      );
    }
    return data;
  }

  /// سبب الرفض كما يكتبه FTTH، مختصراً، ليظهر للوكيل بدل رقم الخطأ وحده.
  static String _serverReason(String body) {
    dynamic json;
    try {
      json = jsonDecode(body);
    } catch (_) {
      return '';
    }
    final parts = <String>[];
    void add(dynamic value) {
      final text = value?.toString().trim() ?? '';
      if (text.isNotEmpty && !parts.contains(text)) parts.add(text);
    }

    if (json is Map) {
      for (final key in ['message', 'title', 'detail', 'error_description']) {
        add(json[key]);
      }
      final errors = json['errors'];
      if (errors is Map) {
        for (final value in errors.values) {
          value is List ? value.forEach(add) : add(value);
        }
      } else if (errors is List) {
        for (final e in errors) {
          add(e is Map ? (e['message'] ?? e['description'] ?? e) : e);
        }
      }
    }
    final text = parts.join(' | ');
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }

  static Map<String, dynamic> _decodeObject(
    http.Response response,
    String operation,
  ) {
    final data = _decode(response, operation);
    if (data is! Map) {
      throw SasProjectNationalException(
        '$operation returned an unexpected response',
        statusCode: response.statusCode,
        response: data,
      );
    }
    return Map<String, dynamic>.from(data);
  }

  static List<Map<String, dynamic>> _extractRows(dynamic data) {
    dynamic rows = data;
    if (data is Map) {
      for (final key in [
        'items',
        'content',
        'results',
        'data',
        'customers',
        'subscriptions',
        'sessions',
      ]) {
        if (data[key] is List) {
          rows = data[key];
          break;
        }
      }
    }
    if (rows is! List) return const [];
    return rows
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  void dispose() => _client.close();
}

class SasProjectNationalException implements Exception {
  const SasProjectNationalException(
    this.message, {
    this.statusCode,
    this.response,
  });

  final String message;
  final int? statusCode;
  final dynamic response;

  @override
  String toString() => message;
}
