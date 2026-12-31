import 'dart:math';

/// أنواع المصروفات التي يسجلها الوكيل.
enum ExpenseCategory {
  electricity('electricity', 'كهرباء'),
  rent('rent', 'إيجار'),
  salaries('salaries', 'رواتب'),
  maintenance('maintenance', 'صيانة'),
  equipment('equipment', 'معدات الشبكة'),
  other('other', 'أخرى');

  const ExpenseCategory(this.value, this.label);

  final String value;
  final String label;

  static ExpenseCategory fromValue(String? value) => ExpenseCategory.values
      .firstWhere((c) => c.value == value, orElse: () => ExpenseCategory.other);
}

final _random = Random();

/// معرف فريد لسطر جديد في الدفتر، يصلح مفتاحاً في Firebase.
String newBookId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
    '${_random.nextInt(1 << 20).toRadixString(36)}';

double _number(dynamic value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

DateTime _date(dynamic value) =>
    DateTime.tryParse('${value ?? ''}') ?? DateTime.now();

/// مصروف: كهرباء أو إيجار أو غيرها. الحذف علامة حتى تصل لكل الأجهزة.
class ExpenseRecord {
  ExpenseRecord({
    required this.id,
    required this.category,
    required this.amount,
    required this.at,
    this.note = '',
    this.deleted = false,
    this.recurringId = '',
  });

  final String id;
  ExpenseCategory category;
  double amount;
  DateTime at;
  String note;
  bool deleted;

  /// المصروف الثابت الذي أضاف هذا الشهر، أو فارغ لمصروف عادي.
  final String recurringId;

  Map<String, dynamic> toJson() => {
    'id': id,
    'category': category.value,
    'amount': amount,
    'at': at.toIso8601String(),
    if (note.isNotEmpty) 'note': note,
    if (deleted) 'deleted': true,
    if (recurringId.isNotEmpty) 'rec': recurringId,
  };

  factory ExpenseRecord.fromJson(Map<String, dynamic> json) => ExpenseRecord(
    id: '${json['id'] ?? ''}',
    category: ExpenseCategory.fromValue(json['category']?.toString()),
    amount: _number(json['amount']),
    at: _date(json['at']),
    note: '${json['note'] ?? ''}',
    deleted: json['deleted'] == true,
    recurringId: '${json['rec'] ?? ''}',
  );
}

/// مصروف ثابت (إيجار، راتب...) يُضاف وحده في كل شهر من بدايته حتى إيقافه.
class RecurringExpense {
  RecurringExpense({
    required this.id,
    required this.category,
    required this.amount,
    required this.day,
    required DateTime start,
    DateTime? end,
    this.note = '',
    this.deleted = false,
  }) : start = DateTime(start.year, start.month),
       end = end == null ? null : DateTime(end.year, end.month);

  final String id;
  ExpenseCategory category;
  double amount;
  String note;

  /// يوم الشهر الذي يُسجَّل فيه؛ يُقصَّر في الأشهر الأقصر.
  int day;

  /// أول شهر، وآخر شهر عند الإيقاف (null: مستمر).
  DateTime start;
  DateTime? end;
  bool deleted;

  /// معرّف ثابت لكل شهر حتى لا يتكرر المصروف بين الأجهزة.
  String recordIdFor(DateTime month) =>
      'rec_${id}_${month.year}${month.month.toString().padLeft(2, '0')}';

  ExpenseRecord recordFor(DateTime month) {
    final lastDay = DateTime(month.year, month.month + 1, 0).day;
    return ExpenseRecord(
      id: recordIdFor(month),
      category: category,
      amount: amount,
      at: DateTime(month.year, month.month, day.clamp(1, lastDay), 12),
      note: note,
      recurringId: id,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'category': category.value,
    'amount': amount,
    'day': day,
    'start': start.toIso8601String(),
    if (end != null) 'end': end!.toIso8601String(),
    if (note.isNotEmpty) 'note': note,
    if (deleted) 'deleted': true,
  };

  factory RecurringExpense.fromJson(Map<String, dynamic> json) =>
      RecurringExpense(
        id: '${json['id'] ?? ''}',
        category: ExpenseCategory.fromValue(json['category']?.toString()),
        amount: _number(json['amount']),
        day: _number(json['day']).round().clamp(1, 31),
        start: _date(json['start']),
        end: json['end'] == null ? null : _date(json['end']),
        note: '${json['note'] ?? ''}',
        deleted: json['deleted'] == true,
      );
}

/// مصروفات الأشهر المستحقة التي لم تُسجَّل بعد، من بداية كل قالب حتى [now].
/// [existingIds] يشمل المحذوف أيضاً، فالشهر المحذوف لا يعود.
List<ExpenseRecord> dueRecurringRecords(
  Iterable<RecurringExpense> templates,
  Set<String> existingIds,
  DateTime now,
) {
  final due = <ExpenseRecord>[];
  final current = DateTime(now.year, now.month);
  for (final t in templates) {
    if (t.deleted || t.id.isEmpty) continue;
    final last = t.end != null && t.end!.isBefore(current) ? t.end! : current;
    for (var m = t.start; !m.isAfter(last); m = DateTime(m.year, m.month + 1)) {
      if (!existingIds.contains(t.recordIdFor(m))) due.add(t.recordFor(m));
    }
  }
  return due;
}

/// بيع جهاز أو مادة: لمشترك على حسابه، أو بيع مباشر لأي زبون.
class ItemSaleRecord {
  ItemSaleRecord({
    required this.id,
    required this.item,
    required this.cost,
    required this.price,
    required this.at,
    this.buyer = '',
    this.subscriberUser = '',
    this.deleted = false,
  });

  final String id;
  String item;
  double cost;
  double price;
  DateTime at;

  /// اسم المشتري كما يُعرض؛ فارغ في البيع المباشر بلا اسم.
  String buyer;

  /// يوزر المشترك حين يُباع على حسابه.
  String subscriberUser;
  bool deleted;

  double get profit => price - cost;

  Map<String, dynamic> toJson() => {
    'id': id,
    'item': item,
    'cost': cost,
    'price': price,
    'at': at.toIso8601String(),
    if (buyer.isNotEmpty) 'buyer': buyer,
    if (subscriberUser.isNotEmpty) 'subscriberUser': subscriberUser,
    if (deleted) 'deleted': true,
  };

  factory ItemSaleRecord.fromJson(Map<String, dynamic> json) => ItemSaleRecord(
    id: '${json['id'] ?? ''}',
    item: '${json['item'] ?? ''}',
    cost: _number(json['cost']),
    price: _number(json['price']),
    at: _date(json['at']),
    buyer: '${json['buyer'] ?? ''}',
    subscriberUser: '${json['subscriberUser'] ?? ''}',
    deleted: json['deleted'] == true,
  );
}
