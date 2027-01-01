import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../models/network_device.dart';
import '../services/device_credentials_store.dart';
import '../widgets/signal_bar.dart';
import '../services/ubiquiti_live.dart'
    if (dart.library.io) '../services/ubiquiti_live_io.dart';

/// شاشة تفاصيل جهاز: تقرأ الجهاز **مباشرةً** من داخل التطبيق (أندرويد، على شبكة
/// الشركة/VPN) وتعرض الاتصال + CCQ/نويز/الإشارة. على الويب تتعذّر القراءة
/// المباشرة (قيود المتصفّح) فتُعرض رسالة وزر «فتح الواجهة الخارجية».
class DeviceDetailsScreen extends StatefulWidget {
  const DeviceDetailsScreen({
    super.key,
    required this.device,
    this.onEdit,
    this.onOpenInterface,
  });

  final NetworkDevice device;
  final VoidCallback? onEdit;
  final VoidCallback? onOpenInterface;

  @override
  State<DeviceDetailsScreen> createState() => _DeviceDetailsScreenState();
}

class _DeviceDetailsScreenState extends State<DeviceDetailsScreen> {
  static const _online = Color(0xFF22A447);
  static const _offline = Color(0xFFE53935);

  /// لون قوة الإشارة اللاسلكية (dBm): أخضر ممتاز، أصفر مقبول، أحمر ضعيف.
  /// عتبات airMAX/واي‑فاي الشائعة: ≥ −65 جيد، −66..−78 متوسّط، < −78 ضعيف.
  Color _signalColor(BuildContext context, double dbm) {
    if (dbm >= -65) return _online;
    if (dbm >= -78) return const Color(0xFFF9A825); // أصفر
    return _offline;
  }

