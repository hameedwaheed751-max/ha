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
  });

  final String id;
  ExpenseCategory category;
  double amount;
  DateTime at;
  String note;
  bool deleted;

  Map<String, dynamic> toJson() => {
    'id': id,
    'category': category.value,
    'amount': amount,
    'at': at.toIso8601String(),
    if (note.isNotEmpty) 'note': note,
    if (deleted) 'deleted': true,
  };

  factory ExpenseRecord.fromJson(Map<String, dynamic> json) => ExpenseRecord(
    id: '${json['id'] ?? ''}',
    category: ExpenseCategory.fromValue(json['category']?.toString()),
    amount: _number(json['amount']),
    at: _date(json['at']),
    note: '${json['note'] ?? ''}',
    deleted: json['deleted'] == true,
  );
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
