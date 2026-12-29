import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../earthlink_change_plan_dialog.dart';
import '../earthlink_mobile_refill_dialog.dart';
import '../earthlink_mobile_service.dart';
import '../earthlink_reseller_service.dart';
import '../fiberx_service.dart';
import '../models.dart';
import '../sas_api_service.dart';
import '../sas_project_national_service.dart';
import '../sas_sync_service.dart';
import 'fiberx_activation_dialog.dart';
import '../services/render_whatsapp_service.dart';
import '../services/sas_auto_sync.dart';
import '../services/subscriber_financial_ledger.dart';
import '../services/whatsapp_notification_dispatcher.dart';
import '../services/whatsapp_notification_preferences.dart';
import 'activation_payment_dialog.dart';
import 'add_subscriber_screen.dart';
import 'ftth_activation_dialog.dart';
import 'ftth_payment_screen.dart';
import 'dashboard_widgets.dart';
import '../theme/app_design.dart';
import 'partial_payment_flow.dart';
import 'purchases_home_screen.dart';
import 'receipt_screen.dart';
import '../services/extension_notice.dart';
import '../services/managers_overview.dart';
import 'subscriber_details_screen.dart';

class SubscribersScreen extends StatefulWidget {
  final String filter;
  final String initialSearch;
  const SubscribersScreen({
    super.key,
    this.filter = 'all',
    this.initialSearch = '',
  });

  @override
  State<SubscribersScreen> createState() => _SubscribersScreenState();
}

class _SubscribersScreenState extends State<SubscribersScreen> {
  final ScrollController _verticalScrollController = ScrollController();

  bool operationBusy = false;
  Subscriber? selected;
  late String q = widget.initialSearch;
  late final TextEditingController _searchController = TextEditingController(
    text: widget.initialSearch,
  );
  late String _filter = widget.filter;
  bool? _cardView;
  int _visibleCards = 50;
  String _sortBy = 'name';
  bool _sortAsc = true;
  int _rowsPerPage = 50;
  int? _sortColumnIndex;
  String _advancedStatus = 'الكل';
  String _advancedConnection = 'الكل';
  String _advancedPackage = 'الكل';
  String _advancedParent = 'الكل';
  bool _includeSubUsers = true;
  String _advancedMac = '';

  // العناصر الجديدة من SAS Radius
  final Map<String, bool> _columnVisibility = {
    'ip': true,
    'remainingDays': true,
    'debtDays': false,
  };

