import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../models.dart';
import '../sas_api_service.dart';
import '../sas_project_national_service.dart';
import '../services/managers_overview.dart';
import '../services/sas_wallets.dart';
import '../theme/app_design.dart';
import 'subscriber_details_screen.dart';

/// ما تحتاجه شاشة «مدراء» من الساسات المربوطة.
class ManagersData {
  const ManagersData({
    required this.accounts,
    this.managers = const {},
    this.balances = const {},
    this.errors = const {},
  });

  final List<SasAccountRef> accounts;

  /// الوكلاء الفرعيون لكل ساس RADIUS برقم حسابه.
  final Map<String, List<SasSubManager>> managers;

  /// الرصيد بمفتاح [SasAccountRef.key].
  final Map<String, double?> balances;
  final Map<String, String> errors;
}

/// قسم لكل ساس مربوط (RADIUS وFTTH) برصيده ومشتركيه، وتحت ساس RADIUS
/// وكلاؤه الفرعيون. الضغط على أي بطاقة يعرض قائمة مشتركيها.
class ManagersScreen extends StatefulWidget {
  const ManagersScreen({super.key, this.loadData, this.subscribers});

  /// للاختبار: بدل قراءة الساسات المربوطة.
  final Future<ManagersData> Function()? loadData;

  /// للاختبار: بدل مشتركي التطبيق.
  final List<Subscriber> Function()? subscribers;

  static Future<ManagersData> loadFromApp() async {
    final radius = (await SasSettings.loadAll())
        .where((a) => a.serverUrl.trim().isNotEmpty)
        .toList();
    final ftth = (await SasProjectNationalSettings.loadAll())
        .where((a) => a.isComplete)
        .toList();
    String radiusTitle(SasSettings a) {
      final company = a.company.trim();
      return company.isEmpty ? a.displayName : '$company — ${a.displayName}';
    }

    final accounts = [
      for (final a in radius)
        SasAccountRef(
          kind: SasKind.radius,
          id: a.accountId,
          title: radiusTitle(a),
        ),
      for (final a in ftth)
        SasAccountRef(
          kind: SasKind.ftth,
          id: a.accountId,
          title: ftth.length > 1 ? 'FTTH — ${a.displayName}' : 'FTTH',
        ),
    ];
    final managers = <String, List<SasSubManager>>{};
    final balances = <String, double?>{};
    final errors = <String, String>{};

    Future<void> readManagers(SasSettings a) async {
      final api = SasApiService(a);
      try {
        managers[a.accountId] = await api.fetchSubManagers().timeout(
          const Duration(seconds: 25),
        );
      } catch (e) {
        errors['radius:${a.accountId}'] = '$e';
      } finally {
        api.dispose();
      }
    }

    Future<void> readRadiusBalances() async {
      try {
        for (final w in (await SasWallets.load()).items) {
          balances['radius:${w.account.accountId}'] = w.balance;
        }
      } catch (_) {}
    }

    Future<void> readFtthBalance(SasProjectNationalSettings a) async {
      // المتصفح يمنع الاتصال بموقع FTTH؛ يُقرأ من تطبيق الهاتف أو ويندوز.
      if (kIsWeb) return;
      final service = SasProjectNationalService(a);
      try {
        balances['ftth:${a.accountId}'] = await service
            .fetchOwnPartnerBalance()
            .timeout(const Duration(seconds: 25));
      } catch (_) {
      } finally {
        service.dispose();
      }
    }

    await Future.wait([
      for (final a in radius) readManagers(a),
      readRadiusBalances(),
      for (final a in ftth) readFtthBalance(a),
    ]);
    return ManagersData(
      accounts: accounts,
      managers: managers,
      balances: balances,
      errors: errors,
    );
  }

  @override
  State<ManagersScreen> createState() => _ManagersScreenState();
}

class _ManagersScreenState extends State<ManagersScreen> {
  late Future<ManagersData> _future = _load();

  Future<ManagersData> _load() =>
      (widget.loadData ?? ManagersScreen.loadFromApp)()..ignore();

  List<Subscriber> get _subscribers =>
      (widget.subscribers ?? () => AppStore.subscribers)();

  void _retry() {
    final next = _load();
    setState(() {
      _future = next;
    });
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

  List<Widget> _section(SasSection section) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: _ManagerCard(
          group: section.all,
          balance: section.balance,
          icon: section.account.kind == SasKind.ftth
              ? Icons.cable_rounded
              : Icons.dns_rounded,
          color: section.account.kind == SasKind.ftth
              ? const Color(0xFF159447)
              : const Color(0xFF00796B),
          onTap: () => _open(section.all),
        ),
      ),
      if (section.error != null)
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 18, bottom: 10),
          child: Text(
            'تعذّر قراءة الوكلاء من هذا الساس',
            style: TextStyle(fontSize: 12.5, color: muted),
          ),
        ),
      for (final (i, group) in section.groups.indexed)
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 18, bottom: 10),
          child: _ManagerCard(
            group: group,
            balance: group.isOwn
                ? (i == 0 ? section.balance : null)
                : group.manager?.balance,
            onTap: () => _open(group),
          ),
        ),
      const SizedBox(height: 8),
    ];
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      appBar: const AppGradientAppBar(title: Text('مدراء')),
      body: FutureBuilder<ManagersData>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return _empty(
              Icons.cloud_off_rounded,
              'تعذّر قراءة الساسات المربوطة. تأكد من الإنترنت ثم أعد المحاولة.',
              retry: true,
            );
          }
          final data = snapshot.data!;
          if (data.accounts.isEmpty) {
            return _empty(Icons.dns_rounded, 'لا توجد ساسات مربوطة بعد.');
          }
          final sections = buildSasSections(
            accounts: data.accounts,
            subscribers: _subscribers,
            managers: data.managers,
            balances: data.balances,
            errors: data.errors,
          );
          return RefreshIndicator(
            onRefresh: () async {
              _retry();
              await _future.catchError((_) => const ManagersData(accounts: []));
            },
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [for (final s in sections) ..._section(s)],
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
    this.icon,
    this.color,
  });

  final ManagerGroup group;
  final double? balance;
  final IconData? icon;
  final Color? color;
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
                icon:
                    icon ??
                    (group.isOwn
                        ? Icons.person_rounded
                        : Icons.supervisor_account_rounded),
                color:
                    color ?? (group.isOwn ? AppColors.blue : AppColors.emerald),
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
