import 'package:flutter/material.dart';

import '../models.dart';
import '../sas_api_service.dart';
import '../services/managers_overview.dart';
import '../services/sas_wallets.dart';
import '../theme/app_design.dart';
import 'subscriber_details_screen.dart';

/// الوكلاء (المدراء الفرعيون) تحت حساب الساس، وعند الضغط على وكيل تظهر
/// قائمة مشتركيه. العدّ من بيانات المزامنة، والرصيد يُقرأ من الساس.
class ManagersScreen extends StatefulWidget {
  const ManagersScreen({
    super.key,
    this.loadManagers,
    this.loadOwnBalance,
    this.subscribers,
  });

  /// للاختبار: بدل طلب index/manager من كل ساس مربوط.
  final Future<List<SasSubManager>> Function()? loadManagers;

  /// للاختبار: بدل رصيد الحساب نفسه من الساس.
  final Future<double?> Function()? loadOwnBalance;

  /// للاختبار: بدل مشتركي التطبيق.
  final List<Subscriber> Function()? subscribers;

  /// رصيد الحساب نفسه (مجموع الساسات المربوطة) كما في لوحة التطبيق.
  static Future<double?> fetchOwnBalance() async =>
      (await SasWallets.load()).totalBalance;

  static Future<List<SasSubManager>> fetchFromSas() async {
    final result = <SasSubManager>[];
    Object? lastError;
    var read = 0;
    for (final settings in await SasSettings.loadAll()) {
      if (settings.serverUrl.trim().isEmpty) continue;
      try {
        result.addAll(
          await SasApiService(
            settings,
          ).fetchSubManagers().timeout(const Duration(seconds: 25)),
        );
        read++;
      } catch (e) {
        lastError = e;
      }
    }
    if (read == 0 && lastError != null) throw lastError;
    return result;
  }

  @override
  State<ManagersScreen> createState() => _ManagersScreenState();
}

class _ManagersScreenState extends State<ManagersScreen> {
  late Future<List<SasSubManager>> _future = _load();
  double? _ownBalance;

  @override
  void initState() {
    super.initState();
    _loadBalance();
  }

  Future<void> _loadBalance() async {
    try {
      final balance =
          await (widget.loadOwnBalance ?? ManagersScreen.fetchOwnBalance)();
      if (mounted) setState(() => _ownBalance = balance);
    } catch (_) {}
  }

  Future<List<SasSubManager>> _load() =>
      (widget.loadManagers ?? ManagersScreen.fetchFromSas)()..ignore();

  List<Subscriber> get _subscribers =>
      (widget.subscribers ?? () => AppStore.subscribers)();

  void _retry() {
    final next = _load();
    setState(() {
      _future = next;
    });
    _loadBalance();
  }

