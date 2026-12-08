import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/network_device.dart';
import '../services/network_devices_service.dart';
import '../services/device_credentials_store.dart';
import '../services/ubiquiti_live.dart'
    if (dart.library.io) '../services/ubiquiti_live_io.dart';
import 'device_details_screen.dart';

/// «قائمة الأجهزة»: مراقبة أجهزة شبكة الوكيل (لنكات/سكترات/بث-استلام).
/// تعرض لكل جهاز حالته الحيّة (متصل/غير متصل) التي يفحصها السيرفر، مع إضافة/تعديل/
/// حذف وفتح واجهة الجهاز في المتصفح.
class DevicesMonitorScreen extends StatefulWidget {
  const DevicesMonitorScreen({
    super.key,
    this.service,
    this.initialDevices,
    this.initialStatuses,
  });

  final NetworkDevicesService? service;
  final List<NetworkDevice>? initialDevices;
  final Map<String, NetworkDeviceStatus>? initialStatuses;

  @override
  State<DevicesMonitorScreen> createState() => _DevicesMonitorScreenState();
}

class _DevicesMonitorScreenState extends State<DevicesMonitorScreen> {
  late final NetworkDevicesService _service =
      widget.service ?? NetworkDevicesService();

  List<NetworkDevice> _devices = const [];
  Map<String, NetworkDeviceStatus> _statuses = const {};
  bool _loading = true;
  String? _error;
  NetworkDeviceType? _filter; // null = الكل

  static const _online = Color(0xFF22A447);
  static const _offline = Color(0xFFE53935);
  static const _unknown = Color(0xFF9AA0A6);

