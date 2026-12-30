import 'dart:async';
import 'dart:convert';
// Import dart:io conditionally to avoid web build issues
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'sas_http_overrides.dart'
    if (dart.library.io) 'sas_http_overrides_io.dart';
import 'services/voucher_store.dart';
import 'models.dart' show Subscriber;
import 'services/runtime_app_config.dart';

class SasSettings {
  static const _serverKey = 'sas_server_url';
  static const _userKey = 'sas_manager_username';
  static const _passKey = 'sas_manager_password';
  static const _securePassKey = 'sas_manager_password_sec';
  static const _proxyKey = 'sas_web_proxy_url';
  static const _proxyEnv = String.fromEnvironment(
    'SAS_WEB_PROXY_URL',
    defaultValue: '',
  );

  String serverUrl;
  String username;
  String password;
  String webProxyUrl;

  /// فارغ للساس الأساسي؛ للساسات الإضافية معرف ثابت يُحفظ على مشتركيها.
  final String accountId;
  String label;

  /// اسم الشركة يظهر فوق اسم الساس.
  String company;

  SasSettings({
    required this.serverUrl,
    required this.username,
    required this.password,
    this.webProxyUrl = '',
    this.accountId = '',
    this.label = '',
    this.company = '',
  });

  bool get isPrimary => accountId.isEmpty;

  String get displayName => label.trim().isNotEmpty
      ? label.trim()
      : (isPrimary ? 'الساس الأساسي' : username);

  static const _labelKey = 'sas_label';
  static const _companyKey = 'sas_company';
  static const _extrasKey = 'sas_extra_accounts';

  static bool get hasExtras => labels.keys.any((k) => k.isNotEmpty);

  static String labelFor(String account) =>
      labels[account] ?? (account.isEmpty ? 'الساس الأساسي' : 'ساس آخر');
  static String _extraPassKey(String id) => 'sas_extra_pass_$id';

  static String newAccountId() =>
      'sas${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';

  /// إعدادات الساس الذي يتبعه المشترك.
  static Future<SasSettings> forSubscriber(Subscriber subscriber) =>
      forAccount(subscriber.sasAccount);

  static Future<SasSettings> forAccount(String accountId) async {
    if (accountId.trim().isEmpty) return load();
    final extras = await loadExtras();
    for (final account in extras) {
      if (account.accountId == accountId) return account;
    }
    throw SasApiException(
      'ساس هذا المشترك لم يعد مربوطاً. أعد إضافته من ربط SAS Radius',
    );
  }

  /// الأساسي أولاً ثم الإضافية؛ الأساسي يُتجاوز إذا لم يُضبط.
  static Future<List<SasSettings>> loadAll() async {
    final primary = await load();
    // مربوط بلا كلمة مرور على هذا الجهاز: يبقى ظاهراً ويُطلب إدخالها.
    return [if (primary.isLinked) primary, ...await loadExtras()];
  }

  Map<String, dynamic> _extraJson() => {
    'label': label.trim(),
    if (company.trim().isNotEmpty) 'company': company.trim(),
    'serverUrl': _normalizeServerUrl(serverUrl),
    'username': username.trim(),
    if (_normalizeProxyUrl(webProxyUrl).isNotEmpty)
      'webProxyUrl': _normalizeProxyUrl(webProxyUrl),
  };

  /// ما يُكتب في السحابة: كل شيء عدا كلمة المرور، فهي على الجهاز فقط.
  /// الحقول الفارغة تُمسح، وكلمة مرور قديمة محفوظة هناك لا تُلمس.
  Map<String, dynamic> _extraCloudPatch() => {
    'label': label.trim(),
    'company': company.trim().isNotEmpty ? company.trim() : null,
    'serverUrl': _normalizeServerUrl(serverUrl),
    'username': username.trim(),
    'webProxyUrl': _normalizeProxyUrl(webProxyUrl).isNotEmpty
        ? _normalizeProxyUrl(webProxyUrl)
        : null,
  };

  static SasSettings? _extraFrom(String id, dynamic value, String password) {
    if (value is! Map || id.trim().isEmpty) return null;
    final server = _normalizeServerUrl('${value['serverUrl'] ?? ''}');
    final user = '${value['username'] ?? ''}'.trim();
    if (server.isEmpty || user.isEmpty) return null;
    final proxy = '${value['webProxyUrl'] ?? ''}'.trim();
    return SasSettings(
      accountId: id,
      label: '${value['label'] ?? ''}'.trim(),
      company: '${value['company'] ?? ''}'.trim(),
      serverUrl: server,
      username: user,
      password: password,
      webProxyUrl: proxy.isNotEmpty
          ? _normalizeProxyUrl(proxy)
          : _normalizeProxyUrl(_proxyEnv),
    );
  }

  static Future<String> _readExtraPassword(
    SharedPreferences p,
    String id,
  ) async {
    try {
      final v = await SasApiService._secureStorage.read(key: _extraPassKey(id));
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
      await SasApiService._secureStorage.write(
        key: _extraPassKey(id),
        value: password,
      );
    } catch (_) {
      await p.setString(_extraPassKey(id), password);
    }
  }

  /// الساسات الإضافية: من Firebase إن أمكن، وإلا من نسخة الجهاز.
  static Future<List<SasSettings>> loadExtras() async {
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
            .ref('agents/$uid/sasAccounts')
            .get()
            .timeout(const Duration(seconds: 5));
        final value = snapshot.value;
        final remote = <String, dynamic>{};
        if (value is Map) {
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
        }
        stored = remote;
        await p.setString(_extrasKey, jsonEncode(stored));
      } catch (e) {
        debugPrint('SAS extras pull failed (using device copy): $e');
      }
    }

    final result = <SasSettings>[];
    for (final entry in stored.entries) {
      final account = _extraFrom(
        entry.key,
        entry.value,
        await _readExtraPassword(p, entry.key),
      );
      if (account != null) result.add(account);
    }
    result.sort((a, b) => a.accountId.compareTo(b.accountId));
    rememberLabels(result);
    return result;
  }

  /// أسماء الساسات لعرضها على بطاقات المشتركين دون انتظار الشبكة.
  static final Map<String, String> labels = {};

  static void rememberLabels(List<SasSettings> extras) {
    labels
      ..removeWhere((key, _) => key.isNotEmpty)
      ..addEntries(extras.map((a) => MapEntry(a.accountId, a.displayName)));
  }

  Future<void> saveExtra() async {
    if (isPrimary) throw SasApiException('هذا هو الساس الأساسي');
    final cleanedServerUrl = _normalizeServerUrl(serverUrl);
    if (cleanedServerUrl.isEmpty || username.trim().isEmpty) {
      throw SasApiException('أدخل رابط الساس واليوزر');
    }
    // السحابة أولاً: نسخة الجهاز تُستبدل بها عند كل تحميل.
    final uid = _uid;
    if (uid != null) {
      await FirebaseDatabase.instance
          .ref('agents/$uid/sasAccounts/$accountId')
          .update(_extraCloudPatch())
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
          .ref('agents/$uid/sasAccounts/$accountId')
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
      await SasApiService._secureStorage.delete(key: _extraPassKey(accountId));
    } catch (_) {}
    await p.remove(_extraPassKey(accountId));
    labels.remove(accountId);
  }

  static String _normalizeServerUrl(String value) {
    var s = value.trim();
    while (s.startsWith('/')) {
      s = s.substring(1).trim();
    }
    if (s.isEmpty) return '';
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    final uri = Uri.parse(s);
    final host = uri.host.toLowerCase();
    if (host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host.endsWith('.localhost')) {
      return '';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  static String _normalizeProxyUrl(String value) {
    var s = value.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.isEmpty) return '';
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    return s;
  }

  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// جلب إعدادات SAS من Firebase RTDB
  static Future<void> _pullSasFromFirebase() async {
    final uid = _uid;
    if (uid == null) return;
    try {
      dynamic data;

      bool hasNonEmpty(dynamic map, String key) {
        if (map is! Map) return false;
        final v = map[key];
        return v != null && v.toString().trim().isNotEmpty;
      }

      // المسار القديم: agents/{uid}/sas
      final legacySnapshot = await FirebaseDatabase.instance
          .ref('agents/$uid/sas')
          .get()
          .timeout(const Duration(seconds: 8));
      data = legacySnapshot.value;

      // المسار الحالي: agents/{uid}_{sasUsername}/sas
      // إذا كان المسار القديم يحتوي قيماً فارغة (placeholders) فلا نعتبره صالحاً.
      // نقرأ currentAgentId أو sasUsername من profile ثم نحاول المسار الجديد.
      final legacyValid =
          hasNonEmpty(data, 'serverUrl') && hasNonEmpty(data, 'username');
      if (!legacyValid) {
        final profileSnapshot = await FirebaseDatabase.instance
            .ref('agents/$uid/profile')
            .get()
            .timeout(const Duration(seconds: 5));
        final profileData = profileSnapshot.value;
        if (profileData is Map) {
          final currentAgentId = (profileData['currentAgentId'] ?? '')
              .toString()
              .trim();
          final sasUsername = (profileData['sasUsername'] ?? '')
              .toString()
              .trim();
          if (currentAgentId.isNotEmpty) {
            final currentSnapshot = await FirebaseDatabase.instance
                .ref('agents/$currentAgentId/sas')
                .get()
                .timeout(const Duration(seconds: 8));
            data = currentSnapshot.value;
          } else if (sasUsername.isNotEmpty) {
            final currentSnapshot = await FirebaseDatabase.instance
                .ref('agents/${uid}_$sasUsername/sas')
                .get()
                .timeout(const Duration(seconds: 8));
            data = currentSnapshot.value;
          }
        }
      }

      if (data is! Map) return;
      final sasData = Map<String, dynamic>.from(data);

      final p = await SharedPreferences.getInstance();

      if (sasData['serverUrl'] != null) {
        await p.setString(
          _serverKey,
          _normalizeServerUrl(sasData['serverUrl'].toString()),
        );
      }
      if (sasData['username'] != null) {
        await p.setString(_userKey, sasData['username'].toString());
      }
      await p.setString(_labelKey, '${sasData['label'] ?? ''}'.trim());
      await p.setString(_companyKey, '${sasData['company'] ?? ''}'.trim());
      final proxyCandidate =
          sasData['webProxyUrl'] ??
          sasData['proxyUrl'] ??
          sasData['renderProxyUrl'];
      if (proxyCandidate != null &&
          proxyCandidate.toString().trim().isNotEmpty) {
        await p.setString(
          _proxyKey,
          _normalizeProxyUrl(proxyCandidate.toString()),
        );
      }
      if (sasData['password'] != null &&
          sasData['password'].toString().isNotEmpty &&
          (await _loadPassword(p)).isEmpty) {
        try {
          await SasApiService._secureStorage.write(
            key: _securePassKey,
            value: sasData['password'].toString(),
          );
        } catch (_) {
          await p.setString(_passKey, sasData['password'].toString());
        }
      }
      debugPrint('SAS settings pulled from Firebase successfully');
    } catch (e) {
      debugPrint('SAS Firebase pull failed: $e');
    }
  }

  static Future<SasSettings> load() async {
    final p = await SharedPreferences.getInstance();

    // نحاول نجلب من Firebase أولاً
    try {
      await _pullSasFromFirebase().timeout(const Duration(seconds: 5));
    } catch (_) {}

    final proxyFromPrefs = [
      p.getString(_proxyKey),
      p.getString('web_proxy_url'),
      p.getString('proxy_url'),
      p.getString('render_proxy_url'),
    ].firstWhere((v) => v != null && v.trim().isNotEmpty, orElse: () => null);

    final primary = SasSettings(
      serverUrl: p.getString(_serverKey)?.trim().isNotEmpty == true
          ? _normalizeServerUrl(p.getString(_serverKey)!)
          : '',
      username: p.getString(_userKey)?.trim().isNotEmpty == true
          ? p.getString(_userKey)!.trim()
          : 'يوزر الساس',
      password: await _loadPassword(p),
      webProxyUrl: proxyFromPrefs != null && proxyFromPrefs.trim().isNotEmpty
          ? _normalizeProxyUrl(proxyFromPrefs)
          : _normalizeProxyUrl(_proxyEnv),
      label: p.getString(_labelKey) ?? '',
      company: p.getString(_companyKey) ?? '',
    );
    labels[''] = primary.displayName;
    return primary;
  }

  bool get isConfigured => isLinked && password.isNotEmpty;

  /// مربوط بالحساب، حتى لو لم تُدخل كلمة مروره على هذا الجهاز بعد.
  bool get isLinked => _normalizeServerUrl(serverUrl).isNotEmpty;

  bool get needsPassword => isLinked && password.isEmpty;

  /// يظهر عندما يُفتح الحساب على جهاز لم تُدخل فيه كلمة مرور الساس.
  String get missingPasswordMessage =>
      'أدخل كلمة مرور "$displayName" على هذا الجهاز: '
      'ربط SAS Radius ← تعديل. تُحفظ على الجهاز فقط.';

  /// فصل الساس الأساسي: تُمسح بياناته من الجهاز والسحابة، والمشتركون كما هم.
  static Future<void> clearPrimary() async {
    final uid = _uid;
    if (uid != null) {
      await FirebaseDatabase.instance
          .ref('agents/$uid/sas')
          .remove()
          .timeout(const Duration(seconds: 8));
      await FirebaseDatabase.instance
          .ref('agents/$uid/profile')
          .update({'sasUsername': ''})
          .timeout(const Duration(seconds: 5));
    }
    final p = await SharedPreferences.getInstance();
    for (final key in [
      _serverKey,
      _userKey,
      _passKey,
      _labelKey,
      _companyKey,
    ]) {
      await p.remove(key);
    }
    try {
      await SasApiService._secureStorage.delete(key: _securePassKey);
    } catch (_) {}
    labels.remove('');
  }

  Future<void> save() async {
    final cleanedServerUrl = _normalizeServerUrl(serverUrl);
    if (cleanedServerUrl.isEmpty) {
      throw SasApiException('عنوان SAS لا يمكن أن يكون فارغاً');
    }
    final p = await SharedPreferences.getInstance();
    await p.setString(_serverKey, cleanedServerUrl);
    await p.setString(_userKey, username.trim());
    await p.setString(_labelKey, label.trim());
    await p.setString(_companyKey, company.trim());
    labels[''] = displayName;
    final cleanedProxyUrl = _normalizeProxyUrl(webProxyUrl);
    if (cleanedProxyUrl.isNotEmpty) {
      await p.setString(_proxyKey, cleanedProxyUrl);
      await p.setString('web_proxy_url', cleanedProxyUrl);
      await p.setString('proxy_url', cleanedProxyUrl);
      await p.setString('render_proxy_url', cleanedProxyUrl);
    } else {
      await p.remove(_proxyKey);
      await p.remove('web_proxy_url');
      await p.remove('proxy_url');
      await p.remove('render_proxy_url');
    }
    // store password in secure storage if available
    try {
      await SasApiService._secureStorage.write(
        key: _securePassKey,
        value: password,
      );
    } catch (_) {
      // fallback to SharedPreferences if secure storage unavailable
      await p.setString(_passKey, password);
    }

    // حفظ في Firebase RTDB
    if (_uid != null) {
      try {
        final emailKey = (FirebaseAuth.instance.currentUser?.email ?? '')
            .trim()
            .toLowerCase();
        final normalizedSasUser = username.trim();
        final agentKey = emailKey.isNotEmpty
            ? '${emailKey}__${normalizedSasUser.toLowerCase()}'
            : normalizedSasUser.toLowerCase();

        final agentRef = FirebaseDatabase.instance.ref('agents/$_uid');
        final sasRef = agentRef.child('sas');
        // كلمة المرور لا تُرفع؛ تبقى على الجهاز في التخزين الآمن.
        await sasRef
            .update({
              'serverUrl': cleanedServerUrl,
              'username': normalizedSasUser,
              'webProxyUrl': cleanedProxyUrl.isNotEmpty
                  ? cleanedProxyUrl
                  : null,
              'label': label.trim().isNotEmpty ? label.trim() : null,
              'company': company.trim().isNotEmpty ? company.trim() : null,
            })
            .timeout(const Duration(seconds: 8));

        await agentRef
            .child('profile')
            .update({
              'email': emailKey,
              'emailKey': emailKey,
              'sasUsername': normalizedSasUser,
              'agentKey': agentKey,
              'currentAgentId': _uid,
            })
            .timeout(const Duration(seconds: 5));

        debugPrint('SAS settings saved to Firebase for agent uid=$_uid');
      } catch (e) {
        debugPrint('Failed to save SAS to Firebase: $e');
      }
    }
  }

  static Future<String> _loadPassword(SharedPreferences p) async {
    try {
      final v = await SasApiService._secureStorage.read(key: _securePassKey);
      if (v != null && v.isNotEmpty) return v;
    } catch (_) {
      // ignore and fallback
    }
    // Do NOT ship a hard-coded default password. Return empty string if none.
    return p.getString(_passKey) ?? '';
  }
}

