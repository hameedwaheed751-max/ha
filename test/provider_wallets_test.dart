import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/sas_api_service.dart';
import 'package:untitled/services/provider_wallets.dart';
import 'package:untitled/services/sas_wallets.dart';

SasSettings _account(String id) => SasSettings(
  serverUrl: 'https://$id.example.com',
  username: 'm',
  password: 'p',
  accountId: id,
  label: id.isEmpty ? 'الأساسي' : 'ساس $id',
  company: id.isEmpty ? 'الأفق' : '',
);

void main() {
  // محمّلات وهمية حتى لا يُستدعى أي مزوّد حقيقي.
  Future<ProviderWallets> load({
    SasWallets? radius,
    ProviderWallet? earthlink,
    ProviderWallet? fiberx,
    List<ProviderWallet>? ftth,
  }) => ProviderWallets.load(
    radius: () async => radius ?? const SasWallets([]),
    earthlink: () async => earthlink,
    fiberx: () async => fiberx,
    ftth: () async => ftth ?? const [],
  );

  test('يرتّب الساسات أولاً ثم إيرثلنك ففايبر اكس فـFTTH', () async {
    final radius = SasWallets([
      SasWallet(account: _account(''), balance: 250000, rewardPoints: 1200),
    ]);
    final wallets = await load(
      radius: radius,
      earthlink: const ProviderWallet(
        provider: WalletProvider.earthlink,
        company: 'إيرثلنك',
        balance: 1340000,
      ),
      fiberx: const ProviderWallet(
        provider: WalletProvider.fiberx,
        company: 'فايبر اكس',
        note: 'غير متاح',
      ),
      ftth: const [
        ProviderWallet(
          provider: WalletProvider.ftth,
          company: 'FTTH',
          balance: 890000,
        ),
      ],
    );

    expect(wallets.items.map((w) => w.provider).toList(), [
      WalletProvider.radius,
      WalletProvider.earthlink,
      WalletProvider.fiberx,
      WalletProvider.ftth,
    ]);
    expect(wallets.several, isTrue);
  });

  test('يُظهر أكثر من محفظة FTTH معاً', () async {
    final wallets = await load(
      ftth: const [
        ProviderWallet(
          provider: WalletProvider.ftth,
          company: 'FTTH — وكيل أ',
          balance: 500000,
        ),
        ProviderWallet(
          provider: WalletProvider.ftth,
          company: 'FTTH — وكيل ب',
          balance: 300000,
        ),
      ],
    );
    final ftth = wallets.items
        .where((w) => w.provider == WalletProvider.ftth)
        .toList();
    expect(ftth.length, 2);
    expect(ftth.map((w) => w.company), ['FTTH — وكيل أ', 'FTTH — وكيل ب']);
  });

  test('يحوّل رصيد الساس (RADIUS) مع النقاط والعنوان', () async {
    final radius = SasWallets([
      SasWallet(account: _account(''), balance: 250000, rewardPoints: 1200),
    ]);
    final wallets = await load(radius: radius);
    final first = wallets.items.single;
    expect(first.provider, WalletProvider.radius);
    expect(first.company, contains('الأفق'));
    expect(first.balance, 250000);
    expect(first.rewardPoints, 1200);
    expect(first.hasBalance, isTrue);
  });

  test('يُسقِط المزوّد غير المربوط (null)', () async {
    final wallets = await load(
      earthlink: const ProviderWallet(
        provider: WalletProvider.earthlink,
        company: 'إيرثلنك',
        balance: 100,
      ),
      // فايبر اكس وFTTH غير مربوطين => null => لا يظهران.
    );
    expect(wallets.items.length, 1);
    expect(wallets.items.single.provider, WalletProvider.earthlink);
    expect(wallets.several, isFalse);
  });

  test('يحمل خطأ المزوّد دون رصيد', () async {
    final wallets = await load(
      earthlink: const ProviderWallet(
        provider: WalletProvider.earthlink,
        company: 'إيرثلنك',
        error: 'تعذّر تسجيل الدخول',
      ),
    );
    final el = wallets.items.single;
    expect(el.hasBalance, isFalse);
    expect(el.error, 'تعذّر تسجيل الدخول');
  });

  test('لا شيء مربوط => قائمة فارغة', () async {
    final wallets = await load();
    expect(wallets.isEmpty, isTrue);
    expect(wallets.several, isFalse);
  });

  group('home strip and detail sheet', () {
    const sas1 = ProviderWallet(
      provider: WalletProvider.radius,
      company: 'الأفق — الأساسي',
      balance: 500000,
    );
    const sas2 = ProviderWallet(
      provider: WalletProvider.radius,
      company: 'ساس 2',
      balance: 200000,
    );
    const el = ProviderWallet(
      provider: WalletProvider.earthlink,
      company: 'إيرثلنك',
      balance: 90000,
    );
    const wallets = ProviderWallets([sas1, el, sas2]);

    test('the strip lists every SAS, not other companies', () {
      expect(wallets.sasItems, [sas1, sas2]);
    });

    test('the detail sheet keeps only the main SAS plus other companies', () {
      expect(wallets.withoutExtraSas.items, [sas1, el]);
    });

    test('the strip shows FTTH balances beside the SAS ones', () {
      const ftth = ProviderWallet(
        provider: WalletProvider.ftth,
        company: 'FTTH',
        balance: 750000,
      );
      expect(const ProviderWallets([sas1, el, ftth]).stripItems, [sas1, ftth]);
      // وكيل FTTH فقط: الشريط يعرض رصيده بدل «—».
      expect(const ProviderWallets([ftth]).stripItems, [ftth]);
    });

    test('with no SAS or FTTH the strip shows the other companies', () {
      expect(const ProviderWallets([el]).stripItems, [el]);
    });

    test('a short strip label drops the company prefix', () {
      expect(sas1.shortTitle, 'الأساسي');
      expect(sas2.shortTitle, 'ساس 2');
    });
  });
}
