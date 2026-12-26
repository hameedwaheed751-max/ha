import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models.dart';
import 'agents_broadcast_screen.dart';
import '../services/agent_login_delete_client.dart';
import '../services/payment_request_service.dart';
import '../services/subscription_request_service.dart';
import '../services/trial_guard_service.dart';
import '../services/whatsapp_notification_dispatcher.dart';
import '../widgets/agent_whatsapp_button.dart';
import '../theme/app_design.dart';
import '../widgets/deleted_agent_login_button.dart';

enum _AdminAction {
  changePlan,
  extend,
  endSubscription,
  resetPassword,
  trialClaims,
  deleteAgent,
}

class SubscriptionRequestsAdminScreen extends StatefulWidget {
  const SubscriptionRequestsAdminScreen({super.key});

  @override
  State<SubscriptionRequestsAdminScreen> createState() =>
      _SubscriptionRequestsAdminScreenState();
}

class _SubscriptionRequestsAdminScreenState
    extends State<SubscriptionRequestsAdminScreen> {
  final TextEditingController _searchController = TextEditingController();
  late final Stream<List<SubscriptionRequestModel>> _requests =
      SubscriptionRequestService.watchRequests();
  final Map<String, Stream<SubscriptionEnd>> _subscriptionEnds = {};
  final Map<String, Future<AgentSubscriberCounts>> _subscriberCounts = {};
  String _searchQuery = '';
  bool _busy = false;

  /// وكلاء حُذفوا قبل حفظ طلباتهم، من بصماتهم؛ يُقرأ مرة.
  Future<List<SubscriptionRequestModel>>? _deletedFromClaims;

  /// ملف كل وكيل مباشرة، فيظهر رقمه أو اسمه بعد أن يعدّله.
  final Map<String, AgentProfile> _profiles = {};
  final Map<String, StreamSubscription<AgentProfile?>> _profileWatchers = {};

  void _watchProfile(SubscriptionRequestModel request) {
    final uid = request.uid;
    if (uid.isEmpty || request.isDeleted) return;
    if (_profileWatchers.containsKey(uid)) return;
    _profileWatchers[uid] = SubscriptionRequestService.watchAgentProfile(uid)
        .listen((profile) {
          if (!mounted) return;
          setState(() {
            if (profile == null) {
              _profiles.remove(uid);
            } else {
              _profiles[uid] = profile;
            }
          });
        }, onError: (_) {});
  }

  @override
  void dispose() {
    for (final watcher in _profileWatchers.values) {
      watcher.cancel();
    }
    _searchController.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  String _agentName(SubscriptionRequestModel request) {
    final fromRequest = '${request.firstName} ${request.lastName}'.trim();
    return _profiles[request.uid]?.nameOr(fromRequest) ?? fromRequest;
  }

  String _phone(SubscriptionRequestModel request) =>
      _profiles[request.uid]?.phoneOr(request.phone) ?? request.phone;

  String _email(SubscriptionRequestModel request) =>
      _profiles[request.uid]?.emailOr(request.email) ?? request.email;

  String _safeEventId(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  String _amountText(String amount) {
    final value = num.tryParse(amount);
    return value == null ? (amount.isEmpty ? '—' : amount) : moneyText(value);
  }

  String _dateText(DateTime? date) {
    if (date == null) return '—';
    final local = date.toLocal();
    return '${local.day.toString().padLeft(2, '0')}/${local.month.toString().padLeft(2, '0')}/${local.year}';
  }

  /// القرار حُفظ قبل هذه الخطوة، فلا يُعرض فشلها على أنه فشل القبول أو الرفض.
  Future<bool> _afterDecision({
    required DailyTaskEvent event,
    required String phone,
    required String text,
    required String eventType,
    required String idempotencyKey,
  }) async {
    try {
      AppStore.addDailyTaskEvent(event);
      final result = await WhatsAppNotificationDispatcher().sendText(
        to: phone,
        text: text,
        eventType: eventType,
        idempotencyKey: idempotencyKey,
      );
      return result.success;
    } catch (e) {
      debugPrint('Notification failed for $eventType: $e');
      return false;
    }
  }

  Future<void> _approve(SubscriptionRequestModel request) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final data = await SubscriptionRequestService.approveRequestById(
        requestId: request.requestId,
        requestData: request.toMap(),
        collectionPath: request.collectionPath,
      );
      final planLabel = (data['planLabel'] ?? '').toString();
      final endDate = DateTime.tryParse((data['endDate'] ?? '').toString());
      final notified = await _afterDecision(
        event: DailyTaskEvent(
          type: 'payment_approved',
          subscriberUser: _email(request),
          subscriberName: _agentName(request),
          at: DateTime.now(),
          note: 'تم قبول طلب الدفع - $planLabel',
        ),
        phone: _phone(request),
        text:
            'مرحباً ${_agentName(request)}،\n✅ تم قبول طلب الاشتراك بنجاح.\n📦 الباقة: $planLabel\n📅 ينتهي الاشتراك: ${_dateText(endDate)}\n\nشكراً لاختياركم خدمتنا.',
        eventType: 'payment_approved',
        idempotencyKey: 'payment_approved:${_safeEventId(request.requestId)}',
      );
      _showMessage(
        notified
            ? 'تم قبول الطلب بنجاح'
            : 'تم قبول الطلب وتفعيل الاشتراك، لكن تعذر إرسال رسالة واتساب للوكيل',
      );
    } catch (e) {
      _showMessage('فشل قبول الطلب: ${errorText(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reject(SubscriptionRequestModel request) async {
    if (_busy) return;
    final reasonController = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('سبب الرفض'),
          content: TextField(
            controller: reasonController,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText: 'اكتب سبب الرفض هنا',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, reasonController.text.trim()),
              child: const Text('تأكيد'),
            ),
          ],
        ),
      ),
    );
    reasonController.dispose();
    if (reason == null || !mounted) return;

    setState(() => _busy = true);
    try {
      await SubscriptionRequestService.rejectRequest(
        requestId: request.requestId,
        reason: reason,
        collectionPath: request.collectionPath,
      );
      final notified = await _afterDecision(
        event: DailyTaskEvent(
          type: 'payment_rejected',
          subscriberUser: _email(request),
          subscriberName: _agentName(request),
          at: DateTime.now(),
          note: reason,
        ),
        phone: _phone(request),
        text:
            'مرحباً ${_agentName(request)}،\n❌ تم رفض طلب الاشتراك.\nالسبب: $reason\n\nللاستفسار يرجى التواصل مع:\n🏢 ${AppStore.effectiveAgentName}\n\nشكراً لكم.',
        eventType: 'payment_rejected',
        idempotencyKey: 'payment_rejected:${_safeEventId(request.requestId)}',
      );
      _showMessage(
        notified
            ? 'تم رفض الطلب'
            : 'تم رفض الطلب، لكن تعذر إرسال رسالة واتساب للوكيل',
      );
    } catch (e) {
      _showMessage('فشل رفض الطلب: ${errorText(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteRequest(
    SubscriptionRequestModel request, {
    int olderCount = 0,
  }) async {
    final confirmed = await _confirm(
      title: 'حذف الطلب',
      content: [
        'سيُحذف هذا الطلب الخاص بـ ${_agentName(request)} نهائياً.',
        if (request.status == SubscriptionRequestService.approvedStatus)
          'يُمحى سجل هذا الدفع، ولا يتغير اشتراك الوكيل.',
        if (olderCount > 0) 'تبقى طلباته السابقة ($olderCount) في البطاقة.',
      ].join('\n'),
      confirmLabel: 'حذف',
    );
    if (!confirmed) return;
    await _runAction(() async {
      await SubscriptionRequestService.deleteRequest(
        requestId: request.requestId,
        collectionPath: request.collectionPath,
      );
      return 'تم حذف البطاقة';
    }, 'فشل حذف البطاقة');
  }

  Future<void> _runAction(
    Future<String> Function() action,
    String failurePrefix,
  ) async {
    try {
      _showMessage(await action());
    } catch (e) {
      _showMessage('$failurePrefix: ${errorText(e)}');
    }
  }

  Future<bool> _confirm({
    required String title,
    required String content,
    required String confirmLabel,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(title),
          content: Text(content),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
    return confirmed == true;
  }

  Future<void> _changePlan(SubscriptionRequestModel request) async {
    final current = PaymentPlanCatalog.normalize(request.selectedPlan);
    final plan = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SimpleDialog(
          title: const Text('تغيير الباقة'),
          children: [
            for (final option in PaymentPlanCatalog.supportedPlans)
              SimpleDialogOption(
                onPressed: option == current
                    ? null
                    : () => Navigator.of(ctx).pop(option),
                child: Text(
                  SubscriptionRequestService.planLabel(option) +
                      (option == current ? ' (الحالية)' : ''),
                ),
              ),
          ],
        ),
      ),
    );
    if (plan == null) return;
    await _runAction(() async {
      await PaymentRequestService.changeRequestPlan(
        requestId: request.requestId,
        plan: plan,
        collectionPath: request.collectionPath,
      );
      return 'تم تغيير الباقة إلى ${SubscriptionRequestService.planLabel(plan)}';
    }, 'فشل تغيير الباقة');
  }

  Future<void> _extend(SubscriptionRequestModel request) async {
    final daysController = TextEditingController(text: '30');
    final days = await showDialog<int>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تمديد الاشتراك'),
          content: TextField(
            controller: daysController,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'عدد الأيام',
              helperText: 'تُضاف بعد المدة المتبقية',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(int.tryParse(daysController.text)),
              child: const Text('تمديد'),
            ),
          ],
        ),
      ),
    );
    daysController.dispose();
    if (days == null) return;
    if (days < 1 || days > 3650) {
      _showMessage('أدخل عدد أيام بين 1 و3650');
      return;
    }
    await _runAction(() async {
      final end = await SubscriptionRequestService.extendSubscription(
        uid: request.uid,
        days: days,
      );
      return 'تم تمديد الاشتراك حتى ${_dateText(end)}';
    }, 'فشل التمديد');
  }

  Future<void> _endSubscription(SubscriptionRequestModel request) async {
    final confirmed = await _confirm(
      title: 'إنهاء الاشتراك',
      content:
          'سيُسجَّل خروج ${_agentName(request)} خلال أقل من دقيقة إذا كان متصلاً، ويمكنك إعادته بالتمديد.',
      confirmLabel: 'إنهاء الاشتراك',
    );
    if (!confirmed) return;
    await _runAction(() async {
      await SubscriptionRequestService.endSubscription(uid: request.uid);
      return 'تم إنهاء الاشتراك';
    }, 'فشل إنهاء الاشتراك');
  }

  Future<void> _resetPassword(SubscriptionRequestModel request) async {
    final confirmed = await _confirm(
      title: 'إعادة تعيين كلمة المرور',
      content:
          'سيصل إلى ${_email(request)} رابط يختار به الوكيل كلمة مرور جديدة.',
      confirmLabel: 'إرسال الرابط',
    );
    if (!confirmed) return;
    await _runAction(() async {
      await SubscriptionRequestService.sendPasswordReset(
        email: _email(request),
      );
      return 'تم إرسال رابط إعادة التعيين إلى ${_email(request)}';
    }, 'فشل إرسال الرابط');
  }

  void _onAdminAction(_AdminAction action, SubscriptionRequestModel request) {
    switch (action) {
      case _AdminAction.changePlan:
        _changePlan(request);
      case _AdminAction.extend:
        _extend(request);
      case _AdminAction.endSubscription:
        _endSubscription(request);
      case _AdminAction.resetPassword:
        _resetPassword(request);
      case _AdminAction.trialClaims:
        _showTrialClaims(request);
      case _AdminAction.deleteAgent:
        _deleteAgent(request);
    }
  }

  Future<void> _deleteAgent(SubscriptionRequestModel request) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _DeleteAgentDialog(agentName: _agentName(request)),
    );
    if (confirmed != true || !mounted) return;
    await _runAction(() async {
      final result = await SubscriptionRequestService.deleteAgentCompletely(
        request.uid,
      );
      _subscriberCounts.remove(request.uid);
      _subscriptionEnds.remove(request.uid);
      final receipts = result.receipts == 0
          ? ''
          : '، وصور الإيصالات ${result.receiptsDeleted} من ${result.receipts}';
      // بعد البيانات، لأن الخادم يرفض حذف حساب دخول وكيل ما زالت بياناته موجودة.
      final login = await AgentLoginDeleteClient().deleteLogin(request.uid);
      final loginNote = login == AgentLoginDeleteOutcome.deleted
          ? '، وحُذف حساب الدخول فيستطيع الاشتراك من جديد بأي كلمة مرور'
          : '. تعذر حذف حساب الدخول، فيشترك من جديد بكلمة مروره القديمة';
      return 'تم حذف بيانات ${_agentName(request)} وطلباته (${result.requests})$receipts$loginNote';
    }, 'فشل حذف الوكيل');
  }

  Future<void> _showTrialClaims(SubscriptionRequestModel request) =>
      showDialog<void>(
        context: context,
        builder: (_) => _TrialClaimsDialog(
          agentName: _agentName(request),
          uid: request.uid,
          phone: _phone(request),
        ),
      );

  List<PopupMenuEntry<_AdminAction>> _adminActions(
    SubscriptionRequestModel request,
    bool canReview,
  ) {
    if (request.isDeleted) {
      return [
        if (request.uid.isNotEmpty)
          const PopupMenuItem(
            value: _AdminAction.trialClaims,
            child: Text('بصمات الباقة المجانية'),
          ),
      ];
    }
    final approved =
        request.status == SubscriptionRequestService.approvedStatus;
    final hasAgent = request.uid.isNotEmpty;
    return [
      if (canReview || (approved && hasAgent))
        const PopupMenuItem(
          value: _AdminAction.changePlan,
          child: Text('تغيير الباقة'),
        ),
      if (approved && hasAgent) ...const [
        PopupMenuItem(
          value: _AdminAction.extend,
          child: Text('تمديد الاشتراك'),
        ),
        PopupMenuItem(
          value: _AdminAction.endSubscription,
          child: Text('إنهاء الاشتراك'),
        ),
      ],
      if (_email(request).isNotEmpty)
        const PopupMenuItem(
          value: _AdminAction.resetPassword,
          child: Text('إعادة تعيين كلمة المرور'),
        ),
      if (hasAgent)
        const PopupMenuItem(
          value: _AdminAction.trialClaims,
          child: Text('بصمات الباقة المجانية'),
        ),
      if (hasAgent) ...[
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _AdminAction.deleteAgent,
          child: Text(
            'حذف الوكيل وبياناته نهائياً',
            style: TextStyle(color: Color(0xFFC62828)),
          ),
        ),
      ],
    ];
  }

  Future<void> _showReceipt(String url) => showDialog<void>(
    context: context,
    builder: (ctx) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('صورة الإيصال'),
        content: SizedBox(
          width: 360,
          child: InteractiveViewer(
            child: Image.network(
              url,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const _ReceiptUnavailable(),
            ),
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

  bool _isOpen(AgentRequests agent) =>
      agent.current.status == SubscriptionRequestService.pendingStatus ||
      agent.current.status == SubscriptionRequestService.reviewingStatus;

  bool _canDelete(SubscriptionRequestModel request) =>
      request.collectionPath == SubscriptionRequestService.collectionName &&
      SubscriptionRequestService.canDelete({
        'status': request.status,
        'reviewedAt': request.reviewedAt,
      });

  /// يعيد قراءة تاريخ الانتهاء بعد فشل التحميل.
  void _retrySubscriptionEnd(String uid) =>
      setState(() => _subscriptionEnds.remove(uid));

  Widget _subscriptionEnd(String uid) => StreamBuilder<SubscriptionEnd>(
    stream: _subscriptionEnds.putIfAbsent(
      uid,
      () => SubscriptionRequestService.watchSubscriptionEnd(uid),
    ),
    builder: (context, snapshot) {
      final status = snapshot.data?.status;
      if (snapshot.hasError || status == SubscriptionEndStatus.unreadable) {
        return InkWell(
          key: ValueKey('retry-end-$uid'),
          onTap: () => _retrySubscriptionEnd(uid),
          child: const Text(
            'تعذّر تحميل تاريخ الانتهاء (اضغط للإعادة)',
            style: TextStyle(
              color: AppColors.orangeInk,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      }
      if (snapshot.connectionState == ConnectionState.waiting) {
        return const Text('تاريخ الانتهاء: …');
      }
      final end = snapshot.data?.end;
      if (end == null) return const Text('لا يوجد اشتراك مفعّل');
      final ended = !end.isAfter(DateTime.now());
      return Text(
        '${ended ? 'انتهى الاشتراك' : 'ينتهي الاشتراك'}: ${_dateText(end)}',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: ended ? const Color(0xFFC62828) : AppColors.emerald,
        ),
      );
    },
  );

  /// مشتركو الساس المزامنون في حساب الوكيل: صفر يعني أنه لم يربط ساسه
  /// أو لا يستخدم التطبيق فعلياً.
  Widget _subscriberCount(String uid) => FutureBuilder<AgentSubscriberCounts>(
    future: _subscriberCounts.putIfAbsent(
      uid,
      () => SubscriptionRequestService.fetchAgentSubscriberCounts(uid),
    ),
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Text('مشتركو الساس: …');
      }
      if (snapshot.hasError) {
        return InkWell(
          onTap: () => setState(() => _subscriberCounts.remove(uid)),
          child: const Text('مشتركو الساس: تعذرت القراءة (اضغط للإعادة)'),
        );
      }
      final counts = snapshot.data;
      if (counts == null) return const Text('مشتركو الساس: —');
      final synced = counts.synced;
      final using = synced > 0;
      // تفصيل حسب المزوّد: يظهر فقط للمزوّدات التي لها مشتركون، وفقط إذا
      // كان هناك أكثر من مزوّد واحد (وإلا فالرقم الموحّد يكفي).
      final parts = <String>[
        if (counts.sas > 0) 'RADIUS ${counts.sas}',
        if (counts.ftth > 0) 'FTTH ${counts.ftth}',
        if (counts.earthlink > 0) 'إيرثلنك ${counts.earthlink}',
        if (counts.fiberx > 0) 'فايبر اكس ${counts.fiberx}',
      ];
      final breakdown = parts.length > 1 ? ' [${parts.join('، ')}]' : '';
      return Text(
        'مشتركو الساس: $synced$breakdown'
        '${counts.total > synced ? ' (من ${counts.total} في التطبيق)' : ''}'
        '${using ? '' : ' — لم يزامن ساسه'}',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: using ? const Color(0xFF2468A2) : const Color(0xFFE65100),
        ),
      );
    },
  );

  Widget _olderRequests(List<SubscriptionRequestModel> older) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text('الطلبات السابقة (${older.length})'),
    children: [
      for (final request in older)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            '${SubscriptionRequestService.planLabelFor(request.selectedPlan)} • ${_statusLabel(request.status)}',
          ),
          subtitle: Text(
            '${_dateText(request.createdAt)} • ${_amountText(request.amount)}'
            '${request.transferNumber.isEmpty ? '' : ' • تحويل ${request.transferNumber}'}',
          ),
          trailing: _canDelete(request)
              ? IconButton(
                  tooltip: 'حذف الطلب',
                  onPressed: () => _deleteRequest(request),
                  icon: const Icon(
                    Icons.delete_rounded,
                    color: Color(0xFFC62828),
                  ),
                )
              : null,
        ),
    ],
  );

  bool _matchesSearch(AgentRequests agent) {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    final request = agent.current;
    return [
      _agentName(request),
      _phone(request),
      _email(request),
      request.requestId,
      request.selectedPlan,
      SubscriptionRequestService.planLabelFor(request.selectedPlan),
    ].join(' | ').toLowerCase().contains(q);
  }

  Widget _requestList(List<AgentRequests> agents, String emptyText) {
    if (agents.isEmpty) return Center(child: Text(emptyText));
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: agents.length,
      itemBuilder: (context, index) => _requestCard(agents[index]),
    );
  }

  Widget _requestCard(AgentRequests agent) {
    final request = agent.current;
    _watchProfile(request);
    final status = request.status;
    final canReview = SubscriptionRequestService.isOpenForReview({
      'status': status,
      'reviewedAt': request.reviewedAt,
    });
    final createdAt = request.createdAt;
    final createdLocal = createdAt?.toLocal();
    final createdText = createdLocal == null
        ? '—'
        : '${_dateText(createdLocal)} ${createdLocal.hour.toString().padLeft(2, '0')}:${createdLocal.minute.toString().padLeft(2, '0')}';
    final isFree = SubscriptionRequestService.isTrialPlan(request.selectedPlan);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _agentName(request).isEmpty
                        ? 'وكيل بدون اسم'
                        : _agentName(request),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: _statusColor(status),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    request.isDeleted ? 'محذوف' : _statusLabel(status),
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
                PopupMenuButton<_AdminAction>(
                  tooltip: 'إدارة الوكيل',
                  onSelected: (action) => _onAdminAction(action, request),
                  itemBuilder: (_) => _adminActions(request, canReview),
                ),
                if (_canDelete(request))
                  IconButton(
                    tooltip: 'حذف البطاقة',
                    onPressed: () =>
                        _deleteRequest(request, olderCount: agent.older.length),
                    icon: const Icon(
                      Icons.delete_rounded,
                      color: Color(0xFFC62828),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (request.uid.isNotEmpty && !request.isDeleted)
              _subscriptionEnd(request.uid),
            if (request.uid.isNotEmpty && !request.isDeleted)
              _subscriberCount(request.uid),
            if (request.isDeleted)
              Text(
                request.deletedAt == null
                    ? 'وكيل محذوف'
                    : 'حُذف الوكيل: ${_dateText(request.deletedAt)}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: Color(0xFFC62828),
                ),
              ),
            if (request.deletedSas.isNotEmpty)
              Text('الساس: ${request.deletedSas}'),
            if (request.isDeleted && request.uid.isNotEmpty)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: DeletedAgentLoginButton(uid: request.uid),
              ),
            Text(
              'الباقة: ${SubscriptionRequestService.planLabelFor(request.selectedPlan)}',
            ),
            Text('السعر: ${_amountText(request.amount)}'),
            Row(
              children: [
                Flexible(
                  child: Text(
                    'الهاتف: ${_phone(request).isEmpty ? '—' : _phone(request)}',
                  ),
                ),
                if (_phone(request).isNotEmpty)
                  AgentWhatsappButton(phone: _phone(request)),
              ],
            ),
            Text('البريد: ${_email(request).isEmpty ? '—' : _email(request)}'),
            Text(
              'رقم التحويل: ${request.transferNumber.isEmpty ? '—' : request.transferNumber}',
            ),
            Text('تاريخ الإرسال: $createdText'),
            if (request.isRenewal) const Text('النوع: تجديد'),
            if (request.source == 'trial') const Text('النوع: تجربة مجانية'),
            if (request.rejectionReason.isNotEmpty)
              Text('سبب الرفض: ${request.rejectionReason}'),
            if (canReview &&
                !isFree &&
                PaymentRequestService.receiptUploadsEnabled &&
                request.receiptImageUrl.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'لا يوجد وصل، تأكد من التحويل قبل القبول',
                  style: TextStyle(
                    color: Color(0xFFC62828),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            if (request.receiptImageUrl.isNotEmpty) ...[
              const SizedBox(height: 10),
              InkWell(
                onTap: () => _showReceipt(request.receiptImageUrl),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.network(
                    request.receiptImageUrl,
                    height: 180,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const _ReceiptUnavailable(),
                  ),
                ),
              ),
            ],
            if (canReview) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy || request.uid.isEmpty
                          ? null
                          : () => _approve(request),
                      icon: const Icon(Icons.check_circle_rounded),
                      label: const Text('قبول'),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.emerald,
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : () => _reject(request),
                      icon: const Icon(Icons.cancel_rounded),
                      label: const Text('رفض'),
                    ),
                  ),
                ],
              ),
            ],
            if (agent.older.isNotEmpty) _olderRequests(agent.older),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: DefaultTabController(
        length: 3,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('طلبات الاشتراك'),
            centerTitle: true,
            actions: [
              IconButton(
                key: const ValueKey('open-agents-broadcast'),
                tooltip: 'رسالة عامة للوكلاء',
                icon: const Icon(Icons.campaign_rounded),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AgentsBroadcastScreen(),
                  ),
                ),
              ),
            ],
          ),
          body: StreamBuilder<List<SubscriptionRequestModel>>(
            stream: _requests,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(child: Text('خطأ: ${snapshot.error}'));
              }

              final agents = SubscriptionRequestService.groupByAgent(
                snapshot.data ?? const [],
              ).where(_matchesSearch).toList();
              final open = agents.where(_isOpen).toList();
              final approved = agents
                  .where(
                    (agent) =>
                        agent.current.status ==
                        SubscriptionRequestService.approvedStatus,
                  )
                  .toList();
              final rejected = agents
                  .where(
                    (agent) =>
                        agent.current.status ==
                        SubscriptionRequestService.rejectedStatus,
                  )
                  .toList();
              final knownUids = <String>{
                for (final request
                    in snapshot.data ?? const <SubscriptionRequestModel>[])
                  if (request.uid.isNotEmpty) request.uid,
              };
              _deletedFromClaims ??=
                  SubscriptionRequestService.loadDeletedAgentCards(knownUids);

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: TextField(
                      controller: _searchController,
                      onChanged: (value) =>
                          setState(() => _searchQuery = value),
                      decoration: InputDecoration(
                        labelText: 'بحث بالاسم أو الهاتف أو البريد أو الباقة',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _searchQuery.isEmpty
                            ? null
                            : IconButton(
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _searchQuery = '');
                                },
                                icon: const Icon(Icons.clear_rounded),
                              ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  TabBar(
                    tabs: [
                      Tab(text: 'معلق (${open.length})'),
                      Tab(text: 'مقبول (${approved.length})'),
                      Tab(text: 'مرفوض (${rejected.length})'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _requestList(open, 'لا توجد طلبات معلقة'),
                        _requestList(approved, 'لا توجد طلبات مقبولة'),
                        FutureBuilder<List<SubscriptionRequestModel>>(
                          future: _deletedFromClaims,
                          builder: (context, deleted) {
                            final restored = [
                              for (final card
                                  in deleted.data ??
                                      const <SubscriptionRequestModel>[])
                                if (!knownUids.contains(card.uid))
                                  AgentRequests(current: card, older: const []),
                            ].where(_matchesSearch);
                            return _requestList([
                              ...rejected,
                              ...restored,
                            ], 'لا توجد طلبات مرفوضة');
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  String _statusLabel(String status) => switch (status) {
    SubscriptionRequestService.approvedStatus => 'مقبول',
    SubscriptionRequestService.rejectedStatus => 'مرفوض',
    SubscriptionRequestService.reviewingStatus => 'قيد القبول',
    _ => 'معلق',
  };

  Color _statusColor(String status) {
    switch (status) {
      case 'approved':
        return AppColors.emerald;
      case 'rejected':
        return const Color(0xFFC62828);
      default:
        return const Color(0xFF1565C0);
    }
  }
}

/// بصمات الوكيل مع من يملك رقمه وساسه، وحذف أي منها لتحريرها.
class _TrialClaimsDialog extends StatefulWidget {
  const _TrialClaimsDialog({
    required this.agentName,
    required this.uid,
    required this.phone,
  });

  final String agentName;
  final String uid;
  final String phone;

  @override
  State<_TrialClaimsDialog> createState() => _TrialClaimsDialogState();
}

class _TrialClaimsDialogState extends State<_TrialClaimsDialog> {
  late Future<List<TrialClaimEntry>> _claims = _load();
  final Set<String> _deleting = {};

  /// رفض القواعد أو غياب الفهرس يعني أن قواعد البصمات لم تُنشر بعد.
  String _claimsError(Object error) {
    final text = error.toString().toLowerCase();
    if (text.contains('permission') || text.contains('index')) {
      return 'قواعد البصمات غير منشورة في Firebase بعد، فلا يمكن قراءتها. '
          'تعمل بعد نشر القواعد مع الإصدار القادم.';
    }
    return 'تعذر قراءة البصمات: ${errorText(error)}';
  }

  Future<List<TrialClaimEntry>> _load() =>
      TrialGuardService.claimsForAgent(uid: widget.uid, phone: widget.phone);

  String _date(DateTime? at) {
    if (at == null) return '—';
    final d = at.toLocal();
    return '${d.day.toString().padLeft(2, '0')}/'
        '${d.month.toString().padLeft(2, '0')}/${d.year}';
  }

  Future<void> _delete(TrialClaimEntry entry) async {
    final mine = entry.ownerUid == widget.uid;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حذف البصمة'),
          content: Text(
            mine
                ? 'تُحرَّر بصمة ${entry.kindLabel} من هذا الحساب، ويسجلها أول '
                      'حساب يستخدمها بعد ذلك.'
                : 'البصمة مسجلة لحساب آخر'
                      '${entry.ownerEmail.isEmpty ? '' : ' (${entry.ownerEmail})'}. '
                      'بعد حذفها يستطيع ${widget.agentName} استخدامها.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    final key = '${entry.kind}/${entry.hash}';
    setState(() => _deleting.add(key));
    try {
      await TrialGuardService.deleteClaim(entry);
      if (!mounted) return;
      setState(() => _claims = _load());
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تم حذف البصمة')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تعذر حذف البصمة: ${errorText(e)}')),
      );
    } finally {
      if (mounted) setState(() => _deleting.remove(key));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text('بصمات ${widget.agentName}'),
        content: SizedBox(
          width: 440,
          child: FutureBuilder<List<TrialClaimEntry>>(
            future: _claims,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const SizedBox(
                  height: 120,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snapshot.hasError) {
                return Text(
                  _claimsError(snapshot.error!),
                  style: TextStyle(color: colors.error),
                );
              }
              final claims = snapshot.data ?? const [];
              if (claims.isEmpty) {
                return const Text(
                  'لا توجد بصمات لهذا الوكيل، ولا لرقمه أو ساسه.',
                );
              }
              return ListView.separated(
                shrinkWrap: true,
                itemCount: claims.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final entry = claims[index];
                  final mine = entry.ownerUid == widget.uid;
                  final key = '${entry.kind}/${entry.hash}';
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      entry.kind == TrialGuardService.phonesKind
                          ? Icons.phone_android_rounded
                          : Icons.dns_rounded,
                    ),
                    title: Text(
                      entry.label.isEmpty
                          ? entry.kindLabel
                          : '${entry.kindLabel}: ${entry.label}',
                    ),
                    subtitle: Text(
                      mine
                          ? 'مسجلة لهذا الحساب — ${_date(entry.at)}'
                          : 'مسجلة لحساب آخر: '
                                '${entry.ownerEmail.isEmpty ? entry.ownerUid : entry.ownerEmail}'
                                ' — ${_date(entry.at)}',
                      style: TextStyle(
                        color: mine ? colors.onSurfaceVariant : colors.error,
                      ),
                    ),
                    trailing: _deleting.contains(key)
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : IconButton(
                            tooltip: 'حذف البصمة',
                            icon: const Icon(
                              Icons.delete_rounded,
                              color: Colors.red,
                            ),
                            onPressed: () => _delete(entry),
                          ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }
}

/// بدل الخطأ الأحمر حين تُحذف صورة الإيصال أو يتعذر تحميلها.
class _ReceiptUnavailable extends StatelessWidget {
  const _ReceiptUnavailable();

  @override
  Widget build(BuildContext context) => Container(
    height: 120,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(14),
    ),
    child: const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.broken_image_rounded, size: 32),
        SizedBox(height: 6),
        Text('تعذر تحميل صورة الإيصال'),
      ],
    ),
  );
}

/// تأكيد الحذف النهائي: يجب كتابة كلمة "حذف" قبل تفعيل الزر.
class _DeleteAgentDialog extends StatefulWidget {
  const _DeleteAgentDialog({required this.agentName});

  final String agentName;

  @override
  State<_DeleteAgentDialog> createState() => _DeleteAgentDialogState();
}

class _DeleteAgentDialogState extends State<_DeleteAgentDialog> {
  static const _word = 'حذف';
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _controller.text.trim() == _word;
    const red = Color(0xFFC62828);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('حذف الوكيل نهائياً'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'سيُحذف من Firebase كل ما يخص '
                '${widget.agentName.isEmpty ? 'هذا الوكيل' : widget.agentName}:',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                '• الملف الشخصي والاشتراك\n'
                '• المشتركون والديون والتقارير والمهام\n'
                '• إعدادات الساس وFTTH\n'
                '• كل طلبات اشتراكه وصور إيصالاتها\n'
                '• حساب الدخول (البريد وكلمة المرور)، فيستطيع الاشتراك من جديد '
                'بالبريد نفسه وبأي كلمة مرور',
              ),
              const SizedBox(height: 8),
              const Text(
                'يبقى: بصمات الباقة المجانية (حتى لا يعود بتجربة جديدة).',
              ),
              const SizedBox(height: 8),
              const Text(
                'لا يمكن التراجع عن هذا الحذف.',
                style: TextStyle(color: red, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'اكتب "$_word" للتأكيد',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: red),
            onPressed: ready ? () => Navigator.pop(context, true) : null,
            child: const Text('حذف نهائي'),
          ),
        ],
      ),
    );
  }
}
