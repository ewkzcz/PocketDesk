/**
 * 局域网升级测试：先走 Tailscale，局域网变得可用后自动切过去；局域网一直不通时保持 Tailscale。
 */
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:pocketdesk/core/connection.dart';
import 'package:pocketdesk/data/models.dart';
import 'package:pocketdesk/net/api.dart';
import 'package:pocketdesk/net/events.dart';
import 'package:web_socket_channel/io.dart';

import '../support/fake_host.dart';

void main() {
  late FakeHost host;
  late HostConnection conn;
  var lanUp = false;

  setUp(() async {
    host = FakeHost();
    await host.start();
    lanUp = false;
    // 局域网地址在 lanUp 为真之前连不上；Tailscale 地址始终通
    conn = HostConnection(
      host: PairedHost(id: 'h', name: '电脑', addresses: ['192.168.242.190', '100.64.0.9'], port: host.base.port, fingerprint: ''),
      token: 'tk',
      cursors: () => {},
      clients: (_) => HttpClient(),
      scheme: 'http',
      apis: (base, token) {
        final up = base.host == '100.64.0.9' || lanUp;
        return PdApi(base: up ? host.base : Uri.parse('http://127.0.0.1:1'), client: IOClient(HttpClient()), token: token);
      },
    )..lanUpgradeEvery = const Duration(milliseconds: 100);
  });
  tearDown(() async {
    conn.dispose();
    await host.close();
  });

  Future<void> until(bool Function() ok) async {
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) throw TimeoutException('条件未满足');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('局域网不通时保持 Tailscale，通了之后自动切到局域网', () async {
    expect(await conn.connect(), isTrue);
    expect(conn.address, '100.64.0.9');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(conn.address, '100.64.0.9');
    lanUp = true;
    await until(() => conn.address == '192.168.242.190');
    expect(conn.kindLabel, '局域网');
  });

  test('手动选定地址时不自动切换', () async {
    conn.manualAddress = '100.64.0.9';
    expect(await conn.connect(), isTrue);
    lanUp = true;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(conn.address, '100.64.0.9');
  });

  test('死掉的局域网地址超时挂起时，Tailscale 仍能快速连上', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final slowConn = HostConnection(
      host: PairedHost(id: 'h2', name: '电脑', addresses: ['192.168.242.190', '100.64.0.9'], port: host.base.port, fingerprint: ''),
      token: 'tk',
      cursors: () => {},
      clients: (_) => HttpClient(),
      scheme: 'http',
      sockets: (_, h) => IOWebSocketChannel.connect(host.base.replace(scheme: 'ws', path: '/ws'), headers: h),
      apis: (base, token) {
        final uri = base.host == '100.64.0.9' ? host.base : Uri.parse('http://127.0.0.1:${server.port}');
        return PdApi(base: uri, client: IOClient(HttpClient()), token: token);
      },
    );
    addTearDown(slowConn.dispose);
    final sw = Stopwatch()..start();
    expect(await slowConn.connect(), isTrue);
    expect(sw.elapsedMilliseconds, lessThan(3500));
    expect(slowConn.address, '100.64.0.9');
  });

  test('同地址离线后调用 connect 或 networkChanged 会刷新通道并恢复在线', () async {
    final liveConn = HostConnection(
      host: PairedHost(id: 'h3', name: '电脑', addresses: ['100.64.0.9'], port: host.base.port, fingerprint: ''),
      token: 'tk',
      cursors: () => {},
      clients: (_) => HttpClient(),
      scheme: 'http',
      sockets: (_, h) => IOWebSocketChannel.connect(host.base.replace(scheme: 'ws', path: '/ws'), headers: h),
      apis: (_, token) => PdApi(base: host.base, client: IOClient(HttpClient()), token: token),
    );
    addTearDown(liveConn.dispose);
    expect(await liveConn.connect(), isTrue);
    await until(() => liveConn.online);
    final firstApi = liveConn.api;

    // 模拟断线并进入离线状态
    await host.dropSockets();
    liveConn.link = LinkState.offline;

    // 调用 connect（离线横幅「重新连接」按钮入口）应立即恢复在线并刷新客户端
    expect(await liveConn.connect(), isTrue);
    await until(() => liveConn.online);
    expect(identical(liveConn.api, firstApi), isFalse);

    // 切网但地址不变（如 Wi-Fi/流量都走同一 Tailscale IP）时，networkChanged 也应重建客户端
    final secondApi = liveConn.api;
    await liveConn.networkChanged();
    await until(() => liveConn.online);
    expect(identical(liveConn.api, secondApi), isFalse);
  });
}
