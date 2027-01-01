export 'services/bookkeeping.dart';

import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'services/bookkeeping.dart';
import 'services/chat_extras.dart';
import 'services/login_help.dart' show authErrorMessage;
import 'services/user_role_service.dart';
import 'services/product_service.dart'
    show GatewayProductImageUploader, ProductImageUploader;
import 'services/subscriber_portal_service.dart';
import 'dart:async';

final RegExp _subscriberUuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

String _normalizeSubscriberId(String? value) {
  final normalized = value?.trim() ?? '';
  if (_subscriberUuidPattern.hasMatch(normalized)) return normalized;

  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20)}';
}

String _monthKeyOf(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}';

class PaymentRecord {
  PaymentRecord({
    required this.amount,
    required this.at,
    this.note = '',
    String this._billingMonthKey = '',
    double this._currentChargeAmount = 0,
  });
  double amount;
  DateTime at;
  String note;
  String? _billingMonthKey;
  double? _currentChargeAmount;

  String get billingMonthKey => _billingMonthKey ?? '';
  set billingMonthKey(String value) => _billingMonthKey = value;

  double get currentChargeAmount => _currentChargeAmount ?? 0;
  set currentChargeAmount(double value) => _currentChargeAmount = value;

  Map<String, dynamic> toJson() => {
    'amount': amount,
    'at': at.toIso8601String(),
    'note': note,
    'billingMonthKey': billingMonthKey,
    'currentChargeAmount': currentChargeAmount,
  };

  factory PaymentRecord.fromJson(Map<String, dynamic> j) => PaymentRecord(
    amount: (j['amount'] ?? 0).toDouble(),
    at: DateTime.tryParse((j['at'] ?? '').toString()) ?? DateTime.now(),
    note: (j['note'] ?? '').toString(),
    billingMonthKey: (j['billingMonthKey'] ?? '').toString(),
    currentChargeAmount: (j['currentChargeAmount'] as num?)?.toDouble() ?? 0,
  );
}

class PaymentAllocation {
  const PaymentAllocation({
    required this.totalApplied,
    required this.appliedToCarriedDebt,
    required this.appliedToCurrentCharge,
  });

  final double totalApplied;
  final double appliedToCarriedDebt;
  final double appliedToCurrentCharge;
}

class InvoiceRecord {
  InvoiceRecord({
    required this.receiptNumber,
    required this.amount,
    required this.at,
    required this.monthKey,
    this.note = '',
    this.subscriptionAmountSnapshot,
    this.paidAmountSnapshot,
    this.remainingAmountSnapshot,
    this.packageSnapshot,
    bool this._cancelled = false,
  });

  bool? _cancelled;

  bool get cancelled => _cancelled ?? false;
  set cancelled(bool value) => _cancelled = value;

  int receiptNumber;
  double amount;
  DateTime at;
  String monthKey;
  String note;
  double? subscriptionAmountSnapshot;
  double? paidAmountSnapshot;
  double? remainingAmountSnapshot;
  String? packageSnapshot;

  Map<String, dynamic> toJson() => {
    'receiptNumber': receiptNumber,
    'amount': amount,
    'at': at.toIso8601String(),
    'monthKey': monthKey,
    'note': note,
    if (subscriptionAmountSnapshot != null)
      'subscriptionAmountSnapshot': subscriptionAmountSnapshot,
    if (paidAmountSnapshot != null) 'paidAmountSnapshot': paidAmountSnapshot,
    if (remainingAmountSnapshot != null)
      'remainingAmountSnapshot': remainingAmountSnapshot,
    if (packageSnapshot != null) 'packageSnapshot': packageSnapshot,
    if (cancelled) 'cancelled': true,
  };

  factory InvoiceRecord.fromJson(Map<String, dynamic> j) {
    double? optionalDouble(dynamic value) {
      if (value is num) return value.toDouble();
      return double.tryParse((value ?? '').toString());
    }

    return InvoiceRecord(
      receiptNumber: int.tryParse((j['receiptNumber'] ?? '').toString()) ?? 0,
      amount: (j['amount'] ?? 0).toDouble(),
      at: DateTime.tryParse((j['at'] ?? '').toString()) ?? DateTime.now(),
      monthKey: (j['monthKey'] ?? '').toString().trim(),
      note: (j['note'] ?? '').toString(),
      subscriptionAmountSnapshot: optionalDouble(
        j['subscriptionAmountSnapshot'],
      ),
      paidAmountSnapshot: optionalDouble(j['paidAmountSnapshot']),
      remainingAmountSnapshot: optionalDouble(j['remainingAmountSnapshot']),
      packageSnapshot: j['packageSnapshot']?.toString(),
      cancelled: j['cancelled'] == true,
    );
  }
}

class DailyTaskEvent {
  DailyTaskEvent({
    required this.type,
    required this.subscriberUser,
    required this.subscriberName,
    required this.at,
    this.amount = 0,
    this.remainingAfter = 0,
    this.note = '',
    String this._category = '',
    String this._cancelReason = '',
  });

  String type;
  String subscriberUser;
  String subscriberName;
  DateTime at;
  double amount;
  double remainingAfter;
  String note;
  String? _category;

  String get category => _category ?? '';
  set category(String value) => _category = value;

  String? _cancelReason;

  String get cancelReason => _cancelReason ?? '';
  set cancelReason(String value) => _cancelReason = value;

  bool get isCancelled => cancelReason.isNotEmpty;

  /// واصل سُجل قبل التفعيل ثم صار جزءاً من حركة التفعيل، فلا يظهر سطراً ثانياً.
  /// يُحفظ كإلغاء لأن المزامنة تعيد الأحداث المحذوفة ولا تعكس الإلغاء.
  bool get isMergedIntoActivation => cancelReason == mergedIntoActivationReason;

  static const mergedIntoActivationReason = 'دُمجت مع واصل عند التفعيل';

  static const manualDebtCategory = 'manual_debt';
  static const purchaseCategory = 'purchase';

  static const debtEntryCollectionType = 'debt_entry_collection';
  static const debtRemovedType = 'debt_removed';
  static const debtEditType = 'debt_edit';
  static const subscriberCreatedType = 'subscriber_created';
  static const subscriberUpdatedType = 'subscriber_updated';
  static const subscriberDeletedType = 'subscriber_deleted';
  static const subscriberPackageChangedType = 'subscriber_package_changed';
  static const subscriberDisabledType = 'subscriber_disabled';
  static const subscriberEnabledType = 'subscriber_enabled';
  static const subscriberExtendedType = 'subscriber_extended';
  static const activationRequestedType = 'activation_requested';

  Map<String, dynamic> toJson() => {
    'type': type,
    'subscriberUser': subscriberUser,
    'subscriberName': subscriberName,
    'at': at.toIso8601String(),
    'amount': amount,
    'remainingAfter': remainingAfter,
    'note': note,
    if (category.isNotEmpty) 'category': category,
    if (cancelReason.isNotEmpty) 'cancelReason': cancelReason,
  };

  factory DailyTaskEvent.fromJson(Map<String, dynamic> j) => DailyTaskEvent(
    type: (j['type'] ?? '').toString(),
    subscriberUser: (j['subscriberUser'] ?? '').toString(),
    subscriberName: (j['subscriberName'] ?? '').toString(),
    at: DateTime.tryParse((j['at'] ?? '').toString()) ?? DateTime.now(),
    amount: (j['amount'] ?? 0).toDouble(),
    remainingAfter: (j['remainingAfter'] ?? 0).toDouble(),
    note: (j['note'] ?? '').toString(),
    category: (j['category'] ?? '').toString(),
    cancelReason: (j['cancelReason'] ?? '').toString(),
  );

  static List<DailyTaskEvent> activationSettlement({
    required String subscriberUser,
    required String subscriberName,
    required DateTime at,
    required double collected,
    required double remaining,
    required String note,
    bool addRemainingDebtEvent = true,
    bool isReactivation = false,
    double? chargedAmount,
  }) {
    final safeCollected = !isReactivation && collected.isFinite && collected > 0
        ? collected
        : 0.0;
    final safeRemaining = remaining.isFinite && remaining > 0 ? remaining : 0.0;
    final safeCharge = chargedAmount != null && chargedAmount.isFinite
        ? chargedAmount.clamp(0, double.infinity).toDouble()
        : safeCollected + safeRemaining;
    // الدين هو ما لم يُدفع من هذا التفعيل فقط، لا مبلغ الاشتراك كاملاً.
    final unpaidCharge = (safeCharge - safeCollected)
        .clamp(0, safeRemaining)
        .toDouble();
    return [
      if (safeCollected > 0.0001)
        DailyTaskEvent(
          type: 'activation',
          subscriberUser: subscriberUser,
          subscriberName: subscriberName,
          at: at,
          amount: safeCollected,
          remainingAfter: safeRemaining,
          note: note,
        ),
      if (addRemainingDebtEvent && unpaidCharge > 0.0001)
        DailyTaskEvent(
          type: 'debt_added',
          subscriberUser: subscriberUser,
          subscriberName: subscriberName,
          at: at,
          amount: unpaidCharge,
          remainingAfter: safeRemaining,
          note: 'المتبقي من مبلغ الاشتراك عند التفعيل',
        ),
    ];
  }

  static double addedDebtAmount({
    required double previousRemaining,
    required double currentRemaining,
  }) {
    if (!previousRemaining.isFinite || !currentRemaining.isFinite) return 0;
    final increase = currentRemaining - previousRemaining;
    return increase > 0.0001 ? increase : 0;
  }
}

class AccountingActivationRecord {
  AccountingActivationRecord({
    required this.subscriberUser,
    required this.subscriberName,
    required this.packageName,
    required this.saleAmount,
    required this.sasDeduction,
    required this.at,
    this.sasBalanceBefore,
    this.sasBalanceAfter,
    this.needsSaleAmountMigration = false,
    this.source = '',
  });

  final String subscriberUser;
  final String subscriberName;
  final String packageName;
  final double saleAmount;
  final double sasDeduction;
  final DateTime at;
  final double? sasBalanceBefore;
  final double? sasBalanceAfter;
  final bool needsSaleAmountMigration;

  /// مصدر المشترك عند التفعيل: sas أو ftth أو local. فارغ في السجلات القديمة.
  final String source;

  double get profit => saleAmount - sasDeduction;

  Map<String, dynamic> toJson() => {
    'subscriberUser': subscriberUser,
    'subscriberName': subscriberName,
    'packageName': packageName,
    'saleAmount': saleAmount,
    'sasDeduction': sasDeduction,
    'profit': profit,
    'at': at.toIso8601String(),
    if (sasBalanceBefore != null) 'sasBalanceBefore': sasBalanceBefore,
    if (sasBalanceAfter != null) 'sasBalanceAfter': sasBalanceAfter,
    if (source.isNotEmpty) 'source': source,
  };

  factory AccountingActivationRecord.fromJson(Map<String, dynamic> json) {
    final hasExplicitSaleAmount =
        json.containsKey('saleAmount') ||
        json.containsKey('subscriptionAmount');
    return AccountingActivationRecord(
      subscriberUser: (json['subscriberUser'] ?? '').toString(),
      subscriberName: (json['subscriberName'] ?? '').toString(),
      packageName: (json['packageName'] ?? '').toString(),
      saleAmount: _number(
        json['saleAmount'] ?? json['subscriptionAmount'] ?? json['paidAmount'],
      ),
      sasDeduction: _number(json['sasDeduction']),
      at: DateTime.tryParse((json['at'] ?? '').toString()) ?? DateTime.now(),
      sasBalanceBefore: _nullableNumber(json['sasBalanceBefore']),
      sasBalanceAfter: _nullableNumber(json['sasBalanceAfter']),
      needsSaleAmountMigration: !hasExplicitSaleAmount,
      source: (json['source'] ?? '').toString(),
    );
  }

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  static double? _nullableNumber(dynamic value) {
    if (value == null) return null;
    return value is num ? value.toDouble() : double.tryParse('$value');
  }
}

class AccountingMonthlySummary {
  const AccountingMonthlySummary({
    required this.sasDeductions,
    required this.subscriberSales,
    required this.profit,
    required this.activationCount,
    this.grossCollections = 0,
    this.paymentCorrections = 0,
  });

  final double sasDeductions;
  final double subscriberSales;
  final double profit;
  final int activationCount;
  final double grossCollections;
  final double paymentCorrections;

  double get netCollections => grossCollections + paymentCorrections;

  factory AccountingMonthlySummary.fromRecords({
    required Iterable<AccountingActivationRecord> activations,
    Iterable<PaymentRecord> payments = const [],
  }) {
    var sasDeductions = 0.0;
    var subscriberSales = 0.0;
    var profit = 0.0;
    var activationCount = 0;
    var grossCollections = 0.0;
    var paymentCorrections = 0.0;

    for (final activation in activations) {
      activationCount++;
      sasDeductions += activation.sasDeduction;
      subscriberSales += activation.saleAmount;
      profit += activation.profit;
    }
    for (final payment in payments) {
      if (!payment.amount.isFinite) continue;
      if (payment.amount > 0) {
        grossCollections += payment.amount;
      } else if (payment.amount < 0) {
        paymentCorrections += payment.amount;
      }
    }

    return AccountingMonthlySummary(
      sasDeductions: sasDeductions,
      subscriberSales: subscriberSales,
      profit: profit,
      activationCount: activationCount,
      grossCollections: grossCollections,
      paymentCorrections: paymentCorrections,
    );
  }
}

/// حالة الدفع عند التفعيل بمصطلحات الوكيل.
enum ActivationPaymentStatus {
  paid('واصل'),
  partial('تسديد جزء'),
  debt('دين كامل'),
  unknown('');

  const ActivationPaymentStatus(this.label);
  final String label;
}

class ActivationOutcome {
  const ActivationOutcome(this.status, {this.collected = 0, this.debt = 0});

  final ActivationPaymentStatus status;
  final double collected;
  final double debt;

  /// يطابق كل تفعيل بحركتي المهام اليومية المسجلتين معه في اللحظة نفسها:
  /// الواصل عند التفعيل والدين المضاف منه.
  static Map<AccountingActivationRecord, ActivationOutcome> of(
    Iterable<AccountingActivationRecord> records,
    Iterable<DailyTaskEvent> events,
  ) {
    String key(String user, String name, DateTime at) {
      final who = user.trim().isNotEmpty ? user.trim() : name.trim();
      return '${who.toLowerCase()}|${at.toUtc().microsecondsSinceEpoch}';
    }

    final collected = <String, double>{};
    final debt = <String, double>{};
    for (final event in events) {
      if (event.isCancelled || event.amount <= 0) continue;
      final k = key(event.subscriberUser, event.subscriberName, event.at);
      if (event.type == 'activation') {
        collected[k] = (collected[k] ?? 0) + event.amount;
      } else if (event.type == 'debt_added') {
        debt[k] = (debt[k] ?? 0) + event.amount;
      }
    }
    return {
      for (final record in records)
        record: () {
          final k = key(
            record.subscriberUser,
            record.subscriberName,
            record.at,
          );
          final paid = collected[k] ?? 0;
          final owed = debt[k] ?? 0;
          final status = paid <= 0.0001 && owed <= 0.0001
              ? ActivationPaymentStatus.unknown
              : owed <= 0.0001
              ? ActivationPaymentStatus.paid
              : paid <= 0.0001
              ? ActivationPaymentStatus.debt
              : ActivationPaymentStatus.partial;
          return ActivationOutcome(status, collected: paid, debt: owed);
        }(),
    };
  }
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.senderName,
    required this.senderEmail,
    this.senderUid = '',
    required this.text,
    required this.sentAt,
    this.editedAt,
    this.deletedAt,
    this.deletedByUid = '',
    this.deletedByAdmin = false,
    this.imageUrl,
    this.replyTo,
  });

  final String id;
  final String senderName;
  final String senderEmail;
  final String senderUid;
  final String text;
  final DateTime sentAt;
  final DateTime? editedAt;
  final DateTime? deletedAt;
  final String deletedByUid;
  final bool deletedByAdmin;
  final String? imageUrl;

  /// الرسالة التي يرد عليها هذا الرد، نسخة مختصرة منها.
  final ChatReply? replyTo;

  ChatMessage copyWith({
    String? text,
    DateTime? editedAt,
    DateTime? deletedAt,
    String? deletedByUid,
    bool? deletedByAdmin,
  }) => ChatMessage(
    id: id,
    senderName: senderName,
    senderEmail: senderEmail,
    senderUid: senderUid,
    text: text ?? this.text,
    sentAt: sentAt,
    editedAt: editedAt ?? this.editedAt,
    deletedAt: deletedAt ?? this.deletedAt,
    deletedByUid: deletedByUid ?? this.deletedByUid,
    deletedByAdmin: deletedByAdmin ?? this.deletedByAdmin,
    imageUrl: imageUrl,
    replyTo: replyTo,
  );

  Map<String, dynamic> toJson() => {
    'senderName': senderName,
    'senderEmail': senderEmail,
    if (senderUid.isNotEmpty) 'senderUid': senderUid,
    'text': text,
    'sentAt': sentAt.toIso8601String(),
    if (editedAt != null) 'editedAt': editedAt!.toIso8601String(),
    if (deletedAt != null) 'deletedAt': deletedAt!.toIso8601String(),
    if (deletedByUid.isNotEmpty) 'deletedByUid': deletedByUid,
    'deletedByAdmin': deletedByAdmin,
    if (imageUrl != null) 'imageUrl': imageUrl,
    if (replyTo != null) 'replyTo': replyTo!.toJson(),
  };

  factory ChatMessage.fromJson(String id, Map<String, dynamic> j) =>
      ChatMessage(
        id: id,
        senderName: (j['senderName'] ?? 'مجهول').toString(),
        senderEmail: (j['senderEmail'] ?? '').toString(),
        senderUid: (j['senderUid'] ?? '').toString(),
        text: (j['text'] ?? '').toString(),
        sentAt:
            DateTime.tryParse((j['sentAt'] ?? '').toString()) ?? DateTime.now(),
        editedAt: j['editedAt'] != null
            ? DateTime.tryParse(j['editedAt'].toString())
            : null,
        deletedAt: j['deletedAt'] != null
            ? DateTime.tryParse(j['deletedAt'].toString())
            : null,
        deletedByUid: (j['deletedByUid'] ?? '').toString(),
        deletedByAdmin: j['deletedByAdmin'] == true,
        imageUrl: j['imageUrl']?.toString(),
        replyTo: ChatReply.fromJson(j['replyTo']),
      );
}

/// نتيجة رفع صورة الدردشة: الرابط، أو رسالة مفهومة للوكيل.
class ChatImageUpload {
  const ChatImageUpload.ok(String this.url) : error = null;
  const ChatImageUpload.fail(String this.error) : url = null;
  final String? url;
  final String? error;
}

