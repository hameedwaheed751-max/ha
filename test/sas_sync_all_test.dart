import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/sas_api_service.dart';
import 'package:untitled/sas_sync_service.dart';

/// ساس وهمي: يرجع مشتركيه بعد أن يُفتح [gate] إن وُجد.
class _GatedSas extends SasApiService {
  _GatedSas(super.settings, this.users, {this.sessions = const [], this.gate});

  final List<Map<String, dynamic>> users;
  final List<Map<String, dynamic>> sessions;
  final Completer<void>? gate;
  bool started = false;
  bool sessionsComplete = true;
  final calls = <String>[];

  @override
  Future<dynamic> fetchUsers() async {
    started = true;
    if (gate != null) await gate!.future;
    return users;
  }

  @override
  Future<List<Map<String, dynamic>>> fetchConnectedSessions() async {
    calls.add('sessions:start');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    lastSessionsComplete = sessionsComplete;
    calls.add('sessions:end');
    return sessions;
  }

  @override
  Future<List<Map<String, dynamic>>> fetchParents() async {
    calls.add('parents');
    return const [];
  }

  @override
  Future<List<Map<String, dynamic>>> fetchProfiles({int managerId = 5}) async {
    calls.add('profiles');
    return const [];
  }

  @override
  List<Map<String, dynamic>> extractUsers(dynamic response) =>
      (response as List).cast<Map<String, dynamic>>();
}

SasSettings _account(String id) => SasSettings(
  serverUrl: 'https://$id.example.com',
  username: 'u',
  password: 'p',
  accountId: id,
);

Map<String, dynamic> _user(String name, String id) => {
  'id': id,
  'username': name,
  'firstname': name,
  'start_date': '2024-01-01T08:30:00',
  'expiration': '2030-01-01',
  'active': 1,
  'profile_name': 'Gold',
};

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    AppStore.subscribers.clear();
  });

  test('every SAS is fetched at the same time, not one after another',
      () async {
    final gate = Completer<void>();
    final a = _GatedSas(_account(''), [_user('ali', '1')], gate: gate);
    final b = _GatedSas(_account('second'), [_user('omar', '2')], gate: gate);
    final apis = {'': a, 'second': b};

    final run = SasSyncService.syncAll(
      accounts: [_account(''), _account('second')],
      apiFor: (s) => apis[s.accountId]!,
    );
    await pumpEventQueue();

    expect(a.started, isTrue);
    expect(b.started, isTrue, reason: 'the second SAS must not wait for the first');

    gate.complete();
    final result = await run;
    expect(result.read, 2);
    expect(result.added, 2);
    expect(AppStore.subscribers.map((s) => s.user), containsAll(['ali', 'omar']));
  });

  test('a full sync saves once, however many SAS there are', () async {
    final apis = {
      '': _GatedSas(_account(''), [_user('ali', '1')]),
      'second': _GatedSas(_account('second'), [_user('omar', '2')]),
    };
    final before = AppStore.subscribersChange.value;

    await SasSyncService.syncAll(
      accounts: [_account(''), _account('second')],
      apiFor: (s) => apis[s.accountId]!,
    );

    expect(AppStore.subscribersChange.value - before, 1);
    expect(AppStore.lastSasSync, isNotNull);
  });

  test('when the agent changed data during the fetch nothing is applied',
      () async {
    final api = _GatedSas(_account(''), [_user('ali', '1')]);

    final result = await SasSyncService.syncAll(
      accounts: [_account('')],
      apiFor: (_) => api,
      isStale: () => true,
    );

    expect(result.stale, isTrue);
    expect(AppStore.subscribers, isEmpty);
  });

  test('the sync also marks who is connected, without a second request',
      () async {
    final api = _GatedSas(
      _account(''),
      [_user('ali', '1'), _user('omar', '2')],
      sessions: [
        {'username': 'ali', 'framedipaddress': '10.0.0.7'},
      ],
    );

    await SasSyncService.syncAll(accounts: [_account('')], apiFor: (_) => api);

    final ali = AppStore.subscribers.firstWhere((s) => s.user == 'ali');
    final omar = AppStore.subscribers.firstWhere((s) => s.user == 'omar');
    expect(ali.isOnline, isTrue);
    expect(ali.liveOnline, isTrue);
    expect(omar.liveOnline, isFalse);
  });

  test('a cut-short online list does not mark the rest offline', () async {
    final rows = [_user('ali', '1'), _user('omar', '2')];
    final full = _GatedSas(
      _account(''),
      rows,
      sessions: [
        {'username': 'ali', 'framedipaddress': '10.0.0.7'},
        {'username': 'omar', 'framedipaddress': '10.0.0.8'},
      ],
    );
    await SasSyncService.syncAll(accounts: [_account('')], apiFor: (_) => full);

    // الساس بطيء: انتهت مهلة قراءة المتصلين بعد الصفحة الأولى.
    final partial = _GatedSas(
      _account(''),
      rows,
      sessions: [
        {'username': 'ali', 'framedipaddress': '10.0.0.7'},
      ],
    )..sessionsComplete = false;
    await SasSyncService.syncAll(
      accounts: [_account('')],
      apiFor: (_) => partial,
    );

    final ali = AppStore.subscribers.firstWhere((s) => s.user == 'ali');
    final omar = AppStore.subscribers.firstWhere((s) => s.user == 'omar');
    expect(ali.isOnline, isTrue);
    expect(omar.isOnline, isTrue, reason: 'missing from a partial list is not offline');
  });

  test('a quick refresh with a cut-short list keeps the others online', () async {
    final rows = [_user('ali', '1'), _user('omar', '2')];
    final both = [
      {'username': 'ali', 'framedipaddress': '10.0.0.7'},
      {'username': 'omar', 'framedipaddress': '10.0.0.8'},
    ];
    await SasSyncService.syncAll(
      accounts: [_account('')],
      apiFor: (_) => _GatedSas(_account(''), rows, sessions: both),
    );

    final partial = _GatedSas(
      _account(''),
      rows,
      sessions: [both.first],
    )..sessionsComplete = false;
    await SasSyncService.refreshConnections(partial);

    final omar = AppStore.subscribers.firstWhere((s) => s.user == 'omar');
    expect(omar.isOnline, isTrue);
  });

  test('the online list is read alone, before the package requests', () async {
    final api = _GatedSas(_account(''), [_user('ali', '1')]);
    await SasSyncService.syncAll(accounts: [_account('')], apiFor: (_) => api);
    expect(api.calls.indexOf('sessions:end'), lessThan(api.calls.indexOf('parents')));
  });

  test('a big list is matched to the existing subscribers correctly', () async {
    final rows = [for (var i = 0; i < 1500; i++) _user('user$i', '$i')];
    final api = _GatedSas(_account(''), rows);

    final first = await SasSyncService.syncAll(
      accounts: [_account('')],
      apiFor: (_) => api,
    );
    // الثانية تثبّت الحقول كما في المزامنة القديمة، والثالثة لا تغيّر شيئاً.
    await SasSyncService.syncAll(accounts: [_account('')], apiFor: (_) => api);
    final third = await SasSyncService.syncAll(
      accounts: [_account('')],
      apiFor: (_) => api,
    );

    expect(first.added, 1500);
    expect(third.added, 0);
    expect(third.updated, 0);
    expect(AppStore.subscribers.length, 1500);
  });
}