  /// يصيغ بايتات إلى وحدة مقروءة (B/KB/MB/GB/TB).
  String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var v = bytes / 1024.0;
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
  }

  static const Duration _autoRefreshEvery = Duration(seconds: 5);

  bool _loading = false;
  bool _busy = false; // منع تداخل عمليات الفحص.
  bool _wifiBusy = false; // أثناء تطبيق تعديل الواي‑فاي.
  Timer? _timer;
  DeviceLiveResult? _result;
  String? _hint; // ملاحظة إرشادية (ويب / بلا كلمة مرور…).
  bool _needsCreds = false; // الماركة تدعم التفاصيل لكن لا كلمة مرور محفوظة.

  NetworkDevice get _d => widget.device;

  /// إشارة Ubiquiti كل ثانية (دخول مرة واحدة) ما دامت الشاشة مفتوحة.
  UbntLiveSession? _live;
  Timer? _liveTimer;
  bool _livePolling = false;
  double? _liveSignal;

  void _startLive(String password) {
    if (_live != null || kIsWeb) return;
    _live = UbntLiveSession(host: _d.host, username: _d.username, password: password);
    _liveTimer = Timer.periodic(const Duration(seconds: 1), (_) => _pollLive());
  }

  Future<void> _pollLive() async {
    final live = _live;
    if (live == null || _livePolling || _busy || _wifiBusy) return;
    _livePolling = true;
    final r = await live.poll();
    _livePolling = false;
    final signal = r.metrics?.signalDbm;
    if (!mounted || signal == null) return;
    setState(() => _liveSignal = signal);
  }

  @override
  void initState() {
    super.initState();
    _refresh();
    // تحديث تلقائي حيّ طالما الشاشة مفتوحة (بلا وميض سبينر).
    if (!kIsWeb) {
      _timer = Timer.periodic(_autoRefreshEvery, (_) => _refresh(silent: true));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _liveTimer?.cancel();
    _live?.close();
    super.dispose();
  }

  Future<void> _refresh({bool silent = false}) async {
    if (kIsWeb) {
      setState(() {
        _hint =
            'القراءة المباشرة تعمل على تطبيق الأندرويد وأنت متصل بشبكة الشركة أو VPN. '
            'على الويب يمكنك فقط فتح واجهة الجهاز.';
        _result = null;
      });
      return;
    }
    if (_busy || _wifiBusy) return; // لا تَقرأ أثناء تعديل الواي‑فاي.
    _busy = true;
    if (!silent) setState(() => _loading = true);

    String? hint;
    var needsCreds = false;
    final password = await DeviceCredentialsStore.getPassword(_d.id);
    // Tenda يدخل بكلمة المرور فقط (بلا اسم مستخدم)؛ بقية الماركات تتطلّب الاثنين.
    final hasPw = password != null && password.isNotEmpty;
    final hasCreds = _d.vendor == NetworkDeviceVendor.tenda
        ? hasPw
        : (_d.username.isNotEmpty && hasPw);
    DeviceLiveResult result;
    if (_d.vendor == NetworkDeviceVendor.ubiquiti && hasCreds) {
      result = await fetchUbiquitiLive(
        host: _d.host,
        username: _d.username,
        password: password,
      );
      if (result.metrics?.signalDbm != null) _startLive(password);
    } else if (_d.vendor == NetworkDeviceVendor.mikrotik && hasCreds) {
      result = await fetchMikrotikLive(
        host: _d.host,
        username: _d.username,
        password: password,
      );
    } else if (_d.vendor == NetworkDeviceVendor.mimosa && hasCreds) {
      result = await fetchMimosaLive(
        host: _d.host,
        username: _d.username,
        password: password,
      );
    } else if (_d.vendor == NetworkDeviceVendor.huawei && hasCreds) {
      result = await fetchHuaweiLive(
        host: _d.host,
        username: _d.username,
        password: password,
      );
    } else if (_d.vendor == NetworkDeviceVendor.tplink && hasCreds) {
      result = await fetchTplinkLive(
        host: _d.host,
        username: _d.username,
        password: password,
      );
    } else if (_d.vendor == NetworkDeviceVendor.tenda && hasCreds) {
      result = await fetchTendaLive(
        host: _d.host,
        username: _d.username,
        password: password,
      );
    } else {
      result = await checkDeviceOnline(host: _d.host, port: _d.port);
      if (_d.vendor.supportsMetrics && !hasCreds) {
        needsCreds = true;
        hint =
            'لقراءة التفاصيل (CCQ والنويز…) أضف اسم المستخدم وكلمة مرور الجهاز. '
            'تُحفظ على هذا الجهاز فقط ولا تُرفع للسحابة.';
      } else if (!_d.vendor.supportsMetrics) {
        hint =
            'قراءة التفاصيل مدعومة حالياً لماركات Ubiquiti و MikroTik و Mimosa و Huawei و TP-Link و Tenda.';
      }
    }
    _busy = false;
    if (!mounted) return;
    setState(() {
      _result = result;
      _liveSignal = null;
      _hint = hint;
      _needsCreds = needsCreds;
      _loading = false;
    });
  }

  /// حوار تعديل اسم/كلمة الواي‑فاي (هواوي: النطاقان؛ TP-Link: الراوتر).
  Future<void> _editWifi() async {
    final password = await DeviceCredentialsStore.getPassword(_d.id);
    if (!mounted) return;
    if (_d.username.isEmpty || password == null || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('أضف اسم المستخدم وكلمة مرور الجهاز أولاً (زر «تعديل»).'),
      ));
      return;
    }
    final ssidCtrl = TextEditingController();
    final pwCtrl = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('تعديل الواي‑فاي'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: ssidCtrl,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: 'اسم الشبكة (SSID)',
                    helperText: _d.vendor == NetworkDeviceVendor.huawei
                        ? 'يُطبَّق على النطاقين 2.4 و5GHz'
                        : 'اسم شبكة الراوتر',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: pwCtrl,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'كلمة المرور الجديدة',
                    helperText: 'اتركها فارغة للإبقاء على الحالية (8 أحرف فأكثر)',
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _d.vendor == NetworkDeviceVendor.huawei
                      ? 'تنبيه: سيُعاد تشغيل الواي‑فاي وقد ينقطع المتصلون نحو ٣٠ ثانية.'
                      : 'تنبيه: سيُعاد تشغيل الواي‑فاي وقد ينقطع المتصلون لحظات.',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تطبيق'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final ssid = ssidCtrl.text.trim();
      final newPw = pwCtrl.text;
      if (ssid.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('اكتب اسم الشبكة (SSID).')));
        return;
      }
      if (newPw.isNotEmpty && newPw.length < 8) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('كلمة المرور يجب أن تكون 8 أحرف فأكثر.')));
        return;
      }
      setState(() => _wifiBusy = true);
      final res = _d.vendor == NetworkDeviceVendor.tplink
          ? await setTplinkWifi(
              host: _d.host,
              username: _d.username,
              password: password,
              ssid: ssid,
              wifiPassword: newPw.isEmpty ? null : newPw,
            )
          : await setHuaweiWifi(
              host: _d.host,
              username: _d.username,
              password: password,
              ssid: ssid,
              wifiPassword: newPw.isEmpty ? null : newPw,
            );
      if (!mounted) return;
      setState(() => _wifiBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res.ok
            ? 'تمّ تطبيق إعدادات الواي‑فاي على النطاقين ✅'
            : (res.error ?? 'تعذّر تطبيق الإعدادات.')),
        backgroundColor: res.ok ? null : Theme.of(context).colorScheme.error,
        duration: const Duration(seconds: 4),
      ));
    } finally {
      ssidCtrl.dispose();
      pwCtrl.dispose();
    }
  }

  // ===== قوائم خيارات اللاسلكي (قياسية، مثل Winbox) =====
  static bool _is5ghz(RouterWireless w) =>
      (w.band ?? '').contains('5ghz') ||
      (int.tryParse(w.frequency ?? '') ?? 0) >= 5000;

  static List<String> _freqOptions(RouterWireless w) {
    final out = <int>[];
    if (_is5ghz(w)) {
      out.addAll([5180, 5200, 5220, 5240, 5260, 5280, 5300, 5320]);
      for (var f = 5500; f <= 5700; f += 20) {
        out.add(f);
      }
      out.addAll([5745, 5765, 5785, 5805, 5825]);
    } else {
      for (var ch = 1; ch <= 13; ch++) {
        out.add(2412 + (ch - 1) * 5);
      }
      out.add(2484);
    }
    final cur = int.tryParse(w.frequency ?? '');
    if (cur != null && !out.contains(cur)) out.add(cur);
    out.sort();
    return out.map((e) => '$e').toList();
  }

  static List<String> _bandOptions(RouterWireless w) {
    final list = _is5ghz(w)
        ? ['5ghz-a', '5ghz-a/n', '5ghz-onlyn', '5ghz-a/n/ac', '5ghz-onlyac']
        : ['2ghz-b', '2ghz-b/g', '2ghz-b/g/n', '2ghz-onlyn', '2ghz-onlyg'];
    if (w.band != null && w.band!.isNotEmpty && !list.contains(w.band)) {
      list.insert(0, w.band!);
    }
    return list;
  }

  static List<String> _widthOptions(RouterWireless w) {
    final list = [
      '20mhz',
      '10mhz',
      '5mhz',
      '20/40mhz-Ce',
      '20/40mhz-eC',
      '20/40mhz-XX',
      '20/40/80mhz-Ceee',
      '20/40/80mhz-eCee',
    ];
    if (w.channelWidth != null &&
        w.channelWidth!.isNotEmpty &&
        !list.contains(w.channelWidth)) {
      list.insert(0, w.channelWidth!);
    }
    return list;
  }

  static const List<String> _rateChoices = [
    '6Mbps', '9Mbps', '12Mbps', '18Mbps', '24Mbps', '36Mbps', '48Mbps', '54Mbps',
  ];

  /// حوار تغيير إعدادات لاسلكي مايكروتك بقوائم اختيار. يرسل المتغيّر فقط.
  Future<void> _editMikrotikWireless(RouterWireless w) async {
    final password = await DeviceCredentialsStore.getPassword(_d.id);
    if (!mounted) return;
    if (_d.username.isEmpty || password == null || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('أضف اسم المستخدم وكلمة مرور الجهاز أولاً (زر «تعديل»).'),
      ));
      return;
    }
    final freqs = _freqOptions(w);
    final bands = _bandOptions(w);
    final widths = _widthOptions(w);
    var freq = w.frequency ?? (freqs.isNotEmpty ? freqs.first : '');
    var band = w.band ?? (bands.isNotEmpty ? bands.first : '');
    var width = w.channelWidth ?? (widths.isNotEmpty ? widths.first : '');
    var txpow = ''; // بلا تغيير.
    final selRates = {...w.supportedRates};
    final ssid = TextEditingController(text: w.ssid ?? '');
    final radio = TextEditingController(text: w.radioName ?? '');

    Widget dropdown(String label, String value, List<String> items,
            ValueChanged<String> onCh) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: DropdownButtonFormField<String>(
            initialValue: items.contains(value) ? value : items.first,
            isExpanded: true,
            decoration: InputDecoration(labelText: label),
            items: items
                .map((e) => DropdownMenuItem(
                    value: e,
                    child: Text(e, textDirection: TextDirection.ltr)))
                .toList(),
            onChanged: (v) => onCh(v ?? value),
          ),
        );

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            title: Text('إعدادات اللاسلكي: ${w.interfaceName}'),
            content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                dropdown('التردّد (MHz)', freq, freqs, (v) => setLocal(() => freq = v)),
                dropdown('الباند', band, bands, (v) => setLocal(() => band = v)),
                dropdown('عرض القناة', width, widths, (v) => setLocal(() => width = v)),
                dropdown('قوة الإرسال (dBm)', txpow, ['', ...List.generate(30, (i) => '${i + 1}')],
                    (v) => setLocal(() => txpow = v)),
                const SizedBox(height: 4),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text('الريتات المدعومة',
                      style: TextStyle(fontSize: 12, color: Theme.of(ctx).hintColor)),
                ),
                Wrap(
                  spacing: 6,
                  children: _rateChoices
                      .map((r) => FilterChip(
                            label: Text(r, textDirection: TextDirection.ltr),
                            selected: selRates.contains(r),
                            onSelected: (s) => setLocal(
                                () => s ? selRates.add(r) : selRates.remove(r)),
                          ))
                      .toList(),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ssid,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(labelText: 'SSID'),
                ),
                TextField(
                  controller: radio,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(labelText: 'radio-name'),
                ),
                const SizedBox(height: 10),
                Text(
                  '⚠️ تغيير التردّد/الباند/عرض القناة/الريت يقطع المتصلين، وقد لا ترجع أجهزتهم إن كانت مقفّلة على القديم.',
                  style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.error),
                ),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تطبيق')),
            ],
          ),
        ),
      );
      if (confirmed != true || !mounted) return;

      final changes = <String, String>{};
      void addIf(String key, String current, String now) {
        if (now.trim().isNotEmpty && now.trim() != current.trim()) {
          changes[key] = now.trim();
        }
      }
      addIf('frequency', w.frequency ?? '', freq);
      addIf('band', w.band ?? '', band);
      addIf('channel-width', w.channelWidth ?? '', width);
      addIf('ssid', w.ssid ?? '', ssid.text);
      addIf('radio-name', w.radioName ?? '', radio.text);
      final rateSel = (_rateChoices.where(selRates.contains)).join(',');
      if (rateSel.isNotEmpty && rateSel != w.supportedRates.join(',')) {
        changes['rate-set'] = 'configured';
        changes['supported-rates-a/g'] = rateSel;
        changes['basic-rates-a/g'] = rateSel;
      }
      if (txpow.trim().isNotEmpty) {
        changes['tx-power-mode'] = 'all-rates-fixed';
        changes['tx-power'] = txpow.trim();
      }
      if (changes.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('لا توجد تغييرات.')));
        return;
      }
      setState(() => _wifiBusy = true);
      final res = await setMikrotikWireless(
        host: _d.host,
        username: _d.username,
        password: password,
        interfaceId: w.id,
        interfaceName: w.interfaceName,
        changes: changes,
      );
      if (!mounted) return;
      setState(() => _wifiBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res.ok
            ? 'تمّ تطبيق إعدادات اللاسلكي ✅'
            : (res.error ?? 'تعذّر تطبيق الإعدادات.')),
        backgroundColor: res.ok ? null : Theme.of(context).colorScheme.error,
        duration: const Duration(seconds: 4),
      ));
    } finally {
      ssid.dispose();
      radio.dispose();
    }
  }

  /// خيارات عرض القناة لأجهزة airOS (أرقام ميغاهرتز) مع إدراج القيمة الحالية.
  static List<String> _ubntWidthOptions(RouterWireless w) {
    final list = ['5', '10', '20', '40'];
    final cur = RegExp(r'\d+').firstMatch(w.channelWidth ?? '')?.group(0);
    if (cur != null && !list.contains(cur)) list.insert(0, cur);
    return list;
  }

  /// حوار تغيير تردّد/عرض قناة جهاز Ubiquiti/airOS بقوائم اختيار. يُطبّق حيّاً
  /// عبر [setUbiquitiWireless] (نموذج link.cgi + apply.cgi). ⚠️ يقطع المتصلين.
  Future<void> _editUbiquitiWireless(RouterWireless w) async {
    final password = await DeviceCredentialsStore.getPassword(_d.id);
    if (!mounted) return;
    if (_d.username.isEmpty || password == null || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('أضف اسم المستخدم وكلمة مرور الجهاز أولاً (زر «تعديل»).'),
      ));
      return;
    }
    final freqs = _freqOptions(w);
    final widths = _ubntWidthOptions(w);
    final curWidth = RegExp(r'\d+').firstMatch(w.channelWidth ?? '')?.group(0) ?? '20';
    var freq = (w.frequency != null && freqs.contains(w.frequency))
        ? w.frequency!
        : (freqs.isNotEmpty ? freqs.first : '');
    var width = widths.contains(curWidth) ? curWidth : widths.first;

    Widget dropdown(String label, String value, List<String> items,
            ValueChanged<String> onCh) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: DropdownButtonFormField<String>(
            initialValue: items.contains(value) ? value : items.first,
            isExpanded: true,
            decoration: InputDecoration(labelText: label),
            items: items
                .map((e) => DropdownMenuItem(
                    value: e,
                    child: Text(e, textDirection: TextDirection.ltr)))
                .toList(),
            onChanged: (v) => onCh(v ?? value),
          ),
        );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('إعدادات اللاسلكي: ${w.interfaceName}'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              dropdown('التردّد (MHz)', freq, freqs, (v) => setLocal(() => freq = v)),
              dropdown('عرض القناة (MHz)', width, widths, (v) => setLocal(() => width = v)),
              const SizedBox(height: 10),
              Text(
                '⚠️ تغيير التردّد أو عرض القناة يقطع الوصلة والمتصلين لحظة التطبيق، '
                'وقد لا ترجع أجهزتهم إن كانت مقفّلة على التردّد القديم.',
                style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.error),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تطبيق')),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    final changes = <String, String>{};
    if (freq.isNotEmpty && freq != (w.frequency ?? '')) changes['frequency'] = freq;
    if (width.isNotEmpty && width != curWidth) changes['channelWidth'] = width;
    if (changes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('لا توجد تغييرات.')));
      return;
    }

    setState(() => _wifiBusy = true);
    final res = await setUbiquitiWireless(
      host: _d.host,
      username: _d.username,
      password: password,
      changes: changes,
    );
    if (!mounted) return;
    setState(() => _wifiBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(res.ok
          ? 'تمّ تطبيق التردّد ✅ (قد ينقطع الاتصال لثوانٍ)'
          : (res.error ?? 'تعذّر تطبيق الإعدادات.')),
      backgroundColor: res.ok ? null : Theme.of(context).colorScheme.error,
      duration: const Duration(seconds: 4),
    ));
  }

  /// إعادة تشغيل جهاز Ubiquiti عبر [rebootUbiquiti] — بتأكيد مزدوج لأنها
  /// تقطع كل المتصلين ~دقيقة.
  Future<void> _rebootUbiquitiDevice() async {
    final password = await DeviceCredentialsStore.getPassword(_d.id);
    if (!mounted) return;
    if (_d.username.isEmpty || password == null || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('أضف اسم المستخدم وكلمة مرور الجهاز أولاً (زر «تعديل»).'),
      ));
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إعادة تشغيل الجهاز'),
        content: Text(
          'سيُعاد تشغيل «${_d.name}» وينقطع كل المتصلين لمدة دقيقة تقريباً.\n'
          'هل أنت متأكد؟',
          style: TextStyle(color: Theme.of(ctx).colorScheme.error),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('نعم، أعد التشغيل'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _wifiBusy = true);
    final res = await rebootUbiquiti(
      host: _d.host,
      username: _d.username,
      password: password,
    );
    if (!mounted) return;
    setState(() => _wifiBusy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(res.ok
          ? 'أُرسل أمر إعادة التشغيل ✅ (يعود الجهاز خلال دقيقة تقريباً)'
          : (res.error ?? 'تعذّرت إعادة التشغيل.')),
      backgroundColor: res.ok ? null : Theme.of(context).colorScheme.error,
      duration: const Duration(seconds: 4),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_d.name),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'فحص الآن',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          if (!kIsWeb && _d.vendor == NetworkDeviceVendor.ubiquiti)
            IconButton(
              tooltip: 'إعادة تشغيل الجهاز',
              onPressed: _wifiBusy ? null : _rebootUbiquitiDevice,
              icon: const Icon(Icons.restart_alt_rounded),
            ),
          if (widget.onEdit != null)
            IconButton(
              tooltip: 'تعديل',
              onPressed: widget.onEdit,
              icon: const Icon(Icons.edit_rounded),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _statusCard(context),
            if (!kIsWeb) ...[
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.autorenew_rounded,
                      size: 13, color: Theme.of(context).hintColor),
                  const SizedBox(width: 4),
                  Text(
                    'يُحدَّث تلقائيًا كل 5 ثوانٍ',
                    style: TextStyle(
                        fontSize: 11.5, color: Theme.of(context).hintColor),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            Text(
              'التفاصيل اللاسلكية',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            _metricsBody(context),
            if (_hint != null) ...[
              const SizedBox(height: 12),
              _note(context, _hint!),
            ],
            if (_needsCreds && widget.onEdit != null) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: widget.onEdit,
                  icon: const Icon(Icons.vpn_key_rounded),
                  label: const Text('أضف كلمة المرور'),
                ),
              ),
            ],
            if (!kIsWeb &&
                (_d.vendor == NetworkDeviceVendor.huawei ||
                    _d.vendor == NetworkDeviceVendor.tplink)) ...[
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _wifiBusy ? null : _editWifi,
                  icon: _wifiBusy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.wifi_rounded),
                  label: Text(_wifiBusy
                      ? 'جارٍ التطبيق… لا تُغلق الشاشة'
                      : 'تعديل اسم/كلمة الواي‑فاي'),
                ),
              ),
            ],
            const SizedBox(height: 20),
            if (widget.onOpenInterface != null)
              OutlinedButton.icon(
                onPressed: widget.onOpenInterface,
                icon: const Icon(Icons.open_in_new_rounded),
                label: const Text('فتح الواجهة الخارجية'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _statusCard(BuildContext context) {
    final r = _result;
    final known = r != null && !_loading;
    final online = r?.online == true;
    final color = !known ? Theme.of(context).disabledColor : (online ? _online : _offline);
    final text = _loading
        ? 'جارٍ الفحص…'
        : r == null
            ? 'بانتظار الفحص'
            : online
                ? (r.latencyMs != null ? 'متصل · ${r.latencyMs}ms' : 'متصل')
                : 'غير متصل';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_loading)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Container(
                    width: 14,
                    height: 14,
                    decoration:
                        BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                const SizedBox(width: 8),
                Text(
                  text,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
                const Spacer(),
                Chip(
                  label: Text(_d.type.label),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const Divider(height: 20),
            _kv('الماركة', _d.vendor.label),
            _kv('العنوان', _d.host),
            if (_d.username.isNotEmpty) _kv('المستخدم', _d.username),
          ],
        ),
      ),
    );
  }

  Widget _metricsBody(BuildContext context) {
    final r = _result;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (r?.error != null && r!.error!.isNotEmpty) {
      return _note(context, r.error!, isError: true);
    }
    final m = r?.metrics;
    if (m == null || !m.hasAnyValue) {
      return _note(
        context,
        kIsWeb
            ? 'افتح من تطبيق الأندرويد لرؤية التفاصيل.'
            : 'لا توجد تفاصيل بعد. اضغط «فحص الآن» وتأكد من بيانات الدخول والاتصال بالشبكة.',
      );
    }
    final tiles = <Widget>[
      if (m.ccqPercent != null)
        _metricTile('CCQ', '${m.ccqPercent!.toStringAsFixed(0)}%',
            Icons.speed_rounded, const Color(0xFF22A447)),
      if (m.noiseDbm != null)
        _metricTile('النويز', '${m.noiseDbm!.toStringAsFixed(0)} dBm',
            Icons.graphic_eq_rounded, const Color(0xFFF57C00)),
      if (m.rssi != null)
        _metricTile('RSSI', m.rssi!.toStringAsFixed(0), Icons.wifi_rounded,
            const Color(0xFF6A4CAF)),
      if (m.txRateMbps != null)
        _metricTile('إرسال', '${m.txRateMbps!.toStringAsFixed(0)} Mbps',
            Icons.upload_rounded, const Color(0xFF1B7F5C)),
      if (m.rxRateMbps != null)
        _metricTile('استلام', '${m.rxRateMbps!.toStringAsFixed(0)} Mbps',
            Icons.download_rounded, const Color(0xFF1261A6)),
      if (m.distanceKm != null)
        _metricTile('المسافة', '${m.distanceKm!.toStringAsFixed(1)} كم',
            Icons.straighten_rounded, const Color(0xFF00897B)),
      // قياسات الفايبر (ONT هواوي).
      if (m.rxPowerDbm != null)
        _metricTile('استقبال ضوئي', '${m.rxPowerDbm!.toStringAsFixed(2)} dBm',
            Icons.wb_incandescent_rounded, const Color(0xFF0877F9)),
      if (m.txPowerDbm != null)
        _metricTile('إرسال ضوئي', '${m.txPowerDbm!.toStringAsFixed(2)} dBm',
            Icons.flare_rounded, const Color(0xFF1B7F5C)),
      if (m.temperatureC != null)
        _metricTile('الحرارة', '${m.temperatureC!.toStringAsFixed(0)}°C',
            Icons.thermostat_rounded, const Color(0xFFF57C00)),
      if (m.losAlarm != null)
        _metricTile(
            'الفايبر',
            m.losAlarm! ? 'مقطوع (LOS)' : 'سليم',
            m.losAlarm! ? Icons.link_off_rounded : Icons.link_rounded,
            m.losAlarm! ? const Color(0xFFE53935) : const Color(0xFF22A447)),
      // قياسات راوتر التوزيع (MikroTik).
      if (m.router?.cpuLoadPct != null)
        _metricTile('المعالج', '${m.router!.cpuLoadPct!.toStringAsFixed(0)}%',
            Icons.memory_rounded, const Color(0xFF0877F9)),
      if (m.router?.memUsedPct != null)
        _metricTile('الذاكرة', '${m.router!.memUsedPct!.toStringAsFixed(0)}%',
            Icons.sd_card_rounded, const Color(0xFF6A4CAF)),
      if (m.router?.voltage != null)
        _metricTile('الجهد', '${m.router!.voltage!.toStringAsFixed(1)}V',
            Icons.bolt_rounded, const Color(0xFFF57C00)),
    ];
    final clients = m.clients;
    final router = m.router;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (m.essid != null && m.essid!.isNotEmpty) ...[
          _kv('اسم البث (SSID)', m.essid!),
          const SizedBox(height: 8),
        ],
        if (router != null) ...[
          if (router.boardName != null) _kv('اللوحة', router.boardName!),
          if (router.version != null) _kv('RouterOS', router.version!),
          if (router.uptime != null) _kv('مدة التشغيل', router.uptime!),
          if (router.wanType != null) _kv('نوع WAN', router.wanType!),
          if (router.wanIp != null) _kv('IP العام (WAN)', router.wanIp!),
          const SizedBox(height: 8),
        ],
        if (m.signalDbm != null) ...[
          SignalBar(dbm: _liveSignal ?? m.signalDbm!),
          const SizedBox(height: 12),
        ],
        if (tiles.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: tiles),
        if (router != null)
          ...router.wireless.map((w) => Padding(
                padding: const EdgeInsets.only(top: 16),
                child: _wirelessCard(context, w),
              )),
        if (router != null && router.interfaces.isNotEmpty) ...[
          const SizedBox(height: 16),
          _interfacesSection(context, router.interfaces),
        ],
        if (clients != null && clients.isNotEmpty) ...[
          const SizedBox(height: 16),
          _clientsSection(context, clients),
        ],
      ],
    );
  }

  /// صياغة سرعة (بت/ثانية) إلى نص مختصر: bps/Kbps/Mbps/Gbps.
  static String _fmtBps(double? bps) {
    if (bps == null) return '—';
    if (bps >= 1e9) return '${(bps / 1e9).toStringAsFixed(2)} Gbps';
    if (bps >= 1e6) return '${(bps / 1e6).toStringAsFixed(1)} Mbps';
    if (bps >= 1e3) return '${(bps / 1e3).toStringAsFixed(0)} Kbps';
    return '${bps.toStringAsFixed(0)} bps';
  }

  Widget _wirelessCard(BuildContext context, RouterWireless w) {
    final hint = Theme.of(context).hintColor;
    Widget row(String k, String? v) => (v == null || v.isEmpty)
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              SizedBox(width: 120, child: Text(k, style: TextStyle(fontSize: 12.5, color: hint))),
              Expanded(
                child: Text(v,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              ),
            ]),
          );
    final chan = [
      if (w.frequency != null) '${w.frequency} MHz',
      if (w.channelWidth != null) w.channelWidth,
      if (w.band != null) w.band,
    ].whereType<String>().join(' · ');
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.wifi_tethering_rounded, size: 18),
            const SizedBox(width: 6),
            Text('لاسلكي: ${w.interfaceName}',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
            const Spacer(),
            if (w.registeredClients != null)
              Text('${w.registeredClients} متصل',
                  style: TextStyle(fontSize: 12, color: hint)),
          ]),
          const SizedBox(height: 8),
          row('SSID', w.ssid),
          row('الاسم', w.radioName),
          row('الوضع', w.mode),
          row('القناة/التردّد', chan.isEmpty ? null : chan),
          row('النويز', w.noiseFloorDbm == null ? null : '${w.noiseFloorDbm!.toStringAsFixed(0)} dBm'),
          row('CCQ', w.overallCcq == null ? null : '${w.overallCcq!.toStringAsFixed(0)}%'),
          row('قوة الإرسال', w.txPower),
          row('الريتات', w.supportedRates.isEmpty ? null : w.supportedRates.join(', ')),
          if (!kIsWeb && w.editable) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _wifiBusy
                    ? null
                    : () => _d.vendor == NetworkDeviceVendor.ubiquiti
                        ? _editUbiquitiWireless(w)
                        : _editMikrotikWireless(w),
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: const Text('تغيير إعدادات اللاسلكي'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _interfacesSection(BuildContext context, List<RouterInterface> ifaces) {
    final up = ifaces.where((i) => i.running).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.settings_ethernet_rounded, size: 18),
            const SizedBox(width: 6),
            Text(
              'المنافذ ($up/${ifaces.length})',
              style:
                  const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...ifaces.map(
          (i) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: i.running
                        ? _online
                        : Theme.of(context).disabledColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    i.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
                if (i.running && (i.rxBps != null || i.txBps != null)) ...[
                  Icon(Icons.download_rounded,
                      size: 13, color: Theme.of(context).hintColor),
                  Text(_fmtBps(i.rxBps),
                      style: TextStyle(
                          fontSize: 11, color: Theme.of(context).hintColor)),
                  const SizedBox(width: 6),
                  Icon(Icons.upload_rounded,
                      size: 13, color: Theme.of(context).hintColor),
                  Text(_fmtBps(i.txBps),
                      style: TextStyle(
                          fontSize: 11, color: Theme.of(context).hintColor)),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _clientsSection(BuildContext context, List<ConnectedClient> clients) {
    final online = clients.where((c) => c.online).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.devices_rounded, size: 18),
            const SizedBox(width: 6),
            Text(
              'الأجهزة المتصلة ($online/${clients.length})',
              style:
                  const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...clients.map(
          (c) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: c.online ? _online : Theme.of(context).disabledColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Icon(c.wifi ? Icons.wifi_rounded : Icons.lan_rounded,
                    size: 15, color: Theme.of(context).hintColor),
                const SizedBox(width: 6),
                // مؤشّر قوة الإشارة الملوّن (أخضر/أصفر/أحمر) للعملاء اللاسلكيين.
                if (c.signalDbm != null) ...[
                  Icon(Icons.signal_cellular_alt_rounded,
                      size: 15, color: _signalColor(context, c.signalDbm!)),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      if (c.signalDbm != null ||
                          c.txRate != null ||
                          c.leaseRemaining != null ||
                          c.rxBytes != null ||
                          c.txBytes != null)
                        Text(
                          [
                            if (c.signalDbm != null) '${c.signalDbm!.toStringAsFixed(0)} dBm',
                            if (c.ccq != null) 'CCQ ${c.ccq!.toStringAsFixed(0)}%',
                            if (c.txRate != null) 'TX ${c.txRate}',
                            if (c.rxBytes != null || c.txBytes != null)
                              '⇅ ${_fmtBytes((c.rxBytes ?? 0) + (c.txBytes ?? 0))}',
                            if (c.leaseRemaining != null) 'DHCP ${c.leaseRemaining}',
                          ].join(' · '),
                          textDirection: TextDirection.ltr,
                          style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                        ),
                    ],
                  ),
                ),
                if (c.ip.isNotEmpty)
                  Text(c.ip,
                      style: TextStyle(
                          fontSize: 12, color: Theme.of(context).hintColor)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _metricTile(String label, String value, IconData icon, Color color) {
    return Container(
      width: 104,
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
                color: color, fontWeight: FontWeight.w900, fontSize: 15),
          ),
          Text(label, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 90,
              child:
                  Text(k, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            Expanded(child: Text(v)),
          ],
        ),
      );

  Widget _note(BuildContext context, String text, {bool isError = false}) {
    final color = isError ? _offline : Theme.of(context).colorScheme.outline;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(isError ? Icons.error_rounded : Icons.info_rounded,
              color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: SelectableText(text)),
          if (isError) ...[
            const SizedBox(width: 6),
            IconButton(
              icon: const Icon(Icons.copy_rounded, size: 20),
              tooltip: 'نسخ التشخيص',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('تم نسخ التشخيص')),
                  );
                }
              },
            ),
          ],
        ],
      ),
    );
  }
}
