/**
 * 会话仓库测试：排序与搜索、未读累计、缓存后补拉、实时事件更新摘要、置顶失败回滚、手机端删除。
 */
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketdesk/core/sessions_store.dart';
import 'package:pocketdesk/data/chat.dart';
import 'package:pocketdesk/data/local_db.dart';
import 'package:pocketdesk/data/models.dart';
import 'package:pocketdesk/net/api.dart';

import '../data/local_db_test.dart' show openTestDb;

/** FakeServer：会话接口的内存实现 */
class FakeServer {
  final sessions = <Map<String, dynamic>>[
    {'id': 'a', 'kind': 'claude', 'title': '修复登录', 'updatedAt': 10, 'preview': '好的'},
    {'id': 'b', 'kind': 'codex', 'title': '写测试', 'updatedAt': 20, 'pinned': false},
    {'id': 'c', 'kind': 'terminal', 'title': '终端', 'updatedAt': 5, 'pinned': true},
  ];
  final events = <String, List<Map<String, dynamic>>>{};
  final workspaces = <Map<String, dynamic>>[];
  final pins = <Map<String, dynamic>>[];
  bool failPatch = false;
  final hidden = <String>{};
  final calls = <String>[];

  http.Response _json(Object v, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(v)), code);

  PdApi api() => PdApi(
        base: Uri.parse('https://h:1'),
        client: MockClient((req) async {
          calls.add('${req.method} ${req.url.path}?${req.url.query}');
          final p = req.url.path;
          if (p == '/api/sessions') return _json(sessions.where((s) => !hidden.contains(s['id'])).toList());
          final hm = RegExp(r'^/api/sessions/(\w+)/(hide|unhide)$').firstMatch(p);
          if (hm != null && req.method == 'POST') {
            final sid = hm.group(1)!;
            final hit = sessions.firstWhere((s) => s['id'] == sid);
            if (hm.group(2) == 'hide') {
              hidden.add(sid);
              return _json({'ok': true});
            }
            hidden.remove(sid);
            return _json(hit);
          }
          if (p == '/api/ws') return _json(workspaces);
          if (p == '/api/document-pins') return _json(pins);
          if (p.endsWith('/document-pin') && req.method == 'PUT') {
            final wsId = Uri.decodeComponent(p.split('/')[3]);
            final path = req.url.queryParameters['path'] ?? '';
            final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
            pins.removeWhere((x) => x['workspaceId'] == wsId && x['path'] == path);
            if (body['pinned'] == true) {
              pins.add({
                'workspaceId': wsId,
                'path': path,
                'size': 0,
                'isDir': body['isDir'] == true,
                'updatedAt': 100,
              });
            }
            return _json({'pinned': body['pinned'] == true});
          }
          final m = RegExp(r'^/api/sessions/(\w+)(/events)?$').firstMatch(p)!;
          if (m.group(2) != null) {
            final all = events[m.group(1)] ?? [];
            final q = req.url.queryParameters;
            final limit = int.parse(q['limit']!);
            if (q.containsKey('before')) {
              final before = int.parse(q['before']!);
              final older = all.where((e) => (e['seq'] as int) < before).toList();
              return _json(older.sublist(older.length > limit ? older.length - limit : 0));
            }
            final after = int.parse(q['after']!);
            return _json(all.where((e) => (e['seq'] as int) > after).take(limit).toList());
          }
          if (failPatch) return _json({'code': 'x', 'message': '失败'}, 500);
          final s = sessions.firstWhere((s) => s['id'] == m.group(1));
          s.addAll((jsonDecode(req.body) as Map).cast<String, dynamic>());
          return _json(s);
        }),
      );
}

Map<String, dynamic> ev(String s, int seq, String type, Map<String, dynamic> d) => {'session': s, 'seq': seq, 'type': type, 'data': d, 'createdAt': seq * 100};