  @override
  void initState() {
    super.initState();
    _loadColumnPreferences();
    // أسماء الساسات الإضافية لبطاقات المشتركين.
    if (AppStore.subscribers.any(
      (s) => s.sasAccount.isNotEmpty || s.sasIds.isNotEmpty,
    )) {
      SasSettings.loadAll().then((_) {
        if (mounted) setState(() {});
      }, onError: (_) {});
    }
    _filteredSubscribers = _buildFilteredSubscribers();
    AppStore.subscribersChange.addListener(_onSubscribersChanged);
    SasAutoSync.instance.error.addListener(_onAutoSyncError);
    // صفحة المشتركين قد تُعرض داخل الرئيسية دون انتقال، فتبدأ المزامنة هنا أيضاً.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => SasAutoSync.instance.trigger(),
    );
  }

  /// المزامنة وأجهزة الوكيل الأخرى قد تستبدل كائنات المشتركين في أي وقت.
  void _onSubscribersChanged() {
    if (!mounted) return;
    setState(() {
      final current = selected;
      selected = null;
      if (current != null) {
        for (final subscriber in AppStore.subscribers) {
          if (subscriber.subscriberId == current.subscriberId) {
            selected = subscriber;
            break;
          }
        }
      }
      _filteredSubscribers = _buildFilteredSubscribers();
    });
  }

  Future<void> _loadColumnPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _columnVisibility['ip'] = prefs.getBool('col_ip') ?? true;
      _columnVisibility['remainingDays'] =
          prefs.getBool('col_remainingDays') ?? true;
      _columnVisibility['debtDays'] = prefs.getBool('col_debtDays') ?? false;
    });
  }

  Future<void> _saveColumnPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('col_ip', _columnVisibility['ip'] ?? false);
    await prefs.setBool(
      'col_remainingDays',
      _columnVisibility['remainingDays'] ?? false,
    );
    await prefs.setBool('col_debtDays', _columnVisibility['debtDays'] ?? false);
  }

  List<Subscriber> _filteredSubscribers = [];

  List<Subscriber> _buildFilteredSubscribers() {
    final z = q.toLowerCase().trim();
    final now = DateTime.now();
    final filtered = AppStore.subscribers.where((s) {
      if (!_matchesFilter(s, _filter, now)) return false;

      final basicMatch =
          s.user.toLowerCase().contains(z) ||
          s.name.toLowerCase().contains(z) ||
          s.phone.contains(z) ||
          s.ip.contains(z) ||
          s.type.toLowerCase().contains(z) ||
          s.packageDisplay.toLowerCase().contains(z);
      if (!basicMatch) return false;

      if (_advancedStatus != 'الكل') {
        if (_advancedStatus == 'فعال' && (!s.isActive || s.disabled)) {
          return false;
        }
        if (_advancedStatus == 'منتهي الصلاحية' && !s.expired) return false;
        if (_advancedStatus == 'معطل' && !s.disabled) return false;
        if (_advancedStatus == 'ينتهي قريباً') {
          if (!s.endsWithinDays(7, now)) return false;
        }
        if (_advancedStatus == 'خلال 3 أيام') {
          if (!s.endsWithinDays(3, now)) return false;
        }
        if (_advancedStatus == 'ينتهي اشتراكهم اليوم') {
          final sameDay =
              s.endDate.year == now.year &&
              s.endDate.month == now.month &&
              s.endDate.day == now.day;
          if (!sameDay) return false;
        }
      }

      if (_advancedConnection != 'الكل') {
        final online = s.isOnline;
        if (_advancedConnection == 'متصل' && !online) return false;
        if (_advancedConnection == 'غير متصل' && online) return false;
      }

      if (_advancedPackage != 'الكل' && s.packageDisplay != _advancedPackage) {
        return false;
      }
      if (_advancedParent != 'الكل' && _parentText(s) != _advancedParent) {
        return false;
      }
      if (_advancedMac.trim().isNotEmpty &&
          !_macText(
            s,
          ).toLowerCase().contains(_advancedMac.toLowerCase().trim())) {
        return false;
      }
      return true;
    }).toList();

    filtered.sort((a, b) {
      int c = 0;
      switch (_sortBy) {
        case 'name':
          c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
          break;
        case 'user':
          c = a.user.toLowerCase().compareTo(b.user.toLowerCase());
          break;
        case 'package':
          c = a.packageDisplay.toLowerCase().compareTo(
            b.packageDisplay.toLowerCase(),
          );
          break;
        case 'date':
          c = a.endDate.compareTo(b.endDate);
          break;
        case 'debt':
          c = a.remaining.compareTo(b.remaining);
          break;
        case 'status':
          c = _statusOrder(a).compareTo(_statusOrder(b));
          break;
        default:
          c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      }
      return _sortAsc ? c : -c;
    });
    return filtered;
  }

  void _reloadSubscribers() {
    setState(() {
      _filteredSubscribers = _buildFilteredSubscribers();
    });
  }

  String fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  void _setStartDateAsActivationDay(Subscriber s, {DateTime? at}) {
    s.markActivationDate(at: at ?? DateTime.now());
  }

  String _parentText(Subscriber s) => managerOf(s);

  String _macText(Subscriber s) => _sasText(s, const [
    'mac',
    'mac_address',
    'macAddress',
    'calling_station_id',
  ], '');

  void _sort(String field, [int? columnIndex]) {
    setState(() {
      if (_sortBy == field) {
        _sortAsc = !_sortAsc;
      } else {
        _sortBy = field;
        _sortAsc = true;
      }
      _sortColumnIndex = columnIndex;
      selected = null;
      _filteredSubscribers = _buildFilteredSubscribers();
    });
  }

  int _statusOrder(Subscriber s) {
    if (s.disabled) return 2;
    if (s.expired) return 1;
    return 0;
  }

  String get pageTitle {
    if (_filter == 'active') return 'المشتركين الفعالين';
    if (_filter == 'expired') return 'المنتهي اشتراكهم';
    if (_filter == 'debts') return 'الديون';
    if (_filter == 'expiring3Days') return 'ينتهون خلال 3 أيام';
    if (_filter == 'online') return 'المتصلون الآن';
    if (_filter == 'today') return 'ينتهون اليوم';
    return 'المشتركين';
  }

  Future<void> add() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const AddSubscriberScreen()),
    );
    if (changed == true && mounted) setState(() => selected = null);
  }

  /// خطأ المزامنة التلقائية يظهر مرة واحدة، ومن الشاشة الظاهرة فقط.
  void _onAutoSyncError() {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!SasAutoSync.instance.claimErrorNotice()) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('تعذرت المزامنة: ${SasAutoSync.instance.error.value}'),
      ),
    );
  }

  @override
  void dispose() {
    AppStore.subscribersChange.removeListener(_onSubscribersChanged);
    SasAutoSync.instance.error.removeListener(_onAutoSyncError);
    _verticalScrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  String normalizePhone(String phone) {
    var n = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (n.startsWith('0')) n = '964${n.substring(1)}';
    return n;
  }

  Future<ActivationPayment?> _confirmActivation(Subscriber subscriber) async {
    subscriber.rolloverToMonth(DateTime.now());
    // التفعيل بالبطاقة متاح لشركة otto-isp فقط؛ نعرف المضيف من إعدادات SAS.
    var cardAvailable = false;
    SasApiService? cardApi;
    try {
      final settings = await SasSettings.forSubscriber(subscriber);
      cardAvailable = SasApiService.supportsCardActivation(settings.serverUrl);
      if (cardAvailable) cardApi = SasApiService(settings);
    } catch (_) {}
    if (!mounted) return null;
    return showDialog<ActivationPayment>(
      context: context,
      builder: (_) => ActivationPaymentDialog(
        subscriber: subscriber,
        suggestedPrice: AppStore.suggestedActivationPrice(subscriber),
        recordedAmount: AppStore.recordedActivationAmount(subscriber),
        cardActivationAvailable: cardAvailable,
        loadUnusedCards: cardApi?.fetchUnusedCards,
      ),
    );
  }

  /// يسجل بيع الاشتراك والواصل بعد نجاح التفعيل في SAS.
  Future<({double collected, InvoiceRecord? invoice})> _recordActivationSale(
    Subscriber s, {
    required ActivationPayment payment,
    required double sasDeduction,
    required DateTime at,
    required String note,
  }) async {
    if (payment.alreadyRecorded) {
      final merged = AppStore.mergeRecordedSaleIntoActivation(s);
      await AppStore.addAccountingActivation(
        AccountingActivationRecord(
          subscriberUser: s.user,
          subscriberName: s.name,
          packageName: s.packageDisplay,
          saleAmount: merged,
          sasDeduction: sasDeduction,
          at: at,
          source: s.source,
        ),
        persist: false,
      );
      for (final event in DailyTaskEvent.activationSettlement(
        subscriberUser: s.user,
        subscriberName: s.name,
        at: at,
        collected: merged,
        remaining: s.remaining,
        note: note,
        addRemainingDebtEvent: false,
      )) {
        await AppStore.addDailyTaskEvent(event, persist: false);
      }
      return (collected: merged, invoice: null);
    }
    final debtAlreadyRecorded =
        s.currentMonthRemaining > 0.0001 && AppStore.hasRecordedCurrentDebt(s);
    s.chargeActivation(payment.saleAmount, at: at);
    final allocation = s.applyPayment(
      payment.collected,
      at: at,
      note: payment.settlement.label,
    );
    final collected = allocation.totalApplied;
    InvoiceRecord? invoice;
    if (collected > 0.0001) {
      final receiptNumber = await AppStore.issueReceiptNumber(persist: false);
      invoice = s.registerInvoiceFromPayment(
        receiptNumber: receiptNumber,
        amount: collected,
        at: at,
        note: 'فاتورة ${payment.settlement.label}',
      );
      s.paymentDate = fmt(at);
    }
    await AppStore.addAccountingActivation(
      AccountingActivationRecord(
        subscriberUser: s.user,
        subscriberName: s.name,
        packageName: s.packageDisplay,
        saleAmount: payment.saleAmount,
        sasDeduction: sasDeduction,
        at: at,
        source: s.source,
      ),
      persist: false,
    );
    for (final event in DailyTaskEvent.activationSettlement(
      subscriberUser: s.user,
      subscriberName: s.name,
      at: at,
      collected: collected,
      remaining: s.remaining,
      note: note,
      addRemainingDebtEvent: !debtAlreadyRecorded,
      chargedAmount: payment.saleAmount,
    )) {
      await AppStore.addDailyTaskEvent(event, persist: false);
    }
    return (collected: collected, invoice: invoice);
  }

  Future<void> _recordActivationLedger(
    Subscriber s, {
    required ActivationPayment payment,
    required ({double collected, InvoiceRecord? invoice}) sale,
    required DateTime at,
  }) async {
    // المبلغ والواصل المسجلان قبل التفعيل قُيّدا في السجل المالي وقتها.
    if (payment.alreadyRecorded) return;
    await _recordLedgerTransaction(
      subscriber: s,
      type: FinancialTransactionType.activation,
      amount: payment.saleAmount,
      date: at,
      referenceId:
          'activation:${s.subscriberId}:${at.toUtc().toIso8601String()}',
      note: s.packageDisplay,
    );
    final invoice = sale.invoice;
    if (invoice == null) return;
    await _recordLedgerTransaction(
      subscriber: s,
      type: FinancialTransactionType.payment,
      amount: sale.collected,
      date: at,
      referenceId: 'payment-receipt:${invoice.receiptNumber}',
      note: invoice.note,
    );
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
    await AppStore.recordLedgerSafe(
      () => SubscriberFinancialLedger().addTransaction(
        subscriberId: subscriber.subscriberId,
        date: date,
        type: type,
        amount: amount,
        referenceId: referenceId,
        note: note,
      ),
    );
  }

  double _toNum(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(
          (value ?? '').toString().replaceAll(',', '').trim(),
        ) ??
        0;
  }

  double _activationReceivedAmount(dynamic response) {
    if (response is Map) {
      for (final key in const [
        '_sas_deduction_amount',
        'required_amount',
        'amount',
        'user_price',
        'price',
        'total',
      ]) {
        final v = _toNum(response[key]);
        if (v > 0) return v;
      }
      final data = response['data'];
      if (data is Map) {
        for (final key in const [
          '_sas_deduction_amount',
          'required_amount',
          'amount',
          'user_price',
          'price',
          'total',
        ]) {
          final v = _toNum(data[key]);
          if (v > 0) return v;
        }
      }
    }
    return 0;
  }

  Future<void> whatsapp(Subscriber s, {String? message}) async {
    final n = RenderWhatsAppService.normalizePhone(s.phone);
    if (n.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('لا يوجد رقم هاتف لهذا المشترك')),
        );
      }
      return;
    }

    final defaultMessage =
        'مرحباً ${s.name}، تحية من ${AppStore.officeName}. تاريخ انتهاء اشتراكك ${fmt(s.endDate)}.';
    final result = await WhatsAppNotificationDispatcher().sendSubscriberMessage(
      s,
      message: (message ?? defaultMessage).trim(),
      eventType: 'general_message',
      eventId: 'manual_${DateTime.now().microsecondsSinceEpoch}',
    );

    if (!mounted) return;
    if (result.success) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تم الإرسال بنجاح')));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل إرسال واتساب: ${result.friendlyError}')),
      );
    }
  }

  Future<void> _sendActivationWhatsApp(
    Subscriber s, {
    double? paidAmount,
  }) async {
    final activationTemplate =
        AppStore.messageTemplates['activation'] ??
        'مرحباً {name}، تم تفعيل اشتراكك لدى {office}. الباقة: {package} وتنتهي بتاريخ {endDate}.';
    try {
      final result = await WhatsAppNotificationDispatcher()
          .notifySubscriptionActivated(
            s,
            template: activationTemplate,
            paidAmount: paidAmount,
            eventId:
                'activation_${s.subscriberId}_${s.startDate.millisecondsSinceEpoch}_${s.endDate.millisecondsSinceEpoch}_${(paidAmount ?? 0).round()}',
          );
      if (!result.success) {
        debugPrint(
          'Activation WhatsApp failed for ${s.name}: ${result.error ?? 'unknown'}',
        );
      }
    } catch (error) {
      debugPrint('Activation WhatsApp failed for ${s.name}: $error');
    }
  }

  /// المشترك يتصل بعد التفعيل بلحظات، فيظهر IP الخاص به دون مزامنة كاملة.
  void _refreshAfterActivation(SasApiService api, Subscriber s, int userId) {
    Future<void> refresh() async {
      for (final wait in const [20, 60]) {
        await Future<void>.delayed(Duration(seconds: wait));
        if (!AppStore.subscribers.any((item) => identical(item, s))) return;
        try {
          SasSyncService.applyUserSnapshot(s, await api.fetchUser(userId));
          await SasSyncService.refreshConnection(api, s);
          await AppStore.save();
        } catch (error) {
          debugPrint('Refresh after activation failed: $error');
        }
        if (s.ip.isNotEmpty && s.isOnline) return;
      }
    }

    RenderWhatsAppService.dispatchInBackground(refresh());
  }

  Future<void> phoneCall(Subscriber s) async {
    final phone = s.phone.trim();
    if (phone.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('لا يوجد رقم هاتف لهذا المشترك')),
        );
      }
      return;
    }
    final uri = Uri(scheme: 'tel', path: phone);
    if (!await launchUrl(uri) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تعذر فتح تطبيق الاتصال')));
    }
  }

  String _renderTemplate(String template, Subscriber s) {
    final paid = s.paid.toStringAsFixed(0);
    final remaining = s.remaining.toStringAsFixed(0);
    final startDate = fmt(s.startDate);
    final endDate = fmt(s.endDate);
    final agentName = AppStore.officeName;
    final whatsappNumber = AppStore.officePhone.trim();
    return template
        .replaceAll('{name}', s.name)
        .replaceAll('{{customer_name}}', s.name)
        .replaceAll('{{الاسم المشترك}}', s.name)
        .replaceAll('{office}', AppStore.officeName)
        .replaceAll('{{agent_name}}', agentName)
        .replaceAll('{{اسم الوكيل}}', AppStore.officeName)
        .replaceAll('{package}', s.packageDisplay)
        .replaceAll('{{package_name}}', s.packageDisplay)
        .replaceAll('{{اسم الباقة}}', s.packageDisplay)
        .replaceAll('{{subscription_start}}', startDate)
        .replaceAll('{{subscription_end}}', endDate)
        .replaceAll('{{subscription_start_date}}', startDate)
        .replaceAll('{{subscription_end_date}}', endDate)
        .replaceAll('{{whatsapp_number}}', whatsappNumber)
        .replaceAll(
          '{{payment_date}}',
          s.paymentDate.isNotEmpty ? s.paymentDate : fmt(DateTime.now()),
        )
        .replaceAll('{{paid_amount}}', paid)
        .replaceAll('{{remaining_amount}}', remaining)
        .replaceAll('{{تاريخ البدء}}', startDate)
        .replaceAll('{endDate}', fmt(s.endDate))
        .replaceAll('{{تاريخ الانتهاء}}', endDate)
        .replaceAll('{price}', s.price.toStringAsFixed(0))
        .replaceAll('{{مبلغ الاشتراك}}', s.price.toStringAsFixed(0))
        .replaceAll('{{المبلغ}}', remaining)
        .replaceAll('{paid}', paid)
        .replaceAll('{{الواصل}}', 'الواصل: $paid')
        .replaceAll('{remaining}', remaining)
        .replaceAll('{{المتبقي}}', 'المتبقي: $remaining');
  }

  void messageTemplates(Subscriber s) {
    const titles = <String, String>{
      'activation': 'رسالة تفعيل',
      'extension': 'رسالة تمديد',
      'nearExpiry': 'قرب انتهاء الاشتراك',
      'expired': 'انتهاء الاشتراك',
      'debt': 'تذكير بالدين',
      'debtPaid': 'استلام دين سابق',
    };

    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const ListTile(
                  leading: Icon(Icons.chat_rounded, color: Colors.green),
                  title: Text(
                    'رسائل واتساب',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text('تُرسَل كما عدّلتها في «أحداث رسائل واتساب»'),
                ),
                const Divider(height: 1),
                ...titles.entries.map((entry) {
                  return ListTile(
                    leading: const Icon(Icons.send_rounded),
                    title: Text(entry.value),
                    onTap: () async {
                      Navigator.pop(ctx);
                      final fallback =
                          AppStore.messageTemplates[entry.key] ?? '';
                      final eventType = manualTemplateEventTypes[entry.key];
                      var message = fallback;
                      if (eventType != null) {
                        try {
                          final pref =
                              await FirebaseWhatsAppNotificationPreferences()
                                  .load(eventType);
                          message = resolveManualTemplateMessage(
                            preferenceMessage: pref.message,
                            fallback: fallback,
                          );
                        } catch (_) {
                          message = fallback;
                        }
                      }
                      RenderWhatsAppService.dispatchInBackground(
                        WhatsAppNotificationDispatcher().sendSubscriberMessage(
                          s,
                          message: message,
                          eventType: 'general_message',
                          eventId:
                              'saved_template_${DateTime.now().microsecondsSinceEpoch}',
                        ),
                      );
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('تمت جدولة إرسال الرسالة عبر واتساب'),
                          ),
                        );
                      }
                    },
                  );
                }),
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// طلب تجديد FTTH قد يخصم مالاً، فلا يُرسل طلب ثانٍ ما دام السابق لم يُحسم.
  Future<void> _activateFtthSubscriber(
    Subscriber s, {
    BuildContext? modalContext,
  }) async {
    if (modalContext != null && modalContext.mounted) {
      Navigator.pop(modalContext);
    }
    if (operationBusy) return;
    operationBusy = true;
    SasProjectNationalService? service;
    try {
      // حساب FTTH الذي يتبعه هذا المشترك (قد يملك الوكيل أكثر من حساب).
      final settings = await SasProjectNationalSettings.forSubscriber(s);
      if (settings.needsPassword) {
        throw Exception(SasProjectNationalSettings.missingPasswordMessage);
      }
      if (settings.username.trim().isEmpty) {
        throw Exception('أكمل إعدادات ساس المشروع الوطني أولاً');
      }
      service = SasProjectNationalService(settings);
      final pending = FtthPendingActivation.fromJson(
        s.sasData[SasProjectNationalService.pendingActivationKey],
      );
      if (pending != null) {
        await _resolveFtthPending(s, service, pending);
      } else {
        await _startFtthActivation(s, service);
      }
    } catch (e) {
      _showFtthMessage('❌ فشل تفعيل FTTH: $e', color: Colors.red.shade600);
    } finally {
      service?.dispose();
      operationBusy = false;
    }
  }

  /// إيرثلنك: الدخول والعرض والمزامنة عبر واجهة تطبيق إيرثلنك (rapi، بلا VPN).
  /// أما التعبئة/التفعيل فمؤجّلة حتى تأكيد عملية تعبئة ناجحة (راجع الذاكرة)،
  /// فنُحدّث القائمة ونرشد لإجرائها من تطبيق إيرثلنك مؤقتاً.
  Future<void> _openEarthlinkRefill(
    Subscriber s, {
    BuildContext? modalContext,
  }) async {
    if (modalContext != null && modalContext.mounted) {
      Navigator.pop(modalContext);
    }
    final settings = await EarthlinkResellerSettings.load();
    if (!settings.isComplete) {
      _showFtthMessage('❌ أكمل ربط إيرثلنك أولاً', color: Colors.red);
      return;
    }
    final data = s.sasData;
    final userId = (data['earthlink_uid'] ?? s.sasId).toString().trim().isEmpty
        ? s.user
        : (data['earthlink_uid'] ?? s.sasId).toString().trim();
    // customerId: الفرضية أنه userIndex الرقمي؛ نرجع إلى userId إن غاب.
    final index = (data['earthlink_index'] ?? '').toString().trim();
    final customerId = index.isNotEmpty ? index : userId;
    if (!mounted) return;
    // مبلغ الاشتراك واختيار الواصل/الجزئي/الدين قبل التفعيل، كبقية الساسات.
    // إلغاء هذا الحوار يعني عدم التفعيل ولا خصم من رصيد الوكيل.
    final payment = await _confirmActivation(s);
    if (payment == null || !mounted) return;
    final result = await showDialog<EarthlinkMobileResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => EarthlinkMobileRefillDialog(
        subscriberName: s.name,
        planName: s.type,
        remainingText: remainingTimeText(s.endDate),
        userId: userId,
        customerId: customerId,
        mobileNumber: s.phone,
        serviceFactory: () async {
          final service = EarthlinkMobileService.fromSettings(settings);
          await service.login().timeout(const Duration(seconds: 60));
          return service;
        },
      ),
    );
    if (result == null || !result.success || !mounted) return;
    final at = DateTime.now();
    s.active = true;
    s.disabled = false;
    // إيرثلنك لا تُعيد تاريخ الانتهاء الجديد في نتيجة التفعيل، فنجلبه من الخادم
    // بمزامنة متزامنة (بدل الخلفية) قبل الرسالة، ثم نضبط تاريخ التفعيل = اليوم
    // بعدها (كي لا تمسح المزامنة علامات التفعيل من sasData). كبقية الساسات،
    // وإلا ظهرت تواريخ قديمة مجمّدة في رسالة الواتساب.
    try {
      await EarthlinkMobileService.syncSaved();
    } catch (_) {}
    _setStartDateAsActivationDay(s, at: at);
    final sale = await _recordActivationSale(
      s,
      payment: payment,
      sasDeduction: 0,
      at: at,
      note: 'تفعيل إيرثلنك',
    );
    await AppStore.save();
    await _recordActivationLedger(s, payment: payment, sale: sale, at: at);
    if (!mounted) return;
    setState(() {
      selected = null;
      _filteredSubscribers = _buildFilteredSubscribers();
    });
    // رسالة "تم التفعيل" للمشترك عبر واتساب الوكيل، كبقية الساسات.
    RenderWhatsAppService.dispatchInBackground(
      _sendActivationWhatsApp(s, paidAmount: sale.collected),
    );
    _showFtthMessage(
      '✅ تم تفعيل إيرثلنك وتسجيل المبلغ',
      color: Colors.green.shade600,
    );
  }

  /// تغيير باقة مشترك إيرثلنك عبر `chnageaccounttype` (دون تعبئة/خصم رصيد).
  Future<void> _changeEarthlinkPlan(
    Subscriber s, {
    BuildContext? modalContext,
  }) async {
    if (modalContext != null && modalContext.mounted) {
      Navigator.pop(modalContext);
    }
    final settings = await EarthlinkResellerSettings.load();
    if (!settings.isComplete) {
      _showFtthMessage('❌ أكمل ربط إيرثلنك أولاً', color: Colors.red);
      return;
    }
    final data = s.sasData;
    final userId = (data['earthlink_uid'] ?? s.sasId).toString().trim().isEmpty
        ? s.user
        : (data['earthlink_uid'] ?? s.sasId).toString().trim();
    final rawIndex = data['accountIndex'];
    final currentIndex = rawIndex is int
        ? rawIndex
        : int.tryParse('${rawIndex ?? ''}'.trim()) ?? 0;
    if (!mounted) return;
    final chosen = await showDialog<EarthlinkMobilePlan>(
      context: context,
      barrierDismissible: false,
      builder: (_) => EarthlinkChangePlanDialog(
        subscriberName: s.name,
        currentPlanName: s.type,
        currentAccountIndex: currentIndex,
        userId: userId,
        serviceFactory: () async {
          final service = EarthlinkMobileService.fromSettings(settings);
          await service.login().timeout(const Duration(seconds: 60));
          return service;
        },
      ),
    );
    if (chosen == null || !mounted) return;
    // تحديث محلّي فوري ثم مزامنة لتأكيد الحالة من الخادم.
    s.type = chosen.name;
    s.sasData = {
      ...s.sasData,
      'accountIndex': chosen.accountIndex,
      'plan': chosen.name,
    };
    await AppStore.save();
    unawaited(EarthlinkMobileService.syncSaved());
    if (!mounted) return;
    setState(() {
      _filteredSubscribers = _buildFilteredSubscribers();
    });
    _showFtthMessage(
      '✅ تم تغيير الباقة إلى ${chosen.name}',
      color: Colors.green.shade600,
    );
  }

  /// تمديد اشتراك مشترك إيرثلنك عبر تطبيق الجوال (`/user/extend`) — مسار
  /// إيرثلنك لا RADIUS. لا يخصم رصيداً؛ يمدّد فقط حسب سياسة إيرثلنك.
  Future<void> _extendEarthlink(
    Subscriber s, {
    BuildContext? modalContext,
  }) async {
    if (modalContext != null && modalContext.mounted) {
      Navigator.pop(modalContext);
    }
    final settings = await EarthlinkResellerSettings.load();
    if (!settings.isComplete) {
      _showFtthMessage('❌ أكمل ربط إيرثلنك أولاً', color: Colors.red);
      return;
    }
    final data = s.sasData;
    final userId = (data['earthlink_uid'] ?? s.sasId).toString().trim().isEmpty
        ? s.user
        : (data['earthlink_uid'] ?? s.sasId).toString().trim();
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تمديد اشتراك إيرثلنك'),
          content: Text('تمديد اشتراك «${s.name}»؟'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تمديد'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final service = EarthlinkMobileService.fromSettings(settings);
    try {
      await service.login().timeout(const Duration(seconds: 60));
      final previousEnd = s.endDate;
      final result = await service.extend(userId);
      if (!mounted) return;
      if (result.success) {
        // التاريخ الجديد يأتي بالمزامنة، ثم رسالة التمديد بدل «قرب الانتهاء».
        unawaited(
          EarthlinkMobileService.syncSaved()
              .catchError((_) => null)
              .then(
                (_) => ExtensionNotice.afterExtension(
                  s,
                  previousEnd: previousEnd,
                ),
              ),
        );
        _showFtthMessage(
          '✅ ${result.message.trim().isNotEmpty ? result.message : 'تم التمديد'}',
          color: Colors.green.shade600,
        );
      } else {
        _showFtthMessage(
          '❌ ${result.message.trim().isNotEmpty ? result.message : 'تعذّر التمديد'}',
          color: Colors.red,
        );
      }
    } catch (e) {
      if (mounted) {
        _showFtthMessage('❌ تعذّر التمديد: $e', color: Colors.red);
      }
    } finally {
      service.dispose();
    }
  }

  /// يبني مشترك فايبر اكس من البيانات المحفوظة لفتح حوار العمليات.
  FiberXSubscriber _fiberxSubscriberOf(Subscriber s) {
    final data = s.sasData;
    final uid = (data['fiberx_uid'] ?? s.sasId).toString().trim();
    final expiration =
        DateTime.tryParse((data['expiration'] ?? '').toString()) ?? s.endDate;
    return FiberXSubscriber(
      radiusUserId: uid.isNotEmpty ? uid : s.user,
      username: (data['username'] ?? s.user).toString(),
      name: s.name,
      phone: s.phone,
      planName: (data['plan'] ?? s.type).toString(),
      billingProfileId: (data['billingProfileId'] ?? '').toString(),
      radiusProfileId: (data['radiusProfileId'] ?? '').toString(),
      balance: 0,
      expiration: expiration,
      remainingDays: 0,
      enabled: s.active,
      online: s.sasOnline,
    );
  }

  /// عمليات مشترك فايبر اكس (تفعيل/تجديد/تغيير باقة) من محفظة الوكيل.
  Future<void> _openFiberXActivation(
    Subscriber s, {
    BuildContext? modalContext,
  }) async {
    if (modalContext != null && modalContext.mounted) {
      Navigator.pop(modalContext);
    }
    final subscriber = _fiberxSubscriberOf(s);
    if (subscriber.radiusUserId.isEmpty) {
      _showFtthMessage('❌ معرّف مشترك فايبر اكس غير موجود', color: Colors.red);
      return;
    }
    final settings = await FiberXSettings.load();
    if (settings.needsPassword) {
      _showFtthMessage(
        '❌ ${FiberXSettings.missingPasswordMessage}',
        color: Colors.red,
      );
      return;
    }
    if (settings.username.trim().isEmpty) {
      _showFtthMessage('❌ أكمل ربط فايبر اكس أولاً', color: Colors.red);
      return;
    }
    if (!mounted) return;
    // مبلغ الاشتراك واختيار الواصل/الجزئي/الدين قبل التفعيل، كبقية الساسات.
    // إلغاء هذا الحوار يعني عدم التفعيل ولا خصم من محفظة الوكيل.
    final payment = await _confirmActivation(s);
    if (payment == null || !mounted) return;
    final result = await showDialog<FiberXActionResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => FiberXActivationDialog(
        subscriber: subscriber,
        serviceFactory: () async {
          final service = FiberXService.fromSettings(settings);
          await service.login().timeout(const Duration(seconds: 60));
          return service;
        },
      ),
    );
    if (result == null || !result.success || !mounted) return;
    final at = DateTime.now();
    // حدّث تاريخ التفعيل (اليوم) والانتهاء الجديد قبل رسالة الواتساب، وإلا
    // ظهرت تواريخ قديمة مجمّدة (startDate يُضبط مرة واحدة عند أول مزامنة،
    // وsyncSaved في الخلفية لم تكتمل بعد). كبقية الساسات.
    s.active = true;
    s.disabled = false;
    if (result.newExpiration != null) s.endDate = result.newExpiration!;
    _setStartDateAsActivationDay(s, at: at);
    unawaited(FiberXService.syncSaved());
    final sale = await _recordActivationSale(
      s,
      payment: payment,
      sasDeduction: (result.totalCharged ?? 0).toDouble(),
      at: at,
      note: 'تفعيل فايبر اكس',
    );
    await AppStore.save();
    await _recordActivationLedger(s, payment: payment, sale: sale, at: at);
    if (!mounted) return;
    setState(() {
      selected = null;
      _filteredSubscribers = _buildFilteredSubscribers();
    });
    // رسالة "تم التفعيل" للمشترك عبر واتساب الوكيل، كبقية الساسات.
    RenderWhatsAppService.dispatchInBackground(
      _sendActivationWhatsApp(s, paidAmount: sale.collected),
    );
    _showFtthMessage(
      '✅ تم تفعيل فايبر اكس وتسجيل المبلغ',
      color: Colors.green.shade600,
    );
  }

  ({String subscriptionId, String customerId}) _ftthIds(Subscriber s) {
    final subscriptionId = s.sasId.trim().isNotEmpty
        ? s.sasId.trim()
        : (s.sasData['subscription_id'] ?? '').toString().trim();
    final customerId = (s.sasData['customer_id'] ?? '').toString().trim();
    return (subscriptionId: subscriptionId, customerId: customerId);
  }

  Future<void> _startFtthActivation(
    Subscriber s,
    SasProjectNationalService service,
  ) async {
    final ids = _ftthIds(s);
    if (ids.subscriptionId.isEmpty) {
      throw Exception('معرّف اشتراك FTTH غير موجود في بيانات المشترك');
    }
    // يُسأل عن المبلغ (واصل/جزئي/دين) أولاً كبقية الساسات، قبل اختيار
    // الباقة/الطريقة. إلغاؤه = لا تفعيل ولا دفع.
    final payment = await _confirmActivation(s);
    if (payment == null || !mounted) return;
    final choice = await showDialog<FtthActivationChoice>(
      context: context,
      builder: (_) => FtthActivationDialog(
        subscriberName: s.name,
        renewal: !s.expired,
        loadQuote: () => service.fetchActivationQuote(
          subscriptionId: ids.subscriptionId,
          customerId: ids.customerId,
        ),
        priceFor: (quote, order) =>
            service.calculatePrice(quote.detail, order: order),
        topUp: (quote, pin) => service.topUpCustomerWallet(
          customerId: quote.detail.customerId,
          cardPin: pin,
        ),
      ),
    );
    if (choice == null || !mounted) return;

    final detail = choice.quote.detail;
    final sentAt = DateTime.now();
    FtthPendingActivation pendingWith({String url = '', String order = ''}) =>
        FtthPendingActivation(
          method: choice.method,
          price: choice.quote.price,
          previousExpiresAt: detail.expiresAt,
          createdAt: sentAt,
          paymentUrl: url,
          orderNumber: order,
        );

    final FtthActivationResult result;
    try {
      result = await _withFtthLoading(
        () => service.activateSubscription(
          detail: detail,
          price: choice.quote.price,
          method: choice.method,
          order: choice.quote.order,
        ),
      );
    } catch (e) {
      // رفض صريح من الخادم يعني أن شيئاً لم يُنفَّذ. أما الانقطاع أو المهلة
      // أو رد ناقص فقد يكون الطلب نُفّذ، فيبقى معلقاً للتحقق.
      if (e is SasProjectNationalException && (e.statusCode ?? 0) >= 400) {
        rethrow;
      }
      await _saveFtthPending(s, pendingWith());
      _showFtthMessage(
        '⚠️ لم تُعرف نتيجة طلب التفعيل. لا تعد الإرسال؛ اضغط تفعيل لاحقاً للتحقق',
        color: Colors.orange.shade800,
      );
      return;
    }

    final pending = pendingWith(
      url: result.paymentUrl,
      order: result.orderNumber,
    );
    await _saveFtthPending(s, pending);
    await _recordSubscriberActivity(
      s,
      DailyTaskEvent.activationRequestedType,
      '${detail.expired ? 'طلب تفعيل' : 'طلب تجديد'} FTTH — ${choice.method.label}',
    );

    if (choice.method.waitsForPayment) {
      if (await _payFtthInApp(s, service, pending, payment: payment)) return;
      if (mounted) {
        await _resolveFtthPending(s, service, pending, payment: payment);
      }
      return;
    }

    // التفعيل بالمحفظة فوري، لكن لا نعتمده قبل أن يظهر التاريخ الجديد في FTTH.
    final renewed = await _withFtthLoading(
      () => _waitForFtthRenewal(service, s, pending),
    );
    if (renewed != null) {
      await _finishFtthActivation(s, pending, renewed, payment: payment);
    } else {
      _showFtthMessage(
        '⚠️ أُرسل الطلب ولم يظهر التجديد في FTTH بعد. لا تعد الإرسال؛ اضغط تفعيل بعد قليل للتحقق',
        color: Colors.orange.shade800,
      );
    }
  }

  Future<FtthSubscriptionDetail?> _waitForFtthRenewal(
    SasProjectNationalService service,
    Subscriber s,
    FtthPendingActivation pending, {
    int attempts = 3,
  }) async {
    final ids = _ftthIds(s);
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (attempt > 0) await Future<void>.delayed(const Duration(seconds: 3));
      try {
        final detail = await service.fetchSubscription(
          subscriptionId: ids.subscriptionId,
          customerId: ids.customerId,
        );
        if (pending.confirmedBy(detail)) return detail;
      } catch (error) {
        debugPrint('FTTH renewal check failed: $error');
      }
    }
    return null;
  }

  Future<void> _resolveFtthPending(
    Subscriber s,
    SasProjectNationalService service,
    FtthPendingActivation pending, {
    ActivationPayment? payment,
  }) async {
    while (true) {
      if (!mounted) return;
      final action = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('طلب تفعيل FTTH بانتظار التأكيد'),
            content: Text(
              '${s.name}\n'
              'الطريقة: ${pending.method.label}\n'
              'المبلغ: ${formatIqd(pending.price)}\n'
              'أُرسل: ${fmt(pending.createdAt)}\n\n'
              '${pending.method.waitsForPayment ? 'لم يكتمل الدفع بعد. اضغط "صفحة الدفع" لإكماله، أو "تحقق" إن كنت دفعت.' : 'تحقق من ظهور التجديد في FTTH.'}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'close'),
                child: const Text('لاحقاً'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'discard'),
                child: Text(
                  pending.orderNumber.isNotEmpty
                      ? 'إلغاء الطلب'
                      : 'تجاهل الطلب',
                ),
              ),
              if (pending.paymentUrl.isNotEmpty)
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, 'open'),
                  child: const Text('صفحة الدفع'),
                ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, 'verify'),
                child: const Text('تحقق'),
              ),
            ],
          ),
        ),
      );
      if (!mounted || action == null || action == 'close') return;
      if (action == 'open') {
        if (await _payFtthInApp(s, service, pending, payment: payment)) return;
        continue;
      }

      // قبل الإلغاء أيضاً نتحقق، حتى لا يُلغى طلب دُفع فعلاً.
      final renewed = await _withFtthLoading(
        () => _waitForFtthRenewal(service, s, pending, attempts: 1),
      );
      if (renewed != null) {
        await _finishFtthActivation(s, pending, renewed, payment: payment);
        return;
      }
      if (action == 'verify') {
        _showFtthMessage(
          'لم يظهر التجديد في FTTH بعد',
          color: Colors.orange.shade800,
        );
        continue;
      }

      if (!await _confirmFtthDiscard(pending)) continue;
      if (pending.orderNumber.isNotEmpty) {
        await _withFtthLoading(() => service.cancelOrder(pending.orderNumber));
      }
      s.sasData.remove(SasProjectNationalService.pendingActivationKey);
      await AppStore.save();
      _showFtthMessage('تم إلغاء طلب التفعيل');
      return;
    }
  }

  Future<bool> _confirmFtthDiscard(FtthPendingActivation pending) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              title: Text(
                pending.orderNumber.isNotEmpty ? 'إلغاء الطلب' : 'تجاهل الطلب',
              ),
              content: Text(
                pending.orderNumber.isNotEmpty
                    ? 'سيُلغى طلب الدفع في FTTH. لا تلغه إن كان المشترك قد دفع.'
                    : 'تأكد من موقع FTTH أن الاشتراك لم يُجدَّد ولم يُخصم المبلغ قبل التجاهل.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('رجوع'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('تأكيد'),
                ),
              ],
            ),
          ),
        ) ??
        false;
  }

  /// يسجل البيع بعد تأكد التجديد. إن أُغلقت نافذة الواصل يبقى الطلب معلقاً
  /// حتى يُسجَّل لاحقاً، فلا يضيع المبلغ ولا يُعاد التفعيل.
  Future<void> _finishFtthActivation(
    Subscriber s,
    FtthPendingActivation pending,
    FtthSubscriptionDetail renewed, {
    ActivationPayment? payment,
  }) async {
    payment ??= await _confirmActivation(s);
    if (payment == null) {
      _showFtthMessage(
        '✅ تم التجديد في FTTH. اضغط تفعيل مرة أخرى لتسجيل المبلغ',
        color: Colors.orange.shade800,
      );
      return;
    }
    final at = DateTime.now();
    s.active = true;
    s.disabled = false;
    if (renewed.expiresAt != null) s.endDate = renewed.expiresAt!;
    _setStartDateAsActivationDay(s, at: at);
    s.sasData.remove(SasProjectNationalService.pendingActivationKey);
    final sale = await _recordActivationSale(
      s,
      payment: payment,
      // رصيد المشترك لا يُخصم من الوكيل.
      sasDeduction: pending.method == FtthPaymentMethod.customerWallet
          ? 0
          : pending.price,
      at: at,
      note: 'تفعيل FTTH — ${pending.method.label}',
    );
    await AppStore.save();
    await _recordActivationLedger(s, payment: payment, sale: sale, at: at);
    if (!mounted) return;
    setState(() {
      selected = null;
      _filteredSubscribers = _buildFilteredSubscribers();
    });
    _showFtthMessage(
      '✅ تم تفعيل FTTH حتى ${fmt(s.endDate)}',
      color: Colors.green.shade600,
    );
  }

  Future<void> _saveFtthPending(
    Subscriber s,
    FtthPendingActivation pending,
  ) async {
    s.sasData[SasProjectNationalService.pendingActivationKey] = pending
        .toJson();
    await AppStore.save();
  }

  /// يفتح الدفع داخل التطبيق، وإن انتهت صفحة البوابة يتحقق من التجديد مباشرة.
  /// يرجع true إن تأكد التجديد وسُجّل.
  Future<bool> _payFtthInApp(
    Subscriber s,
    SasProjectNationalService service,
    FtthPendingActivation pending, {
    ActivationPayment? payment,
  }) async {
    final uri = Uri.tryParse(pending.paymentUrl);
    if (uri == null || !mounted) return false;
    final finished = await FtthPaymentScreen.open(
      context,
      paymentUrl: uri,
      statusPageUrl: service.paymentStatusPageUrl,
    );
    if (!finished || !mounted) return false;
    final renewed = await _withFtthLoading(
      () => _waitForFtthRenewal(service, s, pending),
    );
    if (renewed == null) return false;
    await _finishFtthActivation(s, pending, renewed, payment: payment);
    return true;
  }

  Future<T> _withFtthLoading<T>(Future<T> Function() task) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      return await task();
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _showFtthMessage(String text, {Color? color}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: color,
        duration: const Duration(seconds: 6),
      ),
    );
  }

  /// ضغطتان متتاليتان تعنيان خصمين من رصيد SAS.
  Future<void> _activateSubscriber(
    Subscriber s, {
    BuildContext? modalContext,
  }) async {
    // مشترك FTTH يُفعَّل من FTTH، فمعرّفه لا يخص SAS وقد يطابق مشتركاً آخر فيه.
    if (s.source == 'ftth') {
      return _activateFtthSubscriber(s, modalContext: modalContext);
    }
    // مشترك إيرثلنك يُفعَّل عبر لوحة إيرثلنك (بطاقة/رصيد)، لا SAS.
    if (s.source == 'earthlink') {
      return _openEarthlinkRefill(s, modalContext: modalContext);
    }
    // مشترك فايبر اكس يُفعَّل من منصّته (محفظة الوكيل)، لا SAS.
    if (s.source == 'fiberx') {
      return _openFiberXActivation(s, modalContext: modalContext);
    }
    if (_blockFormer(s)) return;
    if (operationBusy) return;
    operationBusy = true;
    try {
      await _runActivation(s, modalContext: modalContext);
    } finally {
      operationBusy = false;
    }
  }

  Future<void> _runActivation(
    Subscriber s, {
    BuildContext? modalContext,
  }) async {
    bool loadingDialogShown = false;
    bool sasActivated = false;
    // استخراج معرف SAS بشكل آمن
    final sasId = s.sasId.trim();
    final dataId = (s.sasData['id'] ?? s.sasData['user_id'] ?? '')
        .toString()
        .trim();
    final rawId = sasId.isNotEmpty ? sasId : dataId;

    debugPrint('Activation Debug: sasId=$sasId, dataId=$dataId, rawId=$rawId');

    final userId = int.tryParse(rawId);

    if (userId == null || userId == 0) {
      if (modalContext != null && modalContext.mounted) {
        Navigator.pop(modalContext);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ تعذر التفعيل: معرف SAS غير صحيح (rawId=$rawId)'),
            duration: const Duration(seconds: 5),
          ),
        );
      }
      return;
    }

    final activationPayment = await _confirmActivation(s);
    if (activationPayment == null) return;
    try {
      final settings = await SasSettings.forSubscriber(s);
      if (settings.username.trim().isEmpty || settings.password.isEmpty) {
        throw Exception('أكمل إعدادات ربط SAS أولاً');
      }

      debugPrint(
        'Attempting to activate userId=$userId for subscriber ${s.name}',
      );

      final api = SasApiService(settings);

      // عرض شاشة التحميل
      if (modalContext != null && modalContext.mounted) {
        Navigator.pop(modalContext);
      }
      if (mounted) {
        loadingDialogShown = true;
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => const Center(child: CircularProgressIndicator()),
        );
      }

      // تفعيل المشترك في SAS
      final activationTemplate =
          AppStore.messageTemplates['activation'] ??
          'مرحباً {name}، تم تفعيل اشتراكك لدى {office}. الباقة: {package} وتنتهي بتاريخ {endDate}.';
      final activationMessage = _renderTemplate(activationTemplate, s);

      final activationResponse = await api
          .activateUser(
            userId,
            notifyPhone: s.phone,
            notifyMessage: activationMessage,
            cardPin: activationPayment.cardPin,
          )
          .timeout(
            const Duration(seconds: 60),
            onTimeout: () => throw Exception('انتهت مهلة طلب التفعيل'),
          );
      sasActivated = true;

      // جلب بيانات المشترك المحدثة من SAS
      dynamic userData;
      try {
        userData = await api
            .fetchUser(userId)
            .timeout(const Duration(seconds: 15));
      } catch (e) {
        debugPrint('Could not fetch user data: $e');
      }

      // تحديث بيانات المشترك محلياً
      s.active = true;
      s.disabled = false;
      s.points++;

      final activationAmount = _activationReceivedAmount(activationResponse);
      final activatedAt =
          SasSyncService.activationDateFromSas(userData) ??
          SasSyncService.activationDateFromSas(activationResponse) ??
          DateTime.now();
      final recordedAt = DateTime.now();
      _setStartDateAsActivationDay(s, at: activatedAt);
      SasSyncService.applyUserSnapshot(s, userData);

      final sale = await _recordActivationSale(
        s,
        payment: activationPayment,
        sasDeduction: activationAmount,
        at: recordedAt,
        note: 'تفعيل من قائمة المشتركين',
      );

      // حفظ البيانات المحلية أولاً
      await AppStore.save();
      await _recordActivationLedger(
        s,
        payment: activationPayment,
        sale: sale,
        at: recordedAt,
      );

      if (mounted) {
        if (loadingDialogShown && Navigator.of(context).canPop()) {
          Navigator.of(context).pop(); // إغلاق شاشة التحميل فقط
          loadingDialogShown = false;
        }

        RenderWhatsAppService.dispatchInBackground(
          _sendActivationWhatsApp(s, paidAmount: sale.collected),
        );
        _refreshAfterActivation(api, s, userId);

        setState(() {
          selected = null;
          _filteredSubscribers = _buildFilteredSubscribers();
        });

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('✅ تم التفعيل وتحديث بيانات المشترك'),
            backgroundColor: Colors.green.shade600,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        // إغلاق شاشة التحميل فقط إن كانت ما تزال ظاهرة
        if (loadingDialogShown && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
          loadingDialogShown = false;
        }
      }

      if (mounted) {
        final errorStr = e.toString();
        String msg;

        if (sasActivated) {
          msg =
              '⚠️ تم التفعيل في SAS لكن تعذر إكمال تسجيله. لا تعد التفعيل، وراجع مبالغ المشترك';
        } else if (errorStr.contains('نقاط المكافآت غير كافية')) {
          msg = '❌ نقاط المكافآت غير كافية - اطلب من المشترك تجميع نقاط إضافية';
        } else if (errorStr.contains('لا يوجد رصيد متاح')) {
          msg =
              '❌ لا يوجد رصيد - رصيد المشترك والمدير معاً صفر. أضف رصيد للمشترك أو المدير';
        } else if (errorStr.contains('الرصيد صفر') ||
            errorStr.contains('zero balance')) {
          msg =
              '❌ رصيد المشترك صفر - سيتم الاعتماد على رصيد المدير. تأكد من وجود رصيد لدى المدير';
        } else if (errorStr.contains('الرصيد غير كافٍ')) {
          msg = '❌ الرصيد غير كافٍ للتفعيل (المشترك والمدير)';
        } else if (errorStr.contains('تم الوصول إلى الحد الأقصى')) {
          msg =
              '⚠️ تم الوصول إلى الحد الأقصى - الحساب أو المدير وصل للحد. حاول لاحقاً';
        } else if (errorStr.contains('Failed host lookup') ||
            errorStr.contains('SocketException')) {
          msg =
              '❌ فشل الاتصال بخادم SAS - تحقق من الإنترنت أو تواصل مع دعم SAS';
        } else if (errorStr.contains('تعذر الاتصال')) {
          msg = '❌ الاتصال بخادم SAS منقطع - تحقق من الإنترنت أو اسم الخادم';
        } else if (errorStr.contains('403')) {
          msg =
              '❌ خطأ 403: تحقق من صلاحيات المستخدم أو معرف SAS (userId=$userId)';
        } else if (errorStr.contains('401')) {
          msg = '❌ خطأ 401: فشل التحقق من البيانات. تحقق من بيانات الربط';
        } else if (errorStr.contains('404')) {
          msg = '❌ خطأ 404: المشترك غير موجود في SAS (userId=$userId)';
        } else if (errorStr.contains('مهلة')) {
          msg =
              '⚠️ انتهت المهلة وقد يكون التفعيل تم. اعمل مزامنة وتأكد من تاريخ الانتهاء قبل الإعادة';
        } else if (errorStr.contains('رفض SAS')) {
          msg = '❌ رفضت SAS عملية التفعيل. جرب لاحقاً';
        } else {
          msg = '❌ فشل التفعيل في SAS: $errorStr';
        }

        debugPrint('Activation failed: $msg');

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              msg,
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
            backgroundColor: Colors.red.shade600,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
  }

  void operations() {
    final s = selected;
    if (s == null) return;
    // هذه العمليات تخاطب SAS فقط، ومعرف FTTH قد يطابق مشتركاً آخر فيه.
    final isSas = s.source != 'ftth' && !s.isFormer;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: AppColors.chip(AppColors.emerald),
                        ),
                        child: Text(
                          s.name.trim().isEmpty
                              ? 'م'
                              : s.name.trim().characters.first,
                          style: AppFonts.displayStyle(
                            size: 18,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.name,
                              style: AppFonts.displayStyle(size: 17),
                            ),
                            Text(
                              s.user,
                              textDirection: TextDirection.ltr,
                              style: TextStyle(
                                color: Theme.of(
                                  ctx,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                _op(
                  Icons.badge_rounded,
                  Colors.indigo,
                  'تعديل بيانات المشترك',
                  () async {
                    Navigator.pop(ctx);
                    final changed = await Navigator.push<bool>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => AddSubscriberScreen(subscriber: s),
                      ),
                    );
                    if (changed == true && mounted) setState(() {});
                  },
                ),
                if (s.inSeveralSas)
                  _op(
                    Icons.alt_route_rounded,
                    Colors.indigo,
                    'الساس المرجع',
                    () {
                      Navigator.pop(ctx);
                      _pickReferenceSas(s);
                    },
                  ),
                _op(
                  Icons.person_add_rounded,
                  Colors.teal,
                  'إضافة مشترك جديد',
                  () {
                    Navigator.pop(ctx);
                    add();
                  },
                ),
                _op(
                  Icons.check_circle_rounded,
                  Colors.green,
                  (s.source == 'ftth' ||
                              s.source == 'earthlink' ||
                              s.source == 'fiberx') &&
                          !s.expired
                      ? 'تجديد'
                      : 'تفعيل',
                  () async {
                    if (s.source == 'ftth') {
                      _activateFtthSubscriber(s, modalContext: ctx);
                    } else if (s.source == 'earthlink') {
                      _openEarthlinkRefill(s, modalContext: ctx);
                    } else if (s.source == 'fiberx') {
                      _openFiberXActivation(s, modalContext: ctx);
                    } else {
                      _activateSubscriber(s, modalContext: ctx);
                    }
                  },
                ),
                if (s.source == 'earthlink')
                  _op(
                    Icons.swap_horiz_rounded,
                    Colors.purple,
                    'تغيير الباقة',
                    () {
                      // تغيير الباقة في إيرثلنك عبر chnageaccounttype (نداء مستقل).
                      _changeEarthlinkPlan(s, modalContext: ctx);
                    },
                  ),
                if (s.source == 'fiberx')
                  _op(
                    Icons.swap_horiz_rounded,
                    Colors.purple,
                    'تغيير الباقة',
                    () {
                      // تغيير الباقة في فايبر اكس = التفعيل بباقة أخرى.
                      _openFiberXActivation(s, modalContext: ctx);
                    },
                  ),
                // تمديد إيرثلنك عبر مساره الخاص (`/user/extend`) لا RADIUS.
                if (s.source == 'earthlink')
                  _op(Icons.calendar_month_rounded, Colors.orange, 'تمديد', () {
                    _extendEarthlink(s, modalContext: ctx);
                  }),
                // تمديد RADIUS فقط؛ فايبر اكس يغطّيه «التجديد» (تفعيل بباقة).
                if (isSas && s.source != 'earthlink' && s.source != 'fiberx')
                  _op(Icons.calendar_month_rounded, Colors.orange, 'تمديد', () {
                    Navigator.pop(ctx);
                    _extend(s);
                  }),
                // «تغيير الباقة» الخاص بـRADIUS فقط؛ إيرثلنك وفايبر اكس لهما
                // خيارهما أعلاه (تفادي ظهور خيارين لنفس المشترك).
                if (isSas && s.source != 'earthlink' && s.source != 'fiberx')
                  _op(
                    Icons.swap_horiz_rounded,
                    Colors.purple,
                    'تغيير الباقة',
                    () {
                      Navigator.pop(ctx);
                      _changePackage(s);
                    },
                  ),
                if (isSas)
                  _op(Icons.block_rounded, Colors.red, 'تعطيل', () async {
                    // لا نغيّر الحالة محلياً إلا بعد نجاح التعطيل الحقيقي في SAS.
                    final rawId = s.sasId.trim().isNotEmpty
                        ? s.sasId.trim()
                        : (s.sasData['id'] ?? s.sasData['user_id'] ?? '')
                              .toString()
                              .trim();
                    final userId = int.tryParse(rawId);

                    if (userId == null || userId == 0) {
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'تعذر التعطيل: معرف SAS غير صحيح (rawId=$rawId)',
                            ),
                          ),
                        );
                      }
                      return;
                    }

                    try {
                      final settings = await SasSettings.forSubscriber(s);
                      if (settings.username.trim().isEmpty ||
                          settings.password.isEmpty) {
                        throw Exception('أكمل إعدادات ربط SAS أولاً');
                      }

                      final api = SasApiService(settings);
                      await api
                          .disableUser(userId)
                          .timeout(
                            const Duration(seconds: 30),
                            onTimeout: () =>
                                throw Exception('انتهت مهلة طلب التعطيل'),
                          );

                      s.disabled = true;
                      s.active = false;
                      await AppStore.save();
                      await _recordSubscriberActivity(
                        s,
                        DailyTaskEvent.subscriberDisabledType,
                        'تم تعطيل المشترك في SAS',
                      );

                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        setState(() {});
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('✅ تم تعطيل المشترك في SAS بنجاح'),
                          ),
                        );
                      }
                    } catch (e) {
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        final errorStr = e.toString();
                        String msg;

                        if (errorStr.contains('403')) {
                          msg =
                              '❌ خطأ 403: تحقق من صلاحيات المستخدم أو معرف SAS (userId=$userId)';
                        } else if (errorStr.contains('401')) {
                          msg =
                              '❌ خطأ 401: فشل التحقق من البيانات. تحقق من بيانات الربط';
                        } else if (errorStr.contains('404')) {
                          msg =
                              '❌ خطأ 404: المشترك غير موجود في SAS (userId=$userId)';
                        } else {
                          msg = '❌ فشل تعطيل المشترك في SAS: $errorStr';
                        }

                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(msg),
                            duration: const Duration(seconds: 5),
                          ),
                        );
                      }
                    }
                  }),
                if (isSas)
                  _op(Icons.lock_open_rounded, Colors.green, 'إلغاء التعطيل', () async {
                    // لا نغيّر الحالة محلياً إلا بعد نجاح إلغاء التعطيل الحقيقي في SAS.
                    final rawId = s.sasId.trim().isNotEmpty
                        ? s.sasId.trim()
                        : (s.sasData['id'] ?? s.sasData['user_id'] ?? '')
                              .toString()
                              .trim();
                    final userId = int.tryParse(rawId);

                    if (userId == null || userId == 0) {
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'تعذر إلغاء التعطيل: معرف SAS غير صحيح (rawId=$rawId)',
                            ),
                          ),
                        );
                      }
                      return;
                    }

                    try {
                      final settings = await SasSettings.forSubscriber(s);
                      if (settings.username.trim().isEmpty ||
                          settings.password.isEmpty) {
                        throw Exception('أكمل إعدادات ربط SAS أولاً');
                      }

                      final api = SasApiService(settings);
                      await api
                          .enableUser(userId)
                          .timeout(
                            const Duration(seconds: 30),
                            onTimeout: () =>
                                throw Exception('انتهت مهلة طلب إلغاء التعطيل'),
                          );

                      s.disabled = false;
                      s.active = true;
                      await AppStore.save();
                      await _recordSubscriberActivity(
                        s,
                        DailyTaskEvent.subscriberEnabledType,
                        'تم إلغاء تعطيل المشترك في SAS',
                      );

                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        setState(() {});
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              '✅ تم إلغاء تعطيل المشترك في SAS بنجاح',
                            ),
                          ),
                        );
                      }
                    } catch (e) {
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        final errorStr = e.toString();
                        String msg;

                        if (errorStr.contains('403')) {
                          msg =
                              '❌ خطأ 403: تحقق من صلاحيات المستخدم أو معرف SAS (userId=$userId)';
                        } else if (errorStr.contains('401')) {
                          msg =
                              '❌ خطأ 401: فشل التحقق من البيانات. تحقق من بيانات الربط';
                        } else if (errorStr.contains('404')) {
                          msg =
                              '❌ خطأ 404: المشترك غير موجود في SAS (userId=$userId)';
                        } else {
                          msg = '❌ فشل إلغاء التعطيل في SAS: $errorStr';
                        }

                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(msg),
                            duration: const Duration(seconds: 5),
                          ),
                        );
                      }
                    }
                  }),
                _op(
                  Icons.account_balance_wallet_rounded,
                  Colors.brown,
                  'الديون',
                  () async {
                    Navigator.pop(ctx);
                    await _debt(s);
                  },
                ),
                _op(Icons.phone_rounded, Colors.blue, 'اتصال مباشر', () {
                  Navigator.pop(ctx);
                  phoneCall(s);
                }),
                _op(Icons.chat_rounded, AppColors.emerald, 'رسائل واتساب', () {
                  Navigator.pop(ctx);
                  messageTemplates(s);
                }),
                _op(Icons.receipt_long_rounded, Colors.blue, 'طباعة الوصل', () {
                  Navigator.pop(ctx);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ReceiptScreen(subscriber: s),
                    ),
                  );
                }),
                _op(Icons.delete_rounded, Colors.red, 'حذف المشترك', () {
                  Navigator.pop(ctx);
                  _delete(s);
                }),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// سطر في قائمة «عمليات سريعة»: أيقونة ملوّنة بتدرج كما في بقية التطبيق.
  Widget _op(IconData i, Color c, String t, VoidCallback f) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
    leading: AppIconChip(icon: i, color: c, size: 38),
    title: Text(
      t,
      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
    ),
    trailing: const Icon(Icons.chevron_left_rounded),
    onTap: f,
  );

  Future<void> _recordSubscriberActivity(
    Subscriber subscriber,
    String type,
    String note,
  ) async {
    try {
      await AppStore.addDailyTaskEvent(
        DailyTaskEvent(
          type: type,
          subscriberUser: subscriber.user,
          subscriberName: subscriber.name,
          at: DateTime.now(),
          remainingAfter: subscriber.remaining,
          note: note,
        ),
      );
    } catch (error) {
      debugPrint('Could not save subscriber activity: $error');
    }
  }

  String _newGuid() {
    final r = Random.secure();
    String hex(int n) =>
        List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
    // نفس نمط ch.guid() في SAS: 8-4-4-4-12 بدون فرض UUID v4.
    return '${hex(8)}-${hex(4)}-${hex(4)}-${hex(4)}-${hex(12)}';
  }

  InputDecoration _greenDropdownDecoration(String label, IconData icon) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(
        color: isDark ? const Color(0xFFE2E8F0) : colors.onSurfaceVariant,
      ),
      floatingLabelStyle: TextStyle(color: colors.primary),
      prefixIcon: Icon(
        icon,
        color: isDark ? AppColors.mint : AppColors.emerald,
      ),
      filled: true,
      fillColor: isDark
          ? AppColors.darkSurface
          : colors.surfaceContainerHighest,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: isDark ? AppColors.darkLine : AppColors.mintSoft,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: isDark ? AppColors.darkLine : AppColors.mintSoft,
          width: 1.2,
        ),
      ),
      focusedBorder: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
        borderSide: BorderSide(color: AppColors.emerald, width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    );
  }

  /// يختار الوكيل الساس المرجع لمشترك موجود في أكثر من ساس؛ منه تُقرأ
  /// بياناته وإليه تُرسل عملياته من تفعيل وتجديد وغيرها.
  Future<void> _pickReferenceSas(Subscriber s) async {
    final presence = s.sasPresence.toList()
      ..sort((a, b) => a.isEmpty ? -1 : (b.isEmpty ? 1 : a.compareTo(b)));
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  '${s.name} موجود في ${presence.length} ساس. اختر الساس '
                  'الذي تُرسل إليه عمليات التفعيل والتجديد وغيرها.',
                ),
              ),
              for (final account in presence)
                ListTile(
                  leading: Icon(
                    account == s.sasAccount
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: Colors.indigo,
                  ),
                  title: Text(SasSettings.labelFor(account)),
                  subtitle: Text('المعرف: ${s.idIn(account) ?? '-'}'),
                  onTap: () => Navigator.pop(ctx, account),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || picked == s.sasAccount || !mounted) return;
    setState(() => s.useSas(picked));
    await AppStore.save();
    // بيانات المشترك تُقرأ الآن من الساس المرجع الجديد.
    try {
      final userId = int.tryParse(s.sasId.trim());
      if (userId != null) {
        final api = SasApiService(await SasSettings.forSubscriber(s));
        SasSyncService.applyUserSnapshot(s, await api.fetchUser(userId));
        await AppStore.save();
      }
    } catch (e) {
      debugPrint('Refresh after picking SAS failed: $e');
    }
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('صار ${SasSettings.labelFor(picked)} مرجع ${s.name}'),
      ),
    );
  }

  /// المشترك السابق حُذف ساسه: يبقى لديونه فقط ولا يُرسل عنه شيء للساس.
  bool _blockFormer(Subscriber s) {
    if (!s.isFormer) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'مشترك سابق من ساس محذوف: يبقى لتسديد دينه فقط. '
          'يعود تلقائياً إذا ظهر في مزامنة الساس.',
        ),
      ),
    );
    return true;
  }

  void _extend(Subscriber s) {
    if (_blockFormer(s)) return;
    int? selectedProfileId;
    String selectedMethod = 'reward_points';
    List<Map<String, dynamic>> profiles = [];
    bool loading = true;
    String? loadError;
    bool requested = false;
    bool submitting = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> loadProfiles() async {
            try {
              final settings = await SasSettings.forSubscriber(s);
              final api = SasApiService(settings);
              final rows = await api.fetchExtendProfiles(
                int.parse(s.sasId.toString()),
              );
              if (!ctx.mounted) return;
              setLocal(() {
                profiles = rows;
                loading = false;
                loadError = null;
              });
            } catch (e) {
              if (!ctx.mounted) return;
              setLocal(() {
                loading = false;
                loadError = e.toString();
              });
            }
          }

          if (!requested) {
            requested = true;
            Future.microtask(loadProfiles);
          }

          int? idOf(Map<String, dynamic> p) =>
              int.tryParse((p['id'] ?? p['profile_id'] ?? '').toString());
          String nameOf(Map<String, dynamic> p) =>
              (p['name'] ?? p['profile_name'] ?? 'ID ${idOf(p) ?? '-'}')
                  .toString();

          return Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              title: const Text('تمديد الاشتراك'),
              content: loading
                  ? const SizedBox(
                      height: 80,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : loadError != null
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('تعذر جلب الباقات: $loadError'),
                        TextButton.icon(
                          onPressed: () {
                            setLocal(() {
                              loading = true;
                              loadError = null;
                            });
                            loadProfiles();
                          },
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('إعادة المحاولة'),
                        ),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DropdownButtonFormField<int>(
                          initialValue: selectedProfileId,
                          decoration: _greenDropdownDecoration(
                            'اختر الباقة',
                            Icons.inventory_2_rounded,
                          ),
                          dropdownColor: Theme.of(
                            context,
                          ).colorScheme.surfaceContainer,
                          iconEnabledColor: Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                          items: profiles
                              .where((p) => idOf(p) != null)
                              .map(
                                (p) => DropdownMenuItem<int>(
                                  value: idOf(p),
                                  child: Text(nameOf(p)),
                                ),
                              )
                              .toList(),
                          onChanged: (v) =>
                              setLocal(() => selectedProfileId = v),
                        ),
                        const SizedBox(height: 16),
                        DropdownButtonFormField<String>(
                          initialValue: selectedMethod,
                          decoration: _greenDropdownDecoration(
                            'نوع التمديد',
                            Icons.autorenew_rounded,
                          ),
                          dropdownColor: Theme.of(
                            context,
                          ).colorScheme.surfaceContainer,
                          iconEnabledColor: Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: 'credit',
                              child: Text('رصيد المدير'),
                            ),
                            DropdownMenuItem(
                              value: 'reward_points',
                              child: Text('النقاط التشجيعية'),
                            ),
                          ],
                          onChanged: (v) {
                            if (v != null) setLocal(() => selectedMethod = v);
                          },
                        ),
                      ],
                    ),
              actions: [
                TextButton(
                  onPressed: submitting ? null : () => Navigator.pop(ctx),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: loading || submitting || selectedProfileId == null
                      ? null
                      : () async {
                          setLocal(() => submitting = true);
                          final rawUserId = s.sasId.trim().isNotEmpty
                              ? s.sasId.trim()
                              : (s.sasData['id'] ?? s.sasData['user_id'] ?? '')
                                    .toString()
                                    .trim();
                          final userId = int.tryParse(rawUserId);
                          if (userId == null) {
                            if (ctx.mounted) {
                              Navigator.pop(ctx);
                            }
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('لا يوجد SAS ID صحيح للمشترك'),
                                ),
                              );
                            }
                            return;
                          }
                          try {
                            final settings = await SasSettings.forSubscriber(s);
                            final api = SasApiService(settings);
                            final transactionId = _newGuid();
                            final previousEnd = s.endDate;

                            await api
                                .extendUser(
                                  userId: userId,
                                  profileId: selectedProfileId!,
                                  method: selectedMethod,
                                  transactionId: transactionId,
                                )
                                .timeout(
                                  const Duration(seconds: 30),
                                  onTimeout: () =>
                                      throw Exception('انتهت مهلة طلب التمديد'),
                                );
                            await _recordSubscriberActivity(
                              s,
                              DailyTaskEvent.subscriberExtendedType,
                              'تم تمديد الاشتراك إلى ${nameOf(profiles.firstWhere((profile) => idOf(profile) == selectedProfileId, orElse: () => <String, dynamic>{}))} باستخدام ${selectedMethod == 'credit' ? 'رصيد المدير' : 'النقاط التشجيعية'}',
                            );
                            if (ctx.mounted) Navigator.pop(ctx);

                            // v091: لا ننتظر مزامنة جميع المشتركين بعد التمديد.
                            // نجلب المشترك نفسه فقط، ثم نحدّث الواجهة فوراً.
                            try {
                              SasSyncService.applyUserSnapshot(
                                s,
                                await api.fetchUser(userId),
                              );
                              // رسالة التمديد بدل «قرب الانتهاء» للتاريخ الجديد.
                              await ExtensionNotice.afterExtension(
                                s,
                                previousEnd: previousEnd,
                                waitForSend: false,
                              );
                              await AppStore.save();
                            } catch (_) {
                              // نجاح التمديد لا يُلغى إذا تعذر تحديث التفاصيل اللحظي.
                            }
                            if (mounted) setState(() {});

                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'تم تمديد المشترك في SAS بنجاح',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              );
                            }
                          } catch (e) {
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (mounted) {
                              final msg =
                                  e.toString().contains('الرصيد غير كافٍ')
                                  ? 'الرصيد غير كافٍ'
                                  : 'فشل التمديد في SAS: $e';
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    msg,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  duration: const Duration(seconds: 4),
                                ),
                              );
                            }
                          }
                        },
                  child: const Text('تمديد'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _changePackage(Subscriber s) async {
    if (_blockFormer(s)) return;
    final rawId = s.sasId.trim().isNotEmpty
        ? s.sasId.trim()
        : (s.sasData['id'] ?? s.sasData['user_id'] ?? '').toString().trim();
    final userId = int.tryParse(rawId);
    if (userId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا يوجد SAS ID صحيح للمشترك')),
      );
      return;
    }

    try {
      final settings = await SasSettings.forSubscriber(s);
      final api = SasApiService(settings);
      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );

      final profiles = await api.fetchProfiles().timeout(
        const Duration(seconds: 30),
      );
      if (mounted) Navigator.pop(context);
      if (!mounted) return;

      int? idOf(Map<String, dynamic> p) =>
          int.tryParse((p['id'] ?? p['profile_id'] ?? '').toString());
      String nameOf(Map<String, dynamic> p) =>
          (p['name'] ?? p['profile_name'] ?? 'بدون اسم').toString();
      final usable = profiles.where((p) => idOf(p) != null).toList();

      final selected = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Text('تغيير باقة ${s.name}'),
            content: SizedBox(
              width: 420,
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: usable.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final p = usable[i];
                  return ListTile(
                    leading: const Icon(Icons.speed_rounded),
                    title: Text(nameOf(p)),
                    subtitle: Text('ID: ${idOf(p)}'),
                    onTap: () => Navigator.pop(ctx, p),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
            ],
          ),
        ),
      );
      if (selected == null || !mounted) return;

      final profileId = idOf(selected)!;
      final profileName = nameOf(selected);
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('تأكيد تغيير الباقة'),
            content: Text('تغيير باقة ${s.name} إلى $profileName الآن؟'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('تغيير'),
              ),
            ],
          ),
        ),
      );
      if (ok != true || !mounted) return;

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );

      await api
          .changeUserProfile(
            userId: userId,
            profileId: profileId,
            changeType: 'immediate',
          )
          .timeout(const Duration(seconds: 30));

      try {
        final overview = await api.fetchUserOverview(userId);
        if (overview is Map) {
          s.sasData.addAll(Map<String, dynamic>.from(overview));
        }
      } catch (_) {}

      final previousPackage = s.packageDisplay;
      s.setPackageValue(profileName);
      await AppStore.save();
      if (previousPackage != s.packageDisplay) {
        await _recordSubscriberActivity(
          s,
          DailyTaskEvent.subscriberPackageChangedType,
          'تم تغيير الباقة من $previousPackage إلى ${s.packageDisplay}',
        );
      }
      if (mounted) Navigator.pop(context);
      if (!mounted) return;
      setState(() {});

      final isExpired = s.endDate.isBefore(DateTime.now()) || s.expired;
      if (isExpired) {
        final activate = await showDialog<bool>(
          context: context,
          builder: (ctx) => Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              title: const Text('تم تغيير الباقة بنجاح'),
              content: const Text(
                'المشترك منتهي الاشتراك. تغيير الباقة لا يفعّله تلقائياً.\nهل تريد تفعيله الآن؟',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('لاحقاً'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('تفعيل الآن'),
                ),
              ],
            ),
          ),
        );
        final activationPayment = activate == true && mounted
            ? await _confirmActivation(s)
            : null;
        if (activationPayment != null && mounted) {
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (_) => const Center(child: CircularProgressIndicator()),
          );

          final activationResponse = await api
              .activateUser(userId, cardPin: activationPayment.cardPin)
              .timeout(const Duration(seconds: 30));
          s.active = true;
          s.disabled = false;
          final activatedAt =
              SasSyncService.activationDateFromSas(activationResponse) ??
              DateTime.now();
          final recordedAt = DateTime.now();
          _setStartDateAsActivationDay(s, at: activatedAt);

          // جلب بيانات المشترك المحدثة من SAS
          dynamic userData;
          try {
            userData = await api
                .fetchUser(userId)
                .timeout(const Duration(seconds: 15));
          } catch (e) {
            debugPrint('Could not fetch user data: $e');
          }

          SasSyncService.applyUserSnapshot(s, userData);

          final activationAmount = _activationReceivedAmount(
            activationResponse,
          );
          final sale = await _recordActivationSale(
            s,
            payment: activationPayment,
            sasDeduction: activationAmount,
            at: recordedAt,
            note: 'تفعيل بعد تغيير الباقة',
          );
          await AppStore.save();
          await _recordActivationLedger(
            s,
            payment: activationPayment,
            sale: sale,
            at: recordedAt,
          );
          if (mounted) Navigator.pop(context);
          RenderWhatsAppService.dispatchInBackground(
            _sendActivationWhatsApp(s, paidAmount: sale.collected),
          );
          _refreshAfterActivation(api, s, userId);
          if (!mounted) return;
          if (mounted) {
            setState(() {});
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('تم تغيير الباقة وتفعيل المشترك في SAS بنجاح'),
              ),
            );
          }
        }
      } else {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم تغيير الباقة إلى $profileName بنجاح')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('فشل تغيير الباقة: $e')));
      }
    }
  }

  Future<void> _debt(
    Subscriber s, {
    bool autoOpenReceiptAfterSave = false,
  }) async {
    if (AppStore.rolloverMonthlyBalances()) {
      await AppStore.save();
      if (!mounted) return;
    }
    var dialogBillingMonthKey = s.billingMonthKey;
    final price = TextEditingController(text: s.price.toStringAsFixed(0));
    final paid = TextEditingController(text: s.paid.toStringAsFixed(0));
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Text('ديون ${s.name}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: price,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'مبلغ الاشتراك',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: paid,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => setLocal(() {}),
                  decoration: const InputDecoration(
                    labelText: 'واصل الشهر الحالي',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (s.carriedDebt > 0.0001)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'الدين المرحّل: ${moneyText(s.carriedDebt)} • إجمالي المتبقي: ${moneyText(s.remaining)}',
                      style: TextStyle(color: Colors.orange.shade800),
                    ),
                  ),
                const SizedBox(height: 8),
                Builder(
                  builder: (_) {
                    final priceAmount =
                        _parseAmount(price.text.trim()) ?? s.price;
                    final paidAmount = _parseAmount(paid.text.trim()) ?? s.paid;
                    final targetPaidAmount = (paidAmount).clamp(0, priceAmount);
                    final previewRemaining = (priceAmount - targetPaidAmount)
                        .clamp(0, double.infinity);
                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'مبلغ الاشتراك: ${priceAmount.toStringAsFixed(0)}',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'الواصل: ${targetPaidAmount.toStringAsFixed(0)}',
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'المتبقي: ${previewRemaining.toStringAsFixed(0)}',
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () async {
                  if (s.billingMonthKey != dialogBillingMonthKey) {
                    // بدأ شهر جديد أثناء فتح الحوار: رحّل ثم أكمل على الشهر
                    // الجديد بدل إسقاط العملية (القيم المُدخلة تنطبق على الشهر
                    // الحالي). يمنع ضياع التعديل عند تغيّر الشهر أثناء العمل.
                    if (AppStore.rolloverMonthlyBalances()) {
                      await AppStore.save();
                    }
                    s.rolloverToMonth(DateTime.now());
                    dialogBillingMonthKey = s.billingMonthKey;
                  }
                  final oldPrice = s.price;
                  final oldPaid = s.paid;
                  final oldRemaining = s.remaining;
                  final newPrice = _parseAmount(price.text.trim());
                  final newPaidAmount = _parseAmount(paid.text.trim());
                  if (newPrice == null || newPrice < 0) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('أدخل مبلغ اشتراك صحيح')),
                      );
                    }
                    return;
                  }
                  if (newPaidAmount == null ||
                      newPaidAmount < 0 ||
                      newPaidAmount > newPrice) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'يجب أن يكون الواصل بين صفر ومبلغ الاشتراك',
                          ),
                        ),
                      );
                    }
                    return;
                  }

                  final now = DateTime.now();
                  final adjustment = s.adjustDebtAmounts(
                    subscriptionAmount: newPrice,
                    paidAmount: newPaidAmount,
                    at: now,
                  );
                  final delta = adjustment.paymentDelta;
                  final addedDebt = adjustment.addedDebt;
                  final unpaidDebt = adjustment.unpaidAddedDebt;
                  final reducedDebt = adjustment.reducedDebt;
                  final subscriptionDelta = adjustment.subscriptionDelta;
                  if (delta.abs() <= 0.0001 &&
                      subscriptionDelta.abs() <= 0.0001) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('لا يوجد تعديل فعلي على الديون'),
                        ),
                      );
                    }
                    return;
                  }

                  InvoiceRecord? invoice;
                  if (delta > 0.0001) {
                    final receiptNumber = await AppStore.issueReceiptNumber(
                      persist: false,
                    );
                    invoice = s.registerInvoiceFromPayment(
                      receiptNumber: receiptNumber,
                      amount: delta,
                      at: now,
                      note: s.remaining <= 0.0001
                          ? 'تعديل تسديد كامل'
                          : 'تعديل تسديد جزئي',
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
                            ? 'تسديد كامل'
                            : 'تسديد جزئي',
                      ),
                      persist: false,
                    );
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

                  if (delta > 0.0001) s.paymentDate = fmt(now);
                  if (s.paid <= 0 && delta <= 0.0001) s.paymentDate = '';
                  if ((oldPrice - s.price).abs() > 0.0001 ||
                      (oldPaid - s.paid).abs() > 0.0001 ||
                      (oldRemaining - s.remaining).abs() > 0.0001) {
                    final operationDate = fmt(now);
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
                      note: 'تصحيح تخفيض الواصل',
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
                      note: 'إضافة مبلغ من شاشة ديون المشترك',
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

                  if (ctx.mounted) Navigator.pop(ctx);

                  if (autoOpenReceiptAfterSave && mounted) {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            ReceiptScreen(subscriber: s, invoice: invoice),
                      ),
                    );
                  }

                  if (mounted) {
                    setState(() {});
                    final syncWarning = AppStore.lastLedgerSyncError != null
                        ? ' | حُفظ محلياً وتعذّر تسجيل السجل المالي'
                        : AppStore.lastSaveSyncError == null
                        ? ''
                        : ' | حُفظ محلياً وتعذرت المزامنة';
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'تم الحفظ: الاشتراك ${newPrice.toStringAsFixed(0)} | الواصل ${oldPaid.toStringAsFixed(0)} -> ${s.paid.toStringAsFixed(0)} | '
                          'المتبقي ${oldRemaining.toStringAsFixed(0)} -> ${s.remaining.toStringAsFixed(0)}$syncWarning',
                        ),
                      ),
                    );
                  }
                },
                child: const Text('حفظ'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showColumnSelector() {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.view_column_rounded),
              SizedBox(width: 8),
              Text('إظهار/إخفاء الأعمدة'),
            ],
          ),
          content: StatefulBuilder(
            builder: (ctx, setLocal) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CheckboxListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 0),
                  controlAffinity: ListTileControlAffinity.trailing,
                  dense: true,
                  title: const Text('IP'),
                  subtitle: const Text('عرض عنوان IP للمشترك'),
                  value: _columnVisibility['ip'] == true,
                  onChanged: (v) {
                    setLocal(() => _columnVisibility['ip'] = v ?? false);
                    setState(() {});
                    _saveColumnPreferences();
                  },
                ),
                CheckboxListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 0),
                  controlAffinity: ListTileControlAffinity.trailing,
                  dense: true,
                  title: const Text('الأيام المتبقية'),
                  subtitle: const Text('عرض عدد الأيام المتبقية للاشتراك'),
                  value: _columnVisibility['remainingDays'] == true,
                  onChanged: (v) {
                    setLocal(
                      () => _columnVisibility['remainingDays'] = v ?? false,
                    );
                    setState(() {});
                    _saveColumnPreferences();
                  },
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
  }

  void _delete(Subscriber s) {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حذف المشترك'),
          content: Text('هل تريد حذف ${s.name}؟'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                try {
                  await AppStore.deleteSubscriber(s);
                  await _recordSubscriberActivity(
                    s,
                    DailyTaskEvent.subscriberDeletedType,
                    'تم حذف المشترك',
                  );
                  selected = null;
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) setState(() {});
                } catch (error) {
                  if (!ctx.mounted) return;
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(
                      content: Text('تعذر حذف المشترك من Firebase: $error'),
                    ),
                  );
                }
              },
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );
  }

  String _sasText(Subscriber s, List<String> keys, [String fallback = '—']) {
    for (final key in keys) {
      final v = s.sasData[key];
      if (v != null && v.toString().trim().isNotEmpty) {
        return v.toString().trim();
      }
    }
    return fallback;
  }

  Future<void> _showAdvancedSearch() async {
    final packages =
        AppStore.subscribers
            .map((e) => e.packageDisplay.trim())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final parents =
        AppStore.subscribers
            .map(_parentText)
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList()
          ..sort();

    var status = _advancedStatus;
    var package = packages.contains(_advancedPackage)
        ? _advancedPackage
        : 'الكل';
    var parent = parents.contains(_advancedParent) ? _advancedParent : 'الكل';
    var connection = _advancedConnection;
    var includeSubs = _includeSubUsers;
    final macC = TextEditingController(text: _advancedMac);
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.filter_alt_rounded),
                SizedBox(width: 8),
                Text('البحث المتقدم'),
              ],
            ),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: status,
                      decoration: _greenDropdownDecoration(
                        'الحالة',
                        Icons.info_rounded,
                      ),
                      dropdownColor: Theme.of(
                        context,
                      ).colorScheme.surfaceContainer,
                      iconEnabledColor: AppColors.emerald,
                      style: const TextStyle(
                        color: AppColors.emerald,
                        fontWeight: FontWeight.w600,
                      ),
                      items:
                          const [
                                'الكل',
                                'فعال',
                                'منتهي الصلاحية',
                                'معطل',
                                'ينتهي قريباً',
                                'خلال 3 أيام',
                                'ينتهي اشتراكهم اليوم',
                              ]
                              .map(
                                (e) =>
                                    DropdownMenuItem(value: e, child: Text(e)),
                              )
                              .toList(),
                      onChanged: (v) => setLocal(() => status = v ?? 'الكل'),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: connection,
                      decoration: _greenDropdownDecoration(
                        'الاتصال',
                        Icons.wifi_rounded,
                      ),
                      dropdownColor: Theme.of(
                        context,
                      ).colorScheme.surfaceContainer,
                      iconEnabledColor: AppColors.emerald,
                      style: const TextStyle(
                        color: AppColors.emerald,
                        fontWeight: FontWeight.w600,
                      ),
                      items: const ['الكل', 'متصل', 'غير متصل']
                          .map(
                            (e) => DropdownMenuItem(value: e, child: Text(e)),
                          )
                          .toList(),
                      onChanged: (v) =>
                          setLocal(() => connection = v ?? 'الكل'),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: package,
                      decoration: _greenDropdownDecoration(
                        'الباقة',
                        Icons.inventory_2_rounded,
                      ),
                      dropdownColor: Theme.of(
                        context,
                      ).colorScheme.surfaceContainer,
                      iconEnabledColor: AppColors.emerald,
                      style: const TextStyle(
                        color: AppColors.emerald,
                        fontWeight: FontWeight.w600,
                      ),
                      items: ['الكل', ...packages]
                          .map(
                            (e) => DropdownMenuItem(value: e, child: Text(e)),
                          )
                          .toList(),
                      onChanged: (v) => setLocal(() => package = v ?? 'الكل'),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: parent,
                      decoration: _greenDropdownDecoration(
                        'تابع إلى',
                        Icons.person_rounded,
                      ),
                      dropdownColor: Theme.of(
                        context,
                      ).colorScheme.surfaceContainer,
                      iconEnabledColor: AppColors.emerald,
                      style: const TextStyle(
                        color: AppColors.emerald,
                        fontWeight: FontWeight.w600,
                      ),
                      items: ['الكل', ...parents]
                          .map(
                            (e) => DropdownMenuItem(value: e, child: Text(e)),
                          )
                          .toList(),
                      onChanged: (v) => setLocal(() => parent = v ?? 'الكل'),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('المشتركين الفرعيين'),
                      subtitle: const Text(
                        'تضمين المشتركين الفرعيين في النتائج',
                      ),
                      value: includeSubs,
                      onChanged: (v) => setLocal(() => includeSubs = v),
                    ),
                    TextField(
                      controller: macC,
                      decoration: InputDecoration(
                        labelText: 'MAC Address',
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(Icons.router_rounded),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  setState(() {
                    _advancedStatus = 'الكل';
                    _advancedConnection = 'الكل';
                    _advancedPackage = 'الكل';
                    _advancedParent = 'الكل';
                    _includeSubUsers = true;
                    _advancedMac = '';
                    selected = null;
                    _filteredSubscribers = _buildFilteredSubscribers();
                  });
                  Navigator.pop(ctx);
                },
                child: const Text('مسح الفلاتر'),
              ),
              FilledButton.icon(
                onPressed: () {
                  setState(() {
                    _advancedStatus = status;
                    _advancedConnection = connection;
                    _advancedPackage = package;
                    _advancedParent = parent;
                    _includeSubUsers = includeSubs;
                    _advancedMac = macC.text.trim();
                    selected = null;
                    _filteredSubscribers = _buildFilteredSubscribers();
                  });
                  Navigator.pop(ctx);
                },
                icon: const Icon(Icons.search_rounded),
                label: const Text('بحث'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _matchesFilter(Subscriber s, String filter, DateTime now) {
    switch (filter) {
      case 'active':
        return s.isActive;
      case 'expired':
        return s.expired;
      case 'debts':
        return s.remaining > 0;
      case 'expiring3Days':
        if (s.disabled || s.expired) return false;
        return s.endsWithinDays(3, now);
      case 'online':
        return s.isOnline;
      case 'today':
        if (s.disabled || s.expired) return false;
        return s.endDate.year == now.year &&
            s.endDate.month == now.month &&
            s.endDate.day == now.day;
      default:
        return true;
    }
  }

  int _countOf(String filter) {
    final now = DateTime.now();
    return AppStore.subscribers
        .where((s) => _matchesFilter(s, filter, now))
        .length;
  }

  void _setFilter(String filter) {
    setState(() {
      _filter = filter;
      selected = null;
      _visibleCards = 50;
      _filteredSubscribers = _buildFilteredSubscribers();
    });
  }

  void _onBottomNavigation(int index) {
    switch (index) {
      case 0:
        Navigator.of(context).popUntil((route) => route.isFirst);
      case DashboardBottomBar.renewIndex:
        // تجديد: المشتركون الذين تقترب نهايتهم أولاً، والبحث يصل للباقين.
        _setFilter('expiring3Days');
      case 3:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const PurchasesHomeScreen()),
        );
      case DashboardBottomBar.moreIndex:
        Navigator.of(context).popUntil((route) => route.isFirst);
        DashboardMore.open?.call();
    }
  }

  String get _sortLabel => switch (_sortBy) {
    'date' => 'تاريخ الانتهاء',
    'debt' => 'الدين',
    'user' => 'اسم المستخدم',
    'package' => 'الباقة',
    'status' => 'الحالة',
    _ => 'الاسم',
  };

  Widget _filterChip(String value, String label) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final active = _filter == value;
    final ink = isDark ? const Color(0xFFE4EFEA) : AppColors.ink;
    final background = active
        ? (isDark ? AppColors.mint : AppColors.ink)
        : (isDark ? AppColors.darkSurface : Colors.white);
    return Material(
      color: background,
      shape: StadiumBorder(
        side: active
            ? BorderSide.none
            : BorderSide(
                color: isDark ? AppColors.darkLine : const Color(0xFFD5E0DB),
              ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => _setFilter(value),
        child: SizedBox(
          height: 36,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$label ',
                  style: TextStyle(
                    color: active
                        ? (isDark ? AppColors.emeraldNight : Colors.white)
                        : ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${_countOf(value)}',
                  style: TextStyle(
                    color: active
                        ? (isDark
                              ? AppColors.emeraldDeep
                              : const Color(0xFF7CF0C9))
                        : AppColors.inkSoft,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// رأس الشاشة: رجوع، العنوان، مزامنة ساس، ثم البحث داخل الرأس.
  Widget _screenHeader() {
    Widget glass(IconData icon, String tooltip, VoidCallback onTap) => Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );

    return AppHeaderBackground(
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SasAutoSyncBar(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      if (Navigator.of(context).canPop()) ...[
                        glass(
                          Icons.arrow_forward_rounded,
                          'رجوع',
                          () => Navigator.of(context).maybePop(),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Text(
                          pageTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppFonts.displayStyle(
                            size: 20,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      ValueListenableBuilder<bool>(
                        valueListenable: SasAutoSync.instance.running,
                        builder: (context, running, _) => glass(
                          running
                              ? Icons.hourglass_top_rounded
                              : Icons.sync_rounded,
                          'مزامنة ساس',
                          () async {
                            if (running) return;
                            await SasAutoSync.instance.trigger(force: true);
                            if (mounted) _reloadSubscribers();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _searchController,
                    style: const TextStyle(color: AppColors.ink),
                    onChanged: (v) {
                      q = v;
                      selected = null;
                      _visibleCards = 50;
                      _reloadSubscribers();
                    },
                    decoration: InputDecoration(
                      hintText: 'الاسم، الهاتف، اسم المستخدم أو IP',
                      fillColor: Colors.white,
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        color: AppColors.emerald,
                      ),
                      suffixIcon: q.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'مسح البحث',
                              onPressed: () {
                                q = '';
                                _searchController.clear();
                                selected = null;
                                _reloadSubscribers();
                              },
                              icon: const Icon(Icons.clear_rounded),
                            ),
                      contentPadding: const EdgeInsets.symmetric(vertical: 14),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: const BorderSide(
                          color: AppColors.mint,
                          width: 1.6,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _viewButton(bool cards, IconData icon, String tooltip, bool active) {
    const green = AppColors.emerald;
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      onPressed: () => setState(() {
        _cardView = cards;
        selected = null;
      }),
      style: IconButton.styleFrom(
        backgroundColor: active ? green : Colors.transparent,
        foregroundColor: active
            ? Colors.white
            : Theme.of(context).colorScheme.onSurfaceVariant,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      icon: Icon(icon, size: 20),
    );
  }

  Widget _listHeader({required bool useCards, required int shownCount}) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _filterChip('all', 'الكل'),
              _filterChip('active', 'الفعّالون'),
              _filterChip('online', 'أونلاين'),
              _filterChip('expired', 'المنتهون'),
              _filterChip('expiring3Days', 'خلال 3 أيام'),
              _filterChip('today', 'ينتهون اليوم'),
              _filterChip('debts', 'عليهم ديون'),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Flexible(
                flex: 3,
                child: PopupMenuButton<String>(
                  tooltip: 'ترتيب',
                  onSelected: _sort,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'name', child: Text('الاسم')),
                    PopupMenuItem(value: 'date', child: Text('تاريخ الانتهاء')),
                    PopupMenuItem(value: 'debt', child: Text('الدين')),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.outlineVariant),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            'ترتيب: $_sortLabel',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _sortAsc
                              ? Icons.arrow_upward_rounded
                              : Icons.arrow_downward_rounded,
                          size: 15,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.outlined(
                tooltip: 'تصفية متقدمة',
                visualDensity: VisualDensity.compact,
                onPressed: _showAdvancedSearch,
                icon: const Icon(Icons.filter_alt_rounded, size: 20),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: Text(
                  '$shownCount مشترك',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _viewButton(
                false,
                Icons.table_rows_rounded,
                'عرض الجدول',
                !useCards,
              ),
              const SizedBox(width: 4),
              _viewButton(
                true,
                Icons.view_agenda_rounded,
                'عرض البطاقات',
                useCards,
              ),
            ],
          ),
          if (!useCards) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: selected == null ? null : operations,
                    icon: const Icon(Icons.settings_rounded, size: 18),
                    label: const Text('عمليات سريعة'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _showColumnSelector,
                  icon: const Icon(Icons.view_column_rounded, size: 18),
                  label: const Text('المزيد'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _filteredSubscribers;
    final useCards = _cardView ?? MediaQuery.sizeOf(context).width < 520;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final greenSoft = const Color(0xFFE7F4EE);
    final dataSource = _SubscribersDataSource(
      context: context,
      data: data,
      selectedSubscriber: selected,
      onSelect: (s) => setState(() => selected = s),
      onNameTap: (s) async {
        setState(() => selected = s);
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => SubscriberDetailsScreen(
              subscriber: s,
              onEditDebt: (subscriber) => _debt(subscriber),
              onAddDebtAmount: (subscriber) => _debt(subscriber),
              onPartialDebtPayment: (subscriber) =>
                  recordPartialPayment(context, subscriber),
            ),
          ),
        );
        if (mounted) setState(() {});
      },
      onActionSelected: (s, action) async {
        switch (action) {
          case 'activate':
            await _activateSubscriber(s);
            break;
          case 'renew':
            _extend(s);
            break;
          case 'receipt':
            await Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ReceiptScreen(subscriber: s)),
            );
            break;
          case 'edit':
            final changed = await Navigator.push<bool>(
              context,
              MaterialPageRoute(
                builder: (_) => AddSubscriberScreen(subscriber: s),
              ),
            );
            if (changed == true && mounted) setState(() {});
            break;
          case 'add':
            await add();
            break;
          case 'change_package':
            await _changePackage(s);
            break;
          case 'disable':
            if (_blockFormer(s)) break;
            final rawId = s.sasId.trim().isNotEmpty
                ? s.sasId.trim()
                : (s.sasData['id'] ?? s.sasData['user_id'] ?? '')
                      .toString()
                      .trim();
            final userId = int.tryParse(rawId);
            if (userId == null) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('تعذر التعطيل: لا يوجد SAS ID صحيح للمشترك'),
                  ),
                );
              }
              break;
            }
            try {
              final settings = await SasSettings.forSubscriber(s);
              if (settings.username.trim().isEmpty ||
                  settings.password.isEmpty) {
                throw Exception('أكمل إعدادات ربط SAS أولاً');
              }
              final api = SasApiService(settings);
              await api
                  .disableUser(userId)
                  .timeout(
                    const Duration(seconds: 30),
                    onTimeout: () => throw Exception('انتهت مهلة طلب التعطيل'),
                  );
              s.disabled = true;
              s.active = false;
              await AppStore.save();
              await _recordSubscriberActivity(
                s,
                DailyTaskEvent.subscriberDisabledType,
                'تم تعطيل المشترك في SAS',
              );
              if (mounted) setState(() {});
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('فشل تعطيل المشترك في SAS: $e')),
                );
              }
            }
            break;
          case 'enable':
            if (_blockFormer(s)) break;
            final rawId = s.sasId.trim().isNotEmpty
                ? s.sasId.trim()
                : (s.sasData['id'] ?? s.sasData['user_id'] ?? '')
                      .toString()
                      .trim();
            final userId = int.tryParse(rawId);
            if (userId == null) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'تعذر إلغاء التعطيل: لا يوجد SAS ID صحيح للمشترك',
                    ),
                  ),
                );
              }
              break;
            }
            try {
              final settings = await SasSettings.forSubscriber(s);
              if (settings.username.trim().isEmpty ||
                  settings.password.isEmpty) {
                throw Exception('أكمل إعدادات ربط SAS أولاً');
              }
              final api = SasApiService(settings);
              await api
                  .enableUser(userId)
                  .timeout(
                    const Duration(seconds: 30),
                    onTimeout: () =>
                        throw Exception('انتهت مهلة طلب إلغاء التعطيل'),
                  );
              s.disabled = false;
              s.active = true;
              await AppStore.save();
              await _recordSubscriberActivity(
                s,
                DailyTaskEvent.subscriberEnabledType,
                'تم إلغاء تعطيل المشترك في SAS',
              );
              if (mounted) setState(() {});
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('فشل إلغاء التعطيل في SAS: $e')),
                );
              }
            }
            break;
          case 'debts':
            await _debt(s);
            break;
          case 'notifications':
            messageTemplates(s);
            break;
          case 'call':
            await phoneCall(s);
            break;
          case 'whatsapp':
            await whatsapp(s);
            break;
          case 'delete':
            _delete(s);
            break;
          case 'details':
            await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => SubscriberDetailsScreen(
                  subscriber: s,
                  onEditDebt: (subscriber) => _debt(subscriber),
                  onAddDebtAmount: (subscriber) => _debt(subscriber),
                  onPartialDebtPayment: (subscriber) =>
                      recordPartialPayment(context, subscriber),
                ),
              ),
            );
            if (mounted) setState(() {});
            break;
          default:
            break;
        }
      },
      columnVisibility: _columnVisibility,
    );

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        bottomNavigationBar: DashboardBottomBar(
          selectedIndex: DashboardBottomBar.subscribersIndex,
          onSelected: _onBottomNavigation,
        ),
        body: Scrollbar(
          controller: _verticalScrollController,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _verticalScrollController,
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              children: [
                _screenHeader(),
                _listHeader(useCards: useCards, shownCount: data.length),
                const SizedBox(height: 8),
                if (data.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.people_rounded,
                          size: 64,
                          color: Colors.grey.shade300,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          AppStore.subscribers.isEmpty
                              ? 'لا يوجد مشتركين مسجلين'
                              : 'لا توجد نتائج مطابقة للبحث أو التصفية',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(color: Colors.grey.shade600),
                        ),
                      ],
                    ),
                  )
                else if (useCards)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final s in data.take(_visibleCards))
                        _SubscriberCard(
                          subscriber: s,
                          selected: identical(selected, s),
                          onOpen: () => dataSource.onNameTap(s),
                          onActivate: () => _activateSubscriber(s),
                          onPay: () async {
                            await recordPartialPayment(context, s);
                            if (mounted) setState(() {});
                          },
                          onMore: () {
                            setState(() => selected = s);
                            operations();
                          },
                          onPickSas: () => _pickReferenceSas(s),
                        ),
                      if (data.length > _visibleCards)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          child: OutlinedButton(
                            onPressed: () =>
                                setState(() => _visibleCards += 50),
                            child: Text(
                              'عرض المزيد (${data.length - _visibleCards})',
                            ),
                          ),
                        ),
                    ],
                  )
                else
                  SizedBox(
                    width: double.infinity,
                    child: Card(
                      margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 2,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: Theme(
                          data: Theme.of(context).copyWith(
                            dataTableTheme: DataTableThemeData(
                              headingRowColor: WidgetStateProperty.all(
                                isDark
                                    ? AppColors.darkLine
                                    : greenSoft.withValues(alpha: 0.85),
                              ),
                              headingRowHeight: 56,
                              dataRowMinHeight: 64,
                              dataRowMaxHeight: 64,
                              dividerThickness: 1,
                              headingTextStyle: TextStyle(
                                color: isDark
                                    ? AppColors.mint
                                    : AppColors.emerald,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          child: PaginatedDataTable(
                            showCheckboxColumn: false,
                            horizontalMargin: 8,
                            columnSpacing: 8,
                            rowsPerPage: _rowsPerPage,
                            availableRowsPerPage: const [10, 50, 500],
                            onRowsPerPageChanged: (value) {
                              if (value != null) {
                                setState(() => _rowsPerPage = value);
                              }
                            },
                            sortColumnIndex: _sortColumnIndex,
                            sortAscending: _sortAsc,
                            columns: [
                              const DataColumn(
                                label: Text(
                                  'م',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(Icons.info_rounded, size: 18),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'الحالة',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (_sortBy == 'status')
                                      Icon(
                                        _sortAsc
                                            ? Icons.arrow_upward_rounded
                                            : Icons.arrow_downward_rounded,
                                        size: 14,
                                      ),
                                  ],
                                ),
                                onSort: (index, ascending) =>
                                    _sort('status', index),
                              ),
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(Icons.person_rounded, size: 18),
                                    const SizedBox(width: 6),
                                    const Text(
                                      'اسم المشترك',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (_sortBy == 'name')
                                      Icon(
                                        _sortAsc
                                            ? Icons.arrow_upward_rounded
                                            : Icons.arrow_downward_rounded,
                                        size: 14,
                                      ),
                                  ],
                                ),
                                onSort: (index, ascending) =>
                                    _sort('name', index),
                              ),
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(
                                      Icons.account_circle_rounded,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'اسم المستخدم',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (_sortBy == 'user')
                                      Icon(
                                        _sortAsc
                                            ? Icons.arrow_upward_rounded
                                            : Icons.arrow_downward_rounded,
                                        size: 14,
                                      ),
                                  ],
                                ),
                                onSort: (index, ascending) =>
                                    _sort('user', index),
                              ),
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(
                                      Icons.inventory_2_rounded,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'الباقة',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (_sortBy == 'package')
                                      Icon(
                                        _sortAsc
                                            ? Icons.arrow_upward_rounded
                                            : Icons.arrow_downward_rounded,
                                        size: 14,
                                      ),
                                  ],
                                ),
                                onSort: (index, ascending) =>
                                    _sort('package', index),
                              ),
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(Icons.event_rounded, size: 18),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'تاريخ الانتهاء',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (_sortBy == 'date')
                                      Icon(
                                        _sortAsc
                                            ? Icons.arrow_upward_rounded
                                            : Icons.arrow_downward_rounded,
                                        size: 14,
                                      ),
                                  ],
                                ),
                                onSort: (index, ascending) =>
                                    _sort('date', index),
                              ),
                              // Connection column removed
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(
                                      Icons.account_balance_wallet_rounded,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'الديون',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (_sortBy == 'debt')
                                      Icon(
                                        _sortAsc
                                            ? Icons.arrow_upward_rounded
                                            : Icons.arrow_downward_rounded,
                                        size: 14,
                                      ),
                                  ],
                                ),
                                onSort: (index, ascending) =>
                                    _sort('debt', index),
                              ),
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(
                                      Icons.language_rounded,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'IP',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              DataColumn(
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  textDirection: TextDirection.rtl,
                                  children: [
                                    const Icon(
                                      Icons.schedule_rounded,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'الأيام',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            source: dataSource,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SubscriberCard extends StatelessWidget {
  const _SubscriberCard({
    required this.subscriber,
    required this.selected,
    required this.onOpen,
    required this.onActivate,
    required this.onPay,
    required this.onMore,
    this.onPickSas,
  });

  static const _green = Color(0xFF1B8A4B);
  static const _amber = Color(0xFFE67E00);
  static const _red = Color(0xFFD32F2F);

  final Subscriber subscriber;
  final bool selected;
  final VoidCallback onOpen;
  final VoidCallback onActivate;
  final VoidCallback onPay;
  final VoidCallback onMore;
  final VoidCallback? onPickSas;

  (String, Color, IconData) get _status {
    final s = subscriber;
    if (s.isFormer) {
      return ('مشترك سابق', Colors.blueGrey, Icons.history_rounded);
    }
    if (s.awaitingActivation) {
      return ('غير مفعّل', Colors.blueGrey, Icons.hourglass_empty_rounded);
    }
    if (s.disabled) {
      return ('معطل', _amber, Icons.pause_circle_rounded);
    }
    if (s.expired) return ('منتهي', _red, Icons.cancel_rounded);
    if (s.endsWithinDays(3)) {
      return ('قرب الانتهاء', _amber, Icons.warning_amber_rounded);
    }
    if (s.isActive) return ('نشط', _green, Icons.check_circle_rounded);
    return ('غير فعال', Colors.blueGrey, Icons.radio_button_unchecked_rounded);
  }

  Widget _pill(String text, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  static final _arabicText = RegExp(r'[\u0600-\u06FF]');

  /// اليوزر والباقة لاتينيان غالباً، فيجب ألا يعيد السياق العربي ترتيب أجزائهما.
  TextDirection _textDirectionOf(String text) =>
      _arabicText.hasMatch(text) ? TextDirection.rtl : TextDirection.ltr;

  Future<void> _copyIp(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: subscriber.ip.trim()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('تم نسخ عنوان IP')));
  }

  /// نص الحالة بلغة التصميم: «فعّال · 12 يوماً»، «ينتهي اليوم»، «منتهٍ».
  String _statusText(Subscriber s) {
    final status = _status;
    if (status.$1 == 'منتهي') return 'منتهٍ';
    final now = DateTime.now();
    final days = DateTime(
      s.endDate.year,
      s.endDate.month,
      s.endDate.day,
    ).difference(DateTime(now.year, now.month, now.day)).inDays;
    if (status.$1 == 'قرب الانتهاء') {
      if (days <= 0) return 'ينتهي اليوم';
      if (days == 1) return 'ينتهي غداً';
      if (days == 2) return 'بقي يومان';
      return 'بقي $days أيام';
    }
    if (status.$1 == 'نشط') {
      if (days >= 11) return 'فعّال · $days يوماً';
      if (days >= 3) return 'فعّال · $days أيام';
      return 'فعّال';
    }
    return status.$1;
  }

  /// ألوان الحالة: خلفية الشارة ونصها وتدرج الصورة ولون شريط الأيام.
  (Color, Color, List<Color>, Color) get _palette {
    final label = _status.$1;
    if (label == 'منتهي') {
      return (
        const Color(0xFFFDE8E8),
        const Color(0xFF9E2A2A),
        const [Color(0xFFFF8E7A), Color(0xFFE0364B)],
        const Color(0xFFE0364B),
      );
    }
    if (label == 'قرب الانتهاء' || label == 'معطل') {
      return (
        const Color(0xFFFFF1DC),
        const Color(0xFF8A4F00),
        const [Color(0xFFFFC259), Color(0xFFF07A12)],
        const Color(0xFFF07A12),
      );
    }
    if (label == 'نشط') {
      return (
        const Color(0xFFE7F4EE),
        const Color(0xFF0B5C40),
        const [Color(0xFF2ED3A0), Color(0xFF0B7A5C)],
        const Color(0xFF0F9F74),
      );
    }
    return (
      const Color(0xFFEEF1F4),
      const Color(0xFF475569),
      const [Color(0xFFA7B4C2), Color(0xFF64748B)],
      const Color(0xFF94A3B8),
    );
  }

  /// حالة الاتصال نصاً ظاهراً: «متصل» بنقطة خضراء أو «غير متصل» بنقطة رمادية.
  Widget _connectionPill(BuildContext context, bool online) {
    final colors = Theme.of(context).colorScheme;
    final color = online ? const Color(0xFF16A34A) : colors.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: online ? const Color(0xFF22C55E) : const Color(0xFFB0BEC5),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          online ? 'متصل' : 'غير متصل',
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: online ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _metaPill(
    BuildContext context,
    String text,
    IconData icon, {
    Color? color,
  }) {
    final tone = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: tone),
        const SizedBox(width: 4),
        Text(
          text,
          textDirection: _textDirectionOf(text),
          style: TextStyle(
            color: tone,
            fontSize: 12,
            fontWeight: color == null ? null : FontWeight.w600,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = subscriber;
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasDebt = s.remaining > 0.0001;
    final hasIp = s.ip.trim().isNotEmpty;
    final palette = _palette;
    final title = s.name.trim().isEmpty ? s.user : s.name.trim();
    final initial = title.isEmpty ? 'م' : title.characters.first;
    final end =
        '${s.endDate.day.toString().padLeft(2, '0')}/${s.endDate.month.toString().padLeft(2, '0')}/${s.endDate.year}';
    final left = s.endDate.difference(DateTime.now()).inHours / 24;
    final progress = s.expired ? 0.02 : (left / 30).clamp(0.03, 1.0);
    final radius = BorderRadius.circular(20);
    final muted = colors.onSurfaceVariant;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface : Colors.white,
        borderRadius: radius,
        border: selected
            ? Border.all(color: AppColors.emerald, width: 1.6)
            : Border.all(
                color: isDark ? AppColors.darkLine : AppColors.cardLine,
              ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onOpen,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Tooltip(
                      message: s.isOnline ? 'متصل الآن' : 'غير متصل',
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 46,
                            height: 46,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                begin: Alignment.topRight,
                                end: Alignment.bottomLeft,
                                colors: palette.$3,
                              ),
                            ),
                            child: Text(
                              initial,
                              style: AppFonts.displayStyle(
                                size: 18,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          if (s.isOnline)
                            Positioned(
                              bottom: 0,
                              left: 0,
                              child: Container(
                                width: 13,
                                height: 13,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF22C55E),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: isDark
                                        ? AppColors.darkSurface
                                        : Colors.white,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textDirection: _textDirectionOf(title),
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          // اليوزر والباقة نصّان مستقلان كلٌّ باتجاهه، حتى لا
                          // ينقلب ترتيب يوزر لاتيني أو مختلط داخل سطر عربي.
                          Row(
                            children: [
                              Flexible(
                                flex: 3,
                                child: Text(
                                  s.user,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textDirection: _textDirectionOf(s.user),
                                  style: TextStyle(
                                    color: colors.onSurface,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (s.packageDisplay.trim().isNotEmpty) ...[
                                Text(
                                  ' · ',
                                  style: TextStyle(color: muted, fontSize: 12),
                                ),
                                Flexible(
                                  flex: 2,
                                  child: Text(
                                    s.packageDisplay,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textDirection: _textDirectionOf(
                                      s.packageDisplay,
                                    ),
                                    style: TextStyle(
                                      color: muted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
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
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? palette.$2.withValues(alpha: 0.28)
                                : palette.$1,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            _statusText(s),
                            style: TextStyle(
                              color: isDark
                                  ? Color.lerp(palette.$2, Colors.white, 0.6)
                                  : palette.$2,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        // الدين شارة مستقلة حمراء حتى لا يختفي مع طول السطر.
                        if (hasDebt)
                          Container(
                            key: ValueKey('debt-${s.subscriberId}'),
                            margin: const EdgeInsets.only(top: 5),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? AppColors.red.withValues(alpha: 0.22)
                                  : const Color(0xFFFDE8E8),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(
                              'دين ${moneyText(s.remaining)}',
                              style: TextStyle(
                                color: isDark
                                    ? const Color(0xFFFF8E9E)
                                    : AppColors.redInk,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: progress.toDouble(),
                    minHeight: 6,
                    color: palette.$4,
                    backgroundColor: isDark
                        ? AppColors.darkLine
                        : const Color(0xFFF1F4F2),
                  ),
                ),
                const SizedBox(height: 8),
                // سطر المعلومات بعرض البطاقة كاملاً، والأزرار في سطر مستقل تحته.
                Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _connectionPill(context, s.isOnline),
                    _metaPill(context, end, Icons.event_rounded),
                    // الموجود في أكثر من ساس: الضغط يختار الساس المرجع.
                    if (s.inSeveralSas)
                      InkWell(
                        key: ValueKey('pick-sas-${s.subscriberId}'),
                        onTap: onPickSas,
                        borderRadius: BorderRadius.circular(14),
                        child: _pill(
                          '${SasSettings.labelFor(s.sasAccount)} ▾ (${s.sasPresence.length} ساس)',
                          Icons.alt_route_rounded,
                          Colors.indigo,
                        ),
                      )
                    else if (s.sasAccount.isNotEmpty)
                      _metaPill(
                        context,
                        SasSettings.labelFor(s.sasAccount),
                        Icons.dns_rounded,
                      ),
                    if (hasIp)
                      InkWell(
                        onTap: () => _copyIp(context),
                        borderRadius: BorderRadius.circular(8),
                        child: Tooltip(
                          message: 'نسخ IP',
                          child: _metaPill(
                            context,
                            s.ip.trim(),
                            Icons.copy_rounded,
                            // المتصل: IP بالأزرق كما في البطاقة السابقة.
                            color: s.isOnline ? const Color(0xFF1E88E5) : null,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (hasDebt)
                      TextButton(
                        onPressed: onPay,
                        style: TextButton.styleFrom(
                          foregroundColor: isDark
                              ? const Color(0xFFFF8E9E)
                              : AppColors.redInk,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 36),
                        ),
                        child: const Text('تسديد'),
                      ),
                    const SizedBox(width: 4),
                    FilledButton.icon(
                      onPressed: onActivate,
                      // برق للتجديد ومثلث للتفعيل كما في البطاقة السابقة.
                      icon: Icon(
                        s.expired
                            ? Icons.play_arrow_rounded
                            : Icons.bolt_rounded,
                        size: 17,
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: s.expired
                            ? AppColors.emerald
                            : AppColors.blue,
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      label: Text(
                        s.expired ? 'تفعيل' : 'تجديد',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'عمليات سريعة',
                      visualDensity: VisualDensity.compact,
                      onPressed: onMore,
                      icon: const Icon(Icons.more_horiz_rounded),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SubscribersDataSource extends DataTableSource {
  _SubscribersDataSource({
    required this.context,
    required this.data,
    required this.selectedSubscriber,
    required this.onSelect,
    required this.onNameTap,
    required this.onActionSelected,
    required this.columnVisibility,
  });

  final BuildContext context;
  final List<Subscriber> data;
  final Subscriber? selectedSubscriber;
  final ValueChanged<Subscriber> onSelect;
  final Future<void> Function(Subscriber) onNameTap;
  final Future<void> Function(Subscriber, String) onActionSelected;
  final Map<String, bool> columnVisibility;

  String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  static Color _statusColor(Subscriber s) {
    // Disabled users keep the orange highlight.
    if (s.disabled) return Colors.orange;

    final online = s.isOnline;
    if (s.expired) {
      return online ? Colors.red : Colors.orange;
    }
    return online ? Colors.blue : Colors.green;
  }

  static String _statusLabel(Subscriber s) {
    if (s.disabled) return 'معطل';
    if (s.expired) return 'منتهي';
    if (s.isOnline) return 'متصل';
    if (s.isActive) return 'فعال';
    return 'غير فعال';
  }

  static IconData _statusIcon(Subscriber s) {
    if (s.disabled) return Icons.pause_circle_outline_rounded;
    if (s.expired) return Icons.event_busy_rounded;
    if (s.isOnline) return Icons.wifi_rounded;
    if (s.isActive) return Icons.check_circle_outline_rounded;
    return Icons.radio_button_unchecked_rounded;
  }

  @override
  DataRow? getRow(int index) {
    if (index >= data.length) return null;
    final s = data[index];
    // One-time debug: dump sasData for a specific subscriber to inspect online fields
    final selected = identical(selectedSubscriber, s);
    final remainingDays = s.endDate.difference(DateTime.now()).inHours / 24;
    final statusColor = _statusColor(s);
    final cells = [
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 48),
          child: Text('${index + 1}', textAlign: TextAlign.center),
        ),
      ),
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 110),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: statusColor.withValues(alpha: 0.35)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_statusIcon(s), size: 14, color: statusColor),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      _statusLabel(s),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      DataCell(
        InkWell(
          onTap: () async {
            onSelect(s);
            await onNameTap(s);
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Text(
              s.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: Colors.blue.shade700,
              ),
            ),
          ),
        ),
      ),
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: Text(s.user, overflow: TextOverflow.ellipsis),
        ),
      ),
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 160),
          child: Text(
            s.packageDisplay,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.blue.shade700,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 160),
          child: Text(_fmt(s.endDate), overflow: TextOverflow.ellipsis),
        ),
      ),
      DataCell(
        Tooltip(
          message: s.remaining > 0.0001
              ? 'اضغط لعرض أو تعديل ديون ${s.name}'
              : 'لا يوجد مبلغ متبقٍ على ${s.name}',
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () async => onActionSelected(s, 'debts'),
            child: Container(
              constraints: const BoxConstraints(minWidth: 96, maxWidth: 150),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: s.remaining > 0.0001
                    ? const Color(0xFFFFEBEE)
                    : const Color(0xFFE7F4EE),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: s.remaining > 0.0001
                      ? const Color(0xFFEF9A9A)
                      : const Color(0xFFA5D6A7),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    s.remaining > 0.0001
                        ? Icons.payments_rounded
                        : Icons.check_circle_outline_rounded,
                    size: 16,
                    color: s.remaining > 0.0001
                        ? const Color(0xFFC62828)
                        : AppColors.emerald,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      s.remaining > 0.0001 ? moneyText(s.remaining) : 'مسدد',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                        color: s.remaining > 0.0001
                            ? const Color(0xFFC62828)
                            : AppColors.emerald,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      // Connection column removed
      // عمود IP (دائماً)
      DataCell(
        columnVisibility['ip'] == true
            ? ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: InkWell(
                  onTap: () async {
                    final ip = s.ip.trim();
                    if (ip.isEmpty) return;
                    String url;
                    if (ip.contains(':') && !ip.startsWith('[')) {
                      url = 'http://[$ip]';
                    } else {
                      url = 'http://$ip';
                    }
                    final uri = Uri.parse(url);
                    try {
                      await launchUrl(
                        uri,
                        mode: LaunchMode.externalApplication,
                      );
                    } catch (_) {}
                  },
                  child: Tooltip(
                    message: s.isOnline ? 'متصل الآن' : 'آخر IP معروف',
                    child: Text(
                      s.ip.isEmpty ? '—' : s.ip,
                      style: TextStyle(
                        fontWeight: s.isOnline
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: s.isOnline
                            ? Colors.blue.shade700
                            : Colors.grey.shade500,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
      // عمود الأيام (دائماً)
      DataCell(
        columnVisibility['remainingDays'] == true
            ? ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: remainingDays < 0
                        ? Colors.red.withValues(alpha: 0.15)
                        : remainingDays < 7
                        ? Colors.orange.withValues(alpha: 0.15)
                        : Colors.green.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    s.expired ? 'منتهي' : remainingTimeText(s.endDate),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: remainingDays < 0
                          ? Colors.red
                          : remainingDays < 7
                          ? Colors.orange
                          : Colors.green,
                    ),
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    ];

    return DataRow(
      selected: selected,
      onSelectChanged: (_) => onSelect(s),
      cells: cells,
    );
  }

  @override
  int get rowCount => data.length;

  @override
  bool get isRowCountApproximate => false;

  @override
  int get selectedRowCount => 0;
}
