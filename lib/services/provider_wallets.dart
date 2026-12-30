import 'package:flutter/foundation.dart' show kIsWeb;

import '../earthlink_mobile_service.dart';
import '../earthlink_reseller_service.dart';
import '../fiberx_service.dart';
import '../models.dart' show moneyText;
import '../sas_project_national_service.dart';
import 'sas_wallets.dart';

/// الشركة التي يعود لها الرصيد، لتحديد مصدره وتنسيقه.
enum WalletProvider { radius, earthlink, fiberx, ftth }

/// رصيد شركة واحدة مربوطة، كما يظهر في لوحة أرصدة الداشبورد.
class ProviderWallet {
  const ProviderWallet({
    required this.provider,
    required this.company,
    this.balance,
    this.rewardPoints,
    this.error,
    this.note,
  });

  final WalletProvider provider;

  /// العنوان المعروض (اسم الشركة/الساس).
  final String company;

  /// الرصيد المقروء؛ null إن تعذّر أو لم يتوفّر.
  final double? balance;

  /// النقاط التشجيعية — لـRADIUS فقط.
  final double? rewardPoints;

  /// سبب تعذّر القراءة (خطأ اتصال/جلسة).
  final String? error;

  /// سبب عدم التوفّر المتوقّع (لا نقطة التقاط بعد، أو يُقرأ من أندرويد).
  final String? note;

  bool get hasBalance => balance != null;

  /// اسم مختصر لشريط الرئيسية: ما بعد «—» إن وُجد (بلا اسم الشركة).
  String get shortTitle {
    final i = company.lastIndexOf('—');
    return i < 0 ? company.trim() : company.substring(i + 1).trim();
  }
}

/// أرصدة كل الشركات المربوطة (RADIUS + إيرثلنك + فايبر اكس + FTTH)، كلٌّ من
/// مصدره الخاص. تحلّ محل عرض رصيد الساس وحده في الداشبورد.
class ProviderWallets {
  const ProviderWallets(this.items);

  final List<ProviderWallet> items;

  bool get isEmpty => items.isEmpty;
  bool get several => items.length > 1;

  /// ساسات الوكيل وحدها بترتيبها، لشريط الرصيد في الرئيسية.
  List<ProviderWallet> get sasItems =>
      items.where((w) => w.provider == WalletProvider.radius).toList();

  /// شريط الرصيد في الرئيسية: ساسات RADIUS وحسابات FTTH بترتيبها، فوكيل
  /// FTTH وحده يرى رصيده لا «—». بلا أيٍّ منهما تظهر بقية الشركات.
  List<ProviderWallet> get stripItems {
    final main = items
        .where(
          (w) =>
              w.provider == WalletProvider.radius ||
              w.provider == WalletProvider.ftth,
        )
        .toList();
    return main.isEmpty ? items : main;
  }

  /// للنافذة التفصيلية: الساس الرئيسي (أول ساس) وبقية الشركات، بلا تكرار
  /// الساسات الأخرى الظاهرة في الشريط.
  ProviderWallets get withoutExtraSas {
    final kept = <ProviderWallet>[];
    var seenSas = false;
    for (final w in items) {
      if (w.provider == WalletProvider.radius) {
        if (seenSas) continue;
        seenSas = true;
      }
      kept.add(w);
    }
    return ProviderWallets(kept);
  }

  /// يقرأ أرصدة كل المزوّدين المربوطين بالتوازي. المحمّلات قابلة للحقن
  /// للاختبار؛ القيم الافتراضية تقرأ الإعدادات الحقيقية وتسجّل الدخول.
  static Future<ProviderWallets> load({
    Future<SasWallets> Function()? radius,
    Future<ProviderWallet?> Function()? earthlink,
    Future<ProviderWallet?> Function()? fiberx,
    Future<List<ProviderWallet>> Function()? ftth,
  }) async {
    final radiusFuture = (radius ?? SasWallets.load)();
    final earthlinkFuture = (earthlink ?? _loadEarthlink)();
    final fiberxFuture = (fiberx ?? _loadFiberx)();
    final ftthFuture = (ftth ?? _loadFtth)();

    final radiusWallets = await radiusFuture;
    final el = await earthlinkFuture;
    final fx = await fiberxFuture;
    final ft = await ftthFuture;

    return ProviderWallets([
      for (final w in radiusWallets.items) _fromSas(w),
      ?el,
      ?fx,
      ...ft,
    ]);
  }