class SasApiException implements Exception {
  final String message;
  SasApiException(this.message);
  @override
  String toString() => message;
}

enum SasFinancialReportType {
  activations,
  managerInvoices,
  managerJournal,
  userInvoices,
}

class SasFinancialPage {
  const SasFinancialPage({
    required this.rows,
    required this.currentPage,
    required this.lastPage,
    required this.total,
  });

  final List<Map<String, dynamic>> rows;
  final int currentPage;
  final int lastPage;
  final int total;
}

/// وكيل (مدير فرعي) تحت حساب الساس، كما في صفحة المدراء.
class SasSubManager {
  const SasSubManager({
    required this.id,
    required this.username,
    this.name = '',
    this.balance = 0,
    this.usersCount = 0,
    this.parentUsername = '',
  });

  final int id;
  final String username;
  final String name;
  final double balance;
  final int usersCount;
  final String parentUsername;

  factory SasSubManager.fromJson(Map<String, dynamic> j) {
    String text(Object? v) => (v ?? '').toString().trim();
    final first = text(j['firstname']);
    final last = text(j['lastname']);
    final parent = j['parent_details'];
    return SasSubManager(
      id: int.tryParse(text(j['id'])) ?? 0,
      username: text(j['username']),
      name: [first, if (last.length > 1) last].join(' ').trim(),
      balance: double.tryParse(text(j['balance'])) ?? 0,
      usersCount: int.tryParse(text(j['users_count'])) ?? 0,
      parentUsername: parent is Map ? text(parent['username']) : '',
    );
  }

  static List<SasSubManager> parseList(dynamic response) {
    final rows = response is Map ? response['data'] : response;
    if (rows is! List) return const [];
    return [
      for (final row in rows)
        if (row is Map) SasSubManager.fromJson(Map<String, dynamic>.from(row)),
    ].where((m) => m.username.isNotEmpty).toList();
  }
}

class SasManagerJournalEntry {
  const SasManagerJournalEntry({
    required this.id,
    required this.at,
    required this.creditAccount,
    required this.debitAccount,
    required this.amount,
    required this.operation,
    required this.balanceAfter,
  });

  final int id;
  final DateTime at;
  final String creditAccount;
  final String debitAccount;
  final double amount;
  final String operation;
  final double? balanceAfter;

  String get normalizedOperation => operation
      .trim()
      .toLowerCase()
      .replaceAll('إ', 'ا')
      .replaceAll('أ', 'ا')
      .replaceAll('آ', 'ا');

  bool get isDeposit =>
      normalizedOperation.contains('deposit') ||
      normalizedOperation.contains('recharge') ||
      normalizedOperation.contains('topup') ||
      normalizedOperation.contains('top_up') ||
      normalizedOperation.contains('ايداع');

  bool get isDeduction =>
      normalizedOperation.contains('purchase') ||
      normalizedOperation.contains('withdraw') ||
      normalizedOperation.contains('سحب') ||
      normalizedOperation.contains('شراء');

  factory SasManagerJournalEntry.fromJson(Map<String, dynamic> json) {
    double? number(dynamic value) => value is num
        ? value.toDouble()
        : double.tryParse(value?.toString() ?? '');
    final rawDate = (json['created_at'] ?? '').toString().trim();
    return SasManagerJournalEntry(
      id: int.tryParse((json['id'] ?? '').toString()) ?? 0,
      at: DateTime.tryParse(rawDate.replaceFirst(' ', 'T')) ?? DateTime(1970),
      creditAccount: (json['cr'] ?? '').toString(),
      debitAccount: (json['dr'] ?? '').toString(),
      amount: number(json['amount']) ?? 0,
      operation: (json['operation'] ?? '').toString(),
      balanceAfter: number(json['balance']),
    );
  }
}

class SasManagerJournalMonth {
  const SasManagerJournalMonth({required this.entries});

  final List<SasManagerJournalEntry> entries;

  double get deposits => entries
      .where((entry) => entry.isDeposit)
      .fold(0, (sum, entry) => sum + entry.amount);

  double get deductions => entries
      .where((entry) => entry.isDeduction)
      .fold(0, (sum, entry) => sum + entry.amount);

  double? get latestBalance {
    SasManagerJournalEntry? latest;
    for (final entry in entries.where((entry) => entry.balanceAfter != null)) {
      if (latest == null || entry.at.isAfter(latest.at)) {
        latest = entry;
      }
    }
    return latest?.balanceAfter;
  }

  /// رصيد أول الشهر: الرصيد بعد أول حركة، قبل أن تقع.
  double? get openingBalance {
    SasManagerJournalEntry? first;
    for (final entry in entries.where((entry) => entry.balanceAfter != null)) {
      if (first == null || entry.at.isBefore(first.at)) first = entry;
    }
    if (first == null) return null;
    if (first.isDeposit) return first.balanceAfter! - first.amount;
    if (first.isDeduction) return first.balanceAfter! + first.amount;
    return null;
  }
}

class SasApiService implements VoucherApi {
  // Web builds must use the deployed HTTPS proxy. The value comes from
  // SAS_WEB_PROXY_URL or from persisted app settings; it is intentionally not
  // hard-coded to localhost.
  static const String _webProxyBaseRaw = String.fromEnvironment(
    'SAS_WEB_PROXY_URL',
    defaultValue: 'https://netagent-sas-proxy.wakeel-net-hamwdy.workers.dev',
  );
  static String get _runtimeWebProxyBaseRaw {
    return readRuntimeAppConfig('sasWebProxyUrl') ?? _webProxyBaseRaw;
  }

  static const String _proxyToken = String.fromEnvironment(
    'SAS_PROXY_TOKEN',
    defaultValue: '',
  );
  static String get _runtimeProxyToken {
    return readRuntimeAppConfig('sasProxyToken') ?? _proxyToken;
  }

  static const String _legacyProxyToken = String.fromEnvironment(
    'PROXY_TOKEN',
    defaultValue: '',
  );
  static final Map<String, List<Map<String, dynamic>>> _extensionCache = {};
  static final Map<String, DateTime> _extensionCacheAt = {};

  static const _passphrase = 'abcdefghijuklmno0123456789012345';
  final SasSettings settings;
  String? _token;

