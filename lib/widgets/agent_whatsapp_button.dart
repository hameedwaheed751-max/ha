import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../screens/subscriber_portal_invite.dart' show whatsappNumber;

/// رابط محادثة واتساب مع الوكيل من رقمه كما في بطاقته، أو null إن لم يصلح.
Uri? agentWhatsappUri(String phone) {
  final number = whatsappNumber(phone);
  return number == null ? null : Uri.parse('https://wa.me/$number');
}

Future<bool> _openExternal(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

/// زر «مراسلة»: يفتح محادثة الوكيل في واتساب دون نسخ رقمه يدوياً.
class AgentWhatsappButton extends StatelessWidget {
  const AgentWhatsappButton({
    super.key,
    required this.phone,
    this.open = _openExternal,
  });

  final String phone;
  final Future<bool> Function(Uri uri) open;

  @override
  Widget build(BuildContext context) {
    final uri = agentWhatsappUri(phone);
    return TextButton.icon(
      onPressed: uri == null
          ? null
          : () async {
              final ok = await open(uri).catchError((_) => false);
              if (!ok && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('تعذر فتح واتساب على هذا الجهاز')),
                );
              }
            },
      icon: const Icon(Icons.chat_rounded, size: 18),
      label: const Text('مراسلة'),
      style: TextButton.styleFrom(
        foregroundColor: const Color(0xFF1E9E55),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
