import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../models/network_device.dart';
import '../services/device_credentials_store.dart';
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

  static const Duration _autoRefreshEvery = Duration(seconds: 5);

  bool _loading = false;
  bool _busy = false; // منع تداخل عمليات الفحص.
  bool _wifiBusy = false; // أثناء تطبيق تعديل الواي‑فاي.
  Timer? _timer;
  DeviceLiveResult? _result;
  String? _hint; // ملاحظة إرشادية (ويب / بلا كلمة مرور…).
  bool _needsCreds = false; // الماركة تدعم التفاصيل لكن لا كلمة مرور محفوظة.

  NetworkDevice get _d => widget.device;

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
    final hasCreds =
        _d.username.isNotEmpty && password != null && password.isNotEmpty;
    DeviceLiveResult result;
    if (_d.vendor == NetworkDeviceVendor.ubiquiti && hasCreds) {
      result = await fetchUbiquitiLive(
        host: _d.host,
        username: _d.username,
        password: password,
      );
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
    } else {
      result = await checkDeviceOnline(host: _d.host, port: _d.port);
      if (_d.vendor.supportsMetrics && !hasCreds) {
        needsCreds = true;
        hint =
            'لقراءة التفاصيل (CCQ والنويز…) أضف اسم المستخدم وكلمة مرور الجهاز. '
            'تُحفظ على هذا الجهاز فقط ولا تُرفع للسحابة.';
      } else if (!_d.vendor.supportsMetrics) {
        hint =
            'قراءة التفاصيل مدعومة حالياً لماركات Ubiquiti و MikroTik و Mimosa و Huawei.';
      }
    }
    _busy = false;
    if (!mounted) return;
    setState(() {
      _result = result;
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
      if (m.signalDbm != null)
        _metricTile('الإشارة', '${m.signalDbm!.toStringAsFixed(0)} dBm',
            Icons.network_cell_rounded, const Color(0xFF0877F9)),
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
    ];
    final clients = m.clients;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (m.essid != null && m.essid!.isNotEmpty) ...[
          _kv('اسم البث (SSID)', m.essid!),
          const SizedBox(height: 8),
        ],
        if (tiles.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: tiles),
        if (clients != null && clients.isNotEmpty) ...[
          const SizedBox(height: 16),
          _clientsSection(context, clients),
        ],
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
                Expanded(
                  child: Text(
                    c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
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