  /// هل قرأت آخر [fetchConnectedSessions] كل الصفحات. false إذا أوقفتها المهلة
  /// أو حد الصفحات، فالقائمة ناقصة ولا يُعد الغائب عنها غير متصل.
  bool lastSessionsComplete = true;
  // Browsers cannot call SAS directly because its API does not allow CORS.
  final bool _directFallback = false;
  bool _proxyFallback = false;
  final Map<int, dynamic> _profileCache = {};
  final Map<String, String> _cookieHeaders = {};
  static final FlutterSecureStorage _secureStorage =
      const FlutterSecureStorage();
  final http.Client _httpClient = createSasHttpClient();

  SasApiService(this.settings) {
    _debugLog(
      '[SAS DEBUG][LOGGER READY] synchronous=true '
      'platform=${kIsWeb ? "web" : "native"}',
    );
  }

  /// Initialize a custom HTTP client specifically for SAS connections
  /// This allows handling self-signed certificates only for SAS without
  /// affecting other HTTP connections in the app
  /// Dispose of the custom HTTP client to prevent memory leaks
  void dispose() => _httpClient.close();

  void _debugLog(String message) {
    if (kDebugMode) debugPrintSynchronously(message);
  }

  String get _webProxyBase {
    final runtimeProxy = _runtimeWebProxyBaseRaw.trim();
    var proxy = kIsWeb && runtimeProxy.isNotEmpty
        ? runtimeProxy
        : settings.webProxyUrl.trim().isNotEmpty
        ? settings.webProxyUrl.trim()
        : runtimeProxy;
    while (proxy.endsWith('/')) {
      proxy = proxy.substring(0, proxy.length - 1);
    }
    if (proxy.isEmpty) {
      throw SasApiException(
        'رابط بروكسي Render غير محدد. شغّل التطبيق مع '
        '--dart-define=SAS_WEB_PROXY_URL=https://YOUR-PROXY.onrender.com '
        'أو احفظ الرابط في إعدادات التطبيق.',
      );
    }
    if (!proxy.startsWith('http://') && !proxy.startsWith('https://')) {
      proxy = 'https://$proxy';
    }
    final uri = Uri.parse(proxy);
    final host = uri.host.toLowerCase();
    if (host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host.endsWith('.localhost')) {
      throw SasApiException(
        'رابط البروكسي المحلي غير مسموح. استخدم بروكسي Render عبر HTTPS.',
      );
    }
    if (uri.scheme != 'https') {
      throw SasApiException('رابط البروكسي يجب أن يستخدم HTTPS: $proxy');
    }
    return proxy;
  }

  String get _sasInputNormalized {
    return SasSettings._normalizeServerUrl(settings.serverUrl);
  }

  static String computeOriginFor(String serverUrl) {
    final input = SasSettings._normalizeServerUrl(serverUrl);
    final uri = Uri.parse(input);
    return '${uri.scheme}://${uri.authority}';
  }

  static String computeApiBaseFor(String serverUrl) {
    final input = SasSettings._normalizeServerUrl(serverUrl);
    final origin = computeOriginFor(serverUrl);
    final inputUri = Uri.parse(input);
    var path = inputUri.path;

    if (path.isEmpty || path == '/') {
      return '$origin/admin/api/index.php/api/';
    }

    path = path.replaceAll(RegExp(r'/+$'), '');
    final lowerPath = path.toLowerCase();

    final adminBaseStart = lowerPath.indexOf('/admin/api/index.php/api');
    final altBaseStart = lowerPath.indexOf('/api/index.php/api');
    var apiBaseStart = -1;
    var canonicalBase = '/admin/api/index.php/api';
    if (adminBaseStart >= 0 &&
        (altBaseStart < 0 || adminBaseStart <= altBaseStart)) {
      apiBaseStart = adminBaseStart;
      canonicalBase = '/admin/api/index.php/api';
    } else if (altBaseStart >= 0) {
      apiBaseStart = altBaseStart;
      canonicalBase = '/api/index.php/api';
    }

    if (apiBaseStart >= 0) {
      final prefix = path.substring(0, apiBaseStart);
      final cleanPrefix = prefix.replaceAll(RegExp(r'/+$'), '');
      if (cleanPrefix.isEmpty) {
        return '$origin$canonicalBase/';
      }
      return '$origin$cleanPrefix$canonicalBase/';
    }

    path = path.replaceAll(RegExp(r'/(login|auth)$', caseSensitive: false), '');

    if (!path.toLowerCase().contains('/api/')) {
      return '$origin/admin/api/index.php/api/';
    }

    return '$origin${path.endsWith('/') ? path : '$path/'}';
  }

  String get _sasOrigin {
    // الأساس الذي قبل الدخول قد يكون https بدل http المكتوب.
    final discovered = _discoveredApiBase[settings.serverUrl.trim()];
    if (discovered != null) return computeOriginFor(discovered);
    return computeOriginFor(settings.serverUrl);
  }

  /// The API base that answered a login, per saved server URL. Some
  /// companies host SAS under a folder or another path, so the default
  /// base answers 404 and login tries the other known layouts.
  static final Map<String, String> _discoveredApiBase = {};

  String get _sasApiBase {
    return _discoveredApiBase[settings.serverUrl.trim()] ??
        computeApiBaseFor(settings.serverUrl);
  }

