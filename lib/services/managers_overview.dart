import '../models.dart';
import '../sas_api_service.dart';

/// اسم الوكيل (المدير) الذي يتبعه المشترك في الساس.
String managerOf(Subscriber s) {
  for (final key in const [
    'parent_username',
    'parent_name',
    'parent',
    'manager_name',
    'reseller_name',
    'owner_name',
  ]) {
    final value = s.sasData[key];
    if (value == null || value is Map || value is List) continue;
    final text = value.toString().trim();
    if (text.isNotEmpty) return text;
  }
  return '';
}

/// مشتركو وكيل واحد مع عدّ حالاتهم.
class ManagerGroup {
  ManagerGroup({
    required this.username,
    required this.subscribers,
    required this.isOwn,
    this.manager,
    this.label,
    required DateTime now,
  }) : active = subscribers
           .where((s) => s.active && !s.disabled && !s.endDate.isBefore(now))
           .length,
       expiringSoon = subscribers
           .where((s) => !s.disabled && s.endsWithinDays(3, now))
           .length,
       expired = subscribers.where((s) => s.endDate.isBefore(now)).length;

  final String username;
  final SasSubManager? manager;

  /// عنوان صريح (اسم الساس) بدل العنوان المحسوب.
  final String? label;

  /// مشتركو الحساب نفسه، لا وكيل فرعي.
  final bool isOwn;
  final List<Subscriber> subscribers;
  final int active;
  final int expiringSoon;
  final int expired;

  String get title {
    if (label != null) return label!;
    if (isOwn) return 'مشتركو حسابي';
    final name = manager?.name ?? '';
    return name.isNotEmpty ? name : username;
  }
}

/// مجموعات الشاشة: مشتركو الحساب أولاً، ثم كل وكيل فرعي بعدد مشتركيه.
List<ManagerGroup> buildManagerGroups(
  List<Subscriber> subscribers,
  List<SasSubManager> managers, {
  DateTime? now,
}) {
  final at = now ?? DateTime.now();
  final byParent = <String, List<Subscriber>>{};
  for (final s in subscribers) {
    if (s.source != 'sas') continue;
    byParent.putIfAbsent(managerOf(s).toLowerCase(), () => []).add(s);
  }
  final managerByName = {for (final m in managers) m.username.toLowerCase(): m};

  final own = <ManagerGroup>[];
  for (final entry in byParent.entries) {
    if (managerByName.containsKey(entry.key)) continue;
    final list = entry.value..sort(_byName);
    own.add(
      ManagerGroup(
        username: managerOf(list.first),
        subscribers: list,
        isOwn: true,
        now: at,
      ),
    );
  }
  own.sort((a, b) => b.subscribers.length.compareTo(a.subscribers.length));

  final subs = [
    for (final m in managers)
      ManagerGroup(
        username: m.username,
        manager: m,
        subscribers: (byParent[m.username.toLowerCase()] ?? [])..sort(_byName),
        isOwn: false,
        now: at,
      ),
  ]..sort((a, b) => b.subscribers.length.compareTo(a.subscribers.length));
  return [...own, ...subs];
}

int _byName(Subscriber a, Subscriber b) => a.name.compareTo(b.name);

enum SasKind { radius, ftth }

/// ساس مربوط بالتطبيق: RADIUS (أساسي أو إضافي) أو حساب FTTH.
class SasAccountRef {
  const SasAccountRef({
    required this.kind,
    required this.id,
    required this.title,
  });

  final SasKind kind;

  /// فارغ للحساب الأساسي من نوعه.
  final String id;
  final String title;

  String get key => '${kind.name}:$id';

  bool owns(Subscriber s) => switch (kind) {
    SasKind.radius => s.source == 'sas' && s.sasAccount == id,
    SasKind.ftth =>
      s.source == 'ftth' && '${s.sasData['ftth_account'] ?? ''}'.trim() == id,
  };
}

/// قسم ساس واحد في شاشة «مدراء»: كل مشتركيه ورصيده، ووكلاؤه الفرعيون إن وُجدوا.
class SasSection {
  SasSection({
    required this.account,
    required this.all,
    required this.groups,
    this.balance,
    this.error,
  });

  final SasAccountRef account;

  /// كل مشتركي هذا الساس.
  final ManagerGroup all;

  /// «مشتركو حسابي» ثم الوكلاء الفرعيون؛ فارغ إن لم يكن له وكلاء.
  final List<ManagerGroup> groups;
  final double? balance;

  /// تعذّرت قراءة الوكلاء من هذا الساس.
  final String? error;
}

List<SasSection> buildSasSections({
  required List<SasAccountRef> accounts,
  required List<Subscriber> subscribers,
  Map<String, List<SasSubManager>> managers = const {},
  Map<String, double?> balances = const {},
  Map<String, String> errors = const {},
  DateTime? now,
}) {
  final at = now ?? DateTime.now();
  return [
    for (final account in accounts)
      () {
        final own =
            subscribers.where((s) => !s.isFormer && account.owns(s)).toList()
              ..sort(_byName);
        final subs = account.kind == SasKind.radius
            ? (managers[account.id] ?? const <SasSubManager>[])
            : const <SasSubManager>[];
        return SasSection(
          account: account,
          all: ManagerGroup(
            username: '',
            label: account.title,
            subscribers: own,
            isOwn: true,
            now: at,
          ),
          groups: subs.isEmpty
              ? const []
              : buildManagerGroups(own, subs, now: at),
          balance: balances[account.key],
          error: errors[account.key],
        );
      }(),
  ];
}