  @override
  void initState() {
    super.initState();
    if (widget.initialDevices != null) {
      _devices = widget.initialDevices!;
      _statuses = widget.initialStatuses ?? const {};
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final devices = await _service.loadDevices();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _statuses = const {}; // تُملأ من الفحص الحيّ، لا من حالة قديمة.
        _loading = false;
      });
      _runLiveChecks();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'تعذّر تحميل الأجهزة';
        _loading = false;
      });
    }
  }

  /// يفحص كل جهاز حيًّا (اتصال TCP) على أندرويد ويحدّث التايل فور وصول نتيجته.
  /// على الويب لا فحص (قيود المتصفّح) فتبقى الحالة «بانتظار الفحص».
  void _runLiveChecks() {
    if (kIsWeb) return;
    for (final d in _devices) {
      if (d.host.trim().isEmpty) continue;
      checkDeviceOnline(host: d.host, port: d.port).then((r) {
        if (!mounted) return;
        setState(() {
          _statuses = {
            ..._statuses,
            d.id: NetworkDeviceStatus(
              online: r.online,
              latencyMs: r.latencyMs,
              known: true,
            ),
          };
        });
      }).catchError((_) {});
    }
  }

  NetworkDeviceStatus _statusOf(NetworkDevice d) =>
      _statuses[d.id] ?? NetworkDeviceStatus.unknown;

  Color _colorOf(NetworkDeviceStatus s) {
    if (!s.known) return _unknown;
    return s.online ? _online : _offline;
  }

  IconData _typeIcon(NetworkDeviceType t) => switch (t) {
        NetworkDeviceType.link => Icons.compare_arrows_rounded,
        NetworkDeviceType.sector => Icons.cell_tower_rounded,
        NetworkDeviceType.cpe => Icons.router_rounded,
      };

  List<NetworkDevice> get _visible => _filter == null
      ? _devices
      : _devices.where((d) => d.type == _filter).toList();

  Future<void> _openInterface(NetworkDevice d) async {
    final uri = Uri.tryParse(d.managementUrl);
    if (uri == null) {
      _toast('عنوان غير صالح');
      return;
    }
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) _toast('تعذّر فتح واجهة الجهاز');
    } catch (_) {
      _toast('تعذّر فتح واجهة الجهاز');
    }
  }

  Future<void> _addOrEdit({NetworkDevice? existing}) async {
    final hasStored =
        existing != null && await DeviceCredentialsStore.hasPassword(existing.id);
    if (!mounted) return;
    final result = await showModalBottomSheet<DeviceFormResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          _DeviceFormSheet(existing: existing, hasStoredPassword: hasStored),
    );
    if (result == null) return;
    try {
      final saved = await _service.saveDevice(result.device);
      final pw = result.newPassword;
      if (pw != null && pw.isNotEmpty) {
        await DeviceCredentialsStore.setPassword(saved.id, pw);
      }
      _toast(existing == null ? 'تمت إضافة الجهاز' : 'تم حفظ التعديل');
      await _load();
    } catch (_) {
      _toast('تعذّر الحفظ');
    }
  }

  Future<void> _openDetails(NetworkDevice d) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DeviceDetailsScreen(
          device: d,
          onEdit: () => _addOrEdit(existing: d),
          onOpenInterface: () => _openInterface(d),
        ),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _delete(NetworkDevice d) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف الجهاز'),
        content: Text('حذف «${d.name}» من قائمة الأجهزة؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _offline),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    try {
      await _service.deleteDevice(d.id);
      await DeviceCredentialsStore.deletePassword(d.id);
      _toast('تم الحذف');
      await _load();
    } catch (_) {
      _toast('تعذّر الحذف');
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('قائمة الأجهزة'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _addOrEdit(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('إضافة جهاز'),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _centered(Icons.wifi_off_rounded, _error!, action: _load);
    }
    if (_devices.isEmpty) {
      return _centered(
        Icons.router_rounded,
        'لا توجد أجهزة بعد.\nأضف أجهزتك لمراقبة حالتها.',
      );
    }
    final visible = _visible;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        children: [
          _summaryBar(),
          const SizedBox(height: 10),
          _filterChips(),
          const SizedBox(height: 8),
          if (visible.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 48),
              child: Center(child: Text('لا أجهزة بهذا النوع')),
            )
          else
            for (final d in visible) _deviceTile(d),
        ],
      ),
    );
  }

  Widget _summaryBar() {
    var online = 0, offline = 0, unknown = 0;
    for (final d in _devices) {
      final s = _statusOf(d);
      if (!s.known) {
        unknown++;
      } else if (s.online) {
        online++;
      } else {
        offline++;
      }
    }
    Widget pill(Color c, IconData i, String label, int n) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: c.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.withValues(alpha: 0.35)),
            ),
            child: Column(
              children: [
                Icon(i, color: c, size: 20),
                const SizedBox(height: 2),
                Text('$n',
                    style: TextStyle(
                        color: c, fontWeight: FontWeight.w900, fontSize: 18)),
                Text(label, style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
        );
    return Row(
      children: [
        pill(_online, Icons.check_circle_rounded, 'متصل', online),
        const SizedBox(width: 8),
        pill(_offline, Icons.cancel_rounded, 'غير متصل', offline),
        const SizedBox(width: 8),
        pill(_unknown, Icons.help_rounded, 'غير مفحوص', unknown),
      ],
    );
  }

  Widget _filterChips() {
    Widget chip(String label, NetworkDeviceType? type) {
      final selected = _filter == type;
      return Padding(
        padding: const EdgeInsets.only(left: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: selected,
          onSelected: (_) => setState(() => _filter = type),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip('الكل', null),
          for (final t in NetworkDeviceType.values) chip(t.label, t),
        ],
      ),
    );
  }

  Widget _deviceTile(NetworkDevice d) {
    final colors = Theme.of(context).colorScheme;
    final s = _statusOf(d);
    final color = _colorOf(s);
    final statusText = !s.known
        ? 'بانتظار الفحص'
        : s.online
            ? (s.latencyMs != null ? 'متصل · ${s.latencyMs}ms' : 'متصل')
            : 'غير متصل';
    final sub = <String>[
      d.type.label,
      d.host,
      statusText,
      if (s.known && s.lastChangeAt > 0) arabicSince(s.lastChangeAt),
    ].join(' · ');

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => _openDetails(d),
        leading: Stack(
          alignment: Alignment.bottomRight,
          children: [
            CircleAvatar(
              backgroundColor: color.withValues(alpha: 0.15),
              child: Icon(_typeIcon(d.type), color: color),
            ),
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: colors.surface, width: 2),
              ),
            ),
          ],
        ),
        title: Text(d.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(sub,
            maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: PopupMenuButton<String>(
          onSelected: (v) {
            switch (v) {
              case 'details':
                _openDetails(d);
              case 'open':
                _openInterface(d);
              case 'edit':
                _addOrEdit(existing: d);
              case 'delete':
                _delete(d);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(
              value: 'details',
              child: ListTile(
                leading: Icon(Icons.insights_rounded),
                title: Text('التفاصيل'),
              ),
            ),
            PopupMenuItem(
              value: 'open',
              child: ListTile(
                leading: Icon(Icons.open_in_new_rounded),
                title: Text('فتح الواجهة الخارجية'),
              ),
            ),
            PopupMenuItem(
              value: 'edit',
              child: ListTile(
                leading: Icon(Icons.edit_rounded),
                title: Text('تعديل'),
              ),
            ),
            PopupMenuItem(
              value: 'delete',
              child: ListTile(
                leading: Icon(Icons.delete_rounded),
                title: Text('حذف'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _centered(IconData icon, String text, {VoidCallback? action}) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 64, color: Theme.of(context).disabledColor),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(text, textAlign: TextAlign.center),
          ),
          if (action != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: action,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ],
      ),
    );
  }
}

/// نتيجة نموذج الجهاز: الجهاز، وكلمة مرور جديدة نصّاً (null = بلا تغيير).
class DeviceFormResult {
  const DeviceFormResult({required this.device, this.newPassword});

  final NetworkDevice device;
  final String? newPassword;
}

/// نموذج إضافة/تعديل جهاز، يُرجع [DeviceFormResult] عند الحفظ أو null عند الإلغاء.
class _DeviceFormSheet extends StatefulWidget {
  const _DeviceFormSheet({this.existing, this.hasStoredPassword = false});

  final NetworkDevice? existing;
  final bool hasStoredPassword;

  @override
  State<_DeviceFormSheet> createState() => _DeviceFormSheetState();
}

class _DeviceFormSheetState extends State<_DeviceFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _host =
      TextEditingController(text: widget.existing?.host ?? '');
  late final TextEditingController _port = TextEditingController(
      text: widget.existing?.port != null ? '${widget.existing!.port}' : '');
  late final TextEditingController _note =
      TextEditingController(text: widget.existing?.note ?? '');
  late final TextEditingController _username =
      TextEditingController(text: widget.existing?.username ?? '');
  final TextEditingController _password = TextEditingController();
  late NetworkDeviceType _type =
      widget.existing?.type ?? NetworkDeviceType.link;
  late NetworkDeviceVendor _vendor =
      widget.existing?.vendor ?? NetworkDeviceVendor.ubiquiti;
  bool _obscure = true;

  @override
  void dispose() {
    _name.dispose();
    _host.dispose();
    _port.dispose();
    _note.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final base = widget.existing ??
        const NetworkDevice(
          id: '',
          name: '',
          type: NetworkDeviceType.link,
          host: '',
        );
    final device = base.copyWith(
      name: _name.text.trim(),
      type: _type,
      host: _host.text.trim(),
      vendor: _vendor,
      username: _username.text.trim(),
      port: int.tryParse(_port.text.trim()),
      clearPort: _port.text.trim().isEmpty,
      note: _note.text.trim(),
    );
    final pass = _password.text;
    Navigator.pop(
      context,
      DeviceFormResult(device: device, newPassword: pass.isEmpty ? null : pass),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 16 + bottom),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            Text(
              widget.existing == null ? 'إضافة جهاز' : 'تعديل الجهاز',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _name,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'اسم الجهاز',
                hintText: 'مثال: لنك البرج الرئيسي',
                prefixIcon: Icon(Icons.badge_rounded),
              ),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'أدخل اسم الجهاز' : null,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<NetworkDeviceType>(
              initialValue: _type,
              decoration: const InputDecoration(
                labelText: 'النوع',
                prefixIcon: Icon(Icons.category_rounded),
              ),
              items: [
                for (final t in NetworkDeviceType.values)
                  DropdownMenuItem(value: t, child: Text(t.label)),
              ],
              onChanged: (v) => setState(() => _type = v ?? _type),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<NetworkDeviceVendor>(
              initialValue: _vendor,
              decoration: const InputDecoration(
                labelText: 'الماركة',
                prefixIcon: Icon(Icons.memory_rounded),
              ),
              items: [
                for (final v in NetworkDeviceVendor.values)
                  DropdownMenuItem(value: v, child: Text(v.label)),
              ],
              onChanged: (v) => setState(() => _vendor = v ?? _vendor),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _host,
              textInputAction: TextInputAction.next,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'العنوان (IP)',
                hintText: 'مثال: 185.10.20.30',
                prefixIcon: Icon(Icons.lan_rounded),
              ),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'أدخل عنوان الجهاز' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _port,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'منفذ الفحص (اختياري)',
                hintText: 'افتراضي 80',
                prefixIcon: Icon(Icons.settings_ethernet_rounded),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                const Icon(Icons.vpn_key_rounded, size: 18),
                const SizedBox(width: 6),
                Text(
                  'بيانات الدخول (لقراءة التفاصيل)',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _vendor.supportsMetrics
                  ? 'يقرأ السيرفر CCQ والنويز وبقية التفاصيل من الجهاز.'
                  : 'قراءة التفاصيل مدعومة حالياً لماركة Ubiquiti فقط.',
              style: TextStyle(
                fontSize: 11.5,
                color: Theme.of(context).hintColor,
              ),
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _username,
              textInputAction: TextInputAction.next,
              autofillHints: const [],
              decoration: const InputDecoration(
                labelText: 'اسم المستخدم',
                hintText: 'مثال: ubnt',
                prefixIcon: Icon(Icons.person_rounded),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _password,
              obscureText: _obscure,
              decoration: InputDecoration(
                labelText: widget.hasStoredPassword
                    ? 'كلمة المرور (اتركها فارغة للإبقاء على الحالية)'
                    : 'كلمة المرور',
                prefixIcon: const Icon(Icons.lock_rounded),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _note,
              decoration: const InputDecoration(
                labelText: 'ملاحظة (اختياري)',
                prefixIcon: Icon(Icons.sticky_note_2_rounded),
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _submit,
              icon: const Icon(Icons.save_rounded),
              label: const Text('حفظ'),
            ),
            ],
          ),
        ),
      ),
    );
  }
}
