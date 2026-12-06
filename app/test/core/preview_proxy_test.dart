/**
 * 预览回环代理：把本地根路径映射到电脑上的站点前缀，验证 Vite/React 的 /src、/assets 根路径依赖不会丢前缀。
 */
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:pocketdesk/core/connection.dart';
import 'package:pocketdesk/data/models.dart';
import 'package:pocketdesk/ui/viewers/html_preview.dart';

void main() {
  test('预览代理把本地根路径映射到电脑站点前缀', () async {
    final remote = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    remote.listen((req) async {
      if (req.uri.path == '/api/preview/port/5173/main.js') {
        req.response.headers.contentType = ContentType('text', 'javascript', charset: 'utf-8');
        req.response.write('window.pdProxyOK=1;');
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });
    final host = PairedHost(id: 'h1', name: 'test', addresses: const ['127.0.0.1'], port: remote.port, fingerprint: 'fp');
    final conn = HostConnection(
      host: host,
      token: 'token',
      cursors: () => <String, int>{},
      scheme: 'http',
      clients: (_) => HttpClient(),
    );
    conn.address = '127.0.0.1';
    final proxy = await PreviewLoopbackProxy.start(conn, remotePrefix: '/api/preview/port/5173');
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse('${proxy.origin}/main.js'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      expect(resp.statusCode, HttpStatus.ok);
      expect(body, 'window.pdProxyOK=1;');
    } finally {
      client.close(force: true);
      await proxy.close();
      await remote.close(force: true);
    }
  });
}