  Widget _empty(IconData icon, String text, {bool retry = false}) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 42, color: AppColors.inkSoft),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center),
          if (retry) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _retry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ],
      ),
    ),
  );

  void _open(ManagerGroup group) => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => ManagerSubscribersScreen(group: group)),
  );

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      appBar: const AppGradientAppBar(title: Text('مدراء')),
      body: FutureBuilder<List<SasSubManager>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return _empty(
              Icons.cloud_off_rounded,
              'تعذّر قراءة الوكلاء من الساس. تأكد من الإنترنت وربط الساس.',
              retry: true,
            );
          }
          final managers = snapshot.data ?? const [];
          final groups = buildManagerGroups(_subscribers, managers);
          if (managers.isEmpty) {
            return _empty(
              Icons.supervisor_account_rounded,
              'لا يوجد وكلاء تحت حسابك في الساس.',
            );
          }
          return RefreshIndicator(
            onRefresh: () async {
              _retry();
              await _future.catchError((_) => <SasSubManager>[]);
            },
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                for (final (i, group) in groups.indexed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _ManagerCard(
                      group: group,
                      balance: group.isOwn
                          ? (i == 0 ? _ownBalance : null)
                          : group.manager?.balance,
                      onTap: () => _open(group),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

String _number(num n) {
  final s = n.round().toString();
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0 && s[i - 1] != '-') out.write(',');
    out.write(s[i]);
  }
  return out.toString();
}

class _ManagerCard extends StatelessWidget {
  const _ManagerCard({
    required this.group,
    required this.balance,
    required this.onTap,
  });

  final ManagerGroup group;
  final double? balance;
  final VoidCallback onTap;

  Widget _count(BuildContext context, String label, int value, Color color) =>
      Expanded(
        child: Column(
          children: [
            Text(
              _number(value),
              style: AppFonts.displayStyle(size: 18, color: color),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final subtitle = [
      if (group.username.isNotEmpty) group.username,
      if (balance != null) 'الرصيد ${_number(balance!)}',
    ].join('  •  ');
    return AppCard(
      key: ValueKey('manager-${group.username}'),
      radius: 18,
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Column(
        children: [
          Row(
            children: [
              AppIconChip(
                icon: group.isOwn
                    ? Icons.person_rounded
                    : Icons.supervisor_account_rounded,
                color: group.isOwn ? AppColors.blue : AppColors.emerald,
                size: 42,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.rtl,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_left_rounded),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _count(
                context,
                'المشتركين',
                group.subscribers.length,
                Theme.of(context).colorScheme.onSurface,
              ),
              _count(context, 'فعّال', group.active, AppColors.green),
              _count(
                context,
                'ينتهي قريباً',
                group.expiringSoon,
                AppColors.orange,
              ),
              _count(context, 'منتهي', group.expired, AppColors.red),
            ],
          ),
        ],
      ),
    );
  }
}

/// مشتركو وكيل واحد، مع بحث بالاسم أو اسم المستخدم أو الهاتف.
class ManagerSubscribersScreen extends StatefulWidget {
  const ManagerSubscribersScreen({super.key, required this.group});

  final ManagerGroup group;

  @override
  State<ManagerSubscribersScreen> createState() =>
      _ManagerSubscribersScreenState();
}

class _ManagerSubscribersScreenState extends State<ManagerSubscribersScreen> {
  String _query = '';

  List<Subscriber> get _visible {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.group.subscribers;
    return widget.group.subscribers
        .where(
          (s) =>
              s.name.toLowerCase().contains(q) ||
              s.user.toLowerCase().contains(q) ||
              s.phone.contains(q),
        )
        .toList();
  }

  static String _date(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  (String, Color) _status(Subscriber s) {
    if (s.disabled) return ('معطّل', AppColors.inkSoft);
    if (s.expired) return ('منتهي', AppColors.red);
    if (s.endsWithinDays(3)) return ('ينتهي قريباً', AppColors.orange);
    return ('فعّال', AppColors.green);
  }

  @override
  Widget build(BuildContext context) {
    final list = _visible;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppGradientAppBar(title: Text(widget.group.title)),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded),
                  hintText: 'بحث بالاسم أو المستخدم أو الهاتف',
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: list.isEmpty
                  ? const Center(child: Text('لا يوجد مشتركون'))
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, i) {
                        final s = list[i];
                        final (label, color) = _status(s);
                        final number = i + 1;
                        return AppCard(
                          radius: 16,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) =>
                                  SubscriberDetailsScreen(subscriber: s),
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                key: ValueKey('row-number-$number'),
                                width: 30,
                                height: 30,
                                alignment: Alignment.center,
                                margin: const EdgeInsetsDirectional.only(
                                  end: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.emerald.withValues(
                                    alpha: 0.1,
                                  ),
                                  shape: BoxShape.circle,
                                ),
                                child: FittedBox(
                                  child: Text(
                                    '$number',
                                    style: const TextStyle(
                                      color: AppColors.emerald,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      s.name.isNotEmpty ? s.name : s.user,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      '${s.user}  •  ينتهي ${_date(s.endDate)}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    color: color,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
