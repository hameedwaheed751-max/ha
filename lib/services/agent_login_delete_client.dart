import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

enum AgentLoginDeleteOutcome { deleted, dataStillExists, failed }

/// يطلب من الـ gateway حذف حساب الدخول (Firebase Auth) لوكيل حذف المدير
/// بياناته، فيستطيع الاشتراك من جديد بالبريد نفسه وبأي كلمة مرور. حذف الحساب
/// يحتاج صلاحيات الخادم، لذلك لا يتم من التطبيق مباشرة.
class AgentLoginDeleteClient {
  AgentLoginDeleteClient({
    String? gatewayUrl,
    http.Client? client,
    Future<String?> Function()? token,
    this.timeout = const Duration(seconds: 20),
  }) : _gatewayUrl = (gatewayUrl ?? _configuredGatewayUrl).replaceAll(
         RegExp(r'/+$'),
         '',
       ),
       _client = client ?? http.Client(),
       _token = token ?? _currentUserToken;

  static const String _configuredGatewayUrl = String.fromEnvironment(
    'WAHA_GATEWAY_URL',
    defaultValue: 'https://netagentiraq.duckdns.org',
  );

  final String _gatewayUrl;
  final http.Client _client;
  final Future<String?> Function() _token;
  final Duration timeout;

  static Future<String?> _currentUserToken() async {
    final token = await FirebaseAuth.instance.currentUser?.getIdToken();
    return (token == null || token.isEmpty) ? null : token;
  }

  Future<AgentLoginDeleteOutcome> deleteLogin(String uid) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(uid)) {
      return AgentLoginDeleteOutcome.failed;
    }
    try {
      final token = await _token();
      if (token == null) return AgentLoginDeleteOutcome.failed;
      final response = await _client
          .delete(
            Uri.parse('$_gatewayUrl/api/v1/admin/agents/$uid/login'),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(timeout);
      if (response.statusCode == 200) return AgentLoginDeleteOutcome.deleted;
      if (response.statusCode == 409) {
        return AgentLoginDeleteOutcome.dataStillExists;
      }
      debugPrint('agent login delete failed: ${response.statusCode}');
      return AgentLoginDeleteOutcome.failed;
    } catch (e) {
      debugPrint('agent login delete error: $e');
      return AgentLoginDeleteOutcome.failed;
    }
  }
}
