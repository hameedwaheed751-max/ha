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
    required DateTime now,
  }) : active = subscribers.where((s) => s.isActive).length,
       expiringSoon = subscribers
           .where((s) => !s.disabled && s.endsWithinDays(3, now))
           .length,
       expired = subscribers.where((s) => s.endDate.isBefore(now)).length;

  final String username;
  final SasSubManager? manager;

  /// مشتركو الحساب نفسه، لا وكيل فرعي.
  final bool isOwn;
  final List<Subscriber> subscribers;
  final int active;
  final int expiringSoon;
  final int expired;

  String get title {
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