  static ProviderWallet _fromSas(SasWallet w) => ProviderWallet(
    provider: WalletProvider.radius,
    company: w.title,
    balance: w.balance,
    rewardPoints: w.rewardPoints,
    error: w.error,
  );

  /// رصيد الوكيل لدى إيرثلنك عبر تطبيق الجوال (بلا VPN).
  static Future<ProviderWallet?> _loadEarthlink() async {
    final settings = await EarthlinkResellerSettings.load();
    if (!settings.isComplete) return null;
    const company = 'إيرثلنك';
    // API إيرثلنك يرفض من المتصفح (CORS)؛ يُقرأ من تطبيق أندرويد.
    if (kIsWeb) {
      return const ProviderWallet(
        provider: WalletProvider.earthlink,
        company: company,
        note: 'يُقرأ من تطبيق أندرويد',
      );
    }
    final service = EarthlinkMobileService.fromSettings(settings);
    try {
      final balance = await service.fetchBalance();
      return ProviderWallet(
        provider: WalletProvider.earthlink,
        company: company,
        balance: balance,
      );
    } catch (e) {
      return ProviderWallet(
        provider: WalletProvider.earthlink,
        company: company,
        error: '$e',
      );
    } finally {
      service.dispose();
    }
  }

  /// رصيد محفظة الوكيل في فايبر اكس (currentBalance)، مع ملاحظة بالقابل
  /// للصرف عند اختلافه (حجز تأمين). منصّة فايبر اكس ترفض الاتصال من
  /// المتصفح، فعلى الويب يُقرأ من تطبيق أندرويد.
  static Future<ProviderWallet?> _loadFiberx() async {
    final settings = await FiberXSettings.load();
    if (!settings.isComplete) return null;
    const company = 'فايبر اكس';
    if (kIsWeb) {
      return const ProviderWallet(
        provider: WalletProvider.fiberx,
        company: company,
        note: 'يُقرأ من تطبيق أندرويد',
      );
    }
    final service = FiberXService.fromSettings(settings);
    try {
      await service.login();
      final wallet = await service.fetchBalance();
      final held = wallet.currentBalance - wallet.spendableBalance;
      return ProviderWallet(
        provider: WalletProvider.fiberx,
        company: company,
        balance: wallet.currentBalance,
        note: held > 0.5
            ? 'القابل للصرف: ${moneyText(wallet.spendableBalance)}'
            : null,
      );
    } catch (e) {
      return ProviderWallet(
        provider: WalletProvider.fiberx,
        company: company,
        error: '$e',
      );
    } finally {
      service.dispose();
    }
  }

  /// رصيد محفظة الوكيل في FTTH لكل حساب مربوط (partner wallet). يدعم أكثر
  /// من حساب FTTH على نفس admin.ftth.iq، فيظهر صف لكل محفظة.
  static Future<List<ProviderWallet>> _loadFtth() async {
    final accounts = (await SasProjectNationalSettings.loadAll())
        .where((a) => a.isComplete)
        .toList();
    if (accounts.isEmpty) return const [];
    final several = accounts.length > 1;
    String title(SasProjectNationalSettings a) =>
        several ? 'FTTH — ${a.displayName}' : 'FTTH';
    // المتصفح يمنع الاتصال بموقع FTTH (CORS)؛ يُقرأ من تطبيق أندرويد.
    if (kIsWeb) {
      return [
        for (final a in accounts)
          ProviderWallet(
            provider: WalletProvider.ftth,
            company: title(a),
            note: 'يُقرأ من تطبيق أندرويد',
          ),
      ];
    }
    return Future.wait(
      accounts.map((a) async {
        final service = SasProjectNationalService(a);
        try {
          final balance = await service.fetchOwnPartnerBalance();
          return ProviderWallet(
            provider: WalletProvider.ftth,
            company: title(a),
            balance: balance,
          );
        } catch (e) {
          return ProviderWallet(
            provider: WalletProvider.ftth,
            company: title(a),
            error: '$e',
          );
        } finally {
          service.dispose();
        }
      }),
    );
  }
}
