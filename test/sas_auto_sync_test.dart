import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/sas_sync_service.dart';
import 'package:untitled/services/sas_auto_sync.dart';

SasSyncAllResult _ok({bool stale = false}) => SasSyncAllResult(
  accounts: 1,
  read: 3,
  added: 0,
  updated: 1,
  failures: const {},
  stale: stale,
);

void main() {
  late DateTime now;
  late int runs;
  late List<Completer<SasSyncAllResult>> pending;

  SasAutoSync make() => SasAutoSync(
    now: () => now,
    run: (isStale) {
      runs++;
      final c = Completer<SasSyncAllResult>();
      pending.add(c);
      return c.future;
    },
  )..enabled = true;

  setUp(() {
    now = DateTime(2026, 12, 22, 10);
    runs = 0;
    pending = [];
  });

  testWidgets('a thin line shows only while syncing', (tester) async {
    final sync = make();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SasAutoSyncBar(sync: sync))),
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);

    final run = sync.trigger();
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    pending.last.complete(_ok());
    await tester.runAsync(() => run);
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  test('nothing runs until the agent screens enable it', () async {
    final sync = make()..enabled = false;
    expect(await sync.trigger(), isNull);
    expect(runs, 0);
  });

  test('only one sync runs at a time; a second trigger joins it', () async {
    final sync = make();
    final a = sync.trigger();
    final b = sync.trigger();
    expect(runs, 1);
    expect(sync.running.value, isTrue);

    pending.single.complete(_ok());
    expect(await a, isNotNull);
    expect(await b, isNotNull);
    expect(sync.running.value, isFalse);
  });

  test('moving between screens syncs at most once every two minutes', () async {
    final sync = make();
    final first = sync.trigger();
    pending.last.complete(_ok());
    await first;

    now = now.add(const Duration(seconds: 90));
    expect(await sync.trigger(), isNull);
    expect(runs, 1);

    now = now.add(const Duration(seconds: 31));
    final later = sync.trigger();
    expect(runs, 2);
    pending.last.complete(_ok());
    await later;
  });

  test('pull to refresh forces a sync inside the two minutes', () async {
    final sync = make();
    final first = sync.trigger();
    pending.last.complete(_ok());
    await first;

    final forced = sync.trigger(force: true);
    expect(runs, 2);
    pending.last.complete(_ok());
    await forced;
  });

  test('a sync skipped for a local edit is retried at the next move', () async {
    final sync = make();
    final first = sync.trigger();
    pending.last.complete(_ok(stale: true));
    await first;

    final retry = sync.trigger();
    expect(runs, 2);
    pending.last.complete(_ok());
    await retry;
  });

  test('a failure is reported once, not on every move', () async {
    final sync = make();
    final errors = <String?>[];
    sync.error.addListener(() => errors.add(sync.error.value));

    final first = sync.trigger();
    pending.last.completeError(Exception('SAS لا يرد'));
    await first;
    expect(sync.error.value, contains('SAS لا يرد'));

    now = now.add(const Duration(minutes: 3));
    final second = sync.trigger();
    pending.last.completeError(Exception('SAS لا يرد'));
    await second;
    expect(errors.length, 1);

    now = now.add(const Duration(minutes: 3));
    final healed = sync.trigger();
    pending.last.complete(_ok());
    await healed;
    expect(sync.error.value, isNull);
  });

  test('the error message is shown by one screen only', () async {
    final sync = make();
    expect(sync.claimErrorNotice(), isFalse);
    final first = sync.trigger();
    pending.last.completeError(Exception('SAS لا يرد'));
    await first;

    expect(sync.claimErrorNotice(), isTrue);
    expect(sync.claimErrorNotice(), isFalse);

    now = now.add(const Duration(minutes: 3));
    final other = sync.trigger();
    pending.last.completeError(Exception('كلمة المرور خطأ'));
    await other;
    expect(sync.claimErrorNotice(), isTrue);
  });

  test('when every SAS fails the reason becomes the error', () async {
    final sync = make();
    final first = sync.trigger();
    pending.last.complete(
      const SasSyncAllResult(
        accounts: 1,
        read: 0,
        added: 0,
        updated: 0,
        failures: {'الساس الأساسي': 'انتهت المهلة'},
      ),
    );
    await first;
    expect(sync.error.value, contains('انتهت المهلة'));
  });

  test('without any linked SAS it stays quiet', () async {
    final sync = make();
    final first = sync.trigger();
    pending.last.complete(
      const SasSyncAllResult(
        accounts: 0,
        read: 0,
        added: 0,
        updated: 0,
        failures: {},
      ),
    );
    await first;
    expect(sync.error.value, isNull);
  });
}
