import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/sas_api_service.dart';
import 'package:untitled/services/managers_overview.dart';

final _now = DateTime(2026, 12, 29, 12);

Subscriber _sub(
  String user, {
  String parent = '',
  int daysLeft = 20,
  bool disabled = false,
  String key = 'parent_username',
}) => Subscriber(
  user: user,
  name: user,
  phone: '',
  address: '',
  ip: '',
  type: 'Normal',
  price: 30000,
  startDate: _now.subtract(const Duration(days: 10)),
  endDate: _now.add(Duration(days: daysLeft)),
  active: true,
  disabled: disabled,
  source: 'sas',
  sasData: {if (parent.isNotEmpty) key: parent},
);

void main() {
  sectionsMain();
  test('يقرأ الوكلاء من رد index/manager كما يرسله الساس', () {
    final managers = SasSubManager.parseList({
      'current_page': 1,
      'last_page': 1,
      'data': [
        {
          'id': 8479,
          'username': 'admin@hameed',
          'firstname': 'حميد وحيد',
          'lastname': '.',
          'balance': 2500,
          'users_count': 14,
          'parent_details': {'id': 8480, 'username': 'admin@tebara2'},
        },
      ],
    });
    expect(managers, hasLength(1));
    final m = managers.single;
    expect(m.id, 8479);
    expect(m.username, 'admin@hameed');
    expect(m.name, 'حميد وحيد');
    expect(m.balance, 2500);
    expect(m.usersCount, 14);
    expect(m.parentUsername, 'admin@tebara2');
  });

  test('اسم الوكيل يُقرأ من parent_username وأسمائه الأخرى', () {
    expect(managerOf(_sub('a', parent: 'admin@hameed')), 'admin@hameed');
    expect(managerOf(_sub('b', parent: 'ali', key: 'parent_name')), 'ali');
    expect(managerOf(_sub('c')), '');
  });

  test('يجمع المشتركين لكل وكيل ويعدّ حالاتهم، والوكيل بلا مشتركين يظهر', () {
    final groups = buildManagerGroups(
      [
        _sub('1', parent: 'admin@hameed'),
        _sub('2', parent: 'admin@hameed', daysLeft: 2),
        _sub('3', parent: 'admin@hameed', daysLeft: -3),
        _sub('4', parent: 'admin@tebara2'),
        _sub('5', parent: 'admin@tebara2', disabled: true),
      ],
      const [
        SasSubManager(id: 8479, username: 'admin@hameed', name: 'حميد'),
        SasSubManager(id: 9000, username: 'admin@empty', name: 'فارغ'),
      ],
      now: _now,
    );

    final own = groups.first;
    expect(own.isOwn, isTrue);
    expect(own.username, 'admin@tebara2');
    expect(own.subscribers, hasLength(2));

    final hameed = groups.firstWhere((g) => g.username == 'admin@hameed');
    expect(hameed.isOwn, isFalse);
    expect(hameed.manager?.name, 'حميد');
    expect(hameed.subscribers, hasLength(3));
    expect(hameed.active, 2);
    expect(hameed.expiringSoon, 1);
    expect(hameed.expired, 1);

    final empty = groups.firstWhere((g) => g.username == 'admin@empty');
    expect(empty.subscribers, isEmpty);
  });

  test('بلا وكلاء فرعيين لا توجد مجموعات وكلاء', () {
    final groups = buildManagerGroups(
      [_sub('1', parent: 'admin@me')],
      const [],
      now: _now,
    );
    expect(groups.where((g) => !g.isOwn), isEmpty);
  });
}

Subscriber _acct(
  String user, {
  String source = 'sas',
  String account = '',
  String parent = '',
}) {
  final s = _sub(user, parent: parent);
  s.source = source;
  if (source == 'sas') s.sasAccount = account;
  if (source == 'ftth') s.sasData['ftth_account'] = account;
  return s;
}

void sectionsMain() {
  test('قسم لكل ساس مربوط ولكل حساب FTTH، بمشتركيه ورصيده', () {
    final sections = buildSasSections(
      accounts: const [
        SasAccountRef(kind: SasKind.radius, id: '', title: 'الساس الأساسي'),
        SasAccountRef(kind: SasKind.radius, id: 'x2', title: 'ساس 2'),
        SasAccountRef(kind: SasKind.ftth, id: '', title: 'FTTH'),
      ],
      subscribers: [
        _acct('a', parent: 'admin@me'),
        _acct('b', parent: 'admin@hameed'),
        _acct('c', account: 'x2'),
        _acct('f1', source: 'ftth'),
        _acct('f2', source: 'ftth'),
        _acct('e', source: 'earthlink'),
      ],
      managers: const {
        '': [SasSubManager(id: 1, username: 'admin@hameed', name: 'حميد')],
      },
      balances: const {'radius:': 504000, 'ftth:': 750000},
      now: _now,
    );

    expect(sections.map((s) => s.account.title), [
      'الساس الأساسي',
      'ساس 2',
      'FTTH',
    ]);
    final main = sections[0];
    expect(main.all.subscribers.map((s) => s.user), ['a', 'b']);
    expect(main.balance, 504000);
    // الوكيل الفرعي ومشتركو الحساب نفسه تحت الساس الأساسي فقط.
    expect(main.groups.map((g) => g.title), ['مشتركو حسابي', 'حميد']);
    expect(sections[1].all.subscribers.map((s) => s.user), ['c']);
    expect(sections[1].groups, isEmpty);
    expect(sections[2].all.subscribers, hasLength(2));
    expect(sections[2].balance, 750000);
    expect(sections[2].all.title, 'FTTH');
  });
}
