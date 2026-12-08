import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pocketdesk/core/app_state.dart';
import 'package:pocketdesk/core/auth_gate.dart';
import 'package:pocketdesk/core/device_signals.dart';
import 'package:pocketdesk/core/discovery.dart';
import 'package:pocketdesk/core/pairing.dart';
import 'package:pocketdesk/core/pairing_service.dart';
import 'package:pocketdesk/core/phone_space.dart';
import 'package:pocketdesk/core/settings.dart';
import 'package:pocketdesk/core/vault.dart';
import 'package:pocketdesk/data/local_db.dart';
import 'package:pocketdesk/l10n/app_locale.dart';
import 'package:pocketdesk/main.dart';
import 'package:pocketdesk/ui/pages/files_page.dart';
import 'package:pocketdesk/ui/pages/settings_pages.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

const _qrA = String.fromEnvironment('PD_QR_A');
const _qrB = String.fromEnvironment('PD_QR_B');
const _adminA = String.fromEnvironment('PD_ADMIN_A');
const _adminB = String.fromEnvironment('PD_ADMIN_B');
const _keyA = String.fromEnvironment('PD_KEY_A');
const _keyB = String.fromEnvironment('PD_KEY_B');

final _png1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

Future<void> _approveLatest(String adminBase, String key) async {
  if (adminBase.isEmpty || key.isEmpty) return;
  final client = HttpClient();
  try {
    for (var i = 0; i < 300; i++) {
      try {
        final req = await client.getUrl(Uri.parse('$adminBase/admin/api/state'));
        req.headers.set('X-PD-Key', key);
        final res = await req.close();
        final body = jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
        final pending = (body['pending'] as List?) ?? const [];
        if (pending.isNotEmpty) {
          final id = (pending.first as Map)['id'] as String;
          final dReq = await client.postUrl(Uri.parse('$adminBase/admin/api/pair/$id'));
          dReq.headers.set('X-PD-Key', key);
          dReq.headers.contentType = ContentType.json;
          dReq.write(jsonEncode({'allow': true}));
          final dRes = await dReq.close();
          await dRes.drain<void>();
          if (dRes.statusCode < 300) return;
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  } finally {
    client.close();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('iOS native bridge, Keychain, storage, and multi-host flow', (tester) async {
    // 1. Native DeviceBridge on iOS
    const bridge = DeviceBridge();
    await bridge.alert(sound: false);
    await bridge.notify(
      101,
      'PocketDesk 测试通知',
      '请审批命令',
      3,
      link: 'pocketdesk://open?session=assistant',
      urgent: true,
    );
    await bridge.cancelNotify(101);
    await bridge.cancelNotify();
    expect(await bridge.takeLink(), isNull);

    final tmpDir = await getTemporaryDirectory();
    final sampleImg = File(p.join(tmpDir.path, 'ios_clip_test.png'));
    await sampleImg.writeAsBytes(_png1x1);
    final copied = await bridge.copyImage(sampleImg.path, mime: 'image/png');
    expect(copied, isTrue);
    final pastedPath = await bridge.clipboardImage();
    expect(pastedPath, isNotNull);
    expect(await File(pastedPath!).length(), greaterThan(0));

    // 2. Keychain (SecureVault), LocalAuth probe, and Bonjour discovery
    final vault = SecureVault();
    await vault.saveToken('sim-test-host', 'sim-secret-token');
    expect(await vault.token('sim-test-host'), 'sim-secret-token');
    await vault.deleteToken('sim-test-host');
    expect(await vault.token('sim-test-host'), isNull);

    await LocalAuthenticator().available();
    final disc = Discovery();
    await disc.start();
    await disc.stop();

    // 3. Clean Documents directory (database stays in Application Support)
    final docsDir = await getApplicationDocumentsDirectory();
    final supportDir = await getApplicationSupportDirectory();
    final dbPath = p.join(supportDir.path, 'pocketdesk_sim_test.db');
    if (await File(dbPath).exists()) await File(dbPath).delete();
    final db = await LocalDb.open(databaseFactory, dbPath);

    SharedPreferences.setMockInitialValues({'biometric': false});
    final settings = await AppSettings.load();
    settings.language = 'zh';
    PdLocale.language = 'zh';
    settings.styleId = 'ios';

    final app = AppState(
      settings: settings,
      db: db,
      vault: vault,
      paths: AppPaths(temp: Directory(p.join(tmpDir.path, 'pd_sim')), received: docsDir),
      signals: SystemSignals(),
    );
    final gate = AuthGate(
      auth: LocalAuthenticator(),
      enabled: () => false,
      graceMinutes: () => 5,
    );
    final pairing = PairingService(
      db: db,
      vault: vault,
      deviceName: 'iPhone Simulator',
      platform: Platform.operatingSystem,
      installId: settings.installId,
    );

    await app.init();
    expect(await File(p.join(docsDir.path, 'pocketdesk.db')).exists(), isFalse);

    // 4. Pair with two real PocketDesk servers (if provided via dart-define)
    if (_qrA.isNotEmpty && _qrB.isNotEmpty) {
      final tA = PairTicket.parse(_qrA)!;
      final approveA = _approveLatest(_adminA, _keyA);
      final hostA = await pairing.pairTicket(tA);
      await approveA;
      await app.addHost(hostA);

      for (var i = 0; i < 50 && !(app.scope?.conn.online ?? false); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(app.scope?.conn.online, isTrue);

      final tB = PairTicket.parse(_qrB)!;
      final approveB = _approveLatest(_adminB, _keyB);
      final hostB = await pairing.pairTicket(tB);
      await approveB;
      await app.addHost(hostB);

      for (var i = 0; i < 50 && !(app.scope?.conn.online ?? false); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(app.scope?.conn.online, isTrue);
      expect(app.hosts.length, 2);

      await tester.pumpWidget(
        PocketDeskApp(
          settings: settings,
          app: app,
          gate: gate,
          pairing: pairing,
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 2));

      // Verify multi-host subtitle in SessionsPage & switch back to hostA via top bar
      expect(find.textContaining(hostB.name), findsWidgets);
      await tester.tap(find.textContaining(hostB.name).first);
      await tester.pumpAndSettle();
      expect(find.text('切换电脑'), findsOneWidget);
      await tester.tap(find.text(hostA.name));
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(app.host?.id, hostA.id);

      // Navigate across tabs: Contacts -> Discover -> Files -> Me -> Computers
      await tester.tap(find.text('通讯录'));
      await tester.pumpAndSettle();
      expect(find.text('AI 好友'), findsOneWidget);

      await tester.tap(find.text('发现'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('文件'));
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.byType(FilesPage), findsOneWidget);
      expect(find.text('mac-readme.md'), findsOneWidget);
      await tester.tap(find.text('mac-readme.md'));
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.textContaining('Mac-Sim README'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('返回').last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('返回').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('剪切板'));
      await tester.pumpAndSettle(const Duration(seconds: 1));
      await tester.tap(find.bySemanticsLabel('返回').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('我'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手机工作空间'));
      await tester.pumpAndSettle();
      expect(find.text('已授权访问手机存储'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('返回').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('深色'), 300);
      await tester.ensureVisible(find.text('深色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('深色'));
      await tester.pumpAndSettle();
      expect(settings.themeMode, ThemeMode.dark);
      await tester.tap(find.bySemanticsLabel('返回').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text(hostA.name).first);
      await tester.pumpAndSettle();
      expect(find.byType(ComputersPage), findsOneWidget);
      await tester.tap(find.text(hostB.name));
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(app.host?.id, hostB.id);

      // Verify files switched to hostB (Win-Sim)
      await tester.tap(find.bySemanticsLabel('返回').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('发现'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('文件'));
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('win-readme.md'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('返回').last);
      await tester.pumpAndSettle();

      // Verify ManualPairPage mDNS discovery finds real servers in iOS Simulator
      await tester.tap(find.text('我'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('配对新电脑'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('手动输入配对码'));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Mac-Sim'), findsWidgets);
      expect(find.text('Win-Sim'), findsWidgets);
    }

    app.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await db.db.close();
  });
}