/// نوع الصورة من أول بايتاتها، كما يفحصها السيرفر؛ null لغير المدعوم.
String? chatImageContentType(Uint8List bytes) {
  bool at(int i, List<int> sig) {
    if (bytes.length < i + sig.length) return false;
    for (var k = 0; k < sig.length; k++) {
      if (bytes[i + k] != sig[k]) return false;
    }
    return true;
  }

  if (at(0, const [0xff, 0xd8, 0xff])) return 'image/jpeg';
  if (at(0, const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return 'image/png';
  }
  if (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) return 'image/webp';
  return null;
}

class ChatReply {
  const ChatReply({
    required this.messageId,
    required this.senderName,
    this.senderUid = '',
    this.text = '',
    this.hasImage = false,
  });

  static const int maxTextLength = 120;

  factory ChatReply.of(ChatMessage message) {
    final text = message.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    return ChatReply(
      messageId: message.id,
      senderName: message.senderName,
      senderUid: message.senderUid,
      text: text.length > maxTextLength
          ? '${text.substring(0, maxTextLength)}…'
          : text,
      hasImage: (message.imageUrl ?? '').isNotEmpty,
    );
  }

  final String messageId;
  final String senderName;
  final String senderUid;
  final String text;
  final bool hasImage;

  String get preview => text.isNotEmpty ? text : (hasImage ? 'صورة' : 'رسالة');

  Map<String, dynamic> toJson() => {
    'id': messageId,
    'senderName': senderName,
    if (senderUid.isNotEmpty) 'senderUid': senderUid,
    if (text.isNotEmpty) 'text': text,
    if (hasImage) 'hasImage': true,
  };

  static ChatReply? fromJson(dynamic value) {
    if (value is! Map) return null;
    final id = (value['id'] ?? '').toString();
    if (id.isEmpty) return null;
    return ChatReply(
      messageId: id,
      senderName: (value['senderName'] ?? 'مجهول').toString(),
      senderUid: (value['senderUid'] ?? '').toString(),
      text: (value['text'] ?? '').toString(),
      hasImage: value['hasImage'] == true,
    );
  }
}

class DailyTaskSummary {
  const DailyTaskSummary({
    required this.activationCases,
    required this.debtPaymentCases,
    required this.activationCollected,
    required this.debtPaymentsCollected,
    required this.debtRepaymentsTotal,
    required this.debtAddedTotal,
    this.debtReducedTotal = 0,
    this.otherCollected = 0,
  });

  final int activationCases;
  final int debtPaymentCases;
  final double activationCollected;
  final double debtPaymentsCollected;
  final double debtRepaymentsTotal;
  final double debtAddedTotal;
  final double debtReducedTotal;

  /// واصل سُجل مع مبلغه الجديد، كالمشتريات واشتراك لم يُفعل بعد: ليس تسديد دين.
  final double otherCollected;

  double get totalCollected =>
      activationCollected + debtPaymentsCollected + otherCollected;

  double get netDebtMovement =>
      debtAddedTotal - debtRepaymentsTotal - debtReducedTotal;

  /// الديون المضافة بعد خصم التسديدات اللاحقة. الواصل المسجل مع المبلغ في
  /// العملية نفسها لا يُخصم لأن الدين المضاف سُجل أصلاً بعد طرحه.
  static double outstandingAddedDebt(Iterable<DailyTaskEvent> events) {
    final operations = <int, List<DailyTaskEvent>>{};
    for (final event in events) {
      if (event.isCancelled) continue;
      operations
          .putIfAbsent(event.at.microsecondsSinceEpoch, () => [])
          .add(event);
    }

    var added = 0.0;
    var repaid = 0.0;
    for (final operation in operations.values) {
      var collected = 0.0;
      var chargeIncrease = 0.0;
      var hasAddedDebt = false;
      for (final event in operation) {
        if (event.type == 'debt_added') {
          hasAddedDebt = true;
          added += event.amount;
        } else if (event.type == DailyTaskEvent.debtEditType) {
          if (event.amount > chargeIncrease) chargeIncrease = event.amount;
        } else if ((event.type == 'debt_payment' ||
                event.type == DailyTaskEvent.debtEntryCollectionType) &&
            event.category.isEmpty) {
          collected += event.amount;
        }
      }
      if (chargeIncrease <= 0 && hasAddedDebt) continue;
      if (collected > chargeIncrease) repaid += collected - chargeIncrease;
    }
    return added > repaid ? added - repaid : 0;
  }

  static String _operationKey(String user, String name, DateTime at) {
    final subscriber = user.trim().toLowerCase().isNotEmpty
        ? user.trim().toLowerCase()
        : name.trim().toLowerCase();
    return '$subscriber|${at.toUtc().microsecondsSinceEpoch}';
  }

  /// العمليات التي أضافت مبلغاً جديداً: الواصل المسجل معها جزء منها.
  static Set<String> _chargedOperations(Iterable<DailyTaskEvent> events) => {
    for (final event in events)
      if (!event.isCancelled &&
          (event.type == 'debt_added' ||
              event.type == DailyTaskEvent.subscriberCreatedType ||
              (event.type == DailyTaskEvent.debtEditType && event.amount > 0)))
        _operationKey(event.subscriberUser, event.subscriberName, event.at),
  };

  /// تسديد دفعه المشترك لاحقاً، لا واصل سُجل مع مبلغه الجديد في العملية نفسها.
  static bool isLaterPayment(
    DailyTaskEvent event,
    Iterable<DailyTaskEvent> events,
  ) => laterPaymentCheck(events)(event);

  /// يحسب العمليات مرة واحدة ليُفحص بها سجل كامل.
  static bool Function(DailyTaskEvent event) laterPaymentCheck(
    Iterable<DailyTaskEvent> events,
  ) {
    final charged = _chargedOperations(events);
    return (event) {
      if (event.type == 'debt_payment') return true;
      if (event.type != DailyTaskEvent.debtEntryCollectionType) return false;
      if (event.category.isNotEmpty) return false;
      return !charged.contains(
        _operationKey(event.subscriberUser, event.subscriberName, event.at),
      );
    };
  }

  factory DailyTaskSummary.fromEvents(
    Iterable<DailyTaskEvent> events, {
    double Function(DailyTaskEvent event)? amountOf,
    Iterable<AccountingActivationRecord> activations = const [],
  }) {
    const operationKey = _operationKey;
    final liveEvents = events.where((event) => !event.isCancelled).toList();
    // التفعيل بالدين الكامل لا واصل له، فيُعد من سجل المبيعات.
    final activationKeys = <String>{
      for (final record in activations)
        operationKey(record.subscriberUser, record.subscriberName, record.at),
    };
    final chargedOperations = _chargedOperations(liveEvents);
    var debtPaymentCases = 0;
    var activationCollected = 0.0;
    var debtPaymentsCollected = 0.0;
    var debtRepaymentsTotal = 0.0;
    var debtAddedTotal = 0.0;
    var debtReducedTotal = 0.0;
    var otherCollected = 0.0;
    final paymentCaseKeys = <String>{};

    for (final event in liveEvents) {
      final amount = amountOf?.call(event) ?? event.amount;
      final caseKey = operationKey(
        event.subscriberUser,
        event.subscriberName,
        event.at,
      );
      if (event.type == 'activation') {
        activationKeys.add(caseKey);
        if (amount > 0) activationCollected += amount;
      } else if ((event.type == 'debt_payment' ||
              event.type == 'debt_entry_collection') &&
          amount > 0) {
        debtRepaymentsTotal += amount;
        final isRepayment =
            event.type == 'debt_payment' ||
            (event.category.isEmpty && !chargedOperations.contains(caseKey));
        if (!isRepayment) {
          otherCollected += amount;
          continue;
        }
        if (paymentCaseKeys.add(caseKey)) debtPaymentCases++;
        debtPaymentsCollected += amount;
      } else if (event.type == 'debt_added' && amount > 0) {
        debtAddedTotal += amount;
      } else if (event.type == DailyTaskEvent.debtRemovedType && amount > 0) {
        debtReducedTotal += amount;
      }
    }

    return DailyTaskSummary(
      activationCases: activationKeys.length,
      debtPaymentCases: debtPaymentCases,
      activationCollected: activationCollected,
      debtPaymentsCollected: debtPaymentsCollected,
      debtRepaymentsTotal: debtRepaymentsTotal,
      debtAddedTotal: debtAddedTotal,
      debtReducedTotal: debtReducedTotal,
      otherCollected: otherCollected,
    );
  }
}

class DebtAdjustmentResult {
  const DebtAdjustmentResult({
    required this.subscriptionDelta,
    required this.paymentDelta,
    required this.addedDebt,
    required this.reducedDebt,
    this.appliedToCarriedDebt = 0,
    this.appliedToCurrentCharge = 0,
  });

  final double subscriptionDelta;
  final double paymentDelta;
  final double addedDebt;
  final double reducedDebt;
  final double appliedToCarriedDebt;
  final double appliedToCurrentCharge;

  /// ما يظهر للوكيل كدين مضاف. [addedDebt] يبقى كاملاً لأن السجل المالي
  /// يقيّد المبلغ والدفعة كحركتين منفصلتين.
  double get unpaidAddedDebt {
    final paid = paymentDelta > 0 ? paymentDelta : 0.0;
    final unpaid = addedDebt - paid;
    return unpaid > 0 ? unpaid : 0;
  }
}

class Subscriber {
  Subscriber({
    String? subscriberId,
    required this.user,
    required this.name,
    required this.phone,
    required this.address,
    required this.ip,
    required this.type,
    required this.price,
    required this.startDate,
    required this.endDate,
    this.notes = '',
    this.active = true,
    this.disabled = false,
    this.paid = 0,
    double this._carriedDebt = 0,
    String? billingMonthKey,
    bool billingMonthKeyWasMissing = false,
    this.paymentDate = '',
    this.points = 0,
    this.source = 'local',
    this.sasId = '',
    this.sasAccount = '',
    Map<String, String>? sasIds,
    this.sasOnline = false,
    Map<String, dynamic>? sasData,
    List<PaymentRecord>? payments,
    List<InvoiceRecord>? invoices,
  }) : subscriberId = _normalizeSubscriberId(subscriberId),
       payments = payments ?? <PaymentRecord>[],
       invoices = invoices ?? <InvoiceRecord>[],
       sasData = sasData ?? <String, dynamic>{},
       sasIds = sasIds ?? <String, String>{},
       _billingMonthKeyNeedsPersistence = billingMonthKeyWasMissing,
       _billingMonthKey = billingMonthKey?.trim().isNotEmpty == true
           ? billingMonthKey!.trim()
           : _monthKeyOf(DateTime.now());

  final String subscriberId;
  String user;
  String name;
  String phone;
  String address;
  String ip;
  String type;
  String notes;
  String paymentDate;
  double price;
  double paid;
  double? _carriedDebt;
  String? _billingMonthKey;
  bool? _billingMonthKeyNeedsPersistence;
  DateTime startDate;
  DateTime endDate;
  bool active;
  bool disabled;
  int points;
  String source;
  String sasId;
  bool sasOnline;

  /// نتيجة آخر قراءة للجلسات، وتتقدم على حقول الاتصال القديمة في sasData.
  bool? liveOnline;
  Map<String, dynamic> sasData;
  List<PaymentRecord> payments;
  List<InvoiceRecord> invoices;

  /// الساس المرجع للمشترك؛ الفارغ هو الساس الأساسي. منه تُقرأ بياناته وإليه
  /// تُرسل عملياته.
  String sasAccount;

  /// معرف المشترك في كل ساس وُجد فيه بنفس اليوزر، ليبقى بطاقة واحدة.
  final Map<String, String> sasIds;

  /// مفتاح Firebase لا يقبل الفراغ، فيُحفظ الأساسي بهذا الاسم.
  static const String _primarySasKey = '_main';

  /// معرفه في ساس معين، أو null إذا لم يُر فيه.
  String? idIn(String account) {
    final id = sasIds[account];
    if (id != null && id.isNotEmpty) return id;
    if (source == 'sas' && sasAccount == account && sasId.isNotEmpty) {
      return sasId;
    }
    return null;
  }

  /// الساسات التي يوجد فيها المشترك، والمرجع منها دائماً.
  Set<String> get sasPresence => {
    ...sasIds.keys,
    if (source == 'sas') sasAccount,
  };

  bool get inSeveralSas => sasPresence.length > 1;

  /// يجعل ساساً آخر يوجد فيه المشترك هو المرجع لعملياته.
  void useSas(String account) {
    final id = sasIds[account];
    if (id == null || account == sasAccount) return;
    // معرف المرجع لا يُخزن في sasIds؛ المرجع القديم يصير وجوداً فقط.
    if (source == 'sas' && sasId.isNotEmpty) sasIds[sasAccount] = sasId;
    sasIds.remove(account);
    sasAccount = account;
    sasId = id;
  }

  /// يُبعد ساساً حُذف؛ إن كان المرجع ينتقل إلى ساس آخر يوجد فيه.
  /// يرجع false إذا لم يبقَ له ساس آخر.
  bool detachSas(String account) {
    if (sasAccount != account) {
      sasIds.remove(account);
      return true;
    }
    sasIds.remove(account);
    if (sasIds.isEmpty) return false;
    final next = sasIds.keys.first;
    sasId = sasIds.remove(next)!;
    sasAccount = next;
    return true;
  }

  /// مشترك أُبقي بعد حذف ساسه لأن عليه ديناً: لا عمليات ساس عليه.
  static const String formerSource = 'former';
  bool get isFormer => source == formerSource;
  bool get hasDebt => remaining > 0.0001;

  /// أُضيف من التطبيق ولم يُفعَّل بعد من الساس.
  bool get awaitingActivation => source == 'local' && !active && !disabled;

  double get carriedDebt => _carriedDebt ?? 0;
  set carriedDebt(double value) => _carriedDebt = value;

  String get billingMonthKey => _billingMonthKey ?? _monthKeyOf(DateTime.now());
  set billingMonthKey(String value) => _billingMonthKey = value;

  bool get billingMonthKeyNeedsPersistence =>
      _billingMonthKeyNeedsPersistence ?? false;
  set billingMonthKeyNeedsPersistence(bool value) =>
      _billingMonthKeyNeedsPersistence = value;

  double get paymentsTotal =>
      payments.fold<double>(0, (sum, p) => sum + p.amount);

  double get invoicesTotal => invoices
      .where((inv) => !inv.cancelled)
      .fold<double>(0, (sum, inv) => sum + inv.amount);

  double get currentMonthRemaining =>
      (price - paid).clamp(0, double.infinity).toDouble();
  double get remaining => carriedDebt + currentMonthRemaining;
  bool get expired => endDate.isBefore(DateTime.now());

  /// صحيح إذا كان الاشتراك سينتهي خلال هذه المدة بدقة الوقت لا اليوم.
  bool endsWithinDays(int days, [DateTime? now]) {
    final left = endDate.difference(now ?? DateTime.now());
    return !left.isNegative && left <= Duration(days: days);
  }

  bool get isActive => active && !disabled && !expired;
  bool get isOnline => liveOnline ?? (sasOnline || _detectOnline(sasData));

  void markActivationDate({DateTime? at}) {
    final activationDay = DateTime(
      at?.year ?? DateTime.now().year,
      at?.month ?? DateTime.now().month,
      at?.day ?? DateTime.now().day,
    );
    startDate = activationDay;
    final marker = activationDay.toIso8601String();
    sasData['local_activation_date'] = marker;
    sasData['activation_date'] = marker;
  }

  void normalizeDebtFields() {
    if (!price.isFinite || price < 0) {
      price = 0;
    }
    if (!paid.isFinite || paid < 0) {
      paid = 0;
    }
    if (!carriedDebt.isFinite || carriedDebt < 0) {
      carriedDebt = 0;
    }
    if (paid > price) {
      paid = price;
    }
  }

  static double resolveDebtTargetPaid({
    required double price,
    required double currentPaid,
    required double partialAmount,
    double? directTargetPaid,
  }) {
    final safePrice = price.isFinite ? price : 0;
    final safeCurrentPaid = currentPaid.isFinite ? currentPaid : 0;
    final safePartialAmount = partialAmount.isFinite ? partialAmount : 0;

    if (directTargetPaid != null && directTargetPaid.isFinite) {
      return directTargetPaid.clamp(0, safePrice).toDouble();
    }

    if (safePartialAmount <= 0) {
      return safeCurrentPaid.clamp(0, safePrice).toDouble();
    }

    final tentative = safePrice - safePartialAmount;
    return tentative.clamp(0, safePrice).toDouble();
  }

  /// [saleAmount] هو المستحق عن هذا التفعيل. ما دُفع سابقاً هذا الشهر يبقى
  /// مسجلاً، لذلك لا يضيع مبلغ تفعيل ثانٍ في الشهر نفسه.
  void chargeActivation(double saleAmount, {DateTime? at}) {
    if (!saleAmount.isFinite || saleAmount <= 0) {
      throw ArgumentError.value(saleAmount, 'saleAmount');
    }
    rolloverToMonth(at ?? DateTime.now());
    price = paid + saleAmount;
    normalizeDebtFields();
  }

  void setDebtAmounts({
    required double subscriptionAmount,
    required double paidAmount,
  }) {
    price = subscriptionAmount;
    paid = paidAmount;
    normalizeDebtFields();
  }

  void _backfillLegacyPaidToPayments({DateTime? at}) {
    // Legacy subscribers may have `paid` without payment rows.
    if (payments.isEmpty && paid > 0.0001) {
      payments.add(
        PaymentRecord(
          amount: paid,
          at: at ?? DateTime.now(),
          note: 'رصيد واصل سابق',
          billingMonthKey: billingMonthKey,
          currentChargeAmount: paid,
        ),
      );
    }
  }

  void reconcilePaidFromPayments() {
    normalizeDebtFields();
  }

  double adjustPaidToTarget(
    double targetPaid, {
    DateTime? at,
    String? increaseNote,
    String? decreaseNote,
  }) {
    rolloverToMonth(at ?? DateTime.now());
    normalizeDebtFields();
    _backfillLegacyPaidToPayments(at: at);
    if (!targetPaid.isFinite) return 0;

    final boundedTarget = targetPaid.clamp(0, price).toDouble();
    final delta = boundedTarget - paid;
    if (delta.abs() <= 0.0001) return 0;

    final stamp = at ?? DateTime.now();
    paid = boundedTarget;

    payments.add(
      PaymentRecord(
        amount: delta,
        at: stamp,
        billingMonthKey: billingMonthKey,
        currentChargeAmount: delta,
        note: delta >= 0
            ? (increaseNote ?? 'تعديل الواصل من شاشة الديون')
            : (decreaseNote ?? 'تصحيح تخفيض الواصل من شاشة الديون'),
      ),
    );

    normalizeDebtFields();
    return delta;
  }

  DebtAdjustmentResult adjustDebtAmounts({
    required double subscriptionAmount,
    required double paidAmount,
    DateTime? at,
  }) {
    rolloverToMonth(at ?? DateTime.now());
    if (!subscriptionAmount.isFinite || subscriptionAmount < 0) {
      throw ArgumentError.value(subscriptionAmount, 'subscriptionAmount');
    }
    if (!paidAmount.isFinite || paidAmount < 0) {
      throw ArgumentError.value(paidAmount, 'paidAmount');
    }
    if (paidAmount > subscriptionAmount) {
      throw ArgumentError.value(paidAmount, 'paidAmount');
    }
    normalizeDebtFields();
    final previousPrice = price;
    price = subscriptionAmount;
    normalizeDebtFields();
    final subscriptionDelta = price - previousPrice;
    final targetPaid = paidAmount.clamp(0, price).toDouble();
    final requestedPaymentDelta = targetPaid - paid;
    var paymentDelta = 0.0;
    var appliedToCarriedDebt = 0.0;
    var appliedToCurrentCharge = 0.0;
    if (requestedPaymentDelta > 0.0001) {
      final allocation = applyPayment(
        requestedPaymentDelta,
        at: at,
        note: 'واصل من تعديل شاشة الديون',
      );
      paymentDelta = allocation.totalApplied;
      appliedToCarriedDebt = allocation.appliedToCarriedDebt;
      appliedToCurrentCharge = allocation.appliedToCurrentCharge;
    } else if (requestedPaymentDelta < -0.0001) {
      paymentDelta = adjustPaidToTarget(
        targetPaid,
        at: at,
        increaseNote: 'تعديل الواصل من شاشة الديون',
        decreaseNote: 'تخفيض الواصل من شاشة الديون',
      );
    }
    return DebtAdjustmentResult(
      subscriptionDelta: subscriptionDelta,
      paymentDelta: paymentDelta,
      addedDebt: subscriptionDelta > 0 ? subscriptionDelta : 0,
      reducedDebt: subscriptionDelta < 0 ? -subscriptionDelta : 0,
      appliedToCarriedDebt: appliedToCarriedDebt,
      appliedToCurrentCharge: appliedToCurrentCharge,
    );
  }

  double applyPartialPayment(double amount, {DateTime? at, String? note}) {
    return applyPayment(amount, at: at, note: note).totalApplied;
  }

  PaymentAllocation applyPayment(double amount, {DateTime? at, String? note}) {
    rolloverToMonth(at ?? DateTime.now());
    normalizeDebtFields();
    _backfillLegacyPaidToPayments(at: at);
    if (!amount.isFinite || amount <= 0) {
      return const PaymentAllocation(
        totalApplied: 0,
        appliedToCarriedDebt: 0,
        appliedToCurrentCharge: 0,
      );
    }

    final applied = amount > remaining ? remaining : amount;
    if (applied <= 0) {
      return const PaymentAllocation(
        totalApplied: 0,
        appliedToCarriedDebt: 0,
        appliedToCurrentCharge: 0,
      );
    }

    final appliedToCarriedDebt = applied.clamp(0, carriedDebt).toDouble();
    carriedDebt -= appliedToCarriedDebt;
    final appliedToCurrentCharge = applied - appliedToCarriedDebt;
    paid += appliedToCurrentCharge;
    final stamp = at ?? DateTime.now();
    payments.add(
      PaymentRecord(
        amount: applied,
        at: stamp,
        billingMonthKey: billingMonthKey,
        currentChargeAmount: appliedToCurrentCharge,
        note: note ?? (remaining <= 0.0001 ? 'تسديد كامل' : 'تسديد جزئي'),
      ),
    );
    return PaymentAllocation(
      totalApplied: applied,
      appliedToCarriedDebt: appliedToCarriedDebt,
      appliedToCurrentCharge: appliedToCurrentCharge,
    );
  }

  bool rolloverToMonth(DateTime date) {
    final nextMonthKey = monthKeyOf(date);
    if (nextMonthKey.compareTo(billingMonthKey) <= 0) return false;
    carriedDebt += currentMonthRemaining;
    price = 0;
    paid = 0;
    paymentDate = '';
    billingMonthKey = nextMonthKey;
    normalizeDebtFields();
    return true;
  }

  static String monthKeyOf(DateTime date) {
    return _monthKeyOf(date);
  }

  InvoiceRecord? registerInvoiceFromPayment({
    required int receiptNumber,
    required double amount,
    DateTime? at,
    String note = '',
  }) {
    if (receiptNumber <= 0 || amount <= 0 || !amount.isFinite) return null;
    final stamp = at ?? DateTime.now();
    final invoice = InvoiceRecord(
      receiptNumber: receiptNumber,
      amount: amount,
      at: stamp,
      monthKey: monthKeyOf(stamp),
      note: note,
      subscriptionAmountSnapshot: price,
      paidAmountSnapshot: paid,
      remainingAmountSnapshot: remaining,
      packageSnapshot: packageDisplay,
    );
    invoices.add(invoice);
    return invoice;
  }

  Map<String, double> get monthlyPaidTotals {
    final out = <String, double>{};
    for (final p in payments) {
      final key = monthKeyOf(p.at);
      out[key] = (out[key] ?? 0) + p.amount;
    }
    return out;
  }

  Map<String, double> get monthlyInvoiceTotals {
    final out = <String, double>{};
    for (final inv in invoices.where((inv) => !inv.cancelled)) {
      final key = inv.monthKey.isNotEmpty ? inv.monthKey : monthKeyOf(inv.at);
      out[key] = (out[key] ?? 0) + inv.amount;
    }
    return out;
  }

  String get packageDisplay {
    dynamic findInTree(dynamic node) {
      if (node is Map) {
        for (final key in const [
          'profile_name',
          'profile',
          'package_name',
          'package',
          'plan_name',
          'service_name',
        ]) {
          final value = node[key];
          if (value is String || value is num || value is bool) {
            final text = value.toString().trim();
            if (text.isNotEmpty) return text;
          } else if (value is Map || value is List) {
            final nested = findInTree(value);
            if (nested is String && nested.trim().isNotEmpty) return nested;
          }
        }
        for (final value in node.values) {
          final found = findInTree(value);
          if (found is String && found.trim().isNotEmpty) return found;
        }
      } else if (node is List) {
        for (final item in node) {
          final found = findInTree(item);
          if (found is String && found.trim().isNotEmpty) return found;
        }
      }
      return null;
    }

    final found = findInTree(sasData);
    if (found is String && found.trim().isNotEmpty) return found.trim();
    return type.trim().isEmpty ? '—' : type.trim();
  }

  void setPackageValue(String value) {
    final normalized = value.trim();
    if (normalized.isEmpty) return;

    type = normalized;
    sasData['profile_name'] = normalized;
    sasData['package_name'] = normalized;
    sasData['package'] = normalized;
    sasData['profile'] = normalized;
  }

  void refreshOnlineState() {
    sasOnline = _detectOnline(sasData);
  }

  static bool _detectOnline(dynamic node) {
    bool truthy(dynamic v) {
      if (v == true || v == 1) return true;
      final z = (v ?? '').toString().toLowerCase().trim();
      return const [
        '1',
        'true',
        'yes',
        'online',
        'connected',
        'active',
        'up',
        'on',
        'متصل',
      ].contains(z);
    }

    bool check(dynamic value) {
      if (value is Map) {
        for (final key in const [
          'online',
          'is_online',
          'isOnline',
          'connected',
          'is_connected',
          'isConnected',
          'user_online',
          'status_online',
          'online_status',
          'connection_status',
          'acct_status_type',
          'session_status',
          'logged_in',
          'loggedIn',
        ]) {
          if (value.containsKey(key) && truthy(value[key])) return true;
        }
        for (final v in value.values) {
          if (check(v)) return true;
        }
      } else if (value is List) {
        for (final item in value) {
          if (check(item)) return true;
        }
      }
      return false;
    }

    try {
      return check(node);
    } catch (_) {
      return false;
    }
  }

  static bool detectOnline(dynamic node) => _detectOnline(node);

  Map<String, dynamic> toJson() => {
    'subscriberId': subscriberId,
    'user': user,
    'name': name,
    'phone': phone,
    'address': address,
    'ip': ip,
    'type': type,
    'price': price,
    'carriedDebt': carriedDebt,
    'billingMonthKey': billingMonthKey,
    'startDate': startDate.toIso8601String(),
    'endDate': endDate.toIso8601String(),
    'notes': notes,
    'active': active,
    'disabled': disabled,
    'paid': paid,
    'paymentDate': paymentDate,
    'points': points,
    'source': source,
    'sasId': sasId,
    if (sasAccount.isNotEmpty) 'sasAccount': sasAccount,
    if (sasIds.isNotEmpty)
      'sasIds': {
        for (final e in sasIds.entries)
          (e.key.isEmpty ? _primarySasKey : e.key): e.value,
      },
    'sasOnline': sasOnline,
    'sasData': sasData,
    'payments': payments.map((e) => e.toJson()).toList(),
    'invoices': invoices.map((e) => e.toJson()).toList(),
  };

  factory Subscriber.fromJson(Map<String, dynamic> j) {
    final sasData = j['sasData'] is Map
        ? Map<String, dynamic>.from(j['sasData'])
        : <String, dynamic>{};
    final fallbackType = (j['type'] ?? '').toString().trim();
    final packageFromSas = _extractPackageValue(sasData, fallbackType);
    debugPrint(
      'Subscriber.fromJson profile_name=${sasData['profile_name'] ?? ''}, type=$packageFromSas',
    );

    final subscriber = Subscriber(
      subscriberId: (j['subscriberId'] ?? '').toString(),
      user: j['user'] ?? '',
      name: j['name'] ?? '',
      phone: j['phone'] ?? '',
      address: j['address'] ?? '',
      ip: j['ip'] ?? '',
      type: packageFromSas,
      price: (j['price'] ?? 0).toDouble(),
      carriedDebt: (j['carriedDebt'] as num?)?.toDouble() ?? 0,
      billingMonthKey: (j['billingMonthKey'] ?? monthKeyOf(DateTime.now()))
          .toString(),
      billingMonthKeyWasMissing: !j.containsKey('billingMonthKey'),
      startDate: DateTime.tryParse(j['startDate'] ?? '') ?? DateTime.now(),
      endDate: DateTime.tryParse(j['endDate'] ?? '') ?? DateTime.now(),
      notes: j['notes'] ?? '',
      active: j['active'] ?? true,
      disabled: j['disabled'] ?? false,
      paid: (j['paid'] ?? 0).toDouble(),
      paymentDate: j['paymentDate'] ?? '',
      points: j['points'] ?? 0,
      source: j['source'] ?? 'local',
      sasId: (j['sasId'] ?? '').toString(),
      sasAccount: (j['sasAccount'] ?? '').toString(),
      sasIds: j['sasIds'] is Map
          ? {
              for (final e in (j['sasIds'] as Map).entries)
                (e.key == _primarySasKey ? '' : '${e.key}'): '${e.value}',
            }
          : null,
      sasOnline: j['sasOnline'] == true || _detectOnline(sasData),
      sasData: sasData,
      payments: j['payments'] is List
          ? (j['payments'] as List)
                .map(
                  (e) => PaymentRecord.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList()
          : <PaymentRecord>[],
      invoices: j['invoices'] is List
          ? (j['invoices'] as List)
                .map(
                  (e) => InvoiceRecord.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList()
          : <InvoiceRecord>[],
    );
    if (!j.containsKey('paid')) {
      subscriber.paid = subscriber.paymentsTotal
          .clamp(0, subscriber.price)
          .toDouble();
    }
    subscriber.reconcilePaidFromPayments();
    return subscriber;
  }

  static String _extractPackageValue(
    Map<String, dynamic> sasData,
    String fallback,
  ) {
    dynamic findInTree(dynamic node) {
      if (node is Map) {
        for (final key in const [
          'profile_name',
          'profile',
          'package_name',
          'package',
          'plan_name',
          'service_name',
        ]) {
          final value = node[key];
          if (value is String || value is num || value is bool) {
            final text = value.toString().trim();
            if (text.isNotEmpty) return text;
          } else if (value is Map || value is List) {
            final nested = findInTree(value);
            if (nested is String && nested.trim().isNotEmpty) return nested;
          }
        }
        for (final value in node.values) {
          final found = findInTree(value);
          if (found is String && found.trim().isNotEmpty) return found;
        }
      } else if (node is List) {
        for (final item in node) {
          final found = findInTree(item);
          if (found is String && found.trim().isNotEmpty) return found;
        }
      }
      return null;
    }

    final found = findInTree(sasData);
    return (found is String && found.trim().isNotEmpty)
        ? found.trim()
        : fallback;
  }
}

class PackagePlan {
  PackagePlan({
    required this.name,
    required this.price,
    this.cost = 0,
    this.fromSas = false,
    this.fromFiberx = false,
    this.fromEarthlink = false,
    bool? hasPrice,
    bool? hasCost,
  }) : hasPrice = hasPrice ?? price > 0,
       hasCost = hasCost ?? cost > 0;
  String name;
  double price;

  /// كلفة شراء الباقة من الشركة كما يكتبها الوكيل؛ منها يُحسب الربح.
  double cost;

  /// الباقة موجودة في الساس حسب آخر مزامنة: اسمها من الساس وسعرها يدوي.
  bool fromSas;

  /// الباقة موجودة في فايبر اكس حسب آخر جلب لباقاته.
  bool fromFiberx;

  /// الباقة موجودة في إيرثلنك حسب آخر جلب لباقاته.
  bool fromEarthlink;

  /// كتب الوكيل سعر البيع أو الكلفة ولو كان صفراً؛ الخانة الفارغة تعني «بلا سعر».
  bool hasPrice;
  bool hasCost;

  Map<String, dynamic> toJson() => {
    'name': name,
    'price': price,
    if (hasPrice && price <= 0) 'priceSet': true,
    if (hasCost) 'cost': cost,
    if (fromSas) 'sas': true,
    if (fromFiberx) 'fx': true,
    if (fromEarthlink) 'el': true,
  };
  factory PackagePlan.fromJson(Map<String, dynamic> j) => PackagePlan(
    name: (j['name'] ?? '').toString(),
    price: (j['price'] is num ? j['price'] as num : 0).toDouble(),
    cost: (j['cost'] is num ? j['cost'] as num : 0).toDouble(),
    fromSas: j['sas'] == true,
    fromFiberx: j['fx'] == true,
    fromEarthlink: j['el'] == true,
    hasPrice:
        j['priceSet'] == true || (j['price'] is num && (j['price'] as num) > 0),
    hasCost: j['cost'] is num,
  );
}

extension PackagePlanListX on List<PackagePlan> {
  void applyPayload(dynamic payload) {
    final parsed = <PackagePlan>[];

    void addFromMap(Map<String, dynamic> map) {
      final name = (map['name'] ?? '').toString().trim();
      if (name.isEmpty) return;
      parsed.add(PackagePlan.fromJson({...map, 'name': name}));
    }

    if (payload is List) {
      for (final item in payload) {
        if (item is Map) {
          addFromMap(Map<String, dynamic>.from(item));
        } else if (item is String && item.trim().isNotEmpty) {
          final decoded = jsonDecode(item);
          if (decoded is Map) addFromMap(Map<String, dynamic>.from(decoded));
        }
      }
    } else if (payload is Map) {
      for (final entry in payload.entries) {
        if (entry.value is Map) {
          addFromMap(Map<String, dynamic>.from(entry.value as Map));
        }
      }
    } else if (payload is String && payload.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(payload);
        if (decoded is List || decoded is Map) {
          applyPayload(decoded);
        }
      } catch (_) {}
    }

    if (parsed.isNotEmpty) {
      clear();
      addAll(parsed);
    }
  }
}

/// المبالغ بفواصل الآلاف، مثل 35,000 د.ع.
String moneyText(num amount) {
  final rounded = amount.round();
  final digits = rounded.abs().toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+$)'),
    (_) => ',',
  );
  return '${rounded < 0 ? '-' : ''}$digits د.ع';
}

