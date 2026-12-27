import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/services/render_whatsapp_service.dart';
import 'package:untitled/services/whatsapp_notification_preferences.dart';
import 'package:untitled/services/waha_notification_service.dart';
import 'package:untitled/services/whatsapp_notification_dispatcher.dart';

class _InMemoryWhatsAppNotificationPreferences
    implements WhatsAppNotificationPreferences {
  String currentUid = 'agent-1';
  final Map<String, Map<String, WhatsAppNotificationEventPreference>> _values =
      {};

  @override
  Future<WhatsAppNotificationEventPreference> load(String eventType) async =>
      _values[currentUid]?[eventType] ??
      const WhatsAppNotificationEventPreference();

  @override
  Future<void> save(
    String eventType,
    WhatsAppNotificationEventPreference preference,
  ) async {
    (_values[currentUid] ??= {})[eventType] = preference;
  }
}

class _UnavailableWhatsAppNotificationPreferences
    implements WhatsAppNotificationPreferences {
  @override
  Future<WhatsAppNotificationEventPreference> load(String eventType) async {
    throw StateError('settings unavailable');
  }

  @override
  Future<void> save(
    String eventType,
    WhatsAppNotificationEventPreference preference,
  ) async {
    throw StateError('settings unavailable');
  }
}

Subscriber _subscriber() => Subscriber(
  subscriberId: '00000000-0000-4000-8000-000000000001',
  user: 'customer-1',
  name: 'مستخدم تجريبي',
  phone: '0790 000 0000',
  address: '',
  ip: '',
  type: 'الباقة التجريبية',
  price: 50000,
  startDate: DateTime(2026, 10, 20),
  endDate: DateTime(2026, 11, 20),
  paid: 20000,
);

