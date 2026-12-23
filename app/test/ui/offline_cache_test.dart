import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk/core/offline_cache.dart';
import 'package:pocketdesk/ui/pages/offline_cache_page.dart';

import 'harness.dart';

class _FakeHeaders implements HttpHeaders {
  final _map = <String, List<String>>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = ['$value'];
  }

  @override
  String? value(String name) => _map[name.toLowerCase()]?.firstOrNull;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this._bytes, this.statusCode, this.headers);

  final List<int> _bytes;

  @override
  final int statusCode;

  @override
  final HttpHeaders headers;

  @override
  int get contentLength => _bytes.length;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      Stream<List<int>>.value(_bytes).listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this._method, this._uri);

  final String _method;
  final Uri _uri;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  Future<HttpClientResponse> close() async {
    final resHeaders = _FakeHeaders()..set('etag', '"off1"');
    if (_method == 'HEAD') {
      return _FakeResponse(const [], HttpStatus.ok, resHeaders);
    }
    final q = _uri.queryParameters['path'] ?? 'doc';
    final body = utf8.encode('# 周报\n\n本周完成 **$q** 离线缓存，断网可阅读。\n');
    return _FakeResponse(body, HttpStatus.ok, resHeaders);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _FakeRequest('GET', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) async => _FakeRequest('HEAD', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUpAll(loadFonts);

  testWidgets('发现页离线缓存支持文件/文件夹下载、断网打开、单选与多选删除，且置顶文件夹文案正确', (tester) async {
    await HttpOverrides.runZoned(
      () async {
        setSize(tester, const Size(390, 844));
        final env = (await tester.runAsync(UiEnv.create))!;
        await tester.pumpWidget(env.widget());
        await settle(tester);

        // 1. 进入「文件」，验证长按文件夹显示“置顶文件夹”而非“置顶文件”，并缓存整文件夹与单文件
        await openDiscover(tester, '文件');

        await tester.longPress(find.text('20261001'));
        await settle(tester);
        expect(find.text('置顶文件夹'), findsOneWidget);
        expect(find.text('置顶文件'), findsNothing);
        expect(find.text('缓存文件夹到手机'), findsOneWidget);

        await tester.tap(find.text('缓存文件夹到手机'));
        await settle(tester, 20);

        await tester.longPress(find.text('README.md'));
        await settle(tester);
        expect(find.text('缓存到手机'), findsOneWidget);
        await tester.tap(find.text('缓存到手机'));
        await settle(tester, 20);

        final cache = OfflineCache(env.app.paths.offlineDir);
        final sum = await tester.runAsync(cache.summary);
        expect(sum?.fileCount, 2); // 20261001/a.md + README.md

        // 2. 断开电脑连接后，从「发现 -> 离线缓存」进入，依然可浏览工作区并断网打开缓存文件
        await backToHome(tester);
        env.app.scope = null;
        await settle(tester);

        await openDiscover(tester, '离线缓存');
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await settle(tester);
        expect(find.byType(OfflineCachePage), findsOneWidget);
        expect(find.text('payments'), findsOneWidget);

        await tester.tap(find.text('payments'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await settle(tester);
        expect(find.text('20261001'), findsOneWidget);
        expect(find.text('README.md'), findsOneWidget);

        // 断网打开已缓存的 README.md
        await tester.tap(find.text('README.md'));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await settle(tester, 16);
        expect(find.textContaining('周报', findRichText: true), findsWidgets);

        Navigator.of(tester.element(find.textContaining('周报', findRichText: true).first)).pop();
        await settle(tester);

        // 3. 单选删除 README.md（点行尾删除按钮）
        await tester.tap(find.byTooltip('删除').last);
        await settle(tester);
        expect(find.text('删除「README.md」'), findsOneWidget);
        await tester.tap(find.text('删除').last);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await settle(tester);
        final afterSingle = await tester.runAsync(cache.summary);
        await settle(tester);
        expect(afterSingle?.fileCount, 1);
        expect(find.text('README.md'), findsNothing);

        // 4. 多选删除文件夹 20261001
        await tester.tap(find.bySemanticsLabel('多选'));
        await settle(tester);
        await tester.tap(find.text('20261001'));
        await tester.pump();
        await tester.tap(find.text('删除'));
        await settle(tester);
        await tester.tap(find.text('删除').last);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await settle(tester);

        final afterMulti = await tester.runAsync(cache.summary);
        await tester.pump();
        expect(afterMulti?.fileCount, 0);

        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(env.dispose);
      },
      createHttpClient: (_) => _FakeHttpClient(),
    );
  });
}