/// عدد الأيام المتبقّية كرقمٍ فقط، كما في الساس: ينتهي اليوم=0، غداً=1،
/// بعد غد=2، وهكذا. يحسب فرق التقويم (يتجاهل ساعة اليوم)، والسالب يعني
/// انقضى منذ ذلك العدد من الأيام.
String remainingTimeText(DateTime end, [DateTime? now]) {
  final base = now ?? DateTime.now();
  final today = DateTime(base.year, base.month, base.day);
  final endDay = DateTime(end.year, end.month, end.day);
  return '${endDay.difference(today).inDays}';
}

/// استثناء يحمل رسالة عربية جاهزة لعرضها للمستخدم مباشرةً، فلا تُطمَس خلف
/// رسالة «حدث خطأ غير متوقع» العامّة في [errorText].
abstract class UserFacingException implements Exception {
  String get userMessage;
}

/// رسالة تُعرض للمستخدم بدل نص الخطأ الخام.
String errorText(Object error) {
  if (error is StateError) return error.message;
  if (error is UserFacingException) return error.userMessage;
  if (error is FirebaseAuthException) return authErrorMessage(error);
  if (error is FirebaseException) {
    return error.code == 'permission-denied'
        ? 'ليس لهذا الحساب صلاحية تنفيذ العملية'
        : 'تعذر الاتصال بالخادم، حاول مرة أخرى';
  }
  return 'حدث خطأ غير متوقع، حاول مرة أخرى';
}

class AppStore {
  static const int dataVersion = 1;
  static const String subscribersRevisionKey = 'subscribersRevision';
  static const String packagesRevisionKey = 'packagesRevision';

  static bool rolloverMonthlyBalances({DateTime? now}) {
    final reference = now ?? DateTime.now();
    var changed = false;
    for (final subscriber in subscribers) {
      changed = subscriber.rolloverToMonth(reference) || changed;
    }
    return changed;
  }

  static const String dailyTaskEventsKey = 'dailyTaskEvents';
  static const int dailyTaskRetentionDays = 400;
  static const int maxDailyTaskEvents = 12000;
  static const String accountingActivationsKey = 'accountingActivations';
  static const String expensesKey = 'expenses';
  static const String itemSalesKey = 'itemSales';
  static const String recurringExpensesKey = 'recurringExpenses';
  static String? _loadedUid;
  static const String localDataOwnerKey = 'localDataOwnerUid';
  static bool _remoteLoadConfirmed = false;
  static Future<void> _loadQueue = Future<void>.value();
  static const String activationTemplate =
      'مرحباً {{customer_name}}،\n✅ تم تفعيل اشتراك الإنترنت بنجاح.\n📦 الباقة: {{package_name}}\n💰 المبلغ الواصل: {{paid_amount}} دينار عراقي\n💰 المبلغ المتبقي: {{remaining_amount}} دينار عراقي\n📅 يبدأ الاشتراك: {{subscription_start}}\n📅 ينتهي الاشتراك: {{subscription_end}}\nللاستفسار يرجى التواصل مع:\n🏢 {{agent_name}}\n📱 {{whatsapp_number}}\n\nشكراً لاختياركم خدمتنا.';
  static const String debtPaidTemplate =
      'مرحباً {{customer_name}}،\n✅ تم استلام مبلغ الدين المترتب بذمتكم.\n💰 المبلغ الواصل: {{paid_amount}} دينار عراقي\n💰 المتبقي: {{remaining_amount}} دينار عراقي\nنشكر لكم التزامكم بالسداد.\nللاستفسار يرجى التواصل مع:\n🏢 {{agent_name}}\n📱 {{whatsapp_number}}\n\nشكراً لاختياركم خدمتنا.';
  static const String debtTemplate =
      'مرحبا {{customer_name}}\nتم تسجيل مبلغ دين جديد على حسابك\nالمبلغ الواصل: {{paid_amount}} دينار عراقي\nالمبلغ المتبقي: {{remaining_amount}} دينار عراقي\nللاستفسار يرجى التواصل مع:\n{{agent_name}}\n{{whatsapp_number}}';
  static const String nearExpiryTemplate =
      'مرحباً {{customer_name}}،\n⏳ نود إعلامكم بأن اشتراك الإنترنت سينتهي قريباً.\n📦 الباقة: {{package_name}}\n📅 تاريخ الانتهاء: {{subscription_end}}\nلضمان استمرار الخدمة دون انقطاع، يرجى مراجعة:\n🏢 {{agent_name}}\n📱 {{whatsapp_number}}\n\nشكراً لاختياركم خدمتنا.';
  static final List<Subscriber> subscribers = [];
  static final List<DailyTaskEvent> dailyTaskEvents = [];
  static final List<AccountingActivationRecord> accountingActivations = [];
  static final List<ExpenseRecord> expenses = [];
  static final List<RecurringExpense> recurringExpenses = [];
  static final List<ItemSaleRecord> itemSales = [];
  static String agentFirstName = '';
  static String agentLastName = '';
  static String agentName = '';
  static String agentEmail = '';
  static String agentKey = '';
  static final List<ChatMessage> chatMessages = [];

  /// يُخطر الشاشات عند حفظ المشتركين أو وصول نسخة أحدث من جهاز آخر.
  static final ValueNotifier<int> subscribersChange = ValueNotifier<int>(0);
  static final ValueNotifier<int> chatMessagesChange = ValueNotifier<int>(0);
  static DateTime _lastChatOpenedAt = DateTime.now();
  static final ValueNotifier<bool> themeModeChange = ValueNotifier<bool>(false);
  static StreamSubscription<DatabaseEvent>? chatListener;
  static StreamSubscription<DatabaseEvent>? _chatChangedListener;
  static StreamSubscription<DatabaseEvent>? _chatRemovedListener;
  static const String _chatSeenKey = 'chat_last_seen';

  /// تفاعلات الرسائل: معرّف الرسالة ← (معرّف الشخص ← الإيموجي).
  static final Map<String, Map<String, String>> chatReactions = {};

  /// آخر فتح للدردشة لكل شخص، لعدّ من شاهد الرسالة.
  static final Map<String, DateTime> chatSeenByUid = {};

  /// من يكتب الآن.
  static final Map<String, ChatTyping> chatTyping = {};
  static final Map<String, Object?> _chatTypingStamps = {};

  /// يُخطر الشاشة عند تغيّر التفاعلات أو المشاهدات أو الكتابة.
  static final ValueNotifier<int> chatExtrasChange = ValueNotifier<int>(0);
  static StreamSubscription<DatabaseEvent>? _chatReactionsListener;
  static StreamSubscription<DatabaseEvent>? _chatSeenListener;
  static StreamSubscription<DatabaseEvent>? _chatTypingListener;
  static DateTime? _lastTypingWrite;
  static bool _typingActive = false;
  static bool isDarkMode = false;

  static String get effectiveAgentName {
    final names = [
      agentFirstName,
      agentLastName,
    ].where((e) => e.trim().isNotEmpty).toList();
    final derived = names.join(' ').trim();
    if (agentName.trim().isNotEmpty) return agentName.trim();
    if (derived.isNotEmpty) return derived;
    return officeName.trim();
  }

  /// توقيع رسائل المشتركين: اسم المكتب، والاسم الكامل يبقى للدردشة.
  static String get messageSignature {
    final office = officeName.trim();
    return office.isNotEmpty ? office : effectiveAgentName;
  }

  static String subscriptionPlanLabelFor(String plan) {
    switch (plan.trim()) {
      case 'free_15_days':
      case 'trial':
        return 'مجاني 15 يوم';
      case 'three_months':
      case '3m':
        return 'ثلاثة أشهر';
      case 'six_months':
      case '6m':
        return 'ستة أشهر';
      case 'one_year':
      case '1y':
        return 'سنة';
      case 'free':
      default:
        return 'مجاني';
    }
  }

  static int subscriptionDurationDaysFor(String plan) {
    switch (plan.trim()) {
      case 'free_15_days':
      case 'trial':
        return 15;
      case 'three_months':
      case '3m':
        return 90;
      case 'six_months':
      case '6m':
        return 183;
      case 'one_year':
      case '1y':
        return 365;
      case 'free':
      default:
        return 0;
    }
  }

  static String officeName = '';
  static String officePhone = '';
  static String officeAddress = '';

  /// حساب الماستر للوكيل، يظهر للمشترك في تطبيق مشترك نت ضمن «مزوّد الخدمة».
  static String masterAccount = '';

  /// محتوى باركود الماستر (نصّ مقروء من صورة الوكيل)، يرسمه مشترك نت.
  static String masterQr = '';
  static String officeLogoBase64 = '';
  static String receiptFooter = '';
  static String sasUsername = '';
  static String subscriptionPlan = '';
  static String subscriptionPlanLabel = '';
  static int subscriptionDurationDays = 0;
  static String subscriptionPrice = '';
  static String paymentMethod = 'master';
  static bool subscriptionAutoExpire = true;
  static String subscriptionLastPaymentId = '';
  static DateTime? subscriptionStartedAt;
  static DateTime? subscriptionEndsAt;
  static String subscriptionStatus = 'inactive';
  static double balance = 0;
  static int nextReceiptNumber = 1;
  static String? lastSaveSyncError;

  /// آخر خطأ في كتابة السجل المالي (Firebase). يُضبط عند الفشل ويُمسح عند
  /// النجاح، ليُعرض تحذير بدل ابتلاع الخطأ بصمت.
  static String? lastLedgerSyncError;
  static DateTime? lastSasSync;
  static int subscribersRevision = 0;
  static int packagesRevision = 0;
  static final List<PackagePlan> packages = [];

  /// يكتب السجل المالي مع التقاط الفشل بدل ابتلاعه: يضبط [lastLedgerSyncError]
  /// عند الفشل ويمسحه عند النجاح، ويعيد true عند النجاح. الحفظ المحلي مستقل،
  /// فالفشل هنا يعني «حُفظ محلياً وتعذّر تسجيل السجل» لا ضياع البيانات.
  static Future<bool> recordLedgerSafe(Future<void> Function() write) async {
    try {
      await write();
      lastLedgerSyncError = null;
      return true;
    } catch (error) {
      lastLedgerSyncError = '$error';
      return false;
    }
  }

  static void addPackage(PackagePlan package) {
    final normalizedName = package.name.trim();
    if (normalizedName.isEmpty) return;
    final existing = packages.indexWhere(
      (item) => item.name.trim().toLowerCase() == normalizedName.toLowerCase(),
    );
    if (existing >= 0) {
      packages[existing]
        ..price = package.price
        ..hasPrice = package.hasPrice;
      if (package.hasCost) {
        packages[existing]
          ..cost = package.cost
          ..hasCost = true;
      }
      return;
    }
    packages.add(
      PackagePlan(
        name: normalizedName,
        price: package.price,
        cost: package.cost,
        hasPrice: package.hasPrice,
        hasCost: package.hasCost,
      ),
    );
  }

  /// كتب الوكيل كلفة شراء هذه الباقة في جدول الأسعار (ولو صفراً).
  static bool packageCostSet(String packageName) {
    final name = packageName.trim().toLowerCase();
    return packages.any(
      (p) => p.name.trim().toLowerCase() == name && p.hasCost,
    );
  }