void main() {
  late LocalDb db;
  late FakeServer server;
  late SessionsStore store;
  setUp(() async {
    db = await openTestDb();
    server = FakeServer();
    final api = server.api();
    store = SessionsStore(db: db, hostId: 'h', api: () => api);
    await store.init();
    await store.refresh();
  });
  tearDown(() async {
    store.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await db.db.close();
  });

  test('置顶优先、按更新时间倒序，搜索标题与摘要', () {
    expect(store.sessions.map((s) => s.id), ['c', 'b', 'a']);
    store.query = '好的';
    expect(store.sessions.map((s) => s.id), ['a']);
    store.query = '测试';
    expect(store.sessions.map((s) => s.id), ['b']);
  });

  test('实时事件更新摘要与未读，正在查看的会话不计未读', () async {
    store.onEvent(PdEvent.fromJson(ev('a', 1, 'msg.done', {'id': 'm', 'text': '改好了\n请看看'})));
    store.onEvent(PdEvent.fromJson(ev('a', 2, 'approval.request', {'id': 'p', 'summary': '运行 npm test'})));
    store.onEvent(PdEvent.fromJson(ev('a', 3, 'msg.delta', {'id': 'm2', 'text': '…'})));
    expect(store.unread('a'), 2);
    expect(store.byId('a')!.preview, '待确认：运行 npm test');
    expect(store.sessions.first.id, 'c');
    expect(store.sessions[1].id, 'a');
    expect(store.totalUnread, 2);
    store.open('b');
    store.onEvent(PdEvent.fromJson(ev('b', 1, 'msg.done', {'id': 'x', 'text': 'ok'})));
    expect(store.unread('b'), 0);
    store.open('a');
    await Future<void>.delayed(Duration.zero);
    expect(store.unread('a'), 0);
    expect(store.cursors(), {'a': 3, 'b': 1});
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect((await db.cachedEvents('h', 'a')).length, 3);
    expect(await db.unreadCounts('h'), containsPair('a', 0));
  });

  test('打开会话先读缓存再补拉，上滑加载更早记录', () async {
    await db.cacheEvents('h', 'a', [for (var i = 301; i <= 400; i++) PdEvent.fromJson(ev('a', i, 'msg.user', {'text': 'q$i'}))]);
    server.events['a'] = [for (var i = 1; i <= 450; i++) ev('a', i, 'msg.user', {'text': 'q$i'})];
    final log = await store.log('a');
    expect(log.items.length, 150);
    expect(log.lastSeq, 450);
    expect(server.calls.where((c) => c.contains('/events')).single, contains('after=400'));
    expect(await store.loadEarlier('a'), isTrue);
    expect(log.items.length, 350);
    expect((log.items.first as UserItem).text, 'q101');
    expect(await store.loadEarlier('a'), isTrue);
    expect(log.firstSeq, 1);
    expect(await store.loadEarlier('a'), isFalse);
    expect(identical(await store.log('a'), log), isTrue);
  });

  test('没有缓存的长会话只取最近一段，上滑再加载更早的', () async {
    server.events['a'] = [for (var i = 1; i <= 5000; i++) ev('a', i, 'msg.user', {'text': 'q$i'})];
    server.sessions.first['lastSeq'] = 5000;
    await store.refresh();
    final log = await store.log('a');
    expect(log.items.length, 200);
    expect(log.firstSeq, 4801);
    expect(log.lastSeq, 5000);
    expect(server.calls.where((c) => c.contains('/events')).length, lessThanOrEqualTo(2));
    expect(await store.loadEarlier('a'), isTrue);
    expect(log.firstSeq, 4601);
  });

  test('缓存远落后于电脑时丢弃旧缓存，只取最近一段', () async {
    await db.cacheEvents('h', 'a', [for (var i = 1; i <= 50; i++) PdEvent.fromJson(ev('a', i, 'msg.user', {'text': 'old$i'}))]);
    server.events['a'] = [for (var i = 1; i <= 3000; i++) ev('a', i, 'msg.user', {'text': 'q$i'})];
    server.sessions.first['lastSeq'] = 3000;
    await store.refresh();
    final log = await store.log('a');
    expect(log.firstSeq, 2801);
    expect((log.items.first as UserItem).text, 'q2801');
    expect((await db.cachedEvents('h', 'a')).first.seq, 2801);
  });

  test('已打开的会话落后太多时，刷新列表后原地换成最近一段', () async {
    server.events['a'] = [for (var i = 1; i <= 10; i++) ev('a', i, 'msg.user', {'text': 'q$i'})];
    server.sessions.first['lastSeq'] = 10;
    await store.refresh();
    final log = await store.log('a');
    expect(log.lastSeq, 10);
    server.events['a'] = [for (var i = 1; i <= 3000; i++) ev('a', i, 'msg.user', {'text': 'q$i'})];
    server.sessions.first['lastSeq'] = 3000;
    await store.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(identical(store.loadedLog('a'), log), isTrue);
    expect(log.firstSeq, 2801);
    expect(log.lastSeq, 3000);
    expect(store.cursors()['a'], 3000);
  });

  test('网络波动：乱序、缺口、重复都能补齐且不重复', () async {
    server.events['a'] = [for (var i = 1; i <= 3; i++) ev('a', i, 'msg.user', {'text': 'q$i'})];
    final log = await store.log('a');
    expect(log.lastSeq, 3);
    // 电脑上又产生了 4~6，手机先收到 6（4、5 在路上丢了或乱序）
    server.events['a']!.addAll([for (var i = 4; i <= 6; i++) ev('a', i, 'msg.user', {'text': 'q$i'})]);
    store.onEvent(PdEvent.fromJson(ev('a', 6, 'msg.user', {'text': 'q6'})));
    store.onEvent(PdEvent.fromJson(ev('a', 5, 'msg.user', {'text': 'q5'})));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // 重复到达
    store.onEvent(PdEvent.fromJson(ev('a', 6, 'msg.user', {'text': 'q6'})));
    store.onEvent(PdEvent.fromJson(ev('a', 4, 'msg.user', {'text': 'q4'})));
    final texts = log.items.map((i) => (i as UserItem).text).toList();
    expect(texts, ['q1', 'q2', 'q3', 'q4', 'q5', 'q6']);
    expect(store.cursors()['a'], 6);
    // 之后连续的事件正常追加
    store.onEvent(PdEvent.fromJson(ev('a', 7, 'msg.user', {'text': 'q7'})));
    expect((log.items.last as UserItem).text, 'q7');
  });

  test('未打开的会话：重复补发不重复计未读，有缺口时不写入缓存', () async {
    store.onEvent(PdEvent.fromJson(ev('b', 1, 'msg.done', {'id': 'x', 'text': 'a'})));
    store.onEvent(PdEvent.fromJson(ev('b', 1, 'msg.done', {'id': 'x', 'text': 'a'})));
    expect(store.unread('b'), 1);
    store.onEvent(PdEvent.fromJson(ev('b', 3, 'msg.done', {'id': 'y', 'text': 'c'})));
    expect(store.unread('b'), 2);
    expect(store.cursors()['b'], 1);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect((await db.cachedEvents('h', 'b')).map((e) => e.seq), [1]);
    // 重连后补发 2、3：只推进游标，不重复计未读
    store.onEvent(PdEvent.fromJson(ev('b', 2, 'msg.done', {'id': 'z', 'text': 'b'})));
    store.onEvent(PdEvent.fromJson(ev('b', 3, 'msg.done', {'id': 'y', 'text': 'c'})));
    expect(store.unread('b'), 2);
    expect(store.cursors()['b'], 3);
  });

  test('已打开的会话忽略重复事件', () async {
    server.events['a'] = [ev('a', 1, 'msg.user', {'text': 'x'})];
    final log = await store.log('a');
    store.onEvent(PdEvent.fromJson(ev('a', 1, 'msg.user', {'text': 'x'})));
    expect(log.items.length, 1);
  });

  test('置顶失败回滚', () async {
    await store.togglePin('a');
    expect(store.byId('a')!.pinned, isTrue);
    server.failPatch = true;
    await expectLater(store.togglePin('a'), throwsA(isA<ApiException>()));
    expect(store.byId('a')!.pinned, isTrue);
  });

  test('删除会话同步到电脑，之后的新消息不会让它重新出现', () async {
    await store.hide('b');
    expect(store.sessions.map((s) => s.id), isNot(contains('b')));
    expect(await db.hiddenSessions('h'), {'b'});
    expect(server.hidden, contains('b'));
    expect(server.calls, contains('POST /api/sessions/b/hide?'));
    store.onEvent(PdEvent.fromJson({'type': 'session.created', 'data': {'id': 'd', 'kind': 'pi', 'title': '新', 'updatedAt': 99}}));
    expect(store.sessions[1].id, 'd');
    // 电脑端删除通知同样隐藏
    store.onEvent(PdEvent.fromJson({'type': 'session.hidden', 'data': {'id': 'a'}}));
    expect(store.sessions.map((s) => s.id), isNot(contains('a')));
    // 已删除会话的新消息不会让它重新出现
    store.onEvent(PdEvent.fromJson(ev('b', 1, 'msg.delta', {'id': 'm', 'text': '…'})));
    store.onEvent(PdEvent.fromJson(ev('b', 2, 'msg.done', {'id': 'm', 'text': '好了'})));
    expect(store.sessions.map((s) => s.id), isNot(contains('b')));
    expect(store.unread('b'), 0);
    await store.refresh();
    expect(store.sessions.map((s) => s.id), isNot(contains('b')));
  });

  test('其他设备删除消息时同步移除已加载的记录', () async {
    server.events['a'] = [ev('a', 1, 'msg.user', {'text': 'q1'}), ev('a', 2, 'msg.done', {'id': 'm', 'text': 'a1'})];
    final log = await store.log('a');
    expect(log.items.length, 2);
    store.onEvent(PdEvent.fromJson({'type': 'session.events_deleted', 'data': {'session': 'a', 'seqs': [2]}}));
    expect(log.items.length, 1);
    expect(log.items.single.seq, 1);
  });

  test('删除的文件传输助手可以重新打开', () async {
    server.sessions.add({'id': 'assistant', 'kind': 'assistant', 'title': '文件传输助手', 'updatedAt': 30});
    await store.refresh();
    await store.hide('assistant');
    expect(store.sessions.map((s) => s.id), isNot(contains('assistant')));
    final s = await store.showAssistant();
    expect(s?.id, 'assistant');
    expect(store.sessions.map((s) => s.id), contains('assistant'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await db.hiddenSessions('h'), isEmpty);
  });

  test('重新进入会话会补上离开期间的事件', () async {
    server.events['a'] = [for (var i = 1; i <= 10; i++) ev('a', i, 'msg.user', {'text': 'q$i'})];
    server.sessions.first['lastSeq'] = 10;
    await store.refresh();
    final log = await store.log('a');
    expect(log.lastSeq, 10);
    for (var i = 11; i <= 15; i++) {
      server.events['a']!.add(ev('a', i, 'msg.user', {'text': 'q$i'}));
    }
    server.sessions.first['lastSeq'] = 15;
    store.upsert(SessionInfo.fromJson(server.sessions.first));
    final again = await store.log('a');
    expect(identical(again, log), isTrue);
    expect(log.lastSeq, 15);
    expect(log.items.length, 15);
    expect(server.calls.where((c) => c.contains('/events')).last, contains('after=10'));
  });

  test('置顶含短横线和中文的文件夹时自动补全缺失的工作区缓存', () async {
    server.workspaces.add({
      'id': 'ws-zh-1',
      'name': '工作-中文项目',
      'rootPath': '/Users/me/工作-中文项目',
      'readOnly': false,
    });
    expect(store.workspaces['ws-zh-1'], isNull);
    await store.setDocumentPin('ws-zh-1', '2026-09/需求-中文目录', true, isDir: true);
    expect(store.isDocumentPinned('ws-zh-1', '2026-09/需求-中文目录'), isTrue);
    expect(store.workspaces['ws-zh-1']?.name, '工作-中文项目');
  });
}