  /// Every API base worth trying for [serverUrl], the usual one first.
  static List<String> apiBaseCandidatesFor(String serverUrl) {
    final raw = serverUrl.trim();
    final input = SasSettings._normalizeServerUrl(raw);
    if (input.isEmpty) return const [];
    final out = <String>[];
    void add(String base) {
      if (!out.contains(base)) out.add(base);
    }

    void addFor(String url) {
      final origin = computeOriginFor(url);
      add(computeApiBaseFor(url));
      var path = Uri.parse(SasSettings._normalizeServerUrl(url)).path;
      if (!path.toLowerCase().contains('/api/')) {
        path = path.replaceAll(RegExp(r'/+$'), '');
        final tail = RegExp(
          r'/(login|auth|admin|user|index\.html?|index\.php)$',
          caseSensitive: false,
        );
        while (tail.hasMatch(path)) {
          path = path.replaceFirst(tail, '');
        }
        if (path.isNotEmpty) {
          add('$origin$path/admin/api/index.php/api/');
          add('$origin$path/api/index.php/api/');
        }
      }
      add('$origin/api/index.php/api/');
    }

    addFor(input);
    // No scheme typed: the panel may only answer on plain http.
    // يُكتب الرابط أحياناً بشرطة في أوله: «/http://...».
    final typed = raw.replaceFirst(RegExp(r'^[/\s]+'), '').toLowerCase();
    if (!typed.startsWith('http://') && !typed.startsWith('https://')) {
      addFor('http://${input.substring('https://'.length)}');
    }
    // http مكتوب: وسيط الموقع يقبل https فقط، فيُجرَّب بعده.
    if (typed.startsWith('http://')) {
      addFor('https://${input.substring('http://'.length)}');
    }
    return out;
  }

  static bool _isNotFound(Object e) => e.toString().contains('HTTP 404');

  /// وسيط الموقع رفض رابط http: يُجرَّب الرابط نفسه بـ https.
  static bool _isHttpsOnly(Object e) =>
      e.toString().contains('Only https SAS targets');

  static bool _tryNextBase(Object e) => _isNotFound(e) || _isHttpsOnly(e);

  bool get _isResellerServer {
    final normalizedUrl = SasSettings._normalizeServerUrl(settings.serverUrl);
    return normalizedUrl.contains('reseller.nbtel.iq') ||
        normalizedUrl.contains('reseller.nbtle.iq');
  }

  bool get _usesWebProxy {
    return !_directFallback && _proxyFallback;
  }

  void _switchToProxyFallback() {
    if (_proxyFallback) return;
    _proxyFallback = true;
    _debugLog('SAS Direct: failed');
    _debugLog('SAS Proxy: fallback');
  }

  String? _resellerApiServer;

  String? _normalizeResellerApiBase(dynamic value) {
    final raw = value?.toString().trim() ?? '';
    if (raw.isEmpty) return null;

    final candidate = raw.startsWith('/') ? '$_sasOrigin$raw' : raw;
    try {
      return computeApiBaseFor(candidate);
    } catch (_) {
      return null;
    }
  }

  String? _extractResellerApiServer() {
    final cookieHeader =
        _cookieHeaders['set-cookie'] ?? _cookieHeaders['Set-Cookie'] ?? '';
    for (final part in cookieHeader.split(',')) {
      final trimmed = part.trim();
      if (trimmed.startsWith('api_server=')) {
        final value = trimmed.substring('api_server='.length);
        final end = value.indexOf(';');
        final raw = end >= 0 ? value.substring(0, end) : value;
        return _normalizeResellerApiBase(Uri.decodeComponent(raw));
      }
    }
    return null;
  }

  static String resolveResellerApiBase(String serverUrl) {
    final normalizedUrl = SasSettings._normalizeServerUrl(serverUrl);
    final uri = Uri.parse(normalizedUrl);
    final origin = '${uri.scheme}://${uri.authority}';
    if (normalizedUrl.contains('reseller.nbtel.iq') ||
        normalizedUrl.contains('reseller.nbtle.iq')) {
      return '$origin/admin/api/index.php/api/';
    }
    return origin;
  }

  String get _base {
    if (_usesWebProxy) {
      final apiBase = _isResellerServer && _resellerApiServer != null
          ? _resellerApiServer!
          : _sasApiBase;
      final sasPath = Uri.parse(apiBase).path;
      final cleanSasPath = sasPath.endsWith('/')
          ? sasPath.substring(0, sasPath.length - 1)
          : sasPath;
      return '$_webProxyBase/sas$cleanSasPath';
    }
    if (_isResellerServer) {
      if (_resellerApiServer != null) {
        return _resellerApiServer!;
      }
      return '$_sasOrigin/admin/api/index.php/api/';
    }
    return _sasApiBase;
  }

  /// Check if direct connection should be used
  static bool get useDirectConnection {
    return !kIsWeb;
  }

  /// Check if the web proxy is reachable
  Future<bool> checkProxyHealth() async {
    if (!kIsWeb) return true;

    // If direct connection is enabled, skip proxy check
    if (useDirectConnection) {
      debugPrint('Direct connection enabled, skipping proxy health check');
      return true;
    }

    final proxyBase = _webProxyBase;

    try {
      debugPrint('Checking proxy health: $proxyBase/health');
      final response = await _httpClient
          .get(Uri.parse('$proxyBase/health'))
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        debugPrint('Proxy health check passed: $proxyBase');
        return true;
      } else {
        debugPrint(
          'Proxy health check failed with status: ${response.statusCode}',
        );
      }
    } catch (e) {
      debugPrint('Proxy health check failed: $e');
    }

    return false;
  }

  Uri _uriFor(String route) {
    if (_isResellerServer && !_usesWebProxy) {
      final cleanBase = _base.endsWith('/')
          ? _base.substring(0, _base.length - 1)
          : _base;
      final uri = Uri.parse('$cleanBase/$route');
      debugPrint('[Reseller] Route: $route -> $uri');
      return uri;
    }
    final base = _base;
    final cleanRoute = route.startsWith('/') ? route : '/$route';
    final cleanBase = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    final uri = Uri.parse('$cleanBase$cleanRoute');
    debugPrint('Full URI: $uri');
    return uri;
  }

  void _addProxyTarget(Map<String, String> headers) {
    if (_usesWebProxy) {
      headers['X-SAS-Target'] = _sasOrigin.isNotEmpty
          ? (_resellerApiServer != null
                ? Uri.parse(_resellerApiServer!).origin
                : _sasOrigin)
          : _sasInputNormalized;
      final effectiveProxyToken = _runtimeProxyToken.trim().isNotEmpty
          ? _runtimeProxyToken.trim()
          : _legacyProxyToken.trim();
      if (effectiveProxyToken.isNotEmpty) {
        headers['X-Proxy-Token'] = effectiveProxyToken;
        headers['X-SAS-Proxy-Token'] = effectiveProxyToken;
        headers['x-proxy-token'] = effectiveProxyToken;
        headers['x-sas-proxy-token'] = effectiveProxyToken;
        headers['x-api-key'] = effectiveProxyToken;
      }
    }
  }

  String _newSessionId() {
    final random = Random.secure();
    String hex(int length) => List.generate(
      length,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    return '${hex(8)}-${hex(4)}-${hex(4)}-${hex(4)}-${hex(12)}';
  }

  Future<void> login() async {
    if (settings.password.isEmpty) {
      throw SasApiException(settings.missingPasswordMessage);
    }
    final normalizedUrl = SasSettings._normalizeServerUrl(settings.serverUrl);
    if (normalizedUrl.contains('reseller.nbtel.iq') ||
        normalizedUrl.contains('reseller.nbtle.iq')) {
      final payload = jsonEncode({
        'username': settings.username.trim(),
        'password': settings.password,
      });
      final encrypted = _cryptoJsEncrypt(payload, _passphrase);
      Future<http.Response> sendLogin() {
        final uri = _usesWebProxy
            ? Uri.parse('$_webProxyBase/sas/api.php?action=login')
            : Uri.parse('$normalizedUrl/api.php?action=login');
        final headers = <String, String>{
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/plain, */*',
          if (!kIsWeb) ...{
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
            'Accept-Language': 'en-US,en;q=0.9',
            'Origin': normalizedUrl,
            'Referer': '$normalizedUrl/',
          },
        };
        _addProxyTarget(headers);
        _debugLog('[SAS DEBUG][LOGIN] endpoint=$uri method=POST');
        return _httpClient
            .post(
              uri,
              headers: headers,
              body: jsonEncode({'payload': encrypted}),
            )
            .timeout(const Duration(seconds: 45));
      }

      _debugLog('SAS Direct: attempting connection');
      http.Response response;
      try {
        response = await sendLogin();
        _debugLog('SAS Direct: connected');
      } catch (_) {
        _switchToProxyFallback();
        response = await sendLogin();
      }

      debugPrint('====== [Reseller] LOGIN RESPONSE DEBUG START ======');
      debugPrint('[Reseller] Login STATUS: ${response.statusCode}');
      debugPrint('[Reseller] RESPONSE HEADER KEYS:');
      response.headers.forEach((k, v) {
        debugPrint('  HEADER $k');
      });
      final setCookies = response.headers['set-cookie'];
      if (setCookies != null && setCookies.isNotEmpty) {
        final names = setCookies
            .split(',')
            .map((s) => s.trim().split('=').first.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        debugPrint('[Reseller] SET-COOKIE NAMES: $names');
      } else {
        debugPrint('[Reseller] SET-COOKIE NAMES: <absent>');
      }
      if (response.statusCode == 403) {
        throw SasApiException('الخادم رفض تسجيل الدخول (403)');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint(
          '====== [Reseller] LOGIN RESPONSE DEBUG END (non-2xx) ======',
        );
        throw SasApiException('الخادم رجع خطأ HTTP ${response.statusCode}');
      }

      _cookieHeaders.addAll(response.headers);
      _resellerApiServer = _extractResellerApiServer();

      try {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        if (kDebugMode) {
          _debugLog(
            '[SAS DEBUG][LOGIN] response_keys=${decoded.keys.toList()}',
          );
        }
        final successfulServer = decoded['successful_server'];
        final successfulServerApiUrl = successfulServer is Map
            ? successfulServer['api_url']
            : null;
        final responseApiBase = _normalizeResellerApiBase(
          successfulServerApiUrl ?? decoded['api_server'],
        );
        if (kDebugMode) {
          _debugLog(
            '[SAS DEBUG][LOGIN] successful_server.api_url='
            '${successfulServerApiUrl?.toString().trim().isNotEmpty == true ? successfulServerApiUrl : "<absent>"}',
          );
        }
        if (responseApiBase != null) {
          _resellerApiServer = responseApiBase;
        }

        final primaryToken = decoded['token']?.toString().trim() ?? '';
        final fallbackToken = decoded['jwt']?.toString().trim() ?? '';
        final token = primaryToken.isNotEmpty ? primaryToken : fallbackToken;
        if (token.isNotEmpty) {
          _token = token;
        }
      } catch (e) {
        debugPrint(
          '====== [Reseller] LOGIN RESPONSE DEBUG END (json error) ======',
        );
        throw SasApiException('رد الخادم غير مفهوم: $e');
      }
      if (kDebugMode) {
        _debugLog('[SAS DEBUG][LOGIN] final_api_base=$_base');
        _debugLog(
          '[SAS DEBUG][LOGIN] token=${_token != null ? "<redacted-present>" : "<absent>"}',
        );
      }
      debugPrint('====== [Reseller] LOGIN RESPONSE DEBUG END ======');
      return;
    }

    final key = settings.serverUrl.trim();
    final known = _discoveredApiBase[key];
    final candidates = [
      ?known,
      ...apiBaseCandidatesFor(key).where((b) => b != known),
    ];
    Object? lastError;
    for (final base in candidates) {
      _discoveredApiBase[key] = base;
      try {
        await _loginAtCurrentBase();
        _debugLog('[SAS DEBUG][LOGIN] api_base=$base');
        return;
      } catch (e) {
        lastError = e;
        if (!_tryNextBase(e)) {
          if (known == null) _discoveredApiBase.remove(key);
          rethrow;
        }
      }
    }
    _discoveredApiBase.remove(key);
    if (lastError != null && _isNotFound(lastError)) {
      throw SasApiException(
        'رابط الساس غير صحيح: الخادم لا يحتوي على واجهة SAS في هذا العنوان '
        '(HTTP 404). افتح لوحة الساس في المتصفح وانسخ الرابط كما يظهر، '
        'مع رقم المنفذ إن وُجد (مثل :8443) و http أو https.',
      );
    }
    throw lastError ?? SasApiException('فشل تسجيل الدخول إلى SAS');
  }

  Future<void> _loginAtCurrentBase() async {
    final username = settings.username.trim();
    final password = settings.password;

    dynamic data;
    Object? firstError;

    try {
      data = await _post('login', {
        'username': username,
        'password': password,
      }, authenticated: false);
    } catch (e) {
      firstError = e;
      // إذا رفض البروكسي أو SAS الطلب (403) نعيد المحاولة
      if (!_directFallback && _is403Error(e)) {
        debugPrint('403 error on login, retrying with fallback options');
        _token = null;
        try {
          data = await _post('login', {
            'username': username,
            'password': password,
            'language': 'en',
            'session_id': _newSessionId(),
          }, authenticated: false);
          firstError = null;
        } catch (e2) {
          firstError = e2;
        }
      }
      // إذا فشل تسجيل الدخول بـ 401، نجرب form-encoded كحل بديل
      if (firstError != null && firstError.toString().contains('401')) {
        try {
          debugPrint('401 error on login, retrying with form-encoded');
          data = await _loginFormEncoded(username, password);
          firstError = null;
        } catch (e2) {
          firstError = e2;
        }
      }
    }

    // بعض أنظمة SAS (مثل JT) ترسل language و session_id مع تسجيل الدخول.
    // نجرب هذه الصيغة فقط إذا لم تنجح الطريقة الأساسية.
    if (data is! Map || data['token'] == null) {
      try {
        data = await _post('login', {
          'username': username,
          'password': password,
          'language': 'en',
          'session_id': _newSessionId(),
        }, authenticated: false);
      } catch (e) {
        if (firstError != null) {
          throw SasApiException(
            'فشل تسجيل الدخول بالطريقتين: $firstError | $e',
          );
        }
        rethrow;
      }
    }

    // بعض خوادم SAS (مثل resller.nbtel.iq) تتطلب بيانات من نوع form-encoded
    // بدلاً من JSON. نجرب هذه الطريقة إذا فشلت كل الطرق السابقة بـ 403.
    if (data is! Map || data['token'] == null) {
      try {
        data = await _loginFormEncoded(username, password);
        if (data is! Map || data['token'] == null) {
          throw SasApiException('لا يحتوي الرد على رمز دخول');
        }
      } catch (e) {
        debugPrint('Form-encoded login also failed: $e');
      }
    }

    if (data is! Map || data['token'] == null) {
      throw SasApiException('تم الاتصال لكن لم يرجع SAS رمز دخول Token');
    }

    _token = data['token'].toString();
  }

  /// محاولة تسجيل دخول ببيانات من نوع form-encoded بدلاً من JSON
  /// يستخدمها بعض خوادر SAS مثل resller.nbtel.iq
  Future<dynamic> _loginFormEncoded(String username, String password) async {
    final uri = _uriFor('login');
    final formBody = {
      'username': username,
      'password': password,
      'language': 'en',
    };
    final headers = <String, String>{
      'Content-Type': 'application/x-www-form-urlencoded',
      'Accept': 'application/json, text/plain, */*',
      if (!kIsWeb) ...{
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        'Accept-Language': 'en-US,en;q=0.9',
        'Referer': '$_sasOrigin/',
      },
    };
    _addProxyTarget(headers);
    final response = await http
        .post(uri, headers: headers, body: formBody)
        .timeout(const Duration(seconds: 45));
    debugPrint('Form login STATUS: ${response.statusCode}');
    if (response.statusCode == 403) {
      throw SasApiException('SAS رفع 403 على تسجيل الدخول (form-encoded)');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SasApiException('SAS رجع خطأ HTTP ${response.statusCode}');
    }
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map && decoded['token'] != null) {
        _cookieHeaders.addAll(response.headers);
        return decoded;
      }
      return decoded;
    } catch (_) {
      throw SasApiException('رد SAS غير مفهوم (form-encoded)');
    }
  }

  /// يكتشف إذا كان الخطأ ناتجاً عن رفض 403 (من البروكسي أو من SAS مباشرة)
  static bool _is403Error(Object e) {
    final msg = e.toString();
    if (!msg.contains('403')) return false;
    return _isProxyBlockedError(e) ||
        msg.contains('Forbidden') ||
        msg.contains('HTTP 403');
  }

  /// يكتشف إذا كان الخطأ ناتجاً عن رفض السيرفر العلوي للبروكسي (403)
  static bool _isProxyBlockedError(Object e) {
    final msg = e.toString();
    return msg.contains('403') &&
        (msg.contains('upstream returned HTML') ||
            msg.contains('Forbidden') ||
            msg.contains('HTML error'));
  }

  Future<dynamic> fetchUsers() async {
    if (_token == null) await login();

    final all = <Map<String, dynamic>>[];
    final seenUsers = <String>{};
    final seenPages = <String>{};
    const pageSize = 100;

    for (var page = 1; page <= 200; page++) {
      dynamic response;
      Object? lastError;

      for (var attempt = 1; attempt <= 3; attempt++) {
        try {
          debugPrint('[Reseller] fetchUsers page=$page');
          response = await _post('index/user', {
            'page': page,
            'current': page,
            'page_no': page,
            'start': (page - 1) * pageSize,
            'offset': (page - 1) * pageSize,
            'limit': pageSize,
            'length': pageSize,
            'per_page': pageSize,
            'page_size': pageSize,
          });
          lastError = null;
          break;
        } catch (e) {
          lastError = e;
          if (attempt < 3) {
            await Future.delayed(Duration(seconds: attempt));
          }
        }
      }

      if (lastError != null) throw lastError;
      final rows = _extractRows(response);
      if (rows.isEmpty) break;

      final firstProfileName = rows.isNotEmpty
          ? (rows.first['profile_name'] ??
                    rows.first['profile'] ??
                    rows.first['package_name'] ??
                    rows.first['package'] ??
                    '')
                .toString()
          : 'none';
      debugPrint('SAS fetchUsers row0 profile_name=$firstProfileName');

      // بصمة الصفحة تمنع الدوران إذا تجاهل SAS رقم الصفحة وأعاد نفس البيانات.
      final pageFingerprint = rows
          .map((row) {
            return (row['id'] ??
                    row['user_id'] ??
                    row['uid'] ??
                    row['username'] ??
                    row['user'] ??
                    row)
                .toString();
          })
          .join('|');
      if (!seenPages.add(pageFingerprint)) break;

      var addedThisPage = 0;
      for (final row in rows) {
        final key =
            (row['id'] ??
                    row['user_id'] ??
                    row['uid'] ??
                    row['username'] ??
                    row['user'] ??
                    row)
                .toString();
        if (seenUsers.add(key)) {
          all.add(row);
          addedThisPage++;
        }
      }

      if (addedThisPage == 0) break;

      // لا نفترض حجم صفحة SAS؛ بعض السيرفرات ترجع 10 فقط حتى لو طلبنا 25.
      // نستمر إلى أن ترجع صفحة فارغة أو تتكرر نفس الصفحة.
      // بدون تأخير صناعي بين الصفحات؛ سرعة الجلب تعتمد على SAS نفسه.
    }

    return all;
  }

  Future<dynamic> createUser({
    required String username,
    required String password,
    required int profileId,
    required int parentId,
    required String firstName,
    required String lastName,
  }) async {
    if (_token == null) await login();
    return _post('user', {
      'username': username.trim(),
      'password': password,
      'confirm_password': password,
      'profile_id': profileId,
      'parent_id': parentId,
      'firstname': firstName.trim(),
      'lastname': lastName.trim(),
    });
  }

  Future<dynamic> updateUser({
    required String userId,
    required Map<String, dynamic> currentData,
    required String username,
    required String fullName,
    required String phone,
    required String address,
    required String ip,
    bool allowNameUpdate = false,
  }) async {
    if (_token == null) await login();

    // نبدأ من بيانات SAS الخام نفسها حتى لا نسقط حقولاً مطلوبة من الخادم.
    final payload = Map<String, dynamic>.from(currentData);
    final parts = fullName.trim().split(RegExp(r'\s+'));
    final firstName = parts.isEmpty ? fullName.trim() : parts.first;

    String readExistingValue(List<String> keys) {
      for (final key in keys) {
        if (payload.containsKey(key) && payload[key] != null) {
          return payload[key].toString().trim();
        }
      }
      return '';
    }

    void setExistingOr(
      String preferred,
      List<String> alternatives,
      dynamic value,
    ) {
      String? target;
      if (payload.containsKey(preferred)) {
        target = preferred;
      } else {
        for (final key in alternatives) {
          if (payload.containsKey(key)) {
            target = key;
            break;
          }
        }
      }
      payload[target ?? preferred] = value;
    }

    setExistingOr('username', ['user', 'user_name', 'login'], username.trim());

    // لا نغيّر اسم SAS إلا إذا تغيّر الاسم فعلياً من داخل التطبيق.
    final existingFirst = readExistingValue(['firstname', 'first_name']);
    final existingLast = readExistingValue(['lastname', 'last_name']);
    final existingFull = [
      existingFirst,
      existingLast,
    ].where((v) => v.isNotEmpty && v != '-').join(' ').trim();
    final requestedFull = fullName.trim();
    final shouldUpdateName =
        requestedFull.isNotEmpty &&
        existingFull.isNotEmpty &&
        requestedFull != existingFull;

    if (allowNameUpdate && shouldUpdateName && firstName.trim().isNotEmpty) {
      // عند التعديل من التطبيق نحدّث الاسم الأول فقط ونترك اسم العائلة كما هو في SAS.
      setExistingOr('firstname', ['first_name'], firstName.trim());
    }

    if (phone.trim().isNotEmpty) {
      setExistingOr('phone', [
        'mobile',
        'phone_number',
        'mobile_number',
      ], phone.trim());
    }
    if (address.trim().isNotEmpty) {
      setExistingOr('address', ['location'], address.trim());
    }
    if (ip.trim().isNotEmpty) {
      setExistingOr('ip', [
        'ip_address',
        'static_ip',
        'framed_ip_address',
      ], ip.trim());
    }

    return _put('user/$userId', payload);
  }

  Future<dynamic> disableUsers(List<int> userIds) async {
    if (userIds.isEmpty) {
      throw SasApiException('لم يتم تحديد أي مشترك للتعطيل');
    }
    if (_token == null) await login();

    // SAS real request:
    // POST /api/user/disable
    // encrypted body before encryption: {"user_ids":[...]}
    return _post('user/disable', {'user_ids': userIds});
  }

  Future<dynamic> disableUser(int userId) {
    return disableUsers([userId]);
  }

  Future<dynamic> enableUsers(List<int> userIds) async {
    if (userIds.isEmpty) {
      throw SasApiException('لم يتم تحديد أي مشترك لإلغاء التعطيل');
    }
    if (_token == null) await login();

    // SAS counterpart of /user/disable.
    return _post('user/enable', {'user_ids': userIds});
  }

  Future<dynamic> enableUser(int userId) {
    return enableUsers([userId]);
  }

  Future<dynamic> extendUser({
    required int userId,
    required int profileId,
    required String transactionId,
    String method = 'reward_points',
  }) async {
    if (_token == null) await login();

    // HAR الحقيقي يجلب تفاصيل Extension المختار قبل التنفيذ:
    // GET /api/profile/{profileId}
    await fetchProfileDetails(profileId);

    // ثم POST /api/user/extend
    final response = await _post('user/extend', {
      'user_id': userId,
      'profile_id': profileId,
      'method': method,
      'transaction_id': transactionId,
    });

    if (response is Map) {
      final status = response['status'];
      final success = response['success'];
      final message =
          (response['message'] ??
                  response['msg'] ??
                  response['error'] ??
                  response['errors'] ??
                  '')
              .toString();
      final low = message.toLowerCase();

      if (success == false ||
          status == false ||
          status == -1 ||
          status == '-1' ||
          status == 0 ||
          status == '0' ||
          (status is num && status >= 400) ||
          low.contains('fail') ||
          low.contains('error')) {
        if (low.contains('insufficient_balance') ||
            low.contains('insufficient balance')) {
          throw SasApiException('الرصيد غير كافٍ');
        }
        throw SasApiException(
          message.trim().isEmpty ? 'رفض SAS عملية التمديد' : message,
        );
      }
    }

    return response;
  }

  Future<dynamic> changeUserProfile({
    required int userId,
    required int profileId,
    String changeType = 'immediate',
  }) async {
    if (_token == null) await login();

    // HAR الحقيقي:
    // POST /api/user/changeProfile
    // {user_id, profile_id, change_type: immediate}
    final response = await _post('user/changeProfile', {
      'user_id': userId,
      'profile_id': profileId,
      'change_type': changeType,
    });

    if (response is Map) {
      final status = response['status'];
      final success = response['success'];
      final message =
          (response['message'] ?? response['msg'] ?? response['error'] ?? '')
              .toString();
      final low = message.toLowerCase();

      if (success == false ||
          status == false ||
          status == -1 ||
          status == '-1' ||
          status == 0 ||
          status == '0' ||
          (status is num && status >= 400) ||
          low.contains('fail') ||
          low.contains('error')) {
        throw SasApiException(
          message.trim().isEmpty ? 'رفض SAS تغيير الباقة' : message,
        );
      }
    }
    return response;
  }

  dynamic _unwrapSasData(dynamic value) {
    dynamic v = value;
    for (var i = 0; i < 3; i++) {
      if (v is Map && v['data'] != null) {
        v = v['data'];
      } else {
        break;
      }
    }
    return v;
  }

  dynamic _firstDeep(dynamic node, List<String> keys) {
    if (node is Map) {
      for (final key in keys) {
        if (node[key] != null) return node[key];
      }
      for (final value in node.values) {
        final found = _firstDeep(value, keys);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final value in node) {
        final found = _firstDeep(value, keys);
        if (found != null) return found;
      }
    }
    return null;
  }

  num? _asNum(dynamic v) {
    if (v is num) return v;
    return num.tryParse((v ?? '').toString().replaceAll(',', '').trim());
  }

  /// مضيف رابط SAS بأحرف صغيرة، أو فارغ إن تعذّر تحليله. نقية وقابلة للاختبار:
  /// تعتمد المضيف لا نص الرابط كاملاً فلا تنخدع بظهور الاسم في المسار.
  static String _hostOf(String serverUrl) {
    final value = serverUrl.trim();
    if (value.isEmpty) return '';
    final withScheme = value.contains('://') ? value : 'https://$value';
    return (Uri.tryParse(withScheme)?.host ?? '').toLowerCase();
  }

  /// التفعيل بالبطاقة (اختيار PIN غير مستخدم ثم method=card) مدعوم لـ otto-isp
  /// ولوحة reseller.nbtel.iq — كلاهما من عائلة SAS4 ويؤكّد المستخدم عمله فيهما.
  static bool supportsCardActivation(String serverUrl) {
    final host = _hostOf(serverUrl);
    if (host.isEmpty) return false;
    return host == 'otto-isp.com' ||
        host.endsWith('.otto-isp.com') ||
        host == 'reseller.nbtel.iq' ||
        host == 'reseller.nbtle.iq';
  }

  /// متجر الكروت (VoucherStore: رصيد المكتب وشراء كروت جديدة) تطبيق PHP منفصل
  /// خاص بـ otto-isp. nbtel لا يملكه، فله التفعيل بالبطاقة فقط دون متجر.
  static bool supportsCardStore(String serverUrl) {
    final host = _hostOf(serverUrl);
    if (host.isEmpty) return false;
    return host == 'otto-isp.com' || host.endsWith('.otto-isp.com');
  }

  /// Payload تفعيل البطاقة في SAS4: نفس تفعيل الرصيد لكن method=card و pin=رقم
  /// البطاقة. البنية مطابقة لما التُقط (وفُكّ تشفيره) من لوحة otto-isp.
  static Map<String, dynamic> buildCardActivatePayload({
    required int userId,
    required String pin,
    required String transactionId,
    num? price,
    num? units,
    dynamic issueInvoice,
  }) {
    return <String, dynamic>{
      'method': 'card',
      'pin': pin,
      'user_id': userId,
      'money_collected': 1,
      'comments': null,
      'user_price': price ?? 1,
      'issue_invoice': issueInvoice ?? 0,
      'transaction_id': transactionId,
      'activation_units': units ?? 1,
    };
  }

  /// ترجمة رموز أخطاء SAS المعروفة إلى العربية؛ غير المعروف يبقى كما هو.
  static String translateSasError(String raw) {
    final c = raw.trim().toLowerCase();
    if (c.contains('invalid_card') || c.contains('card_invalid')) {
      return 'البطاقة غير صالحة أو مُستعملة';
    }
    if (c.contains('card_used') || c.contains('used_card')) {
      return 'البطاقة مستعملة مسبقاً';
    }
    if (c.contains('card_expired') || c.contains('expired_card')) {
      return 'البطاقة منتهية الصلاحية';
    }
    return raw;
  }

  Future<dynamic> activateUser(
    int userId, {
    String? notifyPhone,
    String? notifyMessage,
    String? cardPin,
  }) async {
    if (_token == null) await login();

    // v095 متعدد الشركات:
    // المصدر الأساسي دائماً هو activationData من نفس SAS المتصل حالياً.
    final rawActivation = await _get('user/activationData/$userId');
    final activation = _unwrapSasData(rawActivation);

    final profileId = int.tryParse(
      (_firstDeep(activation, ['profile_id', 'profileId']) ?? '').toString(),
    );

    // نجلب profile من نفس الشركة إذا توفر، ولا نفشل العملية إن لم يتوفر.
    dynamic profile;
    if (profileId != null) {
      try {
        profile = await _get('profile/$profileId');
      } catch (_) {}
    }

    // اكتشاف طريقة الدفع من رد الشركة نفسها.
    final explicitMethod = _firstDeep(activation, [
      'method',
      'activation_method',
      'payment_method',
      'pay_method',
      'default_method',
    ]);

    final rewardPoints = _asNum(
      _firstDeep(activation, ['reward_points', 'points', 'available_points']),
    );

    final requiredPoints = _asNum(
      _firstDeep(activation, ['required_points', 'points_required']),
    );

    final requiredAmount = _asNum(
      _firstDeep(activation, [
        'required_amount',
        'n_required_amount',
        'amount_required',
      ]),
    );

    String method;
    if (explicitMethod != null && explicitMethod.toString().trim().isNotEmpty) {
      method = explicitMethod.toString().trim();
    } else if (requiredPoints != null &&
        requiredPoints > 0 &&
        rewardPoints != null &&
        rewardPoints >= requiredPoints) {
      // لا نعتمد reward_points عندما required_points = 0 لأن بعض أنظمة SAS
      // تعتبرها تفعيل Credit وليس نقاط.
      method = 'reward_points';
    } else {
      // SAS Radius الشائع وحساب SpeedNet الحقيقي.
      method = 'credit';
    }

    final price =
        _asNum(
          _firstDeep(activation, [
            'user_price',
            'price',
            'unit_price',
            'amount',
            'total',
            'required_amount',
          ]),
        ) ??
        _asNum(
          _firstDeep(profile, ['user_price', 'price', 'unit_price', 'amount']),
        );

    final units =
        _asNum(
          _firstDeep(activation, [
            'activation_units',
            'units',
            'unit',
            'months',
          ]),
        ) ??
        1;

    final issueInvoiceRaw = _firstDeep(activation, [
      'issue_invoice',
      'invoice',
      'create_invoice',
    ]);

    dynamic issueInvoice = issueInvoiceRaw;
    issueInvoice ??= 0;

    final tx = '${DateTime.now().microsecondsSinceEpoch}-$userId';

    // Payload مرن: الحقول الأساسية + حقول SAS الحديثة.
    // السيرفر المتصل هو الذي يقرر القيم من activationData.
    final trimmedCard = cardPin?.trim() ?? '';
    final Map<String, dynamic> payload;
    if (trimmedCard.isNotEmpty) {
      // تفعيل بالبطاقة: method=card و pin=رقم البطاقة؛ قيمة البطاقة تحدد الباقة
      // في SAS، والتسجيل المالي للوكيل لا يتغير.
      payload = buildCardActivatePayload(
        userId: userId,
        pin: trimmedCard,
        transactionId: tx,
        price: price,
        units: units,
        issueInvoice: issueInvoice,
      );
    } else {
      payload = <String, dynamic>{
        'method': method,
        'user_id': userId,
        'issue_invoice': issueInvoice,
        'transaction_id': tx,
      };
      if (method == 'credit') {
        payload['pin'] = '';
        payload['money_collected'] =
            _asNum(_firstDeep(activation, ['money_collected'])) ?? 1;
        if (price != null) payload['user_price'] = price;
        if (requiredAmount != null) payload['required_amount'] = requiredAmount;
        payload['activation_units'] = units;
      } else {
        // بعض نسخ SAS تتطلب حقولاً إضافية مع reward_points.
        payload['units'] = units;
        if (rewardPoints != null) payload['points'] = rewardPoints;
        if (requiredPoints != null) payload['points_required'] = requiredPoints;
        if (price != null) payload['price'] = price;
        if (requiredAmount != null) payload['required_amount'] = requiredAmount;
      }
    }

    final response = await _post('user/activate', payload);

    if (response is Map) {
      final status = response['status'];
      final success = response['success'];
      final message =
          (response['message'] ??
                  response['msg'] ??
                  response['error'] ??
                  response['errors'] ??
                  '')
              .toString();
      final text = message.toLowerCase();

      final explicitFailure =
          success == false ||
          status == false ||
          status == -1 ||
          status == '-1' ||
          status == 0 ||
          status == '0' ||
          (status is num && status >= 400) ||
          text.contains('fail') ||
          text.contains('error');

      if (explicitFailure) {
        throw SasApiException(
          message.trim().isEmpty
              ? 'رفض SAS عملية التفعيل'
              : translateSasError(message),
        );
      }

      final sasDeductionAmount = requiredAmount ?? price;
      if (sasDeductionAmount != null) {
        return <String, dynamic>{
          ...Map<String, dynamic>.from(response),
          '_sas_deduction_amount': sasDeductionAmount,
        };
      }
    }
    return response;
  }

  Future<dynamic> fetchProfileDetails(int profileId) async {
    if (_profileCache.containsKey(profileId)) {
      return _profileCache[profileId];
    }

    if (_token == null) await login();

    final result = await _get('profile/$profileId');

    _profileCache[profileId] = result;

    debugPrint('PROFILE RESULT TYPE: ${result.runtimeType}');
    debugPrint('PROFILE RESULT: $result');

    return result;
  }

  Future<Map<String, dynamic>> fetchDashboardWidgets() async {
    if (_token == null) await login();

    // Endpoints confirmed from the uploaded HAR.
    const widgets = <String, String>{
      'users_count': 'wd_users_count',
      'users_active_count': 'wd_users_active_count',
      'users_online': 'wd_users_online',
      'users_expired_count': 'wd_users_expired_count',
      'users_expiring_in_3_days': 'wd_users_expiring_in_3_days',
      'balance': 'wd_balance',
      'reward_points': 'wd_reward_points',
      'outstanding_debts': 'wd_outstanding_debts',
      'users_expiring_today': 'wd_users_expiring_today',
    };

    final result = <String, dynamic>{};

    // Parallel requests: much faster than waiting one-by-one.
    final entries = await Future.wait(
      widgets.entries.map((e) async {
        try {
          final value = await _get('widgetData/internal/${e.value}');
          return MapEntry<String, dynamic>(e.key, value);
        } catch (_) {
          return MapEntry<String, dynamic>(e.key, null);
        }
      }),
    );

    for (final e in entries) {
      result[e.key] = e.value;
    }
    return result;
  }

  Future<dynamic> fetchUserOverview(int userId) async {
    if (_token == null) await login();
    return await _get('user/overview/$userId');
  }

  Future<dynamic> fetchUser(int userId) async {
    if (_token == null) await login();
    return await _get('user/$userId');
  }

  Future<List<Map<String, dynamic>>> fetchExtendProfiles(int userId) async {
    if (_token == null) await login();

    // التسلسل المثبت من HAR:
    // extensionData للمشترك -> profile_id الحالي -> allowedExtensions
    final extensionData = await _get('user/extensionData/$userId');
    dynamic data = extensionData;
    if (extensionData is Map && extensionData['data'] != null) {
      data = extensionData['data'];
    }
    if (data is! Map) {
      throw SasApiException('رد extensionData غير مفهوم');
    }

    final currentProfileId = int.tryParse(
      (data['profile_id'] ?? data['profileId'] ?? '').toString(),
    );
    if (currentProfileId == null) {
      throw SasApiException('لم يرجع SAS البروفايل الحالي للمشترك');
    }

    // معرفات الباقات تتكرر بين ساسات مختلفة.
    final cacheKey =
        '${settings.serverUrl}|${settings.username}|$currentProfileId';
    final cachedAt = _extensionCacheAt[cacheKey];
    final cached = _extensionCache[cacheKey];
    List<Map<String, dynamic>> rows;

    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < const Duration(seconds: 60)) {
      rows = cached.map((e) => Map<String, dynamic>.from(e)).toList();
    } else {
      final allowed = await _get('allowedExtensions/$currentProfileId');
      rows = _extractRows(allowed);
      _extensionCache[cacheKey] = rows
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      _extensionCacheAt[cacheKey] = DateTime.now();
    }

    if (rows.isEmpty) {
      throw SasApiException('لا توجد Extensions مسموحة لهذا الاشتراك');
    }

    return rows
        .where((e) => e['id'] != null)
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<List<Map<String, dynamic>>> fetchProfiles({int managerId = 5}) async {
    if (_token == null) await login();
    final response = await _get('list/profile/$managerId');
    return _extractRows(response);
  }

  Future<List<Map<String, dynamic>>> fetchConnectedSessions() async {
    if (_token == null) await login();

    final allRows = <Map<String, dynamic>>[];
    final seenPages = <String>{};
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    const pageSize = 100;
    lastSessionsComplete = false;

    for (int page = 1; page <= 100; page++) {
      if (DateTime.now().isAfter(deadline)) {
        debugPrint('ONLINE session lookup deadline reached, stop.');
        break;
      }
      debugPrint('[Reseller] fetchConnectedSessions page=$page');
      final response = await _post('index/online', {
        'page': page,
        'current': page,
        'page_no': page,
        'start': (page - 1) * pageSize,
        'offset': (page - 1) * pageSize,
        'limit': pageSize,
        'length': pageSize,
        'per_page': pageSize,
        'page_size': pageSize,
      });

      final rows = _extractRows(response);

      debugPrint('ONLINE PAGE $page -> ${rows.length}');

      if (rows.isEmpty) {
        lastSessionsComplete = true;
        break;
      }

      final fingerprint = rows
          .map((e) => (e['id'] ?? e['username'] ?? '').toString())
          .join('|');

      if (!seenPages.add(fingerprint)) {
        debugPrint('ONLINE repeated page, stop.');
        lastSessionsComplete = true;
        break;
      }

      allRows.addAll(rows);
    }

    debugPrint('TOTAL ONLINE USERS = ${allRows.length}');
    return allRows;
  }

  Future<List<Map<String, dynamic>>> fetchParents() async {
    if (_token == null) await login();
    final response = await _get('manager');

    // manager endpoint may return one object or a list depending on SAS permissions.
    if (response is List) {
      return response
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    if (response is Map) {
      final m = Map<String, dynamic>.from(response);
      for (final key in ['data', 'rows', 'items', 'result', 'managers']) {
        final v = m[key];
        if (v is List) {
          return v
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        if (v is Map) return [Map<String, dynamic>.from(v)];
      }
      return [m];
    }
    return const [];
  }

  /// الوكلاء تحت هذا الحساب (index/manager) بكل الصفحات.
  Future<List<SasSubManager>> fetchSubManagers() async {
    if (_token == null) await login();
    final result = <SasSubManager>[];
    for (var page = 1; page <= 20; page++) {
      final response = await _post('index/manager', {
        'page': page,
        'count': 100,
        'sortBy': 'username',
        'direction': 'asc',
        'search': '',
        'columns': [
          'username',
          'firstname',
          'lastname',
          'balance',
          'loan_balance',
          'name',
          'username',
          'users_count',
        ],
      });
      result.addAll(SasSubManager.parseList(response));
      final last = response is Map
          ? int.tryParse('${response['last_page'] ?? ''}') ?? page
          : page;
      if (page >= last) break;
    }
    return result;
  }

  Future<dynamic> fetchExtensionData(int userId) async {
    if (_token == null) await login();
    return _get('user/extensionData/$userId');
  }

  Future<Map<String, dynamic>> fetchDashboardWallet(int userId) async {
    final raw = await fetchExtensionData(userId);

    dynamic findValue(dynamic node, List<String> wantedKeys) {
      if (node is Map) {
        for (final entry in node.entries) {
          final key = entry.key.toString().toLowerCase().trim();
          if (wantedKeys.contains(key) && entry.value != null) {
            return entry.value;
          }
        }
        for (final value in node.values) {
          final found = findValue(value, wantedKeys);
          if (found != null) return found;
        }
      } else if (node is List) {
        for (final value in node) {
          final found = findValue(value, wantedKeys);
          if (found != null) return found;
        }
      }
      return null;
    }

    dynamic balance = findValue(raw, const ['balance', 'user_balance']);

    dynamic rewardPoints = findValue(raw, const [
      'reward_points.balance',
      'reward_points_balance',
      'rewardpoints.balance',
    ]);

    if (rewardPoints == null) {
      dynamic rewards = findValue(raw, const ['reward_points', 'rewardpoints']);
      if (rewards is Map) {
        rewardPoints =
            rewards['balance'] ?? rewards['points'] ?? rewards['value'];
      } else if (rewards is num) {
        rewardPoints = rewards;
      }
    }

    if (balance == null && rewardPoints == null) {
      throw SasApiException(
        'رد extensionData لا يحتوي بيانات الرصيد أو النقاط',
      );
    }

    return <String, dynamic>{'balance': balance, 'reward_points': rewardPoints};
  }

  Future<SasFinancialPage> fetchFinancialReport(
    SasFinancialReportType type, {
    int page = 1,
    int count = 10,
    String search = '',
  }) async {
    if (_token == null) await login();
    final response = await _post(
      _financialReportRoute(type),
      buildFinancialReportPayload(
        type,
        page: page,
        count: count,
        search: search,
      ),
    );
    if (response is! Map) {
      throw SasApiException('رد تقرير SAS غير مفهوم');
    }
    return parseFinancialReportResponse(
      response,
      requestedPage: page,
      requestedCount: count,
    );
  }

  static SasFinancialPage parseFinancialReportResponse(
    dynamic response, {
    required int requestedPage,
    required int requestedCount,
  }) {
    final rows = _extractRows(response);

    int? deepNumber(dynamic node, List<String> keys) {
      if (node is Map) {
        for (final key in keys) {
          if (node.containsKey(key)) {
            final value = node[key];
            final parsed = value is num
                ? value.toInt()
                : int.tryParse((value ?? '').toString());
            if (parsed != null) return parsed;
          }
        }
        for (final key in const ['pagination', 'meta', 'data', 'result']) {
          if (node.containsKey(key)) {
            final parsed = deepNumber(node[key], keys);
            if (parsed != null) return parsed;
          }
        }
      }
      return null;
    }

    final currentPage =
        deepNumber(response, const ['current_page', 'currentPage', 'page']) ??
        requestedPage;
    final total =
        deepNumber(response, const [
          'total',
          'recordsTotal',
          'total_count',
          'totalCount',
          'count_all',
        ]) ??
        rows.length;
    var lastPage = deepNumber(response, const [
      'last_page',
      'lastPage',
      'page_count',
      'pageCount',
      'total_pages',
      'totalPages',
    ]);
    if (lastPage == null && total > rows.length && requestedCount > 0) {
      lastPage = (total / requestedCount).ceil();
    }
    lastPage ??= rows.length >= requestedCount ? currentPage + 1 : currentPage;

    return SasFinancialPage(
      rows: rows,
      currentPage: currentPage < 1 ? requestedPage : currentPage,
      lastPage: lastPage < currentPage ? currentPage : lastPage,
      total: total,
    );
  }

  Future<SasManagerJournalMonth> fetchManagerJournalMonth(
    DateTime month,
  ) async {
    final monthStart = DateTime(month.year, month.month);
    final nextMonth = DateTime(month.year, month.month + 1);
    final entries = <SasManagerJournalEntry>[];
    var page = 1;
    var lastPage = 1;

    do {
      final result = await fetchFinancialReport(
        SasFinancialReportType.managerJournal,
        page: page,
        count: 100,
      );
      lastPage = result.lastPage;
      final pageEntries = result.rows
          .map(SasManagerJournalEntry.fromJson)
          .where((entry) => entry.at.year > 1970)
          .toList();
      entries.addAll(
        pageEntries.where(
          (entry) =>
              !entry.at.isBefore(monthStart) && entry.at.isBefore(nextMonth),
        ),
      );
      final reachedOlderRows = pageEntries.any(
        (entry) => entry.at.isBefore(monthStart),
      );
      if (reachedOlderRows || pageEntries.isEmpty) break;
      page++;
    } while (page <= lastPage && page <= 500);

    entries.sort((a, b) => b.at.compareTo(a.at));
    return SasManagerJournalMonth(entries: entries);
  }

  static Map<String, dynamic> buildFinancialReportPayload(
    SasFinancialReportType type, {
    int page = 1,
    int count = 10,
    String search = '',
  }) {
    const columns = <SasFinancialReportType, List<String>>{
      SasFinancialReportType.activations: [
        'created_at',
        'username',
        'firstname',
        'lastname',
        'username',
        'name',
        'price',
        'user_price',
        'old_expiration',
        'new_expiration',
        'activation_method',
        'user_activations_count',
        'refunded',
      ],
      SasFinancialReportType.managerInvoices: [
        'invoice_number',
        'created_at',
        'type',
        'username',
        'amount',
        'description',
        'username',
        'payment_method',
        'comments',
        'paid',
      ],
      SasFinancialReportType.managerJournal: [
        'created_at',
        'cr',
        'dr',
        'amount',
        'balance',
        'operation',
        'description',
        'comment',
      ],
      SasFinancialReportType.userInvoices: [
        'invoice_number',
        'due_date',
        'username',
        'type',
        'amount',
        'description',
        'username',
        'payment_method',
        'paid',
      ],
    };
    return <String, dynamic>{
      'page': page < 1 ? 1 : page,
      'count': count < 1 ? 10 : count,
      'sortBy': type == SasFinancialReportType.activations
          ? 'id'
          : 'created_at',
      'direction': 'desc',
      'search': search.trim(),
      'columns': columns[type]!,
    };
  }

  String _financialReportRoute(SasFinancialReportType type) {
    switch (type) {
      case SasFinancialReportType.activations:
        return 'index/activations';
      case SasFinancialReportType.managerInvoices:
        return 'index/ManagerInvoices';
      case SasFinancialReportType.managerJournal:
        return 'index/ManagerJournal';
      case SasFinancialReportType.userInvoices:
        return 'index/UserInvoices';
    }
  }

  Future<int> testConnection() async {
    debugPrint('Testing connection to SAS...');

    // Check proxy only when it is explicitly enabled for Flutter Web.
    if (kIsWeb && !useDirectConnection) {
      final proxyUrl = _webProxyBase;
      if (proxyUrl.isEmpty) {
        throw SasApiException(
          'رابط البروكسي غير محدد\n\n'
          'الحلول:\n'
          '1. انشر بروكسي SAS على Render\n'
          '2. شغّل التطبيق مع SAS_WEB_PROXY_URL أو احفظ رابط البروكسي في الإعدادات\n\n'
          'يجب أن يكون الرابط HTTPS',
        );
      }

      // Check proxy health
      final proxyOk = await checkProxyHealth();
      if (!proxyOk) {
        throw SasApiException(
          'البروكسي غير متاح\n\n'
          'تأكد من:\n'
          '1. نشر البروكسي على Render وأن /health يعمل\n'
          '2. تحديث رابط البروكسي في SAS_WEB_PROXY_URL أو إعدادات التطبيق\n'
          '3. أن الرابط يبدأ بـ https://\n\n'
          'رابط البروكسي الحالي: $proxyUrl',
        );
      }
    }

    await login().timeout(const Duration(seconds: 20));
    final users = await fetchUsers().timeout(const Duration(seconds: 30));
    debugPrint('Connection successful!');
    return _extractRows(users).length;
  }

  List<Map<String, dynamic>> extractUsers(dynamic response) =>
      _extractRows(response);

  static List<Map<String, dynamic>> _extractRows(dynamic v) {
    dynamic x = v;
    if (x is Map) {
      for (final key in [
        'data',
        'rows',
        'users',
        'items',
        'records',
        'activations',
        'result',
      ]) {
        if (x[key] is List) {
          x = x[key];
          break;
        }
        if (x[key] is Map) {
          final nested = _extractRows(x[key]);
          if (nested.isNotEmpty) return nested;
        }
      }
    }
    if (x is List) {
      return x
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return const [];
  }

  // ======== متجر الكروت (VoucherStore) — otto-isp ========
  // تطبيق PHP منفصل عن لوحة الإدارة، بجسم JSON صريح (لا تشفير). يعيد استخدام
  // جلسة SAS نفسها (توكن Bearer + ترويسات الوكيل/البروكسي).

  String get _voucherBase {
    final base = _base.endsWith('/')
        ? _base.substring(0, _base.length - 1)
        : _base;
    const adminSeg = '/admin/api/index.php/api';
    const voucherSeg = '/VoucherStore/index.php/api';
    if (base.contains(adminSeg)) {
      return base.replaceFirst(adminSeg, voucherSeg);
    }
    final origin = _sasOrigin.isNotEmpty ? _sasOrigin : base;
    final cleanOrigin = origin.endsWith('/')
        ? origin.substring(0, origin.length - 1)
        : origin;
    return '$cleanOrigin$voucherSeg';
  }

  Uri _voucherUri(String route) {
    final cleanRoute = route.startsWith('/') ? route : '/$route';
    return Uri.parse('$_voucherBase$cleanRoute');
  }

  dynamic _decodeVoucher(http.Response res) {
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw SasApiException('الجلسة غير مصرّح لها بمتجر الكروت');
    }
    if (res.statusCode >= 500) {
      throw SasApiException('تعذّر الاتصال بمتجر الكروت (${res.statusCode})');
    }
    try {
      return res.body.isEmpty ? null : jsonDecode(res.body);
    } catch (_) {
      throw SasApiException('رد متجر الكروت غير مفهوم');
    }
  }

  Map<String, String> _voucherHeaders({bool json = false}) {
    final headers = <String, String>{
      'Accept': 'application/json, text/plain, */*',
    };
    if (json) headers['Content-Type'] = 'application/json';
    _addProxyTarget(headers);
    if (_token != null) headers['authorization'] = 'Bearer $_token';
    return headers;
  }

  Future<dynamic> _voucherGet(String route) async {
    if (_token == null) await login();
    final uri = _voucherUri(route);
    var res = await _httpClient
        .get(uri, headers: _voucherHeaders())
        .timeout(const Duration(seconds: 45));
    if (res.statusCode == 401) {
      await login();
      res = await _httpClient
          .get(uri, headers: _voucherHeaders())
          .timeout(const Duration(seconds: 45));
    }
    return _decodeVoucher(res);
  }

  Future<dynamic> _voucherPostPlain(
    String route,
    Map<String, dynamic> body,
  ) async {
    if (_token == null) await login();
    final uri = _voucherUri(route);
    final encoded = jsonEncode(body);
    var res = await _httpClient
        .post(uri, headers: _voucherHeaders(json: true), body: encoded)
        .timeout(const Duration(seconds: 45));
    if (res.statusCode == 401) {
      await login();
      res = await _httpClient
          .post(uri, headers: _voucherHeaders(json: true), body: encoded)
          .timeout(const Duration(seconds: 45));
    }
    return _decodeVoucher(res);
  }

  /// رصيد المكتب من متجر الكروت.
  @override
  Future<double?> fetchVoucherBalance() async =>
      parseVoucherBalance(await _voucherGet('auth'));

  /// سجل شراء الكروت (الأحدث أولاً كما يعيدها الخادم).
  @override
  Future<List<VoucherPurchase>> fetchVoucherPurchases() async =>
      VoucherPurchase.parseList(await _voucherGet('purchase'));

  /// شراء كروت: يخصم من رصيد المكتب ويولّد كروتاً بأرقام PIN جديدة.
  /// يرمي SasApiException برسالة عربية عند الفشل.
  @override
  Future<String> buyVouchers({
    required int cardValue,
    required int quantity,
  }) async {
    final res = await _voucherPostPlain(
      'purchase',
      voucherBuyBody(cardValue: cardValue, quantity: quantity),
    );
    if (!voucherBuySucceeded(res)) {
      throw SasApiException(voucherResultMessage(res));
    }
    return voucherResultMessage(res);
  }

  /// سلاسل الكروت المملوكة (admin API المشفّر: POST index/series).
  /// لوحة nbtel ترسل الفئة بفاصل آلاف نقطة ("1.500"=1500)، فنحلّلها كتجميع؛
  /// otto يرسلها عشرية ("23000.000"=23000) فتبقى على التحليل الافتراضي.
  @override
  Future<List<CardSeries>> fetchCardSeries() async => CardSeries.parseList(
    await _post('index/series', cardSeriesQuery()),
    groupedThousands: _isResellerServer,
  );

  /// كروت سلسلة معيّنة مع أرقام الـ PIN (admin API: POST index/card/{series}).
  @override
  Future<List<CardPin>> fetchSeriesCards(String series) async =>
      CardPin.parseList(await _post('index/card/$series', seriesCardsQuery()));

  /// الكروت غير المستخدمة عبر السلاسل المتوفّرة (available>0)، الأحدث أولاً،
  /// محمّلةً بقيمة الكارت وسلسلته. يتوقّف بعد جمع [maxCards] لتقييد كلفة الشبكة.
  @override
  Future<List<CardPin>> fetchUnusedCards({int maxCards = 200}) async {
    final series = await fetchCardSeries();
    final out = <CardPin>[];
    for (final s in series) {
      if (s.available <= 0) continue;
      final cards = await fetchSeriesCards(s.series);
      for (final c in cards) {
        if (!c.isUsed) out.add(c.withSeriesInfo(s));
      }
      if (out.length >= maxCards) break;
    }
    return out;
  }

  Future<dynamic> _get(String route) async {
    final uri = _uriFor(route);
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/plain, */*',
    };
    if (!_directFallback) headers['Allow-Cache-Y'] = 'yes';
    if (kIsWeb && !_directFallback) headers['X-SAS-DIAG'] = '1';
    _addProxyTarget(headers);
    if (_token != null) headers['authorization'] = 'Bearer $_token';

    http.Response res;
    try {
      if (!_proxyFallback) _debugLog('SAS Direct: attempting connection');
      debugPrint('GET URL: $uri');
      res = await _httpClient
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 45));
      if (!_proxyFallback) _debugLog('SAS Direct: connected');
      debugPrint('GET STATUS: ${res.statusCode}');

      if (res.statusCode == 401) {
        // try to refresh token once
        try {
          await login();
          if (_token != null) headers['authorization'] = 'Bearer $_token';
          res = await _httpClient
              .get(uri, headers: headers)
              .timeout(const Duration(seconds: 45));
        } catch (_) {
          // fallthrough to error handling below
        }
      }
    } catch (e) {
      if (e is SasApiException) rethrow;
      if (!_proxyFallback) {
        _switchToProxyFallback();
        return _get(route);
      }
      throw SasApiException('تعذر جلب بيانات SAS: $e');
    }

    if (res.statusCode == 401 &&
        kIsWeb &&
        !useDirectConnection &&
        !_directFallback) {
      final body = res.body.trim();
      throw SasApiException(
        'رفض التوثيق من البروكسي (401) أثناء GET. '
        'تأكد أن SAS_PROXY_TOKEN في التشغيل يساوي token في Render. '
        '${body.isEmpty ? '' : 'Response: ${body.length > 180 ? body.substring(0, 180) : body}'}',
      );
    }

    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = res.body.trim();
      final detail = body.isEmpty || body.startsWith('<')
          ? ''
          : ': ${body.length > 180 ? body.substring(0, 180) : body}';
      throw SasApiException('SAS رجع خطأ HTTP ${res.statusCode}$detail');
    }

    try {
      return jsonDecode(res.body);
    } catch (_) {
      throw SasApiException('رد SAS غير مفهوم');
    }
  }

  Future<dynamic> _put(String route, Map<String, dynamic> payload) async {
    final uri = _uriFor(route);
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/plain, */*',
    };
    if (!_directFallback) headers['Allow-Cache-Y'] = 'yes';
    _addProxyTarget(headers);
    if (_token != null) headers['authorization'] = 'Bearer $_token';

    http.Response res;
    try {
      if (!_proxyFallback) _debugLog('SAS Direct: attempting connection');
      res = await _httpClient
          .put(
            uri,
            headers: headers,
            body: jsonEncode({
              'payload': _cryptoJsEncrypt(jsonEncode(payload), _passphrase),
            }),
          )
          .timeout(const Duration(seconds: 45));
      if (!_proxyFallback) _debugLog('SAS Direct: connected');

      if (res.statusCode == 502) {
        final connectionMode = useDirectConnection
            ? 'الاتصال المباشر'
            : 'البروكسي';
        throw SasApiException(
          'خطأ 502 من SAS عبر $connectionMode.\n'
          'تأكد من صحة رابط SAS وأن السيرفر متاح من هذا الجهاز/المتصفح.',
        );
      }

      if (res.statusCode == 401) {
        try {
          await login();
          if (_token != null) headers['authorization'] = 'Bearer $_token';
          res = await _httpClient
              .put(
                uri,
                headers: headers,
                body: jsonEncode({
                  'payload': _cryptoJsEncrypt(jsonEncode(payload), _passphrase),
                }),
              )
              .timeout(const Duration(seconds: 45));
        } catch (_) {}
      }
    } catch (e) {
      if (e is SasApiException) rethrow;
      if (!_proxyFallback) {
        _switchToProxyFallback();
        return _put(route, payload);
      }
      throw SasApiException('تعذر تعديل المشترك في SAS: $e');
    }

    if (res.statusCode == 401 &&
        kIsWeb &&
        !useDirectConnection &&
        !_directFallback) {
      final body = res.body.trim();
      throw SasApiException(
        'رفض التوثيق من البروكسي (401) أثناء PUT. '
        'تأكد أن SAS_PROXY_TOKEN في التشغيل يساوي token في Render. '
        '${body.isEmpty ? '' : 'Response: ${body.length > 180 ? body.substring(0, 180) : body}'}',
      );
    }

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SasApiException(
        'فشل تعديل SAS — HTTP ${res.statusCode}: '
        '${res.body.length > 160 ? res.body.substring(0, 160) : res.body}',
      );
    }

    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map && decoded['status'] != null) {
        final status = int.tryParse(decoded['status'].toString());
        if (status != null && status >= 400) {
          throw SasApiException('SAS رفض التعديل — status $status');
        }
      }
      return decoded;
    } catch (e) {
      if (e is SasApiException) rethrow;
      throw SasApiException(
        'تم إرسال PUT لكن رد SAS غير مفهوم: '
        '${res.body.length > 160 ? res.body.substring(0, 160) : res.body}',
      );
    }
  }

