import 'package:flutter/material.dart';

import '../services/agent_login_delete_client.dart';

Future<AgentLoginDeleteOutcome> _defaultDelete(String uid) =>
    AgentLoginDeleteClient().deleteLogin(uid);

/// في بطاقة الوكيل المحذوف: يعيد محاولة حذف حساب دخوله إن تعذر وقت الحذف
/// (الـ gateway متوقف مثلاً)، بدل حذفه يدوياً من Firebase.
class DeletedAgentLoginButton extends StatefulWidget {
  const DeletedAgentLoginButton({
    super.key,
    required this.uid,
    this.deleteLogin = _defaultDelete,
  });

  final String uid;
  final Future<AgentLoginDeleteOutcome> Function(String uid) deleteLogin;

  @override
  State<DeletedAgentLoginButton> createState() =>
      _DeletedAgentLoginButtonState();
}

class _DeletedAgentLoginButtonState extends State<DeletedAgentLoginButton> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    final outcome = await widget.deleteLogin(widget.uid);
    if (!mounted) return;
    setState(() => _busy = false);
    final message = switch (outcome) {
      AgentLoginDeleteOutcome.deleted =>
        'حُذف حساب الدخول، فيستطيع الاشتراك من جديد بأي كلمة مرور',
      AgentLoginDeleteOutcome.dataStillExists =>
        'بيانات هذا الوكيل ما زالت موجودة، فلا يُحذف حساب دخوله',
      AgentLoginDeleteOutcome.failed =>
        'تعذر حذف حساب الدخول، تأكد من الإنترنت وأعد المحاولة',
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: _busy ? null : _run,
      icon: _busy
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.no_accounts_rounded, size: 18),
      label: const Text('حذف حساب الدخول'),
    );
  }
}