void main() {
  test('WAHA is the default provider', () {
    expect(
      WhatsAppNotificationDispatcher.configuredProvider,
      WhatsAppProvider.waha,
    );
    expect(WhatsAppNotificationDispatcher().provider, WhatsAppProvider.waha);
  });

  test(
    'WAHA activation uses NetAgent template data and event idempotency',
    () async {
      final originalOfficeName = AppStore.officeName;
      final originalOfficePhone = AppStore.officePhone;
      final originalAgentName = AppStore.agentName;
      AppStore.officeName = 'مكتب تجريبي';
      AppStore.officePhone = '0790 111 2222';
      AppStore.agentName = 'وكيل الاسم الكامل';
      addTearDown(() {
        AppStore.officeName = originalOfficeName;
        AppStore.officePhone = originalOfficePhone;
        AppStore.agentName = originalAgentName;
      });
      // الدردشة تبقى بالاسم الكامل، والرسالة توقَّع باسم المكتب.
      expect(AppStore.effectiveAgentName, 'وكيل الاسم الكامل');
      expect(AppStore.messageSignature, 'مكتب تجريبي');

      String? sentTo;
      String? sentText;
      String? sentEventType;
      String? sentIdempotencyKey;
      final dispatcher = WhatsAppNotificationDispatcher(
        provider: WhatsAppProvider.waha,
        preferences: _InMemoryWhatsAppNotificationPreferences(),
        wahaSender:
            ({
              required to,
              required text,
              required eventType,
              required idempotencyKey,
            }) async {
              sentTo = to;
              sentText = text;
              sentEventType = eventType;
              sentIdempotencyKey = idempotencyKey;
              return const WahaSendResult(
                success: true,
                messageId: 'message-1',
              );
            },
      );

      final result = await dispatcher.notifySubscriptionActivated(
        _subscriber(),
        paidAmount: 20000,
        eventId: '2026-10-20T00:00:00.000',
      );

      expect(result.success, isTrue);
      expect(sentTo, '9647900000000');
      expect(sentEventType, 'subscription_activated');
      expect(
        sentIdempotencyKey,
        'subscription_activated:00000000-0000-4000-8000-000000000001:2026-10-20T00:00:00.000',
      );
      expect(sentText, contains('تم تفعيل اشتراك الإنترنت بنجاح'));
      expect(sentText, contains('الباقة: الباقة التجريبية'));
      expect(sentText, contains('المبلغ الواصل: 20000 دينار عراقي'));
      expect(sentText, contains('المبلغ المتبقي: 30000 دينار عراقي'));
      expect(sentText, contains('مكتب تجريبي'));
      expect(sentText, isNot(contains('وكيل الاسم الكامل')));
      expect(sentText, contains('9647901112222'));
    },
  );

  test('WAHA failures are returned without falling back to Meta', () async {
    var sendCount = 0;
    final dispatcher = WhatsAppNotificationDispatcher(
      provider: WhatsAppProvider.waha,
      preferences: _InMemoryWhatsAppNotificationPreferences(),
      wahaSender:
          ({
            required to,
            required text,
            required eventType,
            required idempotencyKey,
          }) async {
            sendCount += 1;
            return const WahaSendResult(
              success: false,
              error: 'gateway unavailable',
            );
          },
    );

    final result = await dispatcher.notifySubscriptionActivated(
      _subscriber(),
      eventId: 'activation-once',
    );

    expect(result.success, isFalse);
    expect(result.error, 'gateway unavailable');
    expect(sendCount, 1);
  });

  test(
    'WAHA dispatches debt and both expiry notifications with stable event keys',
    () async {
      final sent = <({String eventType, String text, String idempotencyKey})>[];
      final dispatcher = WhatsAppNotificationDispatcher(
        provider: WhatsAppProvider.waha,
        preferences: _InMemoryWhatsAppNotificationPreferences(),
        wahaSender:
            ({
              required to,
              required text,
              required eventType,
              required idempotencyKey,
            }) async {
              sent.add((
                eventType: eventType,
                text: text,
                idempotencyKey: idempotencyKey,
              ));
              return const WahaSendResult(success: true);
            },
      );

      await dispatcher.notifyDebtReminder(
        _subscriber(),
        remainingBalance: 30000,
        template: 'الدين {{amount}} والمتبقي {{remaining_amount}}',
        eventId: '2026-10-22_debt',
      );
      await dispatcher.notifySubscriptionExpiresIn3Days(
        _subscriber(),
        template: 'ينتهي في {{subscription_end_date}}',
        eventId: '2026-10-22_near-expiry',
      );
      await dispatcher.notifySubscriptionExpired(
        _subscriber(),
        template: 'انتهى في {{subscription_end_date}}',
        eventId: '2026-10-22_expired',
      );

      expect(sent.map((entry) => entry.eventType), [
        'debt_reminder',
        'expiry_3days',
        'subscription_expired',
      ]);
      expect(sent[0].text, 'الدين 30000 والمتبقي 30000');
      expect(sent[1].text, 'ينتهي في 20/11/2026');
      expect(sent[2].text, 'انتهى في 20/11/2026');
      expect(sent.map((entry) => entry.idempotencyKey), [
        'debt_reminder:00000000-0000-4000-8000-000000000001:2026-10-22_debt',
        'expiry_3days:00000000-0000-4000-8000-000000000001:2026-10-22_near-expiry',
        'subscription_expired:00000000-0000-4000-8000-000000000001:2026-10-22_expired',
      ]);
    },
  );

  test(
    'WAHA dispatcher sends general messages, broadcasts, debt-paid, and payment notices',
    () async {
      final sent =
          <
            ({String to, String text, String eventType, String idempotencyKey})
          >[];
      final dispatcher = WhatsAppNotificationDispatcher(
        preferences: _InMemoryWhatsAppNotificationPreferences(),
        wahaSender:
            ({
              required to,
              required text,
              required eventType,
              required idempotencyKey,
            }) async {
              sent.add((
                to: to,
                text: text,
                eventType: eventType,
                idempotencyKey: idempotencyKey,
              ));
              return const WahaSendResult(success: true);
            },
      );

      await dispatcher.sendSubscriberMessage(
        _subscriber(),
        message: 'رسالة تجريبية إلى {name}',
        eventType: 'general_message',
        eventId: 'manual-1',
      );
      await dispatcher.sendSubscriberMessage(
        _subscriber(),
        message: 'حملة إلى {name}',
        eventType: 'broadcast',
        eventId: 'campaign-1',
      );
      await dispatcher.notifyDebtPaid(
        _subscriber(),
        amountPaid: 20000,
        remainingBalance: 0,
        eventId: 'settled-1',
      );
      await dispatcher.sendText(
        to: '0790 000 0000',
        text: 'تم قبول طلب الدفع',
        eventType: 'payment_approved',
        idempotencyKey: 'payment_approved:request-1',
      );

      expect(sent.map((entry) => entry.eventType), [
        'general_message',
        'broadcast',
        'debt_paid',
        'payment_approved',
      ]);
      expect(sent.first.text, contains('رسالة تجريبية إلى مستخدم تجريبي'));
      expect(sent.first.idempotencyKey, contains('manual-1'));
      expect(sent[2].text, contains('المبلغ الواصل: 20000'));
      expect(sent.last.to, '9647900000000');
    },
  );

  test(
    'activation text is rendered using the same public Meta template renderer',
    () {
      final variables = <String, String>{
        'customer_name': 'مستخدم تجريبي',
        'package_name': 'الباقة التجريبية',
        'paid_amount': '20000',
        'remaining_amount': '30000',
        'subscription_start': '20/10/2026',
        'subscription_end': '20/11/2026',
        'agent_name': 'الوكيل',
        'whatsapp_number': '9647901112222',
      };
      final expected = RenderWhatsAppService.applyTemplate(
        AppStore.activationTemplate,
        variables,
      );
      expect(expected, contains('تم تفعيل اشتراك الإنترنت بنجاح'));
      expect(expected, contains('المبلغ الواصل: 20000 دينار عراقي'));
    },
  );

  test(
    'five specific event types always use WAHA even with meta provider',
    () async {
      final sent =
          <
            ({String to, String text, String eventType, String idempotencyKey})
          >[];
      final dispatcher = WhatsAppNotificationDispatcher(
        provider: WhatsAppProvider.meta, // تم تعيين Provider إلى meta
        preferences: _InMemoryWhatsAppNotificationPreferences(),
        wahaSender:
            ({
              required to,
              required text,
              required eventType,
              required idempotencyKey,
            }) async {
              sent.add((
                to: to,
                text: text,
                eventType: eventType,
                idempotencyKey: idempotencyKey,
              ));
              return const WahaSendResult(success: true);
            },
      );

      // اختبار الأنواع الخمسة التي يجب أن تستخدم WAHA دائمًا
      await dispatcher.notifySubscriptionActivated(
        _subscriber(),
        eventId: 'test-activation',
      );
      await dispatcher.notifyDebtReminder(
        _subscriber(),
        remainingBalance: 50000,
        eventId: 'test-debt',
      );
      await dispatcher.notifySubscriptionExpiresIn3Days(
        _subscriber(),
        eventId: 'test-3days',
      );
      await dispatcher.notifySubscriptionExpired(
        _subscriber(),
        eventId: 'test-expired',
      );
      await dispatcher.notifyDebtPaid(
        _subscriber(),
        amountPaid: 20000,
        remainingBalance: 0,
        eventId: 'test-paid',
      );

      // التحقق من أن جميع الأنواع الخمسة تم إرسالها عبر WAHA
      expect(sent.length, 5);
      expect(sent.map((entry) => entry.eventType), [
        'subscription_activated',
        'debt_reminder',
        'expiry_3days',
        'subscription_expired',
        'debt_paid',
      ]);
    },
  );

  test(
    'disabled events are suppressed and independent events still send',
    () async {
      final preferences = _InMemoryWhatsAppNotificationPreferences();
      await preferences.save(
        'debt_reminder',
        const WhatsAppNotificationEventPreference(enabled: false),
      );
      var sendCount = 0;
      final dispatcher = WhatsAppNotificationDispatcher(
        preferences: preferences,
        wahaSender:
            ({
              required to,
              required text,
              required eventType,
              required idempotencyKey,
            }) async {
              sendCount++;
              return const WahaSendResult(success: true);
            },
      );

      final blocked = await dispatcher.notifyDebtReminder(
        _subscriber(),
        remainingBalance: 30000,
        eventId: 'disabled-debt',
      );
      final sent = await dispatcher.notifySubscriptionActivated(
        _subscriber(),
        eventId: 'enabled-activation',
      );

      expect(blocked.success, isFalse);
      expect(blocked.error, 'notification_disabled');
      expect(sent.success, isTrue);
      expect(sendCount, 1);
    },
  );

  test('debt_paid is a configurable event that can be disabled', () async {
    // الحدث مُسجَّل ضمن الأنواع القابلة للتفعيل.
    expect(
      FirebaseWhatsAppNotificationPreferences.eventTypes,
      contains('debt_paid'),
    );

    final preferences = _InMemoryWhatsAppNotificationPreferences();
    await preferences.save(
      'debt_paid',
      const WhatsAppNotificationEventPreference(enabled: false),
    );
    var sendCount = 0;
    final dispatcher = WhatsAppNotificationDispatcher(
      preferences: preferences,
      wahaSender:
          ({
            required to,
            required text,
            required eventType,
            required idempotencyKey,
          }) async {
            sendCount++;
            return const WahaSendResult(success: true);
          },
    );

    final blocked = await dispatcher.notifyDebtPaid(
      _subscriber(),
      amountPaid: 10000,
      remainingBalance: 0,
      eventId: 'disabled-paid',
    );

    expect(blocked.success, isFalse);
    expect(blocked.error, 'notification_disabled');
    expect(sendCount, 0);
  });

  group('message text', () {
    Future<String?> sentText({
      String? saved,
      String? template,
      bool composedText = false,
    }) async {
      final preferences = _InMemoryWhatsAppNotificationPreferences();
      if (saved != null) {
        await preferences.save(
          'debt_reminder',
          WhatsAppNotificationEventPreference(message: saved),
        );
      }
      String? text;
      await WhatsAppNotificationDispatcher(
            preferences: preferences,
            wahaSender:
                ({
                  required to,
                  required text,
                  required eventType,
                  required idempotencyKey,
                }) async {
                  return WahaSendResult(success: true, messageId: text);
                },
          )
          .notifyDebtReminder(
            _subscriber(),
            remainingBalance: 5000,
            template: template,
            composedText: composedText,
            eventId: 'text-check',
          )
          .then((result) => text = result.messageId);
      return text;
    }

    test('the saved event message is used automatically', () async {
      expect(
        await sentText(saved: 'محفوظة', template: 'تلقائية'),
        contains('محفوظة'),
      );
    });

    test('text reviewed before sending wins over the saved one', () async {
      expect(
        await sentText(saved: 'محفوظة', template: 'مكتوبة', composedText: true),
        contains('مكتوبة'),
      );
    });

    test('a blank template falls back to the default text', () async {
      expect(await sentText(template: '   '), isNotEmpty);
    });
  });

  group('send result', () {
    test('an already sent message is skipped, not failed', () {
      expect(
        const WhatsAppDispatchResult(
          success: false,
          error: 'notification_already_sent_or_in_progress',
        ).wasSkipped,
        isTrue,
      );
      expect(
        const WhatsAppDispatchResult(
          success: false,
          statusCode: 500,
        ).wasSkipped,
        isFalse,
      );
    });

    test('technical errors are shown in Arabic', () {
      expect(
        const WhatsAppDispatchResult(
          success: false,
          error: 'WAHA gateway returned HTTP 502.',
          statusCode: 502,
        ).friendlyError,
        isNot(contains('WAHA')),
      );
      expect(
        const WhatsAppDispatchResult(
          success: false,
          statusCode: 429,
        ).friendlyError,
        contains('كثرة الرسائل'),
      );
    });
  });

  test('all dispatcher entry points block disabled events', () async {
    final preferences = _InMemoryWhatsAppNotificationPreferences();
    await preferences.save(
      'subscription_activated',
      const WhatsAppNotificationEventPreference(enabled: false),
    );
    var sendCount = 0;
    final dispatcher = WhatsAppNotificationDispatcher(
      preferences: preferences,
      wahaSender:
          ({
            required to,
            required text,
            required eventType,
            required idempotencyKey,
          }) async {
            sendCount++;
            return const WahaSendResult(success: true);
          },
    );

    final templateSend = await dispatcher.sendSubscriberMessage(
      _subscriber(),
      message: 'رسالة تفعيل',
      eventType: 'subscription_activated',
      eventId: 'manual-activation',
    );
    final textSend = await dispatcher.sendText(
      to: _subscriber().phone,
      text: 'رسالة تفعيل',
      eventType: 'subscription_activated',
      idempotencyKey: 'activation-message',
    );

    expect(templateSend.error, 'notification_disabled');
    expect(textSend.error, 'notification_disabled');
    expect(sendCount, 0);
  });

  test('preference read failures fail closed without sending', () async {
    var sendCount = 0;
    final dispatcher = WhatsAppNotificationDispatcher(
      preferences: _UnavailableWhatsAppNotificationPreferences(),
      wahaSender:
          ({
            required to,
            required text,
            required eventType,
            required idempotencyKey,
          }) async {
            sendCount++;
            return const WahaSendResult(success: true);
          },
    );

    final result = await dispatcher.notifySubscriptionExpired(
      _subscriber(),
      eventId: 'cannot-read-settings',
    );

    expect(result.success, isFalse);
    expect(result.error, 'notification_settings_unavailable');
    expect(sendCount, 0);
  });

  test(
    'event-specific message overrides render and remain account scoped',
    () async {
      final preferences = _InMemoryWhatsAppNotificationPreferences();
      await preferences.save(
        'subscription_activated',
        const WhatsAppNotificationEventPreference(
          enabled: true,
          message: 'رسالة مخصصة إلى {{customer_name}}',
        ),
      );
      preferences.currentUid = 'agent-2';
      expect(
        (await preferences.load('subscription_activated')).message,
        isNull,
      );
      await preferences.save(
        'subscription_activated',
        const WhatsAppNotificationEventPreference(enabled: false),
      );
      preferences.currentUid = 'agent-1';

      String? sentText;
      final dispatcher = WhatsAppNotificationDispatcher(
        preferences: preferences,
        wahaSender:
            ({
              required to,
              required text,
              required eventType,
              required idempotencyKey,
            }) async {
              sentText = text;
              return const WahaSendResult(success: true);
            },
      );
      final result = await dispatcher.notifySubscriptionActivated(
        _subscriber(),
        eventId: 'custom-message',
      );

      expect(result.success, isTrue);
      expect(sentText, contains('رسالة مخصصة إلى مستخدم تجريبي'));
      expect(sentText, isNot(contains('تم تفعيل اشتراك الإنترنت بنجاح')));
    },
  );

  test('event settings do not change the configured provider', () async {
    final preferences = _InMemoryWhatsAppNotificationPreferences();
    final dispatcher = WhatsAppNotificationDispatcher(
      provider: WhatsAppProvider.meta,
      preferences: preferences,
      wahaSender:
          ({
            required to,
            required text,
            required eventType,
            required idempotencyKey,
          }) async => const WahaSendResult(success: true),
    );

    await preferences.save(
      'expiry_3days',
      const WhatsAppNotificationEventPreference(enabled: false),
    );

    expect(dispatcher.provider, WhatsAppProvider.meta);
  });

  test(
    'the debt reminder button sends a reminder, not the debt-added message',
    () async {
      final preferences = _InMemoryWhatsAppNotificationPreferences();
      await preferences.save(
        'debt_reminder',
        const WhatsAppNotificationEventPreference(
          message: 'مرحبا {{customer_name}}\nتم تسجيل مبلغ دين جديد على حسابك',
        ),
      );
      final texts = <String>[];
      final types = <String>[];
      final dispatcher = WhatsAppNotificationDispatcher(
        preferences: preferences,
        wahaSender:
            ({
              required to,
              required text,
              required eventType,
              required idempotencyKey,
            }) async {
              texts.add(text);
              types.add(eventType);
              return const WahaSendResult(success: true);
            },
      );

      final result = await dispatcher.remindDebt(
        _subscriber(),
        eventId: 'manual-reminder',
      );

      expect(result.success, isTrue);
      expect(types, ['debt_reminder']);
      expect(texts.single, contains('تذكير بمبلغ الدين المترتب بذمتكم'));
      expect(texts.single, contains('المبلغ المتبقي: 30000 دينار عراقي'));
      expect(texts.single, isNot(contains('تم تسجيل مبلغ دين جديد')));

      await preferences.save(
        'debt_reminder',
        const WhatsAppNotificationEventPreference(enabled: false),
      );
      final blocked = await dispatcher.remindDebt(
        _subscriber(),
        eventId: 'manual-reminder-2',
      );
      expect(blocked.error, 'notification_disabled');
      expect(texts, hasLength(1));
    },
  );
}
