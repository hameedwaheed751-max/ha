import 'package:flutter/foundation.dart' show debugPrint;

import '../models.dart';
import 'auto_notification_service.dart';
import 'render_whatsapp_service.dart';
import 'whatsapp_notification_dispatcher.dart';

typedef ExtensionCover = Future<void> Function(Subscriber subscriber);
typedef ExtensionSend =
    Future<void> Function(
      Subscriber subscriber, {
      required String message,
      required String eventType,
      required String eventId,
    });

/// ما بعد التمديد الناجح: رسالة التمديد بالتاريخ الجديد، ولا تتبعها رسالة
/// «قرب الانتهاء» لنفس التاريخ (يرسلها السيرفر حين يقترب الانتهاء).
abstract final class ExtensionNotice {
  static const defaultTemplate =
      'مرحباً {name}، تم تمديد اشتراكك لدى {office} حتى {endDate}.';

  static String get savedTemplate {
    final saved = (AppStore.messageTemplates['extension'] ?? '').trim();
    return saved.isEmpty ? defaultTemplate : saved;
  }

  /// يعيد true إن أُرسلت الرسالة. لا يرمي أخطاء.
  static Future<bool> afterExtension(
    Subscriber subscriber, {
    required DateTime previousEnd,
    String? template,
    ExtensionCover? cover,
    ExtensionSend? send,
    bool waitForSend = true,
  }) async {
    if (!subscriber.endDate.isAfter(previousEnd)) return false;
    try {
      // قبل حفظ التاريخ الجديد، كي لا يسبق السيرفرُ التغطيةَ.
      await (cover ?? AutoNotificationService.coverNearExpiryAfterExtension)(
        subscriber,
      );
    } catch (e) {
      debugPrint('extension cover failed: $e');
    }
    if (RenderWhatsAppService.normalizePhone(subscriber.phone).isEmpty) {
      return false;
    }
    final sending = (send ?? _send)(
      subscriber,
      message: template ?? savedTemplate,
      eventType: 'general_message',
      eventId:
          'extension_${subscriber.subscriberId}_${subscriber.endDate.millisecondsSinceEpoch}',
    ).catchError((Object e) => debugPrint('extension WhatsApp failed: $e'));
    // الحفظ لا ينتظر واتساب: التغطية تمّت، والإرسال يكمل في الخلفية.
    if (waitForSend) await sending;
    return true;
  }

  static Future<void> _send(
    Subscriber subscriber, {
    required String message,
    required String eventType,
    required String eventId,
  }) async {
    final result = await WhatsAppNotificationDispatcher().sendSubscriberMessage(
      subscriber,
      message: message,
      eventType: eventType,
      eventId: eventId,
    );
    if (!result.success) {
      debugPrint('extension WhatsApp not sent: ${result.error ?? 'unknown'}');
    }
  }
}