  /// يضيف باقات الساس الجديدة بسعر صفر ويُبقي الأسعار التي أدخلها الوكيل.
  /// قائمة فارغة تعني فشل القراءة فلا يتغير شيء. يرجع عدد الباقات المضافة.
  /// [complete] يعني أن القائمة هي باقات الساس كلها، فقط عندها تُزال علامة
  /// الساس عن باقة غير موجودة فيها؛ وإلا تُضاف الجديدة فقط.
  static int mergeSasPackages(Iterable<String> names, {bool complete = true}) {
    final seen = <String, String>{};
    for (final raw in names) {
      final name = raw.trim();
      if (name.isEmpty || name == '—') continue;
      seen.putIfAbsent(name.toLowerCase(), () => name);
    }
    if (seen.isEmpty) return 0;
    for (final package in packages) {
      final listed = seen.containsKey(package.name.trim().toLowerCase());
      if (complete || listed) package.fromSas = listed;
    }
    final existing = {for (final p in packages) p.name.trim().toLowerCase()};
    var added = 0;
    for (final entry in seen.entries) {
      if (existing.contains(entry.key)) continue;
      packages.add(PackagePlan(name: entry.value, price: 0, fromSas: true));
      added++;
    }
    return added;
  }

  /// يضيف باقات فايبر اكس ويعلّمها، وكلفة الشركة تُقترح كلفة شراء حين لم
  /// يكتبها الوكيل. قائمة فارغة تعني فشل القراءة فلا يتغير شيء.
  /// يرجع عدد الباقات المضافة.
  static int mergeFiberxPackages(
    Iterable<({String name, double price})> plans,
  ) => _mergeProviderPackages(
    plans,
    mark: (p, listed) => p.fromFiberx = listed,
    create: (name, cost) => PackagePlan(
      name: name,
      price: 0,
      cost: cost,
      fromFiberx: true,
      hasCost: cost > 0,
    ),
  );

  /// باقات إيرثلنك بكلفتها على الوكيل (accountCost)، بنفس قواعد فايبر اكس.
  static int mergeEarthlinkPackages(
    Iterable<({String name, double price})> plans,
  ) => _mergeProviderPackages(
    plans,
    mark: (p, listed) => p.fromEarthlink = listed,
    create: (name, cost) => PackagePlan(
      name: name,
      price: 0,
      cost: cost,
      fromEarthlink: true,
      hasCost: cost > 0,
    ),
  );

  /// يعلّم الباقات الموجودة عند المزوّد، ويقترح كلفته كلفةَ شراء لمن لا كلفة
  /// لها، ويضيف الجديد. قائمة فارغة لا تغيّر شيئاً. يعيد عدد المضاف.
  static int _mergeProviderPackages(
    Iterable<({String name, double price})> plans, {
    required void Function(PackagePlan package, bool listed) mark,
    required PackagePlan Function(String name, double cost) create,
  }) {
    final seen = <String, ({String name, double price})>{};
    for (final plan in plans) {
      final name = plan.name.trim();
      if (name.isEmpty) continue;
      seen.putIfAbsent(
        name.toLowerCase(),
        () => (name: name, price: plan.price),
      );
    }
    if (seen.isEmpty) return 0;
    for (final package in packages) {
      final plan = seen.remove(package.name.trim().toLowerCase());
      mark(package, plan != null);
      if (plan != null && !package.hasCost && plan.price > 0) {
        package
          ..cost = plan.price
          ..hasCost = true;
      }
    }
    for (final plan in seen.values) {
      packages.add(create(plan.name, plan.price));
    }
    return seen.length;
  }

  static void removePackage(PackagePlan package) {
    packages.removeWhere(
      (item) =>
          item.name.trim().toLowerCase() == package.name.trim().toLowerCase(),
    );
  }

  static final Map<String, String> messageTemplates = {
    'activation': activationTemplate,
    'extension': 'مرحباً {name}، تم تمديد اشتراكك لدى {office} حتى {endDate}.',
    'nearExpiry': nearExpiryTemplate,
    'expired':
        'مرحباً {name}، اشتراكك لدى {office} منتهي. يرجى التجديد لاستمرار الخدمة.',
    'debt': debtTemplate,
    'debtPaid': debtPaidTemplate,
  };
  static StreamSubscription<DatabaseEvent>? realtimeListener;

  static bool get _isWindowsDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static DatabaseReference get _chatRef =>
      FirebaseDatabase.instance.ref('global_chat/chat');

  // بجانب الرسائل لا داخلها: كل شخص يكتب تحت معرّفه فقط.
  static DatabaseReference get _chatReactionsRef =>
      FirebaseDatabase.instance.ref('global_chat/reactions');
  static DatabaseReference get _chatSeenRef =>
      FirebaseDatabase.instance.ref('global_chat/seen');
  static DatabaseReference get _chatTypingRef =>
      FirebaseDatabase.instance.ref('global_chat/typing');

  static void _migrateNearExpiryTemplate() {
    // Always normalize activation and near-expiry to the canonical wording.
    messageTemplates['nearExpiry'] = nearExpiryTemplate;
    messageTemplates['activation'] = activationTemplate;

    // Always normalize debt templates to the canonical approved wording.
    messageTemplates['debt'] = debtTemplate;
    messageTemplates['debtPaid'] = debtPaidTemplate;
  }

  /// مسار Firebase الأساسي للوكيل: agents/{uid}
  /// بحيث يبدأ كل حساب جديد بعقدة خاصة به ويُحافظ على فصل البيانات بين الحسابات.
  static DatabaseReference get _agentRef {
    final uid = _uid;
    if (uid == null || uid.isEmpty) throw Exception('User not logged in');
    return FirebaseDatabase.instance.ref('agents/$uid');
  }

  static Map<String, dynamic> buildEmptyAgentNodePayload({
    required String uid,
  }) {
    final resolvedUid = uid.trim();
    return {
      'profile': {
        'email': '',
        'name': '',
        'firstName': '',
        'lastName': '',
        'admin': '',
        'company': '',
        'phone': '',
        'sasUsername': '',
        'emailKey': '',
        'agentKey': '',
        'currentAgentId': resolvedUid,
        'createdAt': ServerValue.timestamp,
        'status': 'pending_sas',
      },
      'settings': <String, dynamic>{subscribersRevisionKey: 0},
      'packages': <String, dynamic>{},
      'subscription': <String, dynamic>{
        'plan': 'free',
        'status': 'inactive',
        'durationDays': 0,
        'startDate': null,
        'endDate': null,
        'autoExpire': true,
        'lastPaymentId': null,
      },
      'messageTemplates': <String, dynamic>{
        'activation': activationTemplate,
        'extension':
            'مرحباً {name}، تم تمديد اشتراكك لدى {office} حتى {endDate}.',
        'nearExpiry': nearExpiryTemplate,
        'expired':
            'مرحباً {name}، اشتراكك لدى {office} منتهي. يرجى التجديد لاستمرار الخدمة.',
        'debt': debtTemplate,
        'debtPaid': debtPaidTemplate,
      },
      'subscribers': <dynamic>[],
      'debts': <String, dynamic>{},
      dailyTaskEventsKey: <String, dynamic>{},
      accountingActivationsKey: <String, dynamic>{},
      'sas': <String, dynamic>{'serverUrl': '', 'username': '', 'password': ''},
    };
  }

  static Future<void> initializeEmptyAgentNode({String? uid}) async {
    final resolvedUid = (uid ?? _uid ?? '').trim();
    if (resolvedUid.isEmpty) return;

    final ref = FirebaseDatabase.instance.ref('agents/$resolvedUid');
    final defaults = buildEmptyAgentNodePayload(uid: resolvedUid);

    await ref.set(defaults).timeout(const Duration(seconds: 10));
  }

  static bool get _isLoggedIn {
    try {
      return FirebaseAuth.instance.currentUser != null;
    } catch (e) {
      debugPrint('FirebaseAuth unavailable, using local storage only: $e');
      return false;
    }
  }

