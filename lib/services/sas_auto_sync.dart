import 'package:flutter/material.dart';

import '../models.dart';
import '../sas_sync_service.dart';

/// المزامنة التلقائية مع الساس بدل الزر اليدوي: تبدأ عند التنقل بين الصفحات
/// وعند الرجوع للتطبيق، مزامنة واحدة في كل وقت، ولا تتكرر أكثر من مرة كل
/// [minGap] كي لا يُرهَق الساس. تعمل بصمت؛ الشاشات تعرض [running] و[error].
class SasAutoSync {
  SasAutoSync({
    Future<SasSyncAllResult> Function(bool Function() isStale)? run,
    DateTime Function()? now,
    this.minGap = const Duration(minutes: 2),
  }) : _run = run ?? _syncAll,
       _now = now ?? DateTime.now {
    error.addListener(() => _errorNoticed = false);
  }

  static final SasAutoSync instance = SasAutoSync();

  static Future<SasSyncAllResult> _syncAll(bool Function() isStale) =>
      SasSyncService.syncAll(isStale: isStale);

  final Future<SasSyncAllResult> Function(bool Function() isStale) _run;
  final DateTime Function() _now;
  final Duration minGap;

  /// تفعّلها اللوحة الرئيسية بعد الدخول ([attach])، فلا تعمل في شاشة الدخول.
  bool enabled = false;
  int _holders = 0;

  void attach() => enabled = ++_holders > 0;

  void detach() => enabled = (_holders = _holders > 0 ? _holders - 1 : 0) > 0;

  final ValueNotifier<bool> running = ValueNotifier(false);

  /// سبب آخر فشل، أو null بعد نجاح. لا يتغيّر إذا تكرر نفس السبب، فلا تتكرر
  /// الرسالة عند كل تنقل.
  final ValueNotifier<String?> error = ValueNotifier(null);

  bool _errorNoticed = false;

  /// true لأول شاشة تسأل عن خطأ جديد فقط، فلا تظهر الرسالة مرتين.
  bool claimErrorNotice() {
    if (error.value == null || _errorNoticed) return false;
    return _errorNoticed = true;
  }

  DateTime? _lastDone;
  Future<SasSyncAllResult?>? _inFlight;

  /// [force] للسحب للأسفل: يتجاوز المهلة لكنه ينضم لمزامنة جارية.
  Future<SasSyncAllResult?> trigger({bool force = false}) {
    if (!enabled) return Future.value(null);
    final inFlight = _inFlight;
    if (inFlight != null) return inFlight;
    final last = _lastDone;
    if (!force && last != null && _now().difference(last) < minGap) {
      return Future.value(null);
    }
    final started = _sync();
    _inFlight = started;
    return started.whenComplete(() => _inFlight = null);
  }

  Future<SasSyncAllResult?> _sync() async {
    running.value = true;
    // أي حفظ محلي أو تحديث من جهاز آخر أثناء الجلب يرفع هذا العداد.
    final generation = AppStore.subscribersChange.value;
    try {
      final result = await _run(
        () => AppStore.subscribersChange.value != generation,
      );
      if (result.stale) return result; // تُعاد عند التنقل التالي.
      _lastDone = _now();
      error.value = result.allFailed ? result.failures.values.first : null;
      return result;
    } catch (e) {
      _lastDone = _now();
      error.value = '$e';
      return null;
    } finally {
      running.value = false;
    }
  }
}

/// يبدأ المزامنة التلقائية عند كل انتقال بين الصفحات.
class SasAutoSyncObserver extends NavigatorObserver {
  SasAutoSyncObserver([SasAutoSync? sync]) : _sync = sync;

  final SasAutoSync? _sync;

  void _kick() {
    // بعد اكتمال الانتقال، لا أثناءه.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => (_sync ?? SasAutoSync.instance).trigger(),
    );
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _kick();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _kick();
}

/// خط رفيع أسفل شريط العنوان أثناء المزامنة التلقائية.
class SasAutoSyncBar extends StatelessWidget {
  const SasAutoSyncBar({super.key, this.sync});

  final SasAutoSync? sync;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: (sync ?? SasAutoSync.instance).running,
    builder: (context, running, _) => running
        ? const LinearProgressIndicator(
            minHeight: 3,
            color: Colors.white,
            backgroundColor: Colors.white24,
            semanticsLabel: 'مزامنة الساس',
          )
        : const SizedBox(height: 3),
  );
}
