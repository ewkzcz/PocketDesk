/**
 * 局域网直连与梯子兼容测试：地址分类、代理直连策略、VPN 隧道绕过与兜底竞速、取消清理及 VPN 下 Wi-Fi 判定。
 */
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:pocketdesk/core/device_signals.dart';
import 'package:pocketdesk/net/api.dart';
import 'package:pocketdesk/net/lan_bypass.dart';
import 'package:pocketdesk/net/pinning.dart';

import '../support/test_cert.dart';

void main() {
  tearDown(() {
    LanBypass.allowProxy = false;
    LanBypass.isMobileOverride = null;
    LanBypass.statusOverride = null;
    LanBypass.openTunnelOverride = null;
    LanBypass.closeTunnelOverride = null;
    LanBypass.loopbackConnectOverride = null;
    LanBypass.defaultStartConnectOverride = null;
  });

  test('地址分类：正确区分私有局域网、Tailscale、回环与代理虚拟网段', () {
    expect(isPrivateLanHost('192.168.1.5'), isTrue);
    expect(isPrivateLanHost('10.0.0.8'), isTrue);
    expect(isPrivateLanHost('172.16.0.1'), isTrue);
    expect(isPrivateLanHost('172.31.255.254'), isTrue);
    expect(isPrivateLanHost('169.254.10.2'), isTrue);
    expect(isPrivateLanHost('[fe80::1%en0]'), isTrue);
    expect(isPrivateLanHost('fd12:3456::1'), isTrue);

    expect(isPrivateLanHost('127.0.0.1'), isFalse);
    expect(isPrivateLanHost('::1'), isFalse);
    expect(isPrivateLanHost('198.18.0.1'), isFalse);
    expect(isPrivateLanHost('198.19.0.1'), isFalse);
    expect(isPrivateLanHost('172.15.0.1'), isFalse);
    expect(isPrivateLanHost('172.32.0.1'), isFalse);
    expect(isPrivateLanHost('8.8.8.8'), isFalse);
    expect(isPrivateLanHost('100.64.0.9'), isFalse);
    expect(isPrivateLanHost('fd7a:115c:a1e0::9'), isFalse);
    expect(isPrivateLanHost('pc.tail123.ts.net'), isFalse);

    expect(isTailscaleAddress('100.64.0.9'), isTrue);
    expect(isTailscaleAddress('fd7a:115c:a1e0::9'), isTrue);
    expect(isTailscaleAddress('pc.tail123.ts.net'), isTrue);
  });

  test('pinnedHttpClient 强制走 DIRECT，不经外部 HTTP 代理且保持证书固定', () async {
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(testCertPem))
      ..usePrivateKeyBytes(utf8.encode(testKeyPem));
    final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'name': '直连电脑'}))
        ..close();
    });

    await HttpOverrides.runZoned(() async {
      final client = pinnedHttpClient(testCertFingerprint);
      final api = PdApi(base: Uri.parse('https://127.0.0.1:${server.port}'), client: IOClient(client));
      addTearDown(api.client.close);
      expect((await api.host()).name, '直连电脑');
    }, findProxyFromEnvironment: (_, _) => 'PROXY 127.0.0.1:1');
  });

  test('移动端局域网绕过支持 HTTPS 证书固定与指纹拒绝', () async {
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(testCertPem))
      ..usePrivateKeyBytes(utf8.encode(testKeyPem));
    final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'name': '局域网直连'}))
        ..close();
    });

    LanBypass.isMobileOverride = () => true;
    LanBypass.openTunnelOverride = (_, _, _) async => (id: 1, port: server.port);

    final okApi = PdApi(
      base: Uri.parse('https://192.168.1.20:${server.port}'),
      client: IOClient(pinnedHttpClient(testCertFingerprint)),
    );
    addTearDown(okApi.client.close);
    expect((await okApi.host()).name, '局域网直连');

    final badApi = PdApi(
      base: Uri.parse('https://192.168.1.20:${server.port}'),
      client: IOClient(pinnedHttpClient('0' * 64)),
    );
    addTearDown(badApi.client.close);
    await expectLater(badApi.host(), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'cert')));
  });

  test('开启允许走代理时按环境代理路由，关闭时恢复直连', () async {
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(testCertPem))
      ..usePrivateKeyBytes(utf8.encode(testKeyPem));
    final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'name': '代理后电脑'}))
        ..close();
    });

    await HttpOverrides.runZoned(() async {
      LanBypass.allowProxy = true;
      final proxied = PdApi(base: Uri.parse('https://127.0.0.1:${server.port}'), client: IOClient(pinnedHttpClient(testCertFingerprint)));
      addTearDown(proxied.client.close);
      await expectLater(proxied.host(), throwsA(isA<ApiException>().having((e) => e.offline, 'offline', isTrue)));

      LanBypass.allowProxy = false;
      final direct = PdApi(base: Uri.parse('https://127.0.0.1:${server.port}'), client: IOClient(pinnedHttpClient(testCertFingerprint)));
      addTearDown(direct.client.close);
      expect((await direct.host()).name, '代理后电脑');
    }, findProxyFromEnvironment: (_, _) => 'PROXY 127.0.0.1:1');
  });

  group('LanBypass 建连调度', () {
    late ServerSocket targetServer;

    setUp(() async {
      targetServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      targetServer.listen((s) => s.destroy());
    });

    tearDown(() async {
      await targetServer.close();
    });

    test('非私有地址不走局域网隧道，直接调用默认建连', () async {
      LanBypass.isMobileOverride = () => true;
      var tunnelCalled = false;
      var defaultHost = '';
      LanBypass.openTunnelOverride = (_, _, _) async {
        tunnelCalled = true;
        return null;
      };
      LanBypass.defaultStartConnectOverride = (host, port) {
        defaultHost = host.toString();
        return Socket.startConnect(InternetAddress.loopbackIPv4, targetServer.port);
      };

      final task = await LanBypass.connect(Uri.parse('https://100.64.0.9:8443'), null, null);
      final sock = await task.socket;
      sock.destroy();
      expect(tunnelCalled, isFalse);
      expect(defaultHost, '100.64.0.9');
    });

    test('开启允许走代理时，移动端私有地址也不触发绕过隧道', () async {
      LanBypass.allowProxy = true;
      LanBypass.isMobileOverride = () => true;
      var tunnelCalled = false;
      var defaultHost = '';
      LanBypass.openTunnelOverride = (_, _, _) async {
        tunnelCalled = true;
        return null;
      };
      LanBypass.defaultStartConnectOverride = (host, port) {
        defaultHost = host.toString();
        return Socket.startConnect(InternetAddress.loopbackIPv4, targetServer.port);
      };

      final task = await LanBypass.connect(Uri.parse('https://192.168.1.20:8443'), null, null);
      final sock = await task.socket;
      sock.destroy();
      expect(tunnelCalled, isFalse);
      expect(defaultHost, '192.168.1.20');
    });

    test('手机端开梯子访问私有 IP 时，原生直连成功即不再触发兜底路由', () async {
      LanBypass.isMobileOverride = () => true;
      var fallbackStarted = false;
      LanBypass.openTunnelOverride = (host, port, _) async {
        expect(host, '192.168.1.20');
        expect(port, 8443);
        return (id: 7, port: targetServer.port);
      };
      LanBypass.defaultStartConnectOverride = (host, port) {
        fallbackStarted = true;
        return Socket.startConnect(InternetAddress.loopbackIPv4, targetServer.port);
      };

      final task = await LanBypass.connect(
        Uri.parse('https://192.168.1.20:8443'),
        null,
        null,
        fallbackDelay: const Duration(milliseconds: 200),
      );
      final sock = await task.socket;
      sock.destroy();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(fallbackStarted, isFalse);
    });

    test('原生直连返回 null（未开梯子或无物理 Wi-Fi）时立即走默认路由', () async {
      LanBypass.isMobileOverride = () => true;
      LanBypass.openTunnelOverride = (_, _, _) async => null;
      LanBypass.defaultStartConnectOverride = (_, _) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, targetServer.port);

      final sw = Stopwatch()..start();
      final task = await LanBypass.connect(
        Uri.parse('https://192.168.1.20:8443'),
        null,
        null,
        fallbackDelay: const Duration(seconds: 2),
      );
      final sock = await task.socket;
      sock.destroy();
      expect(sw.elapsedMilliseconds, lessThan(500));
    });

    test('原生直连卡住时兜底路由胜出，且晚到的原生隧道会被自动关闭', () async {
      LanBypass.isMobileOverride = () => true;
      final closedIds = <int>[];
      final slowTunnel = Completer<({int id, int port})?>();
      LanBypass.openTunnelOverride = (_, _, _) => slowTunnel.future;
      LanBypass.closeTunnelOverride = (id) async => closedIds.add(id);
      LanBypass.defaultStartConnectOverride = (_, _) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, targetServer.port);

      final task = await LanBypass.connect(
        Uri.parse('https://10.8.0.5:8443'),
        null,
        null,
        fallbackDelay: const Duration(milliseconds: 30),
      );
      final sock = await task.socket;
      sock.destroy();

      slowTunnel.complete((id: 99, port: targetServer.port));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(closedIds, [99]);
    });

    test('外部取消 ConnectionTask 时立即关闭已建立的原生隧道', () async {
      LanBypass.isMobileOverride = () => true;
      final closedIds = <int>[];
      final tunnelReady = Completer<({int id, int port})?>();
      LanBypass.openTunnelOverride = (_, _, _) => tunnelReady.future;
      LanBypass.closeTunnelOverride = (id) async => closedIds.add(id);
      LanBypass.defaultStartConnectOverride = (_, _) =>
          Completer<ConnectionTask<Socket>>().future;

      final task = await LanBypass.connect(
        Uri.parse('https://192.168.1.20:8443'),
        null,
        null,
        fallbackDelay: const Duration(seconds: 5),
      );
      task.cancel();
      await expectLater(task.socket, throwsA(isA<SocketException>()));
      tunnelReady.complete((id: 42, port: targetServer.port));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(closedIds, [42]);
    });
  });

  test('netStateFrom：仅上报 vpn 但物理 Wi-Fi 在线时仍识别为 Wi-Fi', () {
    final withPhysical = netStateFrom([ConnectivityResult.vpn], 80, BatteryState.discharging, false, physicalWifi: true);
    expect(withPhysical.online, isTrue);
    expect(withPhysical.wifi, isTrue);

    final cellularVpn = netStateFrom([ConnectivityResult.vpn], 80, BatteryState.discharging, false, physicalWifi: false);
    expect(cellularVpn.online, isTrue);
    expect(cellularVpn.wifi, isFalse);
  });
}