  static String? get _uid {
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  /// تحميل بيانات الوكيل من Firebase
  static Future<void> _pullFromFirebase() async {
    if (!_isLoggedIn) return;
    try {
      var snapshot = await _agentRef.get().timeout(const Duration(seconds: 10));
      var data = snapshot.value;
      if (data == null) {
        _remoteLoadConfirmed = true;
        return;
      }
      if (data is! Map) return;
      var agentData = Map<String, dynamic>.from(data);

      // عند بداية التطبيق قد يكون sasUsername غير محمل بعد، فيقرأ AppStore
      // المسار القديم agents/{uid}. إذا وجدنا مؤشراً إلى المسار الحالي
      // agents/{uid}_{sasUsername} نحمل منه البيانات الفعلية قبل تحميل
      // المشتركين حتى لا تفشل مزامنة SAS مع Firebase بسبب اختلاف المسار.
      final uid = _uid;
      final profileForDiscovery = agentData['profile'] is Map
          ? Map<String, dynamic>.from(agentData['profile'])
          : <String, dynamic>{};
      final discoveredUsername = (profileForDiscovery['sasUsername'] ?? '')
          .toString()
          .trim();
      if (uid != null &&
          sasUsername.trim().isEmpty &&
          discoveredUsername.isNotEmpty) {
        sasUsername = discoveredUsername;
        // المسار القديم اختياري: فشل قراءته يجب ألا يلغي تحميل agents/{uid}.
        try {
          final currentSnapshot = await FirebaseDatabase.instance
              .ref('agents/${uid}_$discoveredUsername')
              .get()
              .timeout(const Duration(seconds: 10));
          final currentData = currentSnapshot.value;
          if (currentData is Map) {
            snapshot = currentSnapshot;
            data = snapshot.value;
            agentData = Map<String, dynamic>.from(data as Map);
          }
        } catch (e) {
          debugPrint('Legacy agent path unavailable: $e');
        }
      }
      final p = await SharedPreferences.getInstance();

      int remoteRevision = 0;
      final localRevisionBeforePull = subscribersRevision;
      final allowRemoteBootstrap =
          localRevisionBeforePull == 0 && subscribers.isEmpty;
      if (agentData['settings'] is Map) {
        final settings = Map<String, dynamic>.from(agentData['settings']);
        remoteRevision =
            int.tryParse((settings[subscribersRevisionKey] ?? 0).toString()) ??
            0;
        final shouldApplyRemoteSettings =
            remoteRevision >= localRevisionBeforePull || allowRemoteBootstrap;

        if (shouldApplyRemoteSettings) {
          if (settings['officeName'] != null) {
            officeName = settings['officeName'].toString();
            await p.setString('officeName', officeName);
          }
          if (settings['officePhone'] != null) {
            officePhone = settings['officePhone'].toString();
            await p.setString('officePhone', officePhone);
          }
          if (settings['officeAddress'] != null) {
            officeAddress = settings['officeAddress'].toString();
            await p.setString('officeAddress', officeAddress);
          }
          if (settings['masterAccount'] != null) {
            masterAccount = settings['masterAccount'].toString();
            await p.setString('masterAccount', masterAccount);
          }
          if (settings['masterQr'] != null) {
            masterQr = settings['masterQr'].toString();
            await p.setString('masterQr', masterQr);
          }
          if (settings['officeLogoBase64'] != null) {
            officeLogoBase64 = settings['officeLogoBase64'].toString();
            await p.setString('officeLogoBase64', officeLogoBase64);
          }
          if (settings['receiptFooter'] != null) {
            receiptFooter = settings['receiptFooter'].toString();
            await p.setString('receiptFooter', receiptFooter);
          }
          if (settings['balance'] != null) {
            balance = (settings['balance'] as num).toDouble();
            await p.setDouble('balance', balance);
          }
          if (settings['nextReceiptNumber'] != null) {
            nextReceiptNumber = (settings['nextReceiptNumber'] as num).toInt();
            await p.setInt('nextReceiptNumber', nextReceiptNumber);
          }
          if (settings['lastSasSync'] != null) {
            lastSasSync = DateTime.tryParse(settings['lastSasSync'].toString());
            if (lastSasSync != null) {
              await p.setString('lastSasSync', lastSasSync!.toIso8601String());
            }
          }
        } else {
          debugPrint(
            'Skip stale Firebase settings snapshot. remoteRevision=$remoteRevision, localRevision=$subscribersRevision',
          );
        }
      }

      final packagesPayload = agentData['packages'];
      final packagesListPayload = agentData['packagesList'];
      final allowBootstrap = subscribersRevision == 0 && subscribers.isEmpty;
      final hasRemotePackages =
          packagesPayload != null || packagesListPayload != null;
      final remotePkgRevision = remotePackagesRevision(
        agentData,
        remoteRevision,
      );
      // مثل المشتركين تماماً: نطبّق السحابة فقط إن كانت أحدث، وإلا نحمّل
      // الباقات المحلية بأسعارها. سابقاً كان الخروج المبكر يترك القائمة فارغة
      // ثم يكتبها فوق ملف الجهاز فتُمحى الأسعار المكتوبة.
      if (shouldAcceptRemotePackages(
        hasRemotePayload: hasRemotePackages,
        allowBootstrap: allowBootstrap,
        remoteRevision: remotePkgRevision,
        localRevision: packagesRevision,
      )) {
        applyPackagesPayload(
          packagesListPayload ?? packagesPayload,
          fromRemote: true,
          remoteRevision: remotePkgRevision,
          allowBootstrap: allowBootstrap,
        );
        await p.setInt(packagesRevisionKey, packagesRevision);
        await p.setString('packages', jsonEncode(_packagesListPayload()));
      } else {
        final localP = p.getString('packages');
        if (localP != null && localP.isNotEmpty) {
          try {
            packages.applyPayload(jsonDecode(localP));
          } catch (_) {}
        }
      }

      if (agentData['messageTemplates'] is Map) {
        for (final entry in (Map<String, dynamic>.from(
          agentData['messageTemplates'],
        )).entries) {
          if (entry.value != null) {
            messageTemplates[entry.key] = entry.value.toString();
          }
        }
        _migrateNearExpiryTemplate();
        await p.setString('messageTemplates', jsonEncode(messageTemplates));
      } else {
        final localMt = p.getString('messageTemplates');
        if (localMt != null) {
          try {
            messageTemplates.addAll(
              Map<String, String>.from(jsonDecode(localMt)),
            );
          } catch (_) {}
        }
        _migrateNearExpiryTemplate();
        await p.setString('messageTemplates', jsonEncode(messageTemplates));
      }

      if (agentData['subscription'] is Map) {
        final subscription = Map<String, dynamic>.from(
          agentData['subscription'],
        );
        _applySubscriptionMap(subscription);
        await _saveSubscriptionLocally(p);
      } else {
        final legacyPlan = p.getString('subscriptionPlan') ?? '';
        final legacyStarted = p.getString('subscriptionStartedAt') ?? '';
        final legacyEnded = p.getString('subscriptionEndsAt') ?? '';
        if (legacyPlan.isNotEmpty) subscriptionPlan = legacyPlan;
        subscriptionPlanLabel =
            p.getString('subscriptionPlanLabel') ?? subscriptionPlanLabel;
        if (subscriptionPlan.isNotEmpty) {
          subscriptionPlanLabel = subscriptionPlanLabelFor(subscriptionPlan);
        }
        subscriptionDurationDays =
            p.getInt('subscriptionDurationDays') ?? subscriptionDurationDays;
        subscriptionPrice =
            p.getString('subscriptionPrice') ?? subscriptionPrice;
        paymentMethod = p.getString('paymentMethod') ?? paymentMethod;
        subscriptionAutoExpire =
            p.getBool('subscriptionAutoExpire') ?? subscriptionAutoExpire;
        subscriptionLastPaymentId =
            p.getString('subscriptionLastPaymentId') ??
            subscriptionLastPaymentId;
        subscriptionStatus =
            p.getString('subscriptionStatus') ?? subscriptionStatus;
        subscriptionStartedAt =
            _parseDateTime(legacyStarted) ?? subscriptionStartedAt;
        subscriptionEndsAt = _parseDateTime(legacyEnded) ?? subscriptionEndsAt;
        if (subscriptionPlan.isNotEmpty &&
            subscriptionStartedAt != null &&
            subscriptionEndsAt == null) {
          subscriptionEndsAt = subscriptionStartedAt!.add(
            _subscriptionDurationForPlan(subscriptionPlan),
          );
        }
      }

      if (agentData['profile'] is Map) {
        final profile = Map<String, dynamic>.from(agentData['profile']);
        if (profile['firstName'] != null) {
          agentFirstName = profile['firstName'].toString().trim();
          await p.setString('agentFirstName', agentFirstName);
        }
        if (profile['lastName'] != null) {
          agentLastName = profile['lastName'].toString().trim();
          await p.setString('agentLastName', agentLastName);
        }
        if (profile['name'] != null) {
          agentName = profile['name'].toString().trim();
          await p.setString('agentName', agentName);
        }
        if (agentName.trim().isEmpty) {
          agentName = [
            agentFirstName,
            agentLastName,
          ].where((e) => e.isNotEmpty).join(' ').trim();
          await p.setString('agentName', agentName);
        }
        final authenticatedEmail =
            FirebaseAuth.instance.currentUser?.email?.trim() ?? '';
        final storedProfileEmail = (profile['email'] ?? '').toString().trim();
        if (authenticatedEmail.isNotEmpty) {
          agentEmail = authenticatedEmail;
          await p.setString('agentEmail', agentEmail);
          if (storedProfileEmail != authenticatedEmail) {
            try {
              await snapshot.ref.child('profile').update({
                'email': authenticatedEmail,
                'updatedAt': ServerValue.timestamp,
              });
            } catch (e) {
              debugPrint('Could not sync authenticated profile email: $e');
            }
          }
        } else if (storedProfileEmail.isNotEmpty) {
          agentEmail = storedProfileEmail;
          await p.setString('agentEmail', agentEmail);
        }
        if (profile['agentKey'] != null) {
          agentKey = profile['agentKey'].toString().trim();
          await p.setString('agentKey', agentKey);
        }
        if (profile['sasUsername'] != null) {
          sasUsername = profile['sasUsername'].toString();
        }
        if (profile['phone'] != null) {
          officePhone = profile['phone'].toString().trim();
        }
        refreshSubscriptionStatus();
      }

      var acceptedRemoteSubscribers = false;
      if (remoteRevision > localRevisionBeforePull || allowRemoteBootstrap) {
        acceptedRemoteSubscribers = true;
        final rawJson = jsonEncode(agentData['subscribers'] ?? <dynamic>[]);
        await p.setString('subscribers', rawJson);
        if (remoteRevision > 0) {
          subscribersRevision = remoteRevision;
          await p.setInt(subscribersRevisionKey, subscribersRevision);
        }
      } else if (agentData['subscribers'] != null) {
        debugPrint(
          'Skip stale Firebase subscribers snapshot. remoteRevision=$remoteRevision, localRevision=$subscribersRevision',
        );
      }
      await _loadSubscribers(
        p,
        persistMissingIdsToFirebase: acceptedRemoteSubscribers,
      );
      if (remoteRevision > localRevisionBeforePull || allowRemoteBootstrap) {
        applyDebtsPayload(agentData['debts']);
        await p.setString(
          'subscribers',
          jsonEncode(
            subscribers.map((subscriber) => subscriber.toJson()).toList(),
          ),
        );
      }
      applyDailyTaskEventsPayload(agentData[dailyTaskEventsKey]);
      await _persistDailyTaskEventsLocally(p);
      applyAccountingActivationsPayload(agentData[accountingActivationsKey]);
      await _persistAccountingLocally(p);
      applyExpensesPayload(agentData[expensesKey]);
      applyItemSalesPayload(agentData[itemSalesKey]);
      applyRecurringExpensesPayload(agentData[recurringExpensesKey]);
      await _persistBookLocally(p);
      _remoteLoadConfirmed = true;
    } catch (e) {
      debugPrint('Firebase pull failed: $e');
      final p = await SharedPreferences.getInstance();
      await _loadSubscribers(p);
    }
  }

  static Future<void> _loadSubscribers(
    SharedPreferences p, {
    List<dynamic>? preDecoded,
    bool persistMissingIdsToFirebase = false,
  }) async {
    final primaryRaw = p.getString('subscribers');
    final storageKey =
        preDecoded != null || (primaryRaw != null && primaryRaw.isNotEmpty)
        ? 'subscribers'
        : 'subscribers_backup';
    final raw = preDecoded != null
        ? jsonEncode(preDecoded)
        : (primaryRaw ?? p.getString('subscribers_backup'));
    subscribers.clear();
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        final temp = <Subscriber>[];
        if (decoded is List) {
          for (final e in decoded) {
            if (e is Map) {
              temp.add(Subscriber.fromJson(Map<String, dynamic>.from(e)));
            }
          }
        } else if (decoded is Map) {
          final iterable = decoded.containsKey('subscribers')
              ? (decoded['subscribers'] as Iterable)
              : decoded.values;
          for (final e in iterable) {
            if (e is Map) {
              temp.add(Subscriber.fromJson(Map<String, dynamic>.from(e)));
            }
          }
        }
        subscribers
          ..clear()
          ..addAll(temp);
        await _persistMissingSubscriberIds(
          p,
          decoded,
          storageKey,
          persistToFirebase: persistMissingIdsToFirebase,
        );
      } catch (_) {
        final backup = p.getString('subscribers_backup');
        if (backup != null && backup.isNotEmpty && backup != raw) {
          try {
            final decoded = jsonDecode(backup);
            final List list = decoded['subscribers'] as List;
            subscribers.addAll(
              list.map(
                (e) => Subscriber.fromJson(Map<String, dynamic>.from(e)),
              ),
            );
            await _persistMissingSubscriberIds(
              p,
              decoded,
              'subscribers_backup',
              persistToFirebase: persistMissingIdsToFirebase,
            );
          } catch (_) {
            subscribers.clear();
          }
        }
      }
    }
  }

  static Future<void> _persistMissingSubscriberIds(
    SharedPreferences preferences,
    dynamic decoded,
    String storageKey, {
    required bool persistToFirebase,
  }) async {
    var subscriberIndex = 0;
    var changed = false;
    final firebaseUpdates = <String, dynamic>{};

    void assignId(dynamic record, String databasePath) {
      if (record is! Map || subscriberIndex >= subscribers.length) return;
      final subscriber = subscribers[subscriberIndex++];
      final currentId = (record['subscriberId'] ?? '').toString();
      if (_subscriberUuidPattern.hasMatch(currentId)) return;
      record['subscriberId'] = subscriber.subscriberId;
      firebaseUpdates['$databasePath/subscriberId'] = subscriber.subscriberId;
      changed = true;
    }

    void assignCollection(dynamic collection, String databasePath) {
      if (collection is List) {
        for (var index = 0; index < collection.length; index++) {
          assignId(collection[index], '$databasePath/$index');
        }
      } else if (collection is Map) {
        for (final entry in collection.entries) {
          assignId(entry.value, '$databasePath/${entry.key}');
        }
      }
    }

    if (decoded is List) {
      assignCollection(decoded, 'subscribers');
    } else if (decoded is Map && decoded['subscribers'] is List) {
      assignCollection(decoded['subscribers'], 'subscribers');
    } else if (decoded is Map) {
      assignCollection(decoded, 'subscribers');
    }

    if (!changed) return;
    await preferences.setString(storageKey, jsonEncode(decoded));
    if (persistToFirebase && _isLoggedIn && firebaseUpdates.isNotEmpty) {
      try {
        await _agentRef
            .update(firebaseUpdates)
            .timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('Subscriber id Firebase update failed: $e');
      }
    }
  }

  static Future<void> clearForAccountSwitch({bool clearStorage = false}) async {
    realtimeListener?.cancel();
    realtimeListener = null;

    subscribers.clear();
    packages.clear();
    dailyTaskEvents.clear();
    accountingActivations.clear();
    expenses.clear();
    itemSales.clear();
    recurringExpenses.clear();

    messageTemplates.clear();
    messageTemplates['activation'] = activationTemplate;
    messageTemplates['extension'] =
        'مرحباً {name}، تم تمديد اشتراكك لدى {office} حتى {endDate}.';
    messageTemplates['nearExpiry'] = nearExpiryTemplate;
    messageTemplates['expired'] =
        'مرحباً {name}، اشتراكك لدى {office} منتهي. يرجى التجديد لاستمرار الخدمة.';
    messageTemplates['debt'] = debtTemplate;
    messageTemplates['debtPaid'] = debtPaidTemplate;

    agentFirstName = '';
    agentLastName = '';
    agentName = '';
    agentEmail = '';
    agentKey = '';
    chatMessages.clear();
    noteChatTyping(false);
    stopChatSync();
    chatReactions.clear();
    chatSeenByUid.clear();
    chatTyping.clear();
    _chatTypingStamps.clear();
    officeName = '';
    officePhone = '';
    officeAddress = '';
    masterAccount = '';
    masterQr = '';
    officeLogoBase64 = '';
    receiptFooter = '';
    balance = 0;
    nextReceiptNumber = 1;
    subscribersRevision = 0;
    packagesRevision = 0;
    lastSasSync = null;
    sasUsername = '';
    subscriptionPlan = 'free';
    subscriptionPlanLabel = '';
    subscriptionDurationDays = 0;
    subscriptionPrice = '';
    paymentMethod = 'master';
    subscriptionAutoExpire = true;
    subscriptionLastPaymentId = '';
    subscriptionStartedAt = null;
    subscriptionEndsAt = null;
    subscriptionStatus = 'inactive';
    _loadedUid = null;
    _remoteLoadConfirmed = false;

    if (!clearStorage) return;

    final p = await SharedPreferences.getInstance();
    // كلمات مرور الساسات الإضافية للحساب السابق لا تبقى لحساب آخر.
    final extraPasswordKeys = <String>[];
    try {
      final raw = p.getString('sas_extra_accounts');
      if (raw != null) {
        final ids = (jsonDecode(raw) as Map).keys;
        extraPasswordKeys.addAll(ids.map((id) => 'sas_extra_pass_$id'));
      }
    } catch (_) {}
    for (final key in extraPasswordKeys) {
      await p.remove(key);
    }
    const keysToClear = <String>[
      'officeName',
      'officePhone',
      'officeAddress',
      'masterAccount',
      'masterQr',
      'officeLogoBase64',
      'receiptFooter',
      'balance',
      'nextReceiptNumber',
      'lastSasSync',
      'packages',
      'messageTemplates',
      'subscriptionPlan',
      'subscriptionPlanLabel',
      'subscriptionDurationDays',
      'subscriptionPrice',
      'paymentMethod',
      'subscriptionAutoExpire',
      'subscriptionLastPaymentId',
      'subscriptionStatus',
      'subscriptionStartedAt',
      'subscriptionEndsAt',
      'subscribers',
      'subscribers_backup',
      'sas_server_url',
      'sas_manager_username',
      'sas_manager_password',
      'sas_manager_password_sec',
      'sas_web_proxy_url',
      'web_proxy_url',
      'proxy_url',
      'render_proxy_url',
      'ftth_sas_base_url',
      'ftth_sas_username',
      'ftth_sas_password',
      'sas_extra_accounts',
      'sas_label',
      'sas_company',
      'render_whatsapp_send_logs',
      'subscribersRevision',
      'packagesRevision',
      'dailyTaskEvents',
      'accountingActivations',
      'accountingBalanceAdditions',
      'subscriptionPlan',
      'subscriptionPlanLabel',
      'subscriptionDurationDays',
      'subscriptionPrice',
      'paymentMethod',
      'subscriptionAutoExpire',
      'subscriptionLastPaymentId',
      'subscriptionStatus',
      'subscriptionStartedAt',
      'subscriptionEndsAt',
      'agentFirstName',
      'agentLastName',
      'agentName',
      'agentEmail',
      'agentKey',
      'agentId',
      'sasUsername',
      'dataVersion',
    ];
    for (final key in keysToClear) {
      await p.remove(key);
    }
    await p.remove(_localAccountingKey(accountingActivationsKey));
    await p.remove(_localAccountingKey(expensesKey));
    await p.remove(_localAccountingKey(itemSalesKey));
    await p.remove(_localAccountingKey(recurringExpensesKey));
    await p.remove(_localAccountingKey('accountingBalanceAdditions'));
    const secureStorage = FlutterSecureStorage();
    for (final key in [
      'sas_manager_password_sec',
      'ftth_sas_password',
      ...extraPasswordKeys,
    ]) {
      try {
        await secureStorage.delete(key: key);
      } catch (e) {
        debugPrint('Could not clear secure value: $e');
      }
    }
  }

  /// البيانات القديمة بلا مالك مسجل تُنسب للحساب إذا طابق بريدها فقط.
  static bool isLocalDataOwnedBy({
    required String? storedOwnerUid,
    required String? storedEmail,
    required String uid,
    required String? email,
  }) {
    final owner = storedOwnerUid?.trim() ?? '';
    if (owner.isNotEmpty) return owner == uid;
    final stored = storedEmail?.trim().toLowerCase() ?? '';
    final current = email?.trim().toLowerCase() ?? '';
    return stored.isNotEmpty && stored == current;
  }

  static Future<void> claimLocalDataFor({
    required String uid,
    String? email,
  }) async {
    final p = await SharedPreferences.getInstance();
    final owned = isLocalDataOwnedBy(
      storedOwnerUid: p.getString(localDataOwnerKey),
      storedEmail: p.getString('agentEmail'),
      uid: uid,
      email: email,
    );
    if (!owned) await clearForAccountSwitch(clearStorage: true);
    await p.setString(localDataOwnerKey, uid);
  }

  static Future<void> load() {
    final run = _loadQueue.then((_) => _loadNow());
    _loadQueue = run.catchError((Object e) {
      debugPrint('AppStore load failed: $e');
    });
    return run;
  }

  static Future<void> _loadNow() async {
    final uid = _uid;
    if (uid != null && _loadedUid != uid) {
      await clearForAccountSwitch();
      await claimLocalDataFor(
        uid: uid,
        email: FirebaseAuth.instance.currentUser?.email,
      );
      _loadedUid = uid;
    } else if (uid == null) {
      _loadedUid = null;
    }

    final p = await SharedPreferences.getInstance();
    agentFirstName = p.getString('agentFirstName') ?? '';
    agentLastName = p.getString('agentLastName') ?? '';
    agentName = p.getString('agentName') ?? '';
    agentEmail = p.getString('agentEmail') ?? '';
    agentKey = p.getString('agentKey') ?? '';
    officeName = p.getString('officeName') ?? '';
    officePhone = p.getString('officePhone') ?? '';
    officeAddress = p.getString('officeAddress') ?? '';
    masterAccount = p.getString('masterAccount') ?? '';
    masterQr = p.getString('masterQr') ?? '';
    officeLogoBase64 = p.getString('officeLogoBase64') ?? '';
    receiptFooter = p.getString('receiptFooter') ?? '';
    balance = p.getDouble('balance') ?? 0;
    nextReceiptNumber = p.getInt('nextReceiptNumber') ?? 1;
    subscribersRevision = p.getInt(subscribersRevisionKey) ?? 0;
    packagesRevision = p.getInt(packagesRevisionKey) ?? 0;
    lastSasSync = DateTime.tryParse(p.getString('lastSasSync') ?? '');
    subscriptionPlan = p.getString('subscriptionPlan') ?? '';
    subscriptionPlanLabel = p.getString('subscriptionPlanLabel') ?? '';
    subscriptionDurationDays = p.getInt('subscriptionDurationDays') ?? 0;
    subscriptionPrice = p.getString('subscriptionPrice') ?? '';
    paymentMethod = p.getString('paymentMethod') ?? 'master';
    subscriptionAutoExpire = p.getBool('subscriptionAutoExpire') ?? true;
    subscriptionLastPaymentId = p.getString('subscriptionLastPaymentId') ?? '';
    subscriptionStatus = p.getString('subscriptionStatus') ?? 'inactive';
    subscriptionStartedAt = DateTime.tryParse(
      p.getString('subscriptionStartedAt') ?? '',
    );
    subscriptionEndsAt = DateTime.tryParse(
      p.getString('subscriptionEndsAt') ?? '',
    );
    isDarkMode = p.getBool('isDarkMode') ?? false;
    themeModeChange.value = isDarkMode;
    final eventsRaw = p.getString(dailyTaskEventsKey);
    dailyTaskEvents.clear();
    if (eventsRaw != null && eventsRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(eventsRaw);
        if (decoded is List) {
          for (final e in decoded) {
            if (e is Map) {
              dailyTaskEvents.add(
                DailyTaskEvent.fromJson(Map<String, dynamic>.from(e)),
              );
            }
          }
        }
      } catch (_) {}
    }
    _trimDailyTaskEvents();
    _loadAccountingLocally(p);
    _loadBookLocally(p);
    try {
      await _pullFromFirebase().timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('Firebase sync on load failed: $e');
      packages.clear();
      final pr = p.getString('packages');
      if (pr != null) {
        try {
          packages.addAll(
            (jsonDecode(pr) as List).map(
              (e) => PackagePlan.fromJson(Map<String, dynamic>.from(e)),
            ),
          );
        } catch (_) {}
      }
      final mt = p.getString('messageTemplates');
      if (mt != null) {
        try {
          messageTemplates.addAll(Map<String, String>.from(jsonDecode(mt)));
        } catch (_) {}
      }
      _migrateNearExpiryTemplate();
      await p.setString('messageTemplates', jsonEncode(messageTemplates));
      await _loadSubscribers(p);
    }

    if (!_remoteLoadConfirmed) {
      debugPrint('Firebase data not confirmed; skipping cloud sync on load');
      return;
    }

    final needsMonthKeyMigration = subscribers.any(
      (subscriber) => subscriber.billingMonthKeyNeedsPersistence,
    );
    if (rolloverMonthlyBalances() || needsMonthKeyMigration) await save();

    try {
      await _syncDebtsNodeToFirebase();
    } catch (e) {
      debugPrint('Firebase debts backfill failed: $e');
    }
    try {
      await _syncDailyTaskEventsToFirebase();
    } catch (e) {
      debugPrint('Firebase daily tasks backfill failed: $e');
    }
    try {
      await _syncAccountingToFirebase();
    } catch (e) {
      debugPrint('Firebase accounting backfill failed: $e');
    }
  }

  static DateTime? _parseDateTime(dynamic value) {
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is num) return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    if (value is String && value.trim().isNotEmpty) {
      return DateTime.tryParse(value.trim()) ??
          DateTime.tryParse(value.trim().replaceFirst(' ', 'T'));
    }
    return null;
  }

  static Duration _subscriptionDurationForPlan(String plan) {
    switch (plan.trim()) {
      case 'free_15_days':
      case 'trial':
        return const Duration(days: 15);
      case 'three_months':
      case '3m':
        return const Duration(days: 90);
      case 'six_months':
      case '6m':
        return const Duration(days: 183);
      case 'one_year':
      case '1y':
        return const Duration(days: 365);
      default:
        return const Duration(days: 0);
    }
  }

  static Future<void> _saveSubscriptionLocally(SharedPreferences p) async {
    await p.setString('subscriptionPlan', subscriptionPlan);
    await p.setString('subscriptionPlanLabel', subscriptionPlanLabel);
    await p.setInt('subscriptionDurationDays', subscriptionDurationDays);
    await p.setString('subscriptionPrice', subscriptionPrice);
    await p.setString('paymentMethod', paymentMethod);
    await p.setBool('subscriptionAutoExpire', subscriptionAutoExpire);
    await p.setString('subscriptionLastPaymentId', subscriptionLastPaymentId);
    await p.setString('subscriptionStatus', subscriptionStatus);
    if (subscriptionStartedAt != null) {
      await p.setString(
        'subscriptionStartedAt',
        subscriptionStartedAt!.toIso8601String(),
      );
    }
    if (subscriptionEndsAt != null) {
      await p.setString(
        'subscriptionEndsAt',
        subscriptionEndsAt!.toIso8601String(),
      );
    }
  }

  static void _applySubscriptionMap(Map<String, dynamic> source) {
    final planValue = (source['plan'] ?? '').toString().trim();
    if (planValue.isNotEmpty) subscriptionPlan = planValue;
    final statusValue = (source['status'] ?? '').toString().trim();
    if (statusValue.isNotEmpty) subscriptionStatus = statusValue;
    subscriptionDurationDays =
        int.tryParse((source['durationDays'] ?? 0).toString()) ??
        subscriptionDurationDays;
    subscriptionStartedAt =
        _parseDateTime(source['startDate']) ?? subscriptionStartedAt;
    subscriptionEndsAt =
        _parseDateTime(source['endDate']) ?? subscriptionEndsAt;
    if (source['autoExpire'] != null) {
      subscriptionAutoExpire =
          source['autoExpire'] == true ||
          source['autoExpire'].toString().toLowerCase() == 'true';
    }
    subscriptionLastPaymentId =
        (source['lastPaymentId'] ?? subscriptionLastPaymentId).toString();
    subscriptionPlanLabel = subscriptionPlanLabelFor(subscriptionPlan);
  }

  static void refreshSubscriptionStatus({DateTime? now}) {
    final reference = now ?? DateTime.now();
    if (subscriptionPlan.isEmpty || subscriptionPlan == 'free') {
      subscriptionStatus = 'inactive';
      return;
    }

    if (subscriptionEndsAt == null) {
      if (subscriptionStartedAt != null) {
        subscriptionEndsAt = subscriptionStartedAt!.add(
          _subscriptionDurationForPlan(subscriptionPlan),
        );
      } else {
        subscriptionStatus = 'inactive';
        return;
      }
    }

    // Expire immediately when reaching the end instant (>= endDate).
    subscriptionStatus = reference.isBefore(subscriptionEndsAt!)
        ? 'active'
        : 'expired';
  }

  /// لا يُعد غير النشط ممنوعاً قبل قراءة الاشتراك من الخادم، حتى لا يخرج الوكيل
  /// بسبب انقطاع الإنترنت.
  static bool get isSubscriptionBlocked =>
      subscriptionStatus == 'expired' ||
      (subscriptionStatus != 'active' && _remoteLoadConfirmed);

  /// تنبيه الوكيل قبل انتهاء اشتراكه بسبعة أيام.
  static String? renewalNotice(DateTime now) {
    final end = subscriptionEndsAt;
    if (end == null || !end.isAfter(now)) return null;
    final days = (end.difference(now).inHours / 24).ceil();
    if (days > 7) return null;
    return days <= 1
        ? 'ينتهي اشتراكك خلال يوم واحد'
        : 'ينتهي اشتراكك خلال $days أيام';
  }

  static List<Map<String, dynamic>> _packagesListPayload() =>
      packages.map((e) => e.toJson()).toList();

  /// رقم نسخة الباقات في السحابة؛ النسخ القديمة لا تكتبه فيُستعمل رقم المشتركين.
  static int remotePackagesRevision(dynamic agentData, int fallback) {
    if (agentData is! Map || agentData['settings'] is! Map) return fallback;
    final value = (agentData['settings'] as Map)[packagesRevisionKey];
    return int.tryParse('${value ?? ''}') ?? fallback;
  }

  /// هل نطبّق باقات السحابة بدل المحلية؟ نعم فقط إذا وُجدت حمولة سحابية وكانت
  /// أحدث من المحلي أو كنا في تهيئة أولى. خلاف ذلك نُبقي الباقات المحلية
  /// بأسعارها المكتوبة يدوياً فلا تُمحى. نقي وقابل للاختبار بلا شبكة.
  static bool shouldAcceptRemotePackages({
    required bool hasRemotePayload,
    required bool allowBootstrap,
    required int remoteRevision,
    required int localRevision,
  }) {
    if (!hasRemotePayload) return false;
    return allowBootstrap || remoteRevision > localRevision;
  }

  static void applyPackagesPayload(
    dynamic payload, {
    bool fromRemote = false,
    int remoteRevision = 0,
    bool allowBootstrap = false,
  }) {
    if (fromRemote && !allowBootstrap && remoteRevision <= packagesRevision) {
      return;
    }
    // بعد تطبيق نسخة السحابة لا تُطبَّق عليها نسخة أقدم منها.
    if (fromRemote && remoteRevision > packagesRevision) {
      packagesRevision = remoteRevision;
    }

    final parsed = <PackagePlan>[];

    void addFromMap(Map<String, dynamic> map) {
      final name = (map['name'] ?? '').toString().trim();
      if (name.isEmpty) return;
      parsed.add(PackagePlan.fromJson({...map, 'name': name}));
    }

    if (payload is List) {
      for (final item in payload) {
        if (item is Map) {
          addFromMap(Map<String, dynamic>.from(item));
        } else if (item is String && item.trim().isNotEmpty) {
          try {
            final decoded = jsonDecode(item);
            if (decoded is Map) {
              addFromMap(Map<String, dynamic>.from(decoded));
            }
          } catch (_) {}
        }
      }
    } else if (payload is Map) {
      for (final entry in payload.entries) {
        if (entry.value is Map) {
          addFromMap(Map<String, dynamic>.from(entry.value as Map));
        }
      }
    } else if (payload is String && payload.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(payload);
        if (decoded is List || decoded is Map) {
          applyPackagesPayload(
            decoded,
            fromRemote: fromRemote,
            remoteRevision: remoteRevision,
            allowBootstrap: allowBootstrap,
          );
        }
      } catch (_) {}
    }

    if (parsed.isEmpty) {
      packages.clear();
      return;
    }

    packages
      ..clear()
      ..addAll(parsed);
  }

  static Map<String, dynamic> _packagesMapPayload() {
    final map = <String, dynamic>{};
    for (var i = 0; i < packages.length; i++) {
      map['pkg_$i'] = packages[i].toJson();
    }
    return map;
  }

  static Map<String, dynamic> buildDebtsPayload() {
    final debts = <String, dynamic>{};
    for (final subscriber in subscribers) {
      if (subscriber.remaining <= 0.0001) continue;

      debts[_debtKeyForSubscriber(subscriber)] = _debtPayloadForSubscriber(
        subscriber,
      );
    }
    return debts;
  }

  static String _debtKeyForSubscriber(Subscriber subscriber) {
    final identity = subscriber.sasId.trim().isNotEmpty
        ? 'sas:${subscriber.sasId.trim()}'
        : 'user:${subscriber.user.trim()}';
    return base64Url.encode(utf8.encode(identity)).replaceAll('=', '');
  }

  static Map<String, dynamic> _debtPayloadForSubscriber(Subscriber subscriber) {
    return <String, dynamic>{
      'user': subscriber.user,
      'sasId': subscriber.sasId,
      'name': subscriber.name,
      'phone': subscriber.phone,
      'package': subscriber.packageDisplay,
      'subscriptionAmount': subscriber.price,
      'paidAmount': subscriber.paid,
      'remainingAmount': subscriber.remaining,
      'carriedDebt': subscriber.carriedDebt,
      'billingMonthKey': subscriber.billingMonthKey,
      'paymentDate': subscriber.paymentDate,
      'payments': subscriber.payments
          .map((payment) => payment.toJson())
          .toList(),
    };
  }

  static String _dailyTaskEventKey(DailyTaskEvent event) {
    final identity = <String>[
      event.at.toUtc().toIso8601String(),
      event.type,
      event.subscriberUser.trim().toLowerCase(),
      event.subscriberName.trim().toLowerCase(),
      event.amount.toStringAsFixed(4),
      event.remainingAfter.toStringAsFixed(4),
      event.note,
    ].join('|');
    return base64Url.encode(utf8.encode(identity)).replaceAll('=', '');
  }

  static Map<String, dynamic> buildDailyTaskEventsPayload() {
    _trimDailyTaskEvents();
    return <String, dynamic>{
      for (final event in dailyTaskEvents)
        _dailyTaskEventKey(event): event.toJson(),
    };
  }

  static void applyDailyTaskEventsPayload(dynamic payload) {
    if (payload is! Map) return;

    final eventsByKey = <String, DailyTaskEvent>{
      for (final event in dailyTaskEvents) _dailyTaskEventKey(event): event,
    };
    for (final rawEvent in payload.values) {
      if (rawEvent is! Map) continue;
      final event = DailyTaskEvent.fromJson(
        Map<String, dynamic>.from(rawEvent),
      );
      final key = _dailyTaskEventKey(event);
      // قد تصل نسخة سحابية أقدم أثناء الحفظ، والإلغاء لا يُعكس بعد تسجيله.
      final current = eventsByKey[key];
      if (current != null && current.isCancelled && !event.isCancelled) {
        event.cancelReason = current.cancelReason;
      }
      eventsByKey[key] = event;
    }
    dailyTaskEvents
      ..clear()
      ..addAll(eventsByKey.values);
    dailyTaskEvents.sort((a, b) => b.at.compareTo(a.at));
    _trimDailyTaskEvents();
  }

  static Future<void> _persistDailyTaskEventsLocally(
    SharedPreferences preferences,
  ) async {
    await preferences.setString(
      dailyTaskEventsKey,
      jsonEncode(dailyTaskEvents.map((event) => event.toJson()).toList()),
    );
  }

  static Future<void> _syncDailyTaskEventsToFirebase() async {
    if (!_isLoggedIn) return;
    final payload = buildDailyTaskEventsPayload();
    if (payload.isEmpty) return;
    await _agentRef
        .child(dailyTaskEventsKey)
        .update(payload)
        .timeout(const Duration(seconds: 10));
  }

  static String _accountingActivationKey(AccountingActivationRecord record) {
    final identity = <String>[
      record.at.toUtc().toIso8601String(),
      record.subscriberUser.trim().toLowerCase(),
      record.packageName.trim().toLowerCase(),
      record.saleAmount.toStringAsFixed(4),
      record.sasDeduction.toStringAsFixed(4),
    ].join('|');
    return base64Url.encode(utf8.encode(identity)).replaceAll('=', '');
  }

  static Map<String, dynamic> buildAccountingActivationsPayload() => {
    for (final record in accountingActivations)
      _accountingActivationKey(record): record.toJson(),
  };

  static void applyAccountingActivationsPayload(dynamic payload) {
    if (payload is! Map) return;
    final recordsByKey = <String, AccountingActivationRecord>{
      for (final record in accountingActivations)
        _accountingActivationKey(record): record,
    };
    for (final rawRecord in payload.values) {
      if (rawRecord is! Map) continue;
      final record = AccountingActivationRecord.fromJson(
        Map<String, dynamic>.from(rawRecord),
      );
      recordsByKey[_accountingActivationKey(record)] = record;
    }
    accountingActivations
      ..clear()
      ..addAll(recordsByKey.values)
      ..sort((a, b) => b.at.compareTo(a.at));
    _migrateLegacyAccountingSaleAmounts();
  }

  static void _migrateLegacyAccountingSaleAmounts() {
    for (var index = 0; index < accountingActivations.length; index++) {
      final record = accountingActivations[index];
      if (!record.needsSaleAmountMigration) continue;
      final user = record.subscriberUser.trim().toLowerCase();
      final subscriber = subscribers.cast<Subscriber?>().firstWhere(
        (item) => item?.user.trim().toLowerCase() == user,
        orElse: () => null,
      );
      if (subscriber == null || subscriber.price <= 0) continue;
      accountingActivations[index] = AccountingActivationRecord(
        subscriberUser: record.subscriberUser,
        subscriberName: record.subscriberName,
        packageName: record.packageName,
        saleAmount: subscriber.price,
        sasDeduction: record.sasDeduction,
        at: record.at,
        sasBalanceBefore: record.sasBalanceBefore,
        sasBalanceAfter: record.sasBalanceAfter,
        source: record.source,
      );
    }
  }

  static void _loadAccountingLocally(SharedPreferences preferences) {
    accountingActivations.clear();
    final activationsRaw = preferences.getString(
      _localAccountingKey(accountingActivationsKey),
    );
    try {
      final decoded = jsonDecode(activationsRaw ?? '[]');
      if (decoded is List) {
        accountingActivations.addAll(
          decoded.whereType<Map>().map(
            (item) => AccountingActivationRecord.fromJson(
              Map<String, dynamic>.from(item),
            ),
          ),
        );
      }
    } catch (_) {}
    _migrateLegacyAccountingSaleAmounts();
    accountingActivations.sort((a, b) => b.at.compareTo(a.at));
  }

  static String _localAccountingKey(String key) {
    final uid = _uid?.trim();
    return uid == null || uid.isEmpty ? key : '${key}_$uid';
  }

  static Future<void> _persistAccountingLocally(
    SharedPreferences preferences,
  ) async {
    await preferences.setString(
      _localAccountingKey(accountingActivationsKey),
      jsonEncode(
        accountingActivations.map((record) => record.toJson()).toList(),
      ),
    );
  }

  static Future<void> _syncAccountingToFirebase() async {
    if (!_isLoggedIn) return;
    final activations = buildAccountingActivationsPayload();
    if (activations.isNotEmpty) {
      await _agentRef.child(accountingActivationsKey).update(activations);
    }
  }

  static void applyDebtsPayload(dynamic payload) {
    if (payload is! Map) return;

    for (final rawDebt in payload.values) {
      if (rawDebt is! Map) continue;
      final debt = Map<String, dynamic>.from(rawDebt);
      final sasId = (debt['sasId'] ?? '').toString().trim();
      final user = (debt['user'] ?? '').toString().trim().toLowerCase();
      final index = subscribers.indexWhere((subscriber) {
        if (sasId.isNotEmpty && subscriber.sasId.trim() == sasId) return true;
        return user.isNotEmpty && subscriber.user.trim().toLowerCase() == user;
      });
      if (index < 0) continue;

      final subscriber = subscribers[index];
      final subscriptionAmount = (debt['subscriptionAmount'] as num?)
          ?.toDouble();
      final paidAmount = (debt['paidAmount'] as num?)?.toDouble();
      if (subscriptionAmount != null && paidAmount != null) {
        subscriber.setDebtAmounts(
          subscriptionAmount: subscriptionAmount,
          paidAmount: paidAmount,
        );
      }
      final carriedDebt = (debt['carriedDebt'] as num?)?.toDouble();
      if (carriedDebt != null) subscriber.carriedDebt = carriedDebt;
      final billingMonthKey = (debt['billingMonthKey'] ?? '').toString().trim();
      if (billingMonthKey.isNotEmpty) {
        subscriber.billingMonthKey = billingMonthKey;
      }
      subscriber.paymentDate = (debt['paymentDate'] ?? subscriber.paymentDate)
          .toString();

      final paymentsPayload = debt['payments'];
      if (paymentsPayload is List) {
        final incomingPayments = paymentsPayload
            .whereType<Map>()
            .map(
              (payment) =>
                  PaymentRecord.fromJson(Map<String, dynamic>.from(payment)),
            )
            .toList();
        subscriber.payments = _isWindowsDesktop
            ? _mergePaymentRecords(subscriber.payments, incomingPayments)
            : incomingPayments;
        if (subscriber.payments.isNotEmpty) {
          subscriber.reconcilePaidFromPayments();
        }
      }
    }
  }

  static List<PaymentRecord> _mergePaymentRecords(
    List<PaymentRecord> current,
    List<PaymentRecord> incoming,
  ) {
    final merged = <String, PaymentRecord>{};
    String keyOf(PaymentRecord payment) => [
      payment.at.toUtc().toIso8601String(),
      payment.amount.toStringAsFixed(4),
      payment.note.trim(),
    ].join('|');

    for (final payment in current) {
      merged[keyOf(payment)] = payment;
    }
    for (final payment in incoming) {
      merged[keyOf(payment)] = payment;
    }

    final records = merged.values.toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    return records;
  }

  static Future<void> _syncDebtsNodeToFirebase() async {
    if (!_isLoggedIn) return;
    final debtsPayload = buildDebtsPayload();
    if (_isWindowsDesktop) {
      if (debtsPayload.isEmpty) return;
      await _agentRef
          .child('debts')
          .set(debtsPayload)
          .timeout(const Duration(seconds: 10));
      return;
    }
    await _agentRef
        .child('debts')
        .set(debtsPayload.isEmpty ? null : debtsPayload)
        .timeout(const Duration(seconds: 10));
  }

  static Future<bool> saveAgentProfile({
    required String name,
    required String email,
    required String phone,
    String currentPassword = '',
    String newPassword = '',
  }) async {
    final normalizedName = name.trim();
    final normalizedEmail = email.trim();
    final normalizedPhone = phone.trim();
    final user = FirebaseAuth.instance.currentUser;
    final previousEmail = (user?.email ?? agentEmail).trim();
    final emailChanged =
        normalizedEmail.toLowerCase() != previousEmail.toLowerCase();
    final passwordChanged = newPassword.isNotEmpty;
    var emailVerificationSent = false;

    if (user != null && (emailChanged || passwordChanged)) {
      if (currentPassword.isEmpty) {
        throw StateError('أدخل كلمة المرور الحالية لتأكيد التغيير.');
      }
      if (!user.providerData.any(
        (provider) => provider.providerId == 'password',
      )) {
        throw StateError(
          'تغيير البريد أو كلمة المرور غير متاح لهذا النوع من الحسابات.',
        );
      }

      final credential = EmailAuthProvider.credential(
        email: previousEmail,
        password: currentPassword,
      );
      await user.reauthenticateWithCredential(credential);
      if (emailChanged) {
        await user.verifyBeforeUpdateEmail(normalizedEmail);
        emailVerificationSent = true;
      }
      if (passwordChanged) await user.updatePassword(newPassword);
    } else if (user == null && passwordChanged) {
      throw StateError('يجب تسجيل الدخول لتغيير كلمة المرور.');
    }

    if (user != null) {
      await _agentRef.child('profile').update({
        'name': normalizedName,
        'email': user.email ?? normalizedEmail,
        'phone': normalizedPhone,
        'updatedAt': ServerValue.timestamp,
      });
    }

    agentName = normalizedName;
    agentEmail = user?.email ?? normalizedEmail;
    officePhone = normalizedPhone;

    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('agentName', agentName);
    await preferences.setString('agentEmail', agentEmail);
    await preferences.setString('officePhone', officePhone);
    if (emailChanged && !emailVerificationSent) {
      await preferences.setString('savedLoginEmail', agentEmail);
      await preferences.setString('lastSignedInEmail', agentEmail);
    }
    if (passwordChanged) {
      await preferences.remove('savedLoginPassword');
      await preferences.setBool('rememberMe', false);
    }
    return emailVerificationSent;
  }

  static Future<void> save({Subscriber? changedDebtSubscriber}) async {
    lastSaveSyncError = null;
    if (!_isLoggedIn) {
      debugPrint('AppStore.save: User not logged in, saving locally only');
    }
    final p = await SharedPreferences.getInstance();
    rolloverMonthlyBalances();
    subscribersChange.value++;
    // رفع الرقم قبل تأكيد التحميل يجعل بيانات الجهاز تتغلب على الأحدث سحابياً.
    final canAdvanceRevision = !_isLoggedIn || _remoteLoadConfirmed;
    if (canAdvanceRevision) {
      subscribersRevision = DateTime.now().millisecondsSinceEpoch;
    }
    refreshSubscriptionStatus();

    if (agentName.trim().isEmpty) {
      agentName = [
        agentFirstName,
        agentLastName,
      ].where((e) => e.isNotEmpty).join(' ').trim();
    }

    await p.setString('officeName', officeName);
    await p.setString('officePhone', officePhone);
    await p.setString('officeAddress', officeAddress);
    await p.setString('masterAccount', masterAccount);
    await p.setString('masterQr', masterQr);
    await p.setString('officeLogoBase64', officeLogoBase64);
    await p.setString('receiptFooter', receiptFooter);
    await p.setDouble('balance', balance);
    await p.setInt('nextReceiptNumber', nextReceiptNumber);
    await p.setInt(subscribersRevisionKey, subscribersRevision);
    if (canAdvanceRevision) {
      packagesRevision = DateTime.now().millisecondsSinceEpoch;
    }
    await p.setInt(packagesRevisionKey, packagesRevision);
    if (lastSasSync != null) {
      await p.setString('lastSasSync', lastSasSync!.toIso8601String());
    }
    await p.setString(
      'packages',
      jsonEncode(packages.map((e) => e.toJson()).toList()),
    );
    await p.setString('messageTemplates', jsonEncode(messageTemplates));
    await p.setString('subscriptionPlan', subscriptionPlan);
    await p.setString('subscriptionPlanLabel', subscriptionPlanLabel);
    await p.setInt('subscriptionDurationDays', subscriptionDurationDays);
    await p.setString('subscriptionPrice', subscriptionPrice);
    await p.setString('paymentMethod', paymentMethod);
    await p.setBool('subscriptionAutoExpire', subscriptionAutoExpire);
    await p.setString('subscriptionLastPaymentId', subscriptionLastPaymentId);
    await p.setString('subscriptionStatus', subscriptionStatus);
    if (subscriptionStartedAt != null) {
      await p.setString(
        'subscriptionStartedAt',
        subscriptionStartedAt!.toIso8601String(),
      );
    }
    if (subscriptionEndsAt != null) {
      await p.setString(
        'subscriptionEndsAt',
        subscriptionEndsAt!.toIso8601String(),
      );
    }
    await p.setBool('isDarkMode', isDarkMode);
    final encoded = jsonEncode(subscribers.map((e) => e.toJson()).toList());
    final previous = p.getString('subscribers');
    if (previous != null && previous.isNotEmpty) {
      await p.setString('subscribers_backup', previous);
    }
    await p.setInt('dataVersion', dataVersion);
    await p.setString('subscribers', encoded);
    for (final subscriber in subscribers) {
      subscriber.billingMonthKeyNeedsPersistence = false;
    }
    _trimDailyTaskEvents();
    await p.setString(
      dailyTaskEventsKey,
      jsonEncode(dailyTaskEvents.map((e) => e.toJson()).toList()),
    );
    await _persistAccountingLocally(p);

    if (!_isLoggedIn) return;
    if (!_remoteLoadConfirmed) {
      lastSaveSyncError = 'لم يكتمل تحميل بيانات الحساب من السحابة';
      return;
    }

    try {
      final ref = _agentRef;
      final currentUser = FirebaseAuth.instance.currentUser;
      await ref.child('profile').update({
        'email': currentUser?.email ?? '',
        if (agentFirstName.isNotEmpty) 'firstName': agentFirstName,
        if (agentLastName.isNotEmpty) 'lastName': agentLastName,
        if (agentName.isNotEmpty) 'name': agentName,
        if (officePhone.trim().isNotEmpty) 'phone': officePhone.trim(),
        if (sasUsername.trim().isNotEmpty) 'sasUsername': sasUsername.trim(),
        'updatedAt': ServerValue.timestamp,
      });

      final packagesMap = _packagesMapPayload();
      final packagesList = _packagesListPayload();
      final debtsPayload = buildDebtsPayload();
      final dailyTasksPayload = buildDailyTaskEventsPayload();
      final accountingActivationsPayload = buildAccountingActivationsPayload();
      final shouldPatchSingleWindowsDebt =
          _isWindowsDesktop && changedDebtSubscriber != null;

      // Write revision and subscribers in a single update to avoid
      // intermediate snapshots where revision is new but subscribers are old.
      final storePatch = <String, dynamic>{
        'settings/officeName': officeName,
        'settings/officePhone': officePhone,
        'settings/officeAddress': officeAddress,
        'settings/masterAccount': masterAccount,
        'settings/masterQr': masterQr,
        'settings/officeLogoBase64': officeLogoBase64,
        'settings/receiptFooter': receiptFooter,
        'settings/balance': balance,
        'settings/nextReceiptNumber': nextReceiptNumber,
        'settings/$subscribersRevisionKey': subscribersRevision,
        // الباقات في نفس الكتابة: جهاز آخر لا يرى رقماً جديداً مع أسعار قديمة.
        'settings/$packagesRevisionKey': packagesRevision,
        'packages': packagesMap.isEmpty ? null : packagesMap,
        'packagesList': packagesList.isEmpty ? null : packagesList,
        'subscribers': subscribers.map((e) => e.toJson()).toList(),
        if (!shouldPatchSingleWindowsDebt)
          'debts': debtsPayload.isEmpty ? null : debtsPayload,
        for (final entry in dailyTasksPayload.entries)
          '$dailyTaskEventsKey/${entry.key}': entry.value,
        for (final entry in accountingActivationsPayload.entries)
          '$accountingActivationsKey/${entry.key}': entry.value,
        for (final record in expenses)
          '$expensesKey/${record.id}': record.toJson(),
        for (final record in itemSales)
          '$itemSalesKey/${record.id}': record.toJson(),
        for (final template in recurringExpenses)
          '$recurringExpensesKey/${template.id}': template.toJson(),
      };
      if (lastSasSync != null) {
        storePatch['settings/lastSasSync'] = lastSasSync!.toIso8601String();
      }
      await ref.update(storePatch);

      if (shouldPatchSingleWindowsDebt) {
        await _syncDebtSubscriberToFirebase(changedDebtSubscriber);
      }

      await ref.child('messageTemplates').set(messageTemplates);
      debugPrint('Firebase save completed successfully');
      // «مشترك نت»: ملخصات المربوطين وإشارة التجديد، في الخلفية وللمدير فقط الآن.
      SubscriberPortalSync.instance.schedule();
    } catch (e) {
      lastSaveSyncError = e.toString();
      debugPrint('Firebase save failed: $e');
    }
  }

  static Future<void> _syncDebtSubscriberToFirebase(
    Subscriber subscriber,
  ) async {
    if (!_isLoggedIn) return;
    final key = _debtKeyForSubscriber(subscriber);
    final debtRef = _agentRef.child('debts/$key');
    if (subscriber.remaining <= 0.0001) {
      await debtRef.remove().timeout(const Duration(seconds: 10));
      return;
    }
    await debtRef
        .set(_debtPayloadForSubscriber(subscriber))
        .timeout(const Duration(seconds: 10));
  }

  static void startRealtimeSync() {
    realtimeListener?.cancel();
    if (!_isLoggedIn) {
      debugPrint('Realtime: not logged in');
      return;
    }
    try {
      final ref = _agentRef;
      realtimeListener = ref.onValue.listen((event) async {
        final data = event.snapshot.value;
        if (data == null) {
          _remoteLoadConfirmed = true;
          return;
        }
        try {
          final agentData = Map<String, dynamic>.from(data as Map);
          final p = await SharedPreferences.getInstance();

          int remoteRevision = 0;
          final localRevisionBeforeEvent = subscribersRevision;
          final allowRemoteBootstrap =
              localRevisionBeforeEvent == 0 && subscribers.isEmpty;
          if (agentData['settings'] is Map) {
            final settings = Map<String, dynamic>.from(agentData['settings']);
            remoteRevision =
                int.tryParse(
                  (settings[subscribersRevisionKey] ?? 0).toString(),
                ) ??
                0;
            final shouldApplyRemoteSettings =
                remoteRevision >= localRevisionBeforeEvent ||
                allowRemoteBootstrap;

            if (shouldApplyRemoteSettings) {
              if (settings['officeName'] != null) {
                officeName = settings['officeName'].toString();
                await p.setString('officeName', officeName);
              }
              if (settings['officePhone'] != null) {
                officePhone = settings['officePhone'].toString();
                await p.setString('officePhone', officePhone);
              }
              if (settings['officeAddress'] != null) {
                officeAddress = settings['officeAddress'].toString();
                await p.setString('officeAddress', officeAddress);
              }
              if (settings['masterAccount'] != null) {
                masterAccount = settings['masterAccount'].toString();
                await p.setString('masterAccount', masterAccount);
              }
              if (settings['masterQr'] != null) {
                masterQr = settings['masterQr'].toString();
                await p.setString('masterQr', masterQr);
              }
              if (settings['officeLogoBase64'] != null) {
                officeLogoBase64 = settings['officeLogoBase64'].toString();
                await p.setString('officeLogoBase64', officeLogoBase64);
              }
              if (settings['receiptFooter'] != null) {
                receiptFooter = settings['receiptFooter'].toString();
                await p.setString('receiptFooter', receiptFooter);
              }
              if (settings['balance'] != null) {
                balance = (settings['balance'] as num).toDouble();
                await p.setDouble('balance', balance);
              }
              if (settings['nextReceiptNumber'] != null) {
                nextReceiptNumber = (settings['nextReceiptNumber'] as num)
                    .toInt();
                await p.setInt('nextReceiptNumber', nextReceiptNumber);
              }
              if (settings['lastSasSync'] != null) {
                lastSasSync = DateTime.tryParse(
                  settings['lastSasSync'].toString(),
                );
                if (lastSasSync != null) {
                  await p.setString(
                    'lastSasSync',
                    lastSasSync!.toIso8601String(),
                  );
                }
              }
            } else {
              debugPrint(
                'Realtime: ignored stale settings snapshot. remoteRevision=$remoteRevision, localRevision=$subscribersRevision',
              );
            }
          }
          if (agentData['packagesList'] != null ||
              agentData['packages'] is Map) {
            applyPackagesPayload(
              agentData['packagesList'] ?? agentData['packages'],
              fromRemote: true,
              remoteRevision: remotePackagesRevision(agentData, remoteRevision),
              allowBootstrap: subscribersRevision == 0 && subscribers.isEmpty,
            );
            await p.setInt(packagesRevisionKey, packagesRevision);
            await p.setString(
              'packages',
              jsonEncode(packages.map((e) => e.toJson()).toList()),
            );
          }
          if (agentData['messageTemplates'] is Map) {
            for (final entry in (Map<String, dynamic>.from(
              agentData['messageTemplates'],
            )).entries) {
              if (entry.value != null) {
                messageTemplates[entry.key] = entry.value.toString();
              }
            }
            _migrateNearExpiryTemplate();
            await p.setString('messageTemplates', jsonEncode(messageTemplates));
          }
          if (agentData['profile'] is Map) {
            final profile = Map<String, dynamic>.from(agentData['profile']);
            if (profile['sasUsername'] != null) {
              sasUsername = profile['sasUsername'].toString();
            }
            if (profile['agentKey'] != null) {
              final newKey = profile['agentKey'].toString().trim();
              if (newKey.isNotEmpty && newKey != agentKey) {
                agentKey = newKey;
                await p.setString('agentKey', agentKey);
                if (chatListener == null) startChatSync();
              }
            }
          }
          // يصل تمديد المدير أو إنهاؤه للوكيل المتصل دون إعادة تسجيل الدخول.
          if (agentData['subscription'] is Map) {
            _applySubscriptionMap(
              Map<String, dynamic>.from(agentData['subscription']),
            );
            await _saveSubscriptionLocally(p);
          }
          if (remoteRevision > localRevisionBeforeEvent ||
              allowRemoteBootstrap) {
            final subscribersData = agentData['subscribers'] ?? <dynamic>[];
            final rawJson = jsonEncode(subscribersData);
            await p.setString('subscribers', rawJson);
            if (remoteRevision > 0) {
              subscribersRevision = remoteRevision;
              await p.setInt(subscribersRevisionKey, subscribersRevision);
            }
            await _loadSubscribers(
              p,
              preDecoded: subscribersData,
              persistMissingIdsToFirebase: true,
            );
            applyDebtsPayload(agentData['debts']);
            subscribersChange.value++;
            await p.setString(
              'subscribers',
              jsonEncode(
                subscribers.map((subscriber) => subscriber.toJson()).toList(),
              ),
            );
          } else if (agentData['subscribers'] != null) {
            debugPrint(
              'Realtime: ignored stale subscribers snapshot. remoteRevision=$remoteRevision, localRevision=$subscribersRevision',
            );
          }
          applyDailyTaskEventsPayload(agentData[dailyTaskEventsKey]);
          await _persistDailyTaskEventsLocally(p);
          applyAccountingActivationsPayload(
            agentData[accountingActivationsKey],
          );
          await _persistAccountingLocally(p);
          applyExpensesPayload(agentData[expensesKey]);
          applyItemSalesPayload(agentData[itemSalesKey]);
          applyRecurringExpensesPayload(agentData[recurringExpensesKey]);
          await _persistBookLocally(p);
          _remoteLoadConfirmed = true;
          debugPrint('Realtime agent data updated');
        } catch (e) {
          debugPrint('Realtime update error: $e');
        }
      });
    } catch (e) {
      debugPrint('Realtime start error: $e');
    }
  }

  /// مشتركو ساس واحد لا يوجدون في غيره؛ الفارغ هو الساس الأساسي. من يوجد
  /// في ساس آخر أيضاً لا يُحذف بل ينتقل مرجعه إليه.
  static bool Function(Subscriber) _ofSas(String account) =>
      (s) =>
          s.source == 'sas' &&
          s.sasPresence.length == 1 &&
          s.sasPresence.contains(account);

  static bool Function(Subscriber) _deleteTarget(bool all, String account) =>
      all ? (_) => true : _ofSas(account);

  /// المدينون بين من سيحذفهم الزر، ليُسأل الوكيل عنهم قبل الحذف.
  static List<Subscriber> debtorsAmong({
    required bool all,
    String account = '',
  }) {
    final target = _deleteTarget(all, account);
    return [
      for (final s in subscribers)
        if (target(s) && s.hasDebt) s,
    ];
  }

  static int countToDelete({required bool all, String account = ''}) =>
      subscribers.where(_deleteTarget(all, account)).length;

  static Future<void> deleteAllSubscribers({bool keepDebtors = false}) =>
      _removeSubscribers((_) => true, keepDebtors: keepDebtors);

  static Future<void> deleteSasSubscribersOnly({
    bool keepDebtors = false,
    String account = '',
  }) async {
    var detached = false;
    for (final s in subscribers) {
      if (s.source == 'sas' &&
          s.inSeveralSas &&
          s.sasPresence.contains(account)) {
        s.detachSas(account);
        detached = true;
      }
    }
    await _removeSubscribers(_ofSas(account), keepDebtors: keepDebtors);
    if (detached) await save();
  }

  /// المدين المُبقى يبقى بدينه ووصولاته؛ مشترك الساس أو FTTH يصير «سابقاً».
  static Future<void> _removeSubscribers(
    bool Function(Subscriber subscriber) target, {
    required bool keepDebtors,
  }) async {
    if (!keepDebtors) return _deleteSubscribersWhere(target);
    final archived = <Subscriber, (String, String)>{};
    for (final s in subscribers) {
      if (!target(s) || !s.hasDebt) continue;
      if (s.source == 'sas' || s.source == 'ftth') {
        archived[s] = (s.source, s.sasAccount);
        // بلا ساس: أي ساس يجده لاحقاً بنفس اليوزر يستعيده بدينه.
        s
          ..source = Subscriber.formerSource
          ..sasAccount = ''
          ..sasOnline = false
          ..liveOnline = null;
      }
    }
    try {
      await _deleteSubscribersWhere((s) => target(s) && !s.hasDebt);
      if (archived.isNotEmpty) await save();
    } catch (_) {
      archived.forEach((s, previous) {
        s
          ..source = previous.$1
          ..sasAccount = previous.$2;
      });
      rethrow;
    }
  }

  static Future<void> deleteSubscriber(Subscriber subscriber) async {
    await _deleteSubscribersWhere((item) => identical(item, subscriber));
  }

  static Future<void> _deleteSubscribersWhere(
    bool Function(Subscriber subscriber) shouldDelete,
  ) async {
    if (_isLoggedIn && !_remoteLoadConfirmed) {
      throw StateError(
        'لم يكتمل تحميل بيانات الحساب، أعد المحاولة بعد المزامنة',
      );
    }
    final previousSubscribers = List<Subscriber>.from(subscribers);
    subscribers.removeWhere(shouldDelete);
    if (subscribers.length == previousSubscribers.length) return;

    final previousRevision = subscribersRevision;
    subscribersRevision = DateTime.now().millisecondsSinceEpoch;
    try {
      if (_isLoggedIn) {
        final debtsPayload = buildDebtsPayload();
        await _agentRef
            .update({
              'settings/$subscribersRevisionKey': subscribersRevision,
              'subscribers': subscribers.map((item) => item.toJson()).toList(),
              'debts': debtsPayload.isEmpty ? null : debtsPayload,
            })
            .timeout(const Duration(seconds: 10));
      }
      await save();
    } catch (error) {
      subscribers
        ..clear()
        ..addAll(previousSubscribers);
      subscribersRevision = previousRevision;
      rethrow;
    }
  }

  static bool isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  static DailyTaskSummary summaryOfDay(DateTime day) =>
      DailyTaskSummary.fromEvents(
        dailyTaskEvents.where((event) => isSameDay(event.at, day)),
        activations: accountingActivations.where(
          (record) => isSameDay(record.at, day),
        ),
      );

  /// يلغي دين أو مشتريات مضافة يدوياً، ويحتفظ بالعملية ظاهرة مع سبب الإلغاء.
  static Future<void> cancelManualEntry(
    Subscriber subscriber, {
    required DateTime at,
    required String category,
    required String reason,
    DateTime? now,
  }) async {
    final text = reason.trim();
    if (text.isEmpty) throw StateError('اكتب سبب الإلغاء');
    final user = subscriber.user.trim().toLowerCase();
    final entries = dailyTaskEvents
        .where(
          (event) =>
              !event.isCancelled &&
              event.category == category &&
              event.at.isAtSameMomentAs(at) &&
              event.subscriberUser.trim().toLowerCase() == user,
        )
        .toList();
    if (entries.isEmpty) throw StateError('العملية غير موجودة أو ملغاة سابقاً');

    final stamp = now ?? DateTime.now();
    subscriber.rolloverToMonth(stamp);
    final unpaid = entries
        .where((event) => event.type == 'debt_added')
        .fold<double>(0, (total, event) => total + event.amount);
    final collected = entries
        .where((event) => event.type != 'debt_added')
        .fold<double>(0, (total, event) => total + event.amount);
    if (unpaid > subscriber.remaining + 0.0001) {
      throw StateError(
        'سدد المشترك جزءاً من هذا المبلغ، فلا يمكن إلغاؤه قبل تصحيح الدفعة',
      );
    }

    final fromCarried = min(unpaid, subscriber.carriedDebt);
    subscriber.carriedDebt -= fromCarried;
    subscriber.price -= unpaid - fromCarried;
    if (collected > 0.0001) {
      subscriber.payments.add(
        PaymentRecord(
          amount: -collected,
          at: stamp,
          note: 'إلغاء عملية: $text',
          billingMonthKey: subscriber.billingMonthKey,
        ),
      );
      for (final invoice in subscriber.invoices) {
        if (invoice.at.isAtSameMomentAs(at) &&
            (invoice.amount - collected).abs() <= 0.0001) {
          invoice.cancelled = true;
        }
      }
    }
    subscriber.normalizeDebtFields();
    for (final event in entries) {
      event.cancelReason = text;
    }
    await save();
  }

  static List<DailyTaskEvent> _cancellablePaymentEvents(
    Subscriber subscriber,
    DateTime at,
  ) {
    final user = subscriber.user.trim().toLowerCase();
    final operation = dailyTaskEvents.where(
      (event) =>
          event.at.isAtSameMomentAs(at) &&
          event.subscriberUser.trim().toLowerCase() == user,
    );
    // واصل سُجل مع مبلغ جديد جزء من ذلك المبلغ، وليس تسديداً مستقلاً.
    final hasCharge = operation.any(
      (event) =>
          event.type == 'debt_added' ||
          event.type == 'activation' ||
          (event.type == DailyTaskEvent.debtEditType && event.amount.abs() > 0),
    );
    if (hasCharge) return const [];
    final payments = operation
        .where(
          (event) =>
              !event.isCancelled &&
              event.category.isEmpty &&
              (event.type == 'debt_payment' ||
                  event.type == DailyTaskEvent.debtEntryCollectionType),
        )
        .toList();
    final total = payments.fold<double>(0, (sum, event) => sum + event.amount);
    final recorded = subscriber.payments.any(
      (payment) =>
          payment.at.isAtSameMomentAs(at) &&
          (payment.amount - total).abs() <= 0.0001,
    );
    return recorded ? payments : const [];
  }

  static bool canCancelPayment(Subscriber subscriber, DailyTaskEvent event) =>
      _cancellablePaymentEvents(subscriber, event.at).isNotEmpty;

  /// يلغي عملية تسديد ويعيد مبلغها إلى الدين الذي سددته، مع إبقائها ظاهرة.
  static Future<double> cancelPayment(
    Subscriber subscriber, {
    required DateTime at,
    required String reason,
    DateTime? now,
  }) async {
    final text = reason.trim();
    if (text.isEmpty) throw StateError('اكتب سبب الإلغاء');
    final payments = _cancellablePaymentEvents(subscriber, at);
    if (payments.isEmpty) {
      throw StateError('لا يمكن إلغاء هذه العملية من هنا');
    }

    final stamp = now ?? DateTime.now();
    subscriber.rolloverToMonth(stamp);
    final total = payments.fold<double>(0, (sum, event) => sum + event.amount);
    final toCurrentCharge =
        Subscriber.monthKeyOf(at) == subscriber.billingMonthKey
        ? payments
              .where(
                (event) => event.type == DailyTaskEvent.debtEntryCollectionType,
              )
              .fold<double>(0, (sum, event) => sum + event.amount)
        : 0.0;
    final returnedToCharge = min(toCurrentCharge, subscriber.paid);
    subscriber.paid -= returnedToCharge;
    subscriber.carriedDebt += total - returnedToCharge;
    subscriber.payments.add(
      PaymentRecord(
        amount: -total,
        at: stamp,
        note: 'إلغاء تسديد: $text',
        billingMonthKey: subscriber.billingMonthKey,
      ),
    );
    for (final invoice in subscriber.invoices) {
      if (invoice.at.isAtSameMomentAs(at) &&
          (invoice.amount - total).abs() <= 0.0001) {
        invoice.cancelled = true;
      }
    }
    subscriber.normalizeDebtFields();
    for (final event in payments) {
      event.cancelReason = text;
    }
    await save();
    return total;
  }

  /// عمر الدين من أقدم مبلغ ما زال غير مسدد، بافتراض أن التسديد يبدأ بالأقدم.
  static ({DateTime? since, bool hasSubscription, bool hasPurchases})
  debtBreakdown(Subscriber subscriber) {
    final user = subscriber.user.trim().toLowerCase();
    final added =
        dailyTaskEvents
            .where(
              (event) =>
                  event.type == 'debt_added' &&
                  !event.isCancelled &&
                  event.amount > 0 &&
                  event.subscriberUser.trim().toLowerCase() == user,
            )
            .toList()
          ..sort((a, b) => b.at.compareTo(a.at));

    var uncovered = subscriber.remaining;
    DateTime? since;
    var hasSubscription = false;
    var hasPurchases = false;
    for (final event in added) {
      if (uncovered <= 0.0001) break;
      uncovered -= event.amount;
      since = event.at;
      if (event.category == DailyTaskEvent.purchaseCategory) {
        hasPurchases = true;
      } else {
        hasSubscription = true;
      }
    }
    if (since == null || uncovered > 0.0001) hasSubscription = true;
    return (
      since: since,
      hasSubscription: hasSubscription,
      hasPurchases: hasPurchases,
    );
  }

  static double suggestedActivationPrice(Subscriber subscriber) {
    if (subscriber.currentMonthRemaining > 0.0001) {
      return subscriber.currentMonthRemaining;
    }
    final package = subscriber.packageDisplay.trim().toLowerCase();
    for (final plan in packages) {
      if (plan.name.trim().toLowerCase() == package && plan.price > 0) {
        return plan.price;
      }
    }
    final user = subscriber.user.trim().toLowerCase();
    for (final record in accountingActivations) {
      if (record.subscriberUser.trim().toLowerCase() == user &&
          record.saleAmount > 0) {
        return record.saleAmount;
      }
    }
    return subscriber.price;
  }

  /// حركات الواصل التي سجلت مبلغ هذا الاشتراك بالكامل قبل تفعيله. فارغة إذا
  /// بقي من المبلغ شيء أو كان الواصل تسديداً لبيع تفعيل سابق.
  static List<DailyTaskEvent> _recordedSaleCollections(Subscriber subscriber) {
    if (subscriber.currentMonthRemaining > 0.0001) return const [];
    final user = subscriber.user.trim().toLowerCase();
    if (user.isEmpty) return const [];
    final month = subscriber.billingMonthKey;
    final sold = accountingActivations
        .where(
          (record) =>
              record.subscriberUser.trim().toLowerCase() == user &&
              Subscriber.monthKeyOf(record.at) == month,
        )
        .fold<double>(0, (sum, record) => sum + record.saleAmount);
    final unsold = subscriber.paid - sold;
    if (unsold <= 0.0001) return const [];

    final collections =
        dailyTaskEvents
            .where(
              (event) =>
                  !event.isCancelled &&
                  event.category.isEmpty &&
                  event.type == DailyTaskEvent.debtEntryCollectionType &&
                  event.subscriberUser.trim().toLowerCase() == user &&
                  Subscriber.monthKeyOf(event.at) == month,
            )
            .toList()
          ..sort((a, b) => b.at.compareTo(a.at));
    final matched = <DailyTaskEvent>[];
    var total = 0.0;
    for (final event in collections) {
      if (total >= unsold - 0.0001) break;
      matched.add(event);
      total += event.amount;
    }
    return (total - unsold).abs() <= 0.0001 ? matched : const [];
  }

  static double recordedActivationAmount(Subscriber subscriber) =>
      _recordedSaleCollections(
        subscriber,
      ).fold<double>(0, (sum, event) => sum + event.amount);

  /// يدمج الواصل المسجل قبل التفعيل في حركة التفعيل دون مساس بالمبالغ.
  static double mergeRecordedSaleIntoActivation(Subscriber subscriber) {
    final collections = _recordedSaleCollections(subscriber);
    final moments = collections.map((event) => event.at).toList();
    final user = subscriber.user.trim().toLowerCase();
    final edits = dailyTaskEvents.where(
      (event) =>
          event.type == DailyTaskEvent.debtEditType &&
          event.subscriberUser.trim().toLowerCase() == user &&
          moments.any(event.at.isAtSameMomentAs),
    );
    var merged = 0.0;
    for (final event in collections) {
      merged += event.amount;
    }
    for (final event in [...collections, ...edits]) {
      event.cancelReason = DailyTaskEvent.mergedIntoActivationReason;
    }
    return merged;
  }

  static bool hasRecordedActivation(Subscriber subscriber) {
    final marker =
        subscriber.sasData['local_activation_date'] ??
        subscriber.sasData['activation_date'] ??
        subscriber.sasData['activated_at'];
    if (marker != null && marker.toString().trim().isNotEmpty) return true;

    final user = subscriber.user.trim().toLowerCase();
    if (user.isEmpty) return false;
    return accountingActivations.any(
          (record) => record.subscriberUser.trim().toLowerCase() == user,
        ) ||
        dailyTaskEvents.any(
          (event) =>
              event.type == 'activation' &&
              event.subscriberUser.trim().toLowerCase() == user,
        );
  }

  static bool hasRecordedCurrentDebt(Subscriber subscriber) {
    final user = subscriber.user.trim().toLowerCase();
    if (user.isEmpty || subscriber.remaining <= 0.0001) return false;

    DailyTaskEvent? latestFinancialEvent;
    for (final event in dailyTaskEvents) {
      if (event.isCancelled ||
          event.subscriberUser.trim().toLowerCase() != user ||
          (event.type != 'activation' &&
              event.type != 'debt_added' &&
              event.type != 'debt_payment' &&
              event.type != DailyTaskEvent.debtRemovedType &&
              event.type != DailyTaskEvent.debtEntryCollectionType)) {
        continue;
      }
      if (latestFinancialEvent == null ||
          event.at.isAfter(latestFinancialEvent.at)) {
        latestFinancialEvent = event;
      }
    }

    return (latestFinancialEvent?.type == 'debt_added' ||
            latestFinancialEvent?.type == 'debt_payment' ||
            latestFinancialEvent?.type == DailyTaskEvent.debtRemovedType ||
            latestFinancialEvent?.type ==
                DailyTaskEvent.debtEntryCollectionType) &&
        (latestFinancialEvent!.remainingAfter - subscriber.remaining).abs() <=
            0.0001;
  }

  static void _trimDailyTaskEvents() {
    final now = DateTime.now();
    dailyTaskEvents.removeWhere(
      (event) => now.difference(event.at).inDays > dailyTaskRetentionDays,
    );
    if (dailyTaskEvents.length > maxDailyTaskEvents) {
      dailyTaskEvents.sort((a, b) => a.at.compareTo(b.at));
      final overflow = dailyTaskEvents.length - maxDailyTaskEvents;
      dailyTaskEvents.removeRange(0, overflow);
    }
  }

  static Future<void> addDailyTaskEvent(
    DailyTaskEvent event, {
    bool persist = true,
  }) async {
    dailyTaskEvents.insert(0, event);
    _trimDailyTaskEvents();
    if (!persist) return;
    final p = await SharedPreferences.getInstance();
    await _persistDailyTaskEventsLocally(p);
    if (_isLoggedIn) {
      await _agentRef
          .child('$dailyTaskEventsKey/${_dailyTaskEventKey(event)}')
          .set(event.toJson())
          .timeout(const Duration(seconds: 10));
    }
  }

  /// كلفة الباقة كما كتبها الوكيل في جدول الأسعار، أو صفر إن لم تُكتب.
  static double packageCostFor(String packageName) {
    final name = packageName.trim().toLowerCase();
    if (name.isEmpty) return 0;
    for (final plan in packages) {
      if (plan.name.trim().toLowerCase() == name) return plan.cost;
    }
    return 0;
  }

  static List<ExpenseRecord> get activeExpenses =>
      expenses.where((record) => !record.deleted).toList();

  static List<ItemSaleRecord> get activeItemSales =>
      itemSales.where((record) => !record.deleted).toList();

  static void _mergeById<T>(
    List<T> list,
    dynamic payload,
    T Function(Map<String, dynamic>) parse,
    String Function(T) idOf,
    DateTime Function(T) atOf,
  ) {
    if (payload is! Map) return;
    final byId = {for (final item in list) idOf(item): item};
    for (final raw in payload.values) {
      if (raw is! Map) continue;
      final item = parse(Map<String, dynamic>.from(raw));
      if (idOf(item).isEmpty) continue;
      byId[idOf(item)] = item;
    }
    list
      ..clear()
      ..addAll(byId.values)
      ..sort((a, b) => atOf(b).compareTo(atOf(a)));
  }

  static void applyExpensesPayload(dynamic payload) => _mergeById(
    expenses,
    payload,
    ExpenseRecord.fromJson,
    (record) => record.id,
    (record) => record.at,
  );

  static void applyItemSalesPayload(dynamic payload) => _mergeById(
    itemSales,
    payload,
    ItemSaleRecord.fromJson,
    (record) => record.id,
    (record) => record.at,
  );

  static void applyRecurringExpensesPayload(dynamic payload) => _mergeById(
    recurringExpenses,
    payload,
    RecurringExpense.fromJson,
    (template) => template.id,
    (template) => template.start,
  );

  @visibleForTesting
  static Future<void> loadBookForTest() async =>
      _loadBookLocally(await SharedPreferences.getInstance());

  static void _loadBookLocally(SharedPreferences preferences) {
    expenses.clear();
    itemSales.clear();
    recurringExpenses.clear();
    Map<String, dynamic> read(String key) {
      try {
        final decoded = jsonDecode(
          preferences.getString(_localAccountingKey(key)) ?? '{}',
        );
        return decoded is Map ? Map<String, dynamic>.from(decoded) : {};
      } catch (_) {
        return {};
      }
    }

    applyExpensesPayload(read(expensesKey));
    applyItemSalesPayload(read(itemSalesKey));
    applyRecurringExpensesPayload(read(recurringExpensesKey));
  }

  static Future<void> _persistBookLocally(SharedPreferences preferences) async {
    await preferences.setString(
      _localAccountingKey(expensesKey),
      jsonEncode({for (final r in expenses) r.id: r.toJson()}),
    );
    await preferences.setString(
      _localAccountingKey(itemSalesKey),
      jsonEncode({for (final r in itemSales) r.id: r.toJson()}),
    );
    await preferences.setString(
      _localAccountingKey(recurringExpensesKey),
      jsonEncode({for (final r in recurringExpenses) r.id: r.toJson()}),
    );
  }

  /// يحفظ مصروفاً ثابتاً (جديداً أو معدلاً أو موقوفاً).
  static Future<void> saveRecurringExpense(RecurringExpense template) async {
    recurringExpenses
      ..removeWhere((existing) => existing.id == template.id)
      ..add(template);
    await _persistBookLocally(await SharedPreferences.getInstance());
    if (_isLoggedIn) {
      await _agentRef
          .child('$recurringExpensesKey/${template.id}')
          .set(template.toJson())
          .timeout(const Duration(seconds: 10));
    }
  }

  /// يضيف مصروفات الأشهر المستحقة من المصروفات الثابتة ويعيد عددها.
  /// لا يعمل قبل وصول بيانات السحابة، حتى لا يعيد شهراً حُذف من جهاز آخر.
  static Future<int> ensureRecurringExpenses({DateTime? now}) async {
    if (_isLoggedIn && !_remoteLoadConfirmed) return 0;
    final due = dueRecurringRecords(recurringExpenses, {
      for (final e in expenses) e.id,
    }, now ?? DateTime.now());
    if (due.isEmpty) return 0;
    expenses
      ..addAll(due)
      ..sort((a, b) => b.at.compareTo(a.at));
    await _persistBookLocally(await SharedPreferences.getInstance());
    if (_isLoggedIn) {
      try {
        await _agentRef
            .update({for (final r in due) '$expensesKey/${r.id}': r.toJson()})
            .timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('Recurring expenses sync failed: $e');
      }
    }
    return due.length;
  }

  /// يحفظ مصروفاً جديداً أو معدلاً أو محذوفاً، محلياً ثم في السحابة.
  static Future<void> saveExpense(ExpenseRecord record) async {
    expenses.removeWhere((existing) => existing.id == record.id);
    expenses
      ..add(record)
      ..sort((a, b) => b.at.compareTo(a.at));
    await _persistBookLocally(await SharedPreferences.getInstance());
    if (_isLoggedIn) {
      await _agentRef
          .child('$expensesKey/${record.id}')
          .set(record.toJson())
          .timeout(const Duration(seconds: 10));
    }
  }

  static Future<void> saveItemSale(ItemSaleRecord record) async {
    itemSales.removeWhere((existing) => existing.id == record.id);
    itemSales
      ..add(record)
      ..sort((a, b) => b.at.compareTo(a.at));
    await _persistBookLocally(await SharedPreferences.getInstance());
    if (_isLoggedIn) {
      await _agentRef
          .child('$itemSalesKey/${record.id}')
          .set(record.toJson())
          .timeout(const Duration(seconds: 10));
    }
  }

  static Future<void> addAccountingActivation(
    AccountingActivationRecord record, {
    bool persist = true,
  }) async {
    final key = _accountingActivationKey(record);
    accountingActivations.removeWhere(
      (existing) => _accountingActivationKey(existing) == key,
    );
    accountingActivations.insert(0, record);
    if (!persist) return;
    final preferences = await SharedPreferences.getInstance();
    await _persistAccountingLocally(preferences);
    if (_isLoggedIn) {
      await _agentRef
          .child('$accountingActivationsKey/$key')
          .set(record.toJson())
          .timeout(const Duration(seconds: 10));
    }
  }

  static Future<int> issueReceiptNumber({bool persist = true}) async {
    final number = nextReceiptNumber;
    nextReceiptNumber++;
    if (persist) {
      // الرقم يُحفظ محلياً في بداية save؛ لا نترك فشل/تعلّق الحفظ السحابي
      // يمنع إصدار الرقم (وإلا يبقى الوصل بلا رقم وأزراره معطّلة).
      try {
        await save().timeout(const Duration(seconds: 8));
      } catch (_) {}
    }
    return number;
  }

  static Future<void> startChatSync() async {
    stopChatSync();
    final ref = _chatRef;
    try {
      final prefs = await SharedPreferences.getInstance();
      final seen = DateTime.tryParse(prefs.getString(_chatSeenKey) ?? '');
      if (seen != null) _lastChatOpenedAt = seen;
      debugPrint('CHAT DEBUG UID: $_uid');
      debugPrint('CHAT DEBUG agentEmail: $agentEmail');
      debugPrint('CHAT DEBUG sasUsername: $sasUsername');
      debugPrint('CHAT DEBUG officeName: $officeName');
      debugPrint('CHAT DEBUG agentKey: $agentKey');
      debugPrint('CHAT DEBUG _chatRef: ${_chatRef.path}');
      debugPrint('CHAT DEBUG ref.path: ${ref.path}');
      final event = await ref.once();
      final snapshot = event.snapshot;
      if (snapshot.value is Map) {
        final Map<String, dynamic> existing = Map<String, dynamic>.from(
          snapshot.value as Map,
        );
        final loaded = <ChatMessage>[];
        for (final entry in existing.entries) {
          // رسالة تالفة واحدة لا توقف تحميل الدردشة كلها.
          if (entry.value is! Map) continue;
          loaded.add(
            ChatMessage.fromJson(
              entry.key,
              Map<String, dynamic>.from(entry.value as Map),
            ),
          );
        }
        loaded.sort((a, b) => b.sentAt.compareTo(a.sentAt));
        chatMessages
          ..clear()
          ..addAll(loaded);
        chatMessagesChange.value++;
      }

      debugPrint('CHAT LISTENER ATTACHED');
      chatListener = ref.onChildAdded.listen((event) {
        final snapshot = event.snapshot;
        debugPrint('CHAT MESSAGE RECEIVED ${snapshot.key}');
        if (snapshot.value is! Map) return;
        final msg = ChatMessage.fromJson(
          snapshot.key!,
          Map<String, dynamic>.from(snapshot.value as Map),
        );
        if (!chatMessages.any((m) => m.id == msg.id)) {
          chatMessages.insert(0, msg);
          chatMessagesChange.value++;
        }
      });
      // التعديل والحذف من الأجهزة الأخرى يصلان مباشرة.
      _chatChangedListener = ref.onChildChanged.listen((event) {
        final snapshot = event.snapshot;
        if (snapshot.key == null || snapshot.value is! Map) return;
        applyChatChange(
          ChatMessage.fromJson(
            snapshot.key!,
            Map<String, dynamic>.from(snapshot.value as Map),
          ),
        );
      });
      _chatRemovedListener = ref.onChildRemoved.listen((event) {
        final key = event.snapshot.key;
        if (key != null) applyChatRemoval(key);
      });
      _startChatExtrasSync();
      _writeChatSeen();
    } catch (e) {
      debugPrint('Chat sync error: $e');
    }
  }

  static int get unreadChatCount {
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    if (currentUid == null) return 0;
    return chatMessages
        .where(
          (message) =>
              message.senderUid != currentUid &&
              message.sentAt.isAfter(_lastChatOpenedAt),
        )
        .length;
  }

  /// تحديث رسالة موجودة بعد تعديلها أو حذفها.
  static void applyChatChange(ChatMessage msg) {
    final index = chatMessages.indexWhere((m) => m.id == msg.id);
    if (index < 0) return;
    chatMessages[index] = msg;
    chatMessagesChange.value++;
  }

  static void applyChatRemoval(String id) {
    final before = chatMessages.length;
    chatMessages.removeWhere((m) => m.id == id);
    if (chatMessages.length != before) chatMessagesChange.value++;
  }

  static void markChatOpened() {
    markChatSeen();
    chatMessagesChange.value++;
  }

  /// كل ما وصل حتى الآن مقروء؛ يُحفظ ليصح العدد بعد إغلاق التطبيق.
  static void markChatSeen() {
    _lastChatOpenedAt = DateTime.now();
    final stamp = _lastChatOpenedAt.toIso8601String();
    SharedPreferences.getInstance()
        .then((p) => p.setString(_chatSeenKey, stamp))
        .catchError((_) => false);
    _writeChatSeen();
  }

  static void _writeChatSeen() {
    final uid = _uid;
    if (uid == null || uid.isEmpty) return;
    final stamp = _lastChatOpenedAt.toIso8601String();
    chatSeenByUid[uid] = _lastChatOpenedAt;
    try {
      unawaited(
        _chatSeenRef.child(uid).set(stamp).catchError((Object e) {
          debugPrint('Chat seen write error: $e');
        }),
      );
    } catch (e) {
      debugPrint('Chat seen write error: $e');
    }
  }

  static void _startChatExtrasSync() {
    _chatReactionsListener?.cancel();
    _chatSeenListener?.cancel();
    _chatTypingListener?.cancel();
    void onError(Object e) => debugPrint('Chat extras sync error: $e');
    _chatReactionsListener = _chatReactionsRef.onValue.listen(
      (event) => applyChatReactionsPayload(event.snapshot.value),
      onError: onError,
    );
    _chatSeenListener = _chatSeenRef.onValue.listen(
      (event) => applyChatSeenPayload(event.snapshot.value),
      onError: onError,
    );
    _chatTypingListener = _chatTypingRef.onValue.listen(
      (event) => applyChatTypingPayload(event.snapshot.value),
      onError: onError,
    );
  }

  static void applyChatReactionsPayload(Object? value) {
    chatReactions.clear();
    if (value is Map) {
      value.forEach((msgId, byUid) {
        if (byUid is! Map) return;
        final map = <String, String>{};
        byUid.forEach((uid, emoji) {
          if (emoji is String && chatReactionEmojis.contains(emoji)) {
            map[uid.toString()] = emoji;
          }
        });
        if (map.isNotEmpty) chatReactions[msgId.toString()] = map;
      });
    }
    chatExtrasChange.value++;
  }

  static void applyChatSeenPayload(Object? value) {
    chatSeenByUid.clear();
    if (value is Map) {
      value.forEach((uid, stamp) {
        final at = stamp is String ? DateTime.tryParse(stamp) : null;
        if (at != null) chatSeenByUid[uid.toString()] = at;
      });
    }
    chatExtrasChange.value++;
  }

  /// الوقت المحفوظ وقت الوصول لهذا الجهاز؛ لا يتغير إلا إذا حدّث الكاتب
  /// حالته، فتختفي حالة من توقف عن الكتابة ولو بقيت في Firebase.
  static void applyChatTypingPayload(Object? value, {DateTime? now}) {
    final at = now ?? DateTime.now();
    final seen = <String>{};
    if (value is Map) {
      value.forEach((uid, entry) {
        if (entry is! Map) return;
        final key = uid.toString();
        seen.add(key);
        final stamp = entry['at'];
        final name = entry['name'] is String ? entry['name'] as String : '';
        final previous = chatTyping[key];
        if (previous == null || _chatTypingStamps[key] != stamp) {
          chatTyping[key] = ChatTyping(name: name, receivedAt: at);
          _chatTypingStamps[key] = stamp;
        }
      });
    }
    chatTyping.removeWhere((uid, _) => !seen.contains(uid));
    _chatTypingStamps.removeWhere((uid, _) => !seen.contains(uid));
    chatExtrasChange.value++;
  }

  /// تفاعل هذا الجهاز على الرسالة، أو null.
  static String? myChatReaction(String msgId) {
    final uid = _uid;
    if (uid == null) return null;
    return chatReactions[msgId]?[uid];
  }

  /// الضغط على نفس الإيموجي مرة ثانية يلغيه.
  static Future<bool> toggleChatReaction(String msgId, String emoji) async {
    final uid = _uid;
    if (uid == null || uid.isEmpty) return false;
    if (!chatReactionEmojis.contains(emoji)) return false;
    final before = chatReactions[msgId]?[uid];
    final next = before == emoji ? null : emoji;
    void apply(String? value) {
      final map = chatReactions.putIfAbsent(msgId, () => {});
      if (value == null) {
        map.remove(uid);
      } else {
        map[uid] = value;
      }
      if (map.isEmpty) chatReactions.remove(msgId);
      chatExtrasChange.value++;
    }

    apply(next);
    try {
      final ref = _chatReactionsRef.child(msgId).child(uid);
      await (next == null ? ref.remove() : ref.set(next)).timeout(
        const Duration(seconds: 10),
      );
      return true;
    } catch (e) {
      debugPrint('Chat reaction error: $e');
      apply(before);
      return false;
    }
  }

  /// تُستدعى مع كل تغيير في خانة الكتابة؛ تكتب كل ٣ ثوانٍ على الأكثر.
  static void noteChatTyping(bool typing) {
    final uid = _uid;
    if (uid == null || uid.isEmpty) return;
    final DatabaseReference ref;
    try {
      ref = _chatTypingRef.child(uid);
    } catch (_) {
      return;
    }
    if (!typing) {
      if (!_typingActive) return;
      _typingActive = false;
      _lastTypingWrite = null;
      unawaited(ref.remove().catchError((Object _) {}));
      return;
    }
    final now = DateTime.now();
    if (_typingActive &&
        _lastTypingWrite != null &&
        now.difference(_lastTypingWrite!) < const Duration(seconds: 3)) {
      return;
    }
    _typingActive = true;
    _lastTypingWrite = now;
    unawaited(
      ref
          .onDisconnect()
          .remove()
          .then(
            (_) => ref.set({
              'name': _chatSenderName(),
              'at': ServerValue.timestamp,
            }),
          )
          .catchError((Object e) {
            debugPrint('Chat typing write error: $e');
          }),
    );
  }

  static void stopChatSync() {
    chatListener?.cancel();
    chatListener = null;
    _chatChangedListener?.cancel();
    _chatChangedListener = null;
    _chatRemovedListener?.cancel();
    _chatRemovedListener = null;
    _chatReactionsListener?.cancel();
    _chatReactionsListener = null;
    _chatSeenListener?.cancel();
    _chatSeenListener = null;
    _chatTypingListener?.cancel();
    _chatTypingListener = null;
  }

  static Future<bool> get isAdmin async {
    final role = await UserRoleService.resolveRole();
    return role == UserRoleService.adminRole;
  }

  /// حدود قواعد Firebase للدردشة.
  static const int chatTextMaxLength = 2000;

  static String _chatSenderName() {
    final name = effectiveAgentName.trim();
    if (name.isEmpty) return 'وكيل';
    return name.length > 80 ? name.substring(0, 80) : name;
  }

  static Future<bool> sendChatMessage(
    String text, {
    String? imageUrl,
    ChatReply? replyTo,
  }) async {
    final ref = _chatRef;
    final senderUid = _uid;
    if (senderUid == null ||
        senderUid.isEmpty ||
        (text.trim().isEmpty && imageUrl == null)) {
      debugPrint(
        'sendChatMessage: ref is null or content empty. agentKey=$agentKey, uid=$_uid',
      );
      return false;
    }
    final msgId = ref.push().key;
    if (msgId == null) return false;
    try {
      final msg = ChatMessage(
        id: msgId,
        // قواعد Firebase ترفض اسماً أطول من 80 حرفاً.
        senderName: _chatSenderName(),
        senderEmail: agentEmail,
        senderUid: senderUid,
        text: text.trim(),
        sentAt: DateTime.now(),
        imageUrl: imageUrl,
        replyTo: replyTo,
      );
      chatMessages.insert(0, msg);
      chatMessagesChange.value++;
      await ref
          .child(msgId)
          .set(msg.toJson())
          .timeout(const Duration(seconds: 10));
      return true;
    } catch (e) {
      debugPrint('Send chat message error: $e');
      // لا تبقى رسالة لم تصل ظاهرة كأنها أُرسلت.
      chatMessages.removeWhere((m) => m.id == msgId);
      chatMessagesChange.value++;
      // الكتابة قد تبقى في طابور Firebase وتصل لاحقاً؛ نلغيها كي لا
      // تتكرر الرسالة إذا أعاد الوكيل إرسالها.
      unawaited(ref.child(msgId).remove().catchError((_) {}));
      return false;
    }
  }

  /// حد السيرفر للصورة الواحدة (MAX_IMAGE_BYTES في الـ gateway).
  static const int chatImageMaxBytes = 4 * 1024 * 1024;

  /// مشروع Firebase بلا تخزين صور، فصور الدردشة تُرفع إلى سيرفر الوكيل
  /// كصور المتجر. قابل للاستبدال في الاختبارات.
  static ProductImageUploader chatImageUploader = GatewayProductImageUploader();

  static Future<ChatImageUpload> uploadChatImage(XFile file) async {
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (e) {
      debugPrint('Read chat image error: $e');
      return const ChatImageUpload.fail('تعذر قراءة الصورة من الجهاز');
    }
    final type = chatImageContentType(bytes);
    if (type == null) {
      return const ChatImageUpload.fail('اختر صورة بصيغة JPG أو PNG أو WEBP');
    }
    if (bytes.length > chatImageMaxBytes) {
      return const ChatImageUpload.fail('الصورة كبيرة جداً، اختر صورة أصغر');
    }
    final result = await chatImageUploader.upload(bytes, contentType: type);
    if (result.ok) return ChatImageUpload.ok(result.url!);
    if (result.rateLimited) {
      return const ChatImageUpload.fail(
        'أرسلت صوراً كثيرة، انتظر قليلاً ثم حاول',
      );
    }
    return const ChatImageUpload.fail(
      'تعذر رفع الصورة، تحقق من الإنترنت وحاول مجدداً',
    );
  }

  static void toggleTheme() {
    isDarkMode = !isDarkMode;
    themeModeChange.value = isDarkMode;
    save();
  }

  static Future<bool> editChatMessage(String msgId, String newText) async {
    final ref = _chatRef;
    final senderUid = _uid;
    if (senderUid == null || senderUid.isEmpty || newText.trim().isEmpty) {
      return false;
    }
    try {
      final snapshot = await ref.child(msgId).get();
      if (!snapshot.exists) return false;
      final msg = ChatMessage.fromJson(
        msgId,
        Map<String, dynamic>.from(snapshot.value as Map),
      );
      if (msg.senderUid != senderUid || msg.deletedAt != null) return false;
      final updated = msg.copyWith(
        text: newText.trim(),
        editedAt: DateTime.now(),
      );
      await ref
          .child(msgId)
          .update({
            'text': updated.text,
            'editedAt': updated.editedAt!.toIso8601String(),
          })
          .timeout(const Duration(seconds: 10));
      final index = chatMessages.indexWhere((m) => m.id == msgId);
      if (index >= 0) {
        chatMessages[index] = updated;
        chatMessagesChange.value++;
      }
      return true;
    } catch (e) {
      debugPrint('Edit chat message error: $e');
      return false;
    }
  }

  static Future<bool> deleteChatMessage(String msgId) async {
    final ref = _chatRef;
    final senderUid = _uid;
    if (senderUid == null || senderUid.isEmpty) return false;
    try {
      final snapshot = await ref.child(msgId).get();
      if (!snapshot.exists) return false;
      final msg = ChatMessage.fromJson(
        msgId,
        Map<String, dynamic>.from(snapshot.value as Map),
      );
      final isAdminUser = await isAdmin;
      if (msg.senderUid != senderUid && !isAdminUser) return false;
      final deletedAt = DateTime.now();
      await ref
          .child(msgId)
          .update({
            'deletedAt': deletedAt.toIso8601String(),
            'deletedByUid': senderUid,
            'deletedByAdmin': isAdminUser,
          })
          .timeout(const Duration(seconds: 10));
      final index = chatMessages.indexWhere((m) => m.id == msgId);
      if (index >= 0) {
        chatMessages[index] = msg.copyWith(
          deletedAt: deletedAt,
          deletedByUid: senderUid,
          deletedByAdmin: isAdminUser,
        );
        chatMessagesChange.value++;
      }
      return true;
    } catch (e) {
      debugPrint('Delete chat message error: $e');
      return false;
    }
  }

  static Future<void> deleteAllChat() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final role = await UserRoleService.resolveRole(uid: user.uid);
    if (role != UserRoleService.adminRole) return;
    final ref = _chatRef;
    try {
      final snapshot = await ref.get().timeout(const Duration(seconds: 10));
      for (final child in snapshot.children) {
        final key = child.key;
        if (key == null) continue;
        await ref.child(key).remove().timeout(const Duration(seconds: 10));
      }
      chatMessages.clear();
      chatMessagesChange.value++;
      await _chatReactionsRef.remove().timeout(const Duration(seconds: 10));
      chatReactions.clear();
      chatExtrasChange.value++;
    } catch (e) {
      debugPrint('Delete all chat error: $e');
    }
  }
}