  Future<dynamic> _post(
    String route,
    Map<String, dynamic> payload, {
    bool authenticated = true,
    Map<String, String>? extraHeaders,
  }) async {
    final uri = _uriFor(route);
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/plain, */*',
    };
    if (!_directFallback) headers['Allow-Cache-Y'] = 'yes';
    if (kIsWeb && !_directFallback) headers['X-SAS-DIAG'] = '1';
    _addProxyTarget(headers);
    if (extraHeaders != null && extraHeaders.isNotEmpty) {
      headers.addAll(extraHeaders);
    }
    if (authenticated && _token != null) {
      headers['authorization'] = 'Bearer $_token';
    }
    http.Response res;
    try {
      if (!_proxyFallback) _debugLog('SAS Direct: attempting connection');
      res = await _httpClient
          .post(
            uri,
            headers: headers,
            body: jsonEncode({
              'payload': _cryptoJsEncrypt(jsonEncode(payload), _passphrase),
            }),
          )
          .timeout(const Duration(seconds: 45));
      if (!_proxyFallback) _debugLog('SAS Direct: connected');

      if (authenticated && res.statusCode == 401) {
        // attempt to refresh token once then retry
        try {
          await login();
          if (_token != null) headers['authorization'] = 'Bearer $_token';
          res = await _httpClient
              .post(
                uri,
                headers: headers,
                body: jsonEncode({
                  'payload': _cryptoJsEncrypt(jsonEncode(payload), _passphrase),
                }),
              )
              .timeout(const Duration(seconds: 45));
        } catch (_) {}
      }
    } catch (e) {
      if (e is SasApiException) rethrow;
      if (!_proxyFallback) {
        _switchToProxyFallback();
        return _post(
          route,
          payload,
          authenticated: authenticated,
          extraHeaders: extraHeaders,
        );
      }
      throw SasApiException('تعذر الاتصال بخادم SAS: $e');
    }
    if (res.statusCode == 401 &&
        kIsWeb &&
        !useDirectConnection &&
        !_directFallback) {
      final body = res.body.trim();
      throw SasApiException(
        'رفض التوثيق من البروكسي (401) أثناء POST. '
        'تأكد أن SAS_PROXY_TOKEN في التشغيل يساوي token في Render. '
        '${body.isEmpty ? '' : 'Response: ${body.length > 180 ? body.substring(0, 180) : body}'}',
      );
    }

    if (res.statusCode < 200 || res.statusCode >= 400) {
      final body = res.body.trim();
      final detail = body.isEmpty || body.startsWith('<')
          ? ''
          : ': ${body.length > 180 ? body.substring(0, 180) : body}';
      throw SasApiException('SAS رجع خطأ HTTP ${res.statusCode}$detail');
    }
    try {
      return jsonDecode(res.body);
    } catch (_) {
      throw SasApiException(
        'رد SAS غير مفهوم: ${res.body.length > 120 ? res.body.substring(0, 120) : res.body}',
      );
    }
  }

  String _cryptoJsEncrypt(String plainText, String passphrase) {
    final salt = Uint8List.fromList(
      List<int>.generate(8, (_) => Random.secure().nextInt(256)),
    );
    final derived = _evpBytesToKey(utf8.encode(passphrase), salt, 48);
    final key = enc.Key(Uint8List.fromList(derived.sublist(0, 32)));
    final iv = enc.IV(Uint8List.fromList(derived.sublist(32, 48)));
    final aes = enc.Encrypter(
      enc.AES(key, mode: enc.AESMode.cbc, padding: 'PKCS7'),
    );
    final cipher = aes.encrypt(plainText, iv: iv).bytes;
    final out = <int>[...ascii.encode('Salted__'), ...salt, ...cipher];
    return base64Encode(out);
  }

  List<int> _evpBytesToKey(List<int> password, List<int> salt, int length) {
    final out = <int>[];
    List<int> block = const [];
    while (out.length < length) {
      block = md5.convert(<int>[...block, ...password, ...salt]).bytes;
      out.addAll(block);
    }
    return out.sublist(0, length);
  }
}
