import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:pocketdesk/core/app_state.dart';
import 'package:pocketdesk/core/connection.dart';
import 'package:pocketdesk/core/sessions_store.dart';
import 'package:pocketdesk/core/settings.dart';
import 'package:pocketdesk/core/transfer_manager.dart';
import 'package:pocketdesk/core/vault.dart';
import 'package:pocketdesk/data/models.dart';
import 'package:pocketdesk/net/api.dart';
import 'package:pocketdesk/net/document_model.dart';
import 'package:pocketdesk/ui/pages/annotation_settings_page.dart';
import 'package:pocketdesk/ui/pages/document_ai_page.dart';
import 'package:pocketdesk/ui/viewers/document_assist.dart';
import 'package:pocketdesk/ui/viewers/document_chat.dart';
import 'package:pocketdesk/ui/viewers/html_preview.dart';
import 'package:pocketdesk/ui/viewers/md_viewer.dart';
import 'package:pocketdesk/ui/viewers/open_file.dart';
import 'package:pocketdesk/ui/viewers/pdf_viewer.dart';
import 'package:pocketdesk/ui/viewers/text_viewer.dart';
import 'package:pocketdesk/ui/chat/markdown.dart' show AnnoAnchorSyntax;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/services_test.dart' show FakeDiscovery, FakeSignals;
import '../data/local_db_test.dart' show openTestDb;

PdApi apiFor(Object? Function(http.Request) respond) => PdApi(
  base: Uri.parse('https://paired.test'),
  client: MockClient(
    (request) async => http.Response(
      jsonEncode(respond(request)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    ),
  ),
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets('选择 CC Switch 后须确认填入，保存前可以改模型', (tester) async {
    final saved = <Map<String, dynamic>>[];
    final api = apiFor((request) {
      final path = request.url.path;
      if (request.method == 'PUT') {
        saved.add(jsonDecode(request.body) as Map<String, dynamic>);
        return {};
      }
      return switch (path) {
        '/api/document-ai' => {
          'endpoint': 'https://manual.test/v1/messages',
          'model': 'old',
          'format': 'messages',
        },
        '/api/agents/claude/providers' => {'available': true, 'list': []},
        '/api/agents/codex/providers' => {
          'available': true,
          'list': [
            {'id': 'relay', 'name': 'Codex Relay', 'host': 'relay.test'},
          ],
        },
        '/api/document-ai/provider' => {
          'endpoint': 'https://relay.test/v1/responses',
          'model': 'imported-model',
          'format': 'responses',
          'hasKey': true,
        },
        _ => throw StateError(path),
      };
    });
    await tester.pumpWidget(MaterialApp(home: DocumentAIPage(api: api)));
    await tester.pumpAndSettle();

    final model = find.widgetWithText(TextField, '如 gpt-4o / deepseek-chat');
    await tester.enterText(model, 'draft');
    Future<void> selectProvider() async {
      await tester.tap(find.text('从 CC Switch 选择'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Codex Relay'));
      await tester.pumpAndSettle();
      expect(find.text('用 CC Switch 配置覆盖表单？'), findsOneWidget);
    }

    await selectProvider();
    expect(tester.widget<TextField>(model).controller!.text, 'draft');
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(model).controller!.text, 'draft');
    expect(saved, isEmpty);

    await selectProvider();
    await tester.tap(find.text('覆盖并填入'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(model).controller!.text, 'imported-model');
    expect(find.text('Responses'), findsOneWidget);
    await tester.enterText(model, 'different-model');
    expect(saved, isEmpty);
    await tester.scrollUntilVisible(
      find.text('保存'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved.single, containsPair('providerId', 'relay'));
    expect(saved.single, containsPair('confirmImport', true));
    expect(saved.single, containsPair('model', 'different-model'));
    expect(saved.single, containsPair('key', ''));
  });

  testWidgets('文档 AI 页面只显示对话，不加载文档预览', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = apiFor(
      (request) => request.url.path.endsWith('/document-source')
          ? {'text': 'Preview body'}
          : [],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DocumentChatPage(
          ws: const Workspace(
            id: 'w',
            name: 'Project',
            rootPath: '/project',
            readOnly: false,
          ),
          path: 'notes.txt',
          api: api,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Preview body'), findsNothing);
    expect(find.text('输入关于这份文档的问题'), findsOneWidget);
    expect(find.bySemanticsLabel('调整文档和对话区域大小'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('文档对话可以整理为知识库文档', (tester) async {
    Map<String, dynamic>? submitted;
    final api = apiFor((request) {
      final path = request.url.path;
      if (path.endsWith('/knowledge')) {
        if (request.method == 'GET') {
          return [
            {
              'name': '已有知识库.md',
              'path': '知识库/已有知识库.md',
              'sourcePath': 'notes.md',
            },
          ];
        }
        submitted = jsonDecode(request.body) as Map<String, dynamic>;
        return {'name': 'notes-知识库.md', 'path': 'notes-知识库.md'};
      }
      if (path.endsWith('/document-chats')) {
        return [
          {'id': 'chat'},
        ];
      }
      return {
        'id': 'chat',
        'title': '文档问题',
        'maxTurns': 50,
        'turns': [
          {'question': '讲什么？', 'answer': '文档正文'},
        ],
      };
    });
    await tester.pumpWidget(
      MaterialApp(
        home: DocumentChatPage(
          ws: const Workspace(
            id: 'w',
            name: 'Project',
            rootPath: '/project',
            readOnly: false,
          ),
          path: 'notes.md',
          api: api,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('关联知识库'));
    await tester.pumpAndSettle();
    expect(find.text('关联知识库'), findsOneWidget);
    expect(find.text('已有知识库.md'), findsOneWidget);
    await tester.tap(find.text('新建知识库'));
    await tester.pumpAndSettle();
    expect(find.text('整理内容'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(2), '按主题整理');
    await tester.tap(find.text('生成文档'));
    await tester.pumpAndSettle();
    expect(submitted?['prompt'], '按主题整理');
    expect(submitted?['sourceText'], contains('文档正文'));
    expect(submitted?.containsKey('fileName'), isFalse);
    expect(find.text('知识库已生成'), findsOneWidget);
    expect(find.text('notes-知识库.md'), findsOneWidget);
  });

  test(
    'Phone model requests stream only the documented text and reasoning',
    () async {
      final events = <String>[];
      final model = DirectDocumentModel(
        'https://provider.test/v1/messages',
        'example-model',
        'messages',
        'local-key',
      );
      final provider = MockClient.streaming((request, body) async {
        expect(request.url.host, 'provider.test');
        expect(request.headers['authorization'], isNull);
        expect(request.headers['x-api-key'], 'local-key');
        expect(request.followRedirects, isFalse);
        final payload = await utf8.decoder.bind(body).join();
        expect(payload, contains('Document: example.md'));
        expect(payload, contains('"stream":true'));
        expect(payload, isNot(contains('previous reasoning')));
        final chunks = [
          'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"考え"}}\r\n\r\n',
          'data: {"type":"content_block_delta","delta":{"type":"signature_delta","signature":"opaque"}}\n\n',
          'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"回答"}}\n\n',
        ];
        return http.StreamedResponse(
          Stream.fromIterable(chunks.expand(utf8.encode).map((b) => [b])),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      final result = await model.ask(
        client: provider,
        name: 'example.md',
        source: 'Document text',
        question: 'Question?',
        history: [
          {
            'question': 'earlier',
            'answer': 'previous answer',
            'reasoning': 'previous reasoning',
          },
        ],
        onDelta: (kind, text) => events.add('$kind:$text'),
      );
      expect(events, ['reasoning:考え', 'answer:回答']);
      expect(result['answer'], '回答');
      expect(result['reasoning'], '考え');
    },
  );

  test(
    'DirectDocumentModel accepts content parts without done event',
    () async {
      const model = DirectDocumentModel(
        'https://provider.test/v1/chat/completions',
        'example-model',
        'chat_completions',
        '',
      );
      final client = MockClient.streaming((request, body) async {
        final chunks = [
          'data: {"choices":[{"delta":{"content":[{"type":"text","text":"分段"}]}}]}\n\n',
          'data: {"choices":[{"delta":{"content":[{"type":"text","text":"回答"}]}}]}\n\n',
        ];
        return http.StreamedResponse(
          Stream.fromIterable(chunks.expand(utf8.encode).map((b) => [b])),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      final result = await model.ask(
        client: client,
        name: 'note.md',
        source: 'body',
        history: const [],
        question: 'q',
        onDelta: (_, _) {},
      );
      expect(result['answer'], '分段回答');
    },
  );

  test(
    'DirectDocumentModel retries an empty stream and keeps the final SSE event',
    () async {
      var calls = 0;
      final provider = MockClient.streaming((request, body) async {
        await body.drain<void>();
        calls++;
        if (calls == 1) {
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        return http.StreamedResponse(
          Stream.value(
            utf8.encode('data: {"choices":[{"delta":{"content":"重试成功"}}]}'),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      const model = DirectDocumentModel(
        'https://provider.test/v1/chat/completions',
        'example-model',
        'chat_completions',
        '',
      );
      final result = await model.ask(
        client: provider,
        name: 'note.md',
        source: 'source',
        history: const [],
        question: 'question',
        onDelta: (_, _) {},
      );
      expect(calls, 2);
      expect(result['answer'], '重试成功');
    },
  );

  testWidgets(
    'Document chat streams before completion and shows reasoning separately',
    (tester) async {
      final stream = StreamController<List<int>>();
      final turn = {
        'question': 'Question?',
        'answer': 'Final answer',
        'reasoning': 'Provider reasoning',
      };
      Map<String, dynamic> chat(List<Map<String, dynamic>> turns) => {
        'id': 'chat',
        'maxTurns': 50,
        'turns': turns,
      };
      final api = PdApi(
        base: Uri.parse('https://paired.test'),
        client: MockClient.streaming((request, body) async {
          await body.drain<void>();
          final path = request.url.path;
          if (path.endsWith('/turns')) {
            expect(request.headers['accept'], 'text/event-stream');
            return http.StreamedResponse(
              stream.stream,
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }
          final result = switch (path.split('/').last) {
            'document-source' => {'text': 'Document'},
            'document-chats' => [
              {'id': 'chat'},
            ],
            _ => chat([]),
          };
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(result))),
            200,
          );
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DocumentChatPage(
            ws: const Workspace(
              id: 'w',
              name: 'Project',
              rootPath: '/project',
              readOnly: false,
            ),
            path: 'notes.txt',
            api: api,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Question?');
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      void emit(String event, Object value) => stream.add(
        utf8.encode('event: $event\ndata: ${jsonEncode(value)}\n\n'),
      );
      emit('reasoning', 'Provider reasoning');
      emit('answer', 'Final answer');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Final answer'), findsOneWidget);
      expect(find.text('模型思考'), findsOneWidget);
      expect(find.text('Provider reasoning'), findsNothing);
      emit('done', chat([turn]));
      unawaited(stream.close());
      await tester.pumpAndSettle();
      expect(find.text('模型思考'), findsOneWidget);
      await tester.tap(find.text('模型思考'));
      await tester.pumpAndSettle();
      expect(find.text('Provider reasoning'), findsOneWidget);
    },
  );

  testWidgets('通用 AI 配置支持局域网非 HTTPS 地址（如本地千问）', (tester) async {
    Future<void> openPage(PdApi api) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<bool>(
                      builder: (_) => DocumentAIPage(api: api),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    final saved = <Map<String, dynamic>>[];
    await openPage(
      apiFor((request) {
        if (request.method == 'PUT') {
          saved.add(jsonDecode(request.body) as Map<String, dynamic>);
          return {};
        }
        return switch (request.url.path) {
          '/api/document-ai' => {
            'endpoint': '',
            'model': '',
            'format': 'chat_completions',
          },
          '/api/agents/claude/providers' => {'available': false, 'list': []},
          '/api/agents/codex/providers' => {'available': false, 'list': []},
          _ => throw StateError(request.url.path),
        };
      }),
    );

    await tester.enterText(
      find.widgetWithText(TextField, 'http(s)://…/v1/…'),
      'http://192.168.1.50:11434/v1/chat/completions',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '如 gpt-4o / deepseek-chat'),
      'qwen2.5:14b',
    );
    await tester.scrollUntilVisible(
      find.text('保存'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final directSaved = await DirectDocumentModel.load();
    expect(
      directSaved?.endpoint,
      'http://192.168.1.50:11434/v1/chat/completions',
    );
    expect(directSaved?.uri?.scheme, 'http');
    expect(directSaved?.model, 'qwen2.5:14b');
    expect(directSaved?.contextTurns, 20);

    // 再切到电脑代理模式测试保存到服务端
    await openPage(
      apiFor((request) {
        if (request.method == 'PUT') {
          saved.add(jsonDecode(request.body) as Map<String, dynamic>);
          return {};
        }
        return switch (request.url.path) {
          '/api/document-ai' => {
            'endpoint': 'https://old.test/v1/chat/completions',
            'model': 'old',
            'format': 'chat_completions',
          },
          '/api/agents/claude/providers' => {'available': false, 'list': []},
          '/api/agents/codex/providers' => {'available': false, 'list': []},
          _ => throw StateError(request.url.path),
        };
      }),
    );
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'http(s)://…/v1/…'),
      'http://192.168.1.50:11434/v1/chat/completions',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '如 gpt-4o / deepseek-chat'),
      'qwen2.5:14b',
    );
    await tester.scrollUntilVisible(
      find.text('保存'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
      saved.single,
      containsPair('endpoint', 'http://192.168.1.50:11434/v1/chat/completions'),
    );
    expect(saved.single, containsPair('model', 'qwen2.5:14b'));
    expect(saved.single, containsPair('contextTurns', 20));
  });

  test('DirectDocumentModel 支持系统提示词与预设，并支持单次对话覆盖', () async {
    const preset = DocumentPromptPreset(
      id: 'p1',
      name: '学习扩展',
      prompt: '请结合文档深入讲解并扩展背景知识',
    );
    const model = DirectDocumentModel(
      'https://provider.test/v1/chat/completions',
      'gpt-test',
      'chat_completions',
      'k',
      systemPrompt: '全局学习提示词',
      promptPresets: [preset],
    );
    await DirectDocumentModel.save(model);
    final loaded = await DirectDocumentModel.load();
    expect(loaded?.systemPrompt, '全局学习提示词');
    expect(loaded?.promptPresets.length, 1);
    expect(loaded?.promptPresets.first.name, '学习扩展');

    final seenSystems = <String>[];
    final client = MockClient.streaming((request, body) async {
      final payload = jsonDecode(
        await utf8.decoder.bind(body).join(),
      ) as Map<String, dynamic>;
      final msgs = payload['messages'] as List<dynamic>;
      seenSystems.add(
        (msgs.first as Map<String, dynamic>)['content'] as String,
      );
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
          ),
        ),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });

    await loaded!.ask(
      client: client,
      name: 'note.md',
      source: 'body',
      history: const [],
      question: 'q1',
      onDelta: (_, _) {},
    );
    await loaded.ask(
      client: client,
      name: 'note.md',
      source: 'body',
      history: const [],
      question: 'q2',
      chatSystemPrompt: '单次对话覆盖提示词',
      onDelta: (_, _) {},
    );
    expect(seenSystems, ['全局学习提示词', '单次对话覆盖提示词']);
  });

  test('DirectDocumentModel 支持同目录文档工具调用及 400 自动回退', () async {
    const model = DirectDocumentModel(
      'https://provider.test/v1/chat/completions',
      'gpt-test',
      'chat_completions',
      'k',
    );
    var round = 0;
    final calledTools = <String>[];
    final client = MockClient.streaming((request, body) async {
      final raw = await utf8.decoder.bind(body).join();
      final payload = jsonDecode(raw) as Map<String, dynamic>;
      round++;
      if (round == 1) {
        expect(payload['tools'], isNotNull);
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              '{"choices":[{"message":{"tool_calls":[{"id":"tc1","type":"function","function":{"name":"read_sibling_document","arguments":"{\\"filename\\":\\"extra.md\\"}"}}]}}]}',
            ),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      final msgs = payload['messages'] as List<dynamic>;
      expect(
        msgs.any((m) => (m as Map)['role'] == 'tool' && (m['content'] as String).contains('888')),
        isTrue,
      );
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            'data: {"choices":[{"delta":{"content":"补充内容是 888"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
          ),
        ),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });

    final turn = await model.ask(
      client: client,
      name: 'main.md',
      source: '主文档',
      history: const [],
      question: '补充数字是多少',
      onDelta: (_, _) {},
      onToolCall: (name, args) async {
        calledTools.add('$name:${args['filename']}');
        return '{"filename":"extra.md","content":"值=888"}';
      },
    );
    expect(calledTools, ['read_sibling_document:extra.md']);
    expect(turn['answer'], '补充内容是 888');

    // 当服务端不支持 tools 返回 400 时，自动退化为无 tools 的直连提问
    var fbCalls = 0;
    final fbClient = MockClient.streaming((request, body) async {
      final payload = jsonDecode(await utf8.decoder.bind(body).join()) as Map<String, dynamic>;
      fbCalls++;
      if (payload.containsKey('tools')) {
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"error":"unsupported tools"}')),
          400,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            'data: {"choices":[{"delta":{"content":"回退成功"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
          ),
        ),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });
    final fbTurn = await model.ask(
      client: fbClient,
      name: 'main.md',
      source: '主文档',
      history: const [],
      question: 'hi',
      onDelta: (_, _) {},
      onToolCall: (_, _) async => '{}',
    );
    expect(fbCalls, 2);
    expect(fbTurn['answer'], '回退成功');
  });

  test('ReaderNav 在普通目录与日期目录都能计算上一篇和下一篇', () {
    const a = FileEntry(name: 'a.md', path: 'docs/a.md', isDir: false, size: 10, modTime: 1);
    const b = FileEntry(name: 'b.md', path: 'docs/b.md', isDir: false, size: 10, modTime: 2);
    const c = FileEntry(name: 'c.md', path: 'docs/c.md', isDir: false, size: 10, modTime: 3);
    final nav = ReaderNav.of(b, const [a, b, c]);
    expect(nav.prev?.path, 'docs/a.md');
    expect(nav.next?.path, 'docs/c.md');
    final firstNav = ReaderNav.of(a, const [a, b, c]);
    expect(firstNav.prev, isNull);
    expect(firstNav.next?.path, 'docs/b.md');
  });

  test('重复出现的 AI 增强阅读锚点不会导致 Markdown 解析死循环', () {
    final linked = <String>[];
    final html = md.markdownToHtml(
      'USB TTL 用于调试，USB TTL 也用于串口通信。',
      inlineSyntaxes: [
        AnnoAnchorSyntax({'usb ttl': 'a1'}, (id, _) => linked.add(id)),
      ],
    );
    expect(linked, ['a1']);
    expect(html, contains('a1'));
    expect(html, contains('USB TTL'));
  });

  testWidgets('Markdown 阅读页双击与手机长按不遮挡自由选区，右键菜单可选 AI 解读与复制且关闭开关时不显示', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final db = (await tester.runAsync(openTestDb))!;
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pdmd')))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.db.close();
        await tmp.delete(recursive: true);
      });
    });

    const explainEnabled = true;
    final contextCalls = <Map<String, dynamic>>[];
    final api = PdApi(
      base: Uri.parse('https://paired.test'),
      client: MockClient((request) async {
        final p = request.url.path;
        if (p.endsWith('/file')) {
          return http.Response.bytes(
            utf8.encode('# 标题\n\n这里是一段包含专有名词 DMA 的正文内容。'),
            200,
            headers: {'etag': 'e1'},
          );
        }
        if (p == '/api/document-ai') {
          return http.Response(
            jsonEncode({
              'annotation': {
                'autoOnFirstOpen': false,
                'explainOnDoubleTap': explainEnabled,
                'activeModeId': 'terms',
                'density': 'medium',
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (p.endsWith('/document-annotations')) {
          return http.Response(
            jsonEncode({'scanned': true, 'contentHash': 'h1', 'items': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (p.endsWith('/document-annotations/context')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          contextCalls.add(body);
          return http.Response(
            jsonEncode({
              'id': 'ctx1',
              'scopeKey': 'line:1',
              'kind': 'line',
              'anchorText': body['anchorText'],
              'question': '什么是 DMA？',
              'answer': 'DMA 是直接内存访问。',
              'followUps': [],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );

    const host = PairedHost(
      id: 'h1',
      name: '测试电脑',
      addresses: ['127.0.0.1'],
      port: 8443,
      fingerprint: 'aa',
      deviceId: 'd1',
      lastUsed: 1,
    );
    final conn = HostConnection(
      host: host,
      token: 'tk',
      cursors: () => {},
      apis: (_, _) => api,
    )..debugOnline(
        '127.0.0.1',
        const HostStatus(
          name: '测试电脑',
          os: 'darwin',
          version: '1.0',
          apiVersion: '1',
          fingerprint: 'aa',
          agents: [],
          features: Features(agents: true, terminal: true, fileEdit: true),
          addresses: [HostAddress(ip: '127.0.0.1', kind: 'lan')],
          port: 8443,
          deviceId: 'd1',
        ),
      );
    final sessions = SessionsStore(db: db, hostId: host.id, api: () => api);
    final transfers = TransferManager(
      db: db,
      hostId: host.id,
      conn: conn,
      saver: DownloadsSaver(DirSaver(() async => tmp)),
      tempDir: () async => tmp,
      options: () => const QueueOptions(),
    );
    final app = AppState(
      settings: settings,
      db: db,
      vault: MemoryVault(),
      paths: AppPaths(temp: tmp, received: tmp),
      signals: FakeSignals(),
      discovery: FakeDiscovery.new,
    )..scope = HostScope(host, conn, sessions, transfers);
    addTearDown(app.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: app),
        ],
        child: const MaterialApp(
          home: MarkdownReaderPage(
            ws: Workspace(id: 'w', name: 'Project', rootPath: '/project', readOnly: false),
            entry: FileEntry(name: 'doc.md', path: 'doc.md', isDir: false, size: 60, modTime: 1),
          ),
        ),
      ),
    );
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
      if (find.textContaining('DMA', findRichText: true).evaluate().isNotEmpty &&
          find.byTooltip('AI 增强阅读').evaluate().isNotEmpty) {
        break;
      }
    }

    final paragraph = find.textContaining('DMA', findRichText: true).first;
    // 快速双击不再触发解读（防止滑动或连点误触）
    await tester.tap(paragraph);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(paragraph);
    await tester.pump(const Duration(milliseconds: 400));
    expect(contextCalls, isEmpty);

    // 手机长按不再弹出自定义整段拦截弹窗（不出现“问 AI”底部菜单），保留原生选区与复制/全选/AI 解读工具栏
    await tester.longPress(paragraph);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('问 AI'), findsNothing);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Select all'), findsOneWidget);
    expect(find.text('AI 解读'), findsOneWidget);
    await tester.tapAt(const Offset(10, 100));
    await tester.pump(const Duration(milliseconds: 350));

    // 电脑端鼠标右键菜单显示 AI 解读、问 AI、复制、全选
    await tester.tap(paragraph, buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('AI 解读'), findsOneWidget);

    await tester.tap(find.text('AI 解读'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(contextCalls, hasLength(1));
    expect(contextCalls.single['anchorText'], contains('DMA'));
    expect(find.text('DMA 是直接内存访问。', findRichText: true), findsOneWidget);

    // 关闭浮窗与开关后，右键菜单不再显示 AI 解读项，仅保留基础功能
    await tester.tapAt(const Offset(10, 100));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    settings.doubleTapAnnotation = false;
    await tester.tap(paragraph, buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('AI 解读'), findsNothing);
    expect(find.text('复制'), findsOneWidget);
    // 关闭弹窗
    await tester.tapAt(const Offset(10, 100));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(contextCalls, hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  });

  test('buildVisibleWindows 合并为最多 5 个窗口，snippetAround 截断长上下文防止超限', () {
    final segments = [
      for (var i = 1; i <= 9; i++) '第$i段 术语$i 是核心模块，负责处理窗口调度与协议协商。',
    ];
    final wins = DocumentAnnotationController.buildVisibleWindows('', segments: segments);
    expect(wins.length, 5);
    for (var i = 1; i <= 9; i++) {
      expect(wins.join('\n'), contains('术语$i'));
    }

    final longDoc = '${'A' * 15000}【关键术语 DMA_TX】负责直接内存搬运。${'B' * 15000}';
    final snippet = DocumentAnnotationController.snippetAround(
      longDoc,
      anchor: 'DMA_TX',
      maxChars: 12000,
    );
    expect(snippet.length, lessThanOrEqualTo(12000));
    expect(snippet, contains('DMA_TX'));
    expect(snippet, contains('前文省略'));
  });

  testWidgets('HTML 预览页与纯文本页均挂载 AI 增强阅读并可触发可见范围 5 窗口增强', (tester) async {
    SharedPreferences.setMockInitialValues({'doc.anno.auto': false});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final db = (await tester.runAsync(openTestDb))!;
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pd_other_fmt_')))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.db.close();
        await tmp.delete(recursive: true);
      });
    });

    final extractCalls = <Map<String, dynamic>>[];
    final api = PdApi(
      base: Uri.parse('https://paired.test'),
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/ws/w/document-annotations' && request.method == 'GET') {
          return http.Response(
            jsonEncode({'contentHash': 'h1', 'scanned': false, 'items': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/ws/w/document-annotations/extract' && request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          extractCalls.add(body);
          return http.Response(
            jsonEncode({
              'contentHash': 'h1',
              'scanned': false,
              'items': [
                {
                  'id': 'v1',
                  'scopeKey': 'vis:v1',
                  'kind': 'visible',
                  'anchorText': 'WebSocket',
                  'question': 'WebSocket 在这里起什么作用？',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/document-ai') {
          return http.Response(
            jsonEncode({
              'annotation': {
                'autoOnFirstOpen': false,
                'explainOnDoubleTap': true,
                'density': 'medium',
                'activeModeId': 'terms',
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/ws/w/file') {
          return http.Response.bytes(
            utf8.encode('Line 1 WebSocket handshake protocol\nLine 2 TLS ALPN negotiation\n'),
            200,
            headers: {'etag': 'e1'},
          );
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );

    const host = PairedHost(
      id: 'h1',
      name: '测试电脑',
      addresses: ['127.0.0.1'],
      port: 8443,
      fingerprint: 'aa',
      deviceId: 'd1',
      lastUsed: 1,
    );
    final conn = HostConnection(
      host: host,
      token: 'tk',
      cursors: () => {},
      apis: (_, _) => api,
    )..debugOnline(
        '127.0.0.1',
        const HostStatus(
          name: '测试电脑',
          os: 'darwin',
          version: '1.0',
          apiVersion: '1',
          fingerprint: 'aa',
          agents: [],
          features: Features(agents: true, terminal: true, fileEdit: true),
          addresses: [HostAddress(ip: '127.0.0.1', kind: 'lan')],
          port: 8443,
          deviceId: 'd1',
        ),
      );
    final sessions = SessionsStore(db: db, hostId: host.id, api: () => api);
    final transfers = TransferManager(
      db: db,
      hostId: host.id,
      conn: conn,
      saver: DownloadsSaver(DirSaver(() async => tmp)),
      tempDir: () async => tmp,
      options: () => const QueueOptions(),
    );
    final app = AppState(
      settings: settings,
      db: db,
      vault: MemoryVault(),
      paths: AppPaths(temp: tmp, received: tmp),
      signals: FakeSignals(),
      discovery: FakeDiscovery.new,
    )..scope = HostScope(host, conn, sessions, transfers);
    addTearDown(app.dispose);

    const ws = Workspace(id: 'w', name: 'Project', rootPath: '/project', readOnly: false);

    // 1. HTML 预览页挂载 AI 增强阅读
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: app),
        ],
        child: MaterialApp(
          home: HtmlPreviewPage(
            title: 'demo.html',
            html: '<html><body>${List.generate(12, (i) => '<p>段落$i WebSocket 长连接与心跳转发机制。</p>').join()}</body></html>',
            ws: ws,
            path: 'demo.html',
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byTooltip('AI 增强阅读'), findsWidgets);
    await tester.tap(find.byTooltip('AI 增强阅读').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('隐藏光点'), findsOneWidget);
    expect(find.text('AI 增强阅读'), findsOneWidget);
    await tester.tap(find.text('AI 增强阅读'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('增强可见范围'), findsOneWidget);

    await tester.tap(find.text('增强可见范围'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(extractCalls, hasLength(1));
    expect(extractCalls.single['mode'], 'visible');
    expect((extractCalls.single['windows'] as List).length, lessThanOrEqualTo(5));
    expect(find.text('WebSocket 在这里起什么作用？'), findsOneWidget);

    // 2. 纯文本/代码查看页挂载 AI 增强阅读
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: app),
        ],
        child: const MaterialApp(
          home: TextViewerPage(ws: ws, path: 'notes.txt', readOnly: true),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byTooltip('AI 增强阅读'), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  });

  testWidgets('PDF 可见5页增强会自动剔除已增强重叠页，大于2MB的非index HTML仍走内置网页渲染', (tester) async {
    SharedPreferences.setMockInitialValues({'doc.anno.auto': false});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final db = (await tester.runAsync(openTestDb))!;
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pd_vis_dedup_')))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.db.close();
        await tmp.delete(recursive: true);
      });
    });

    final extractBodies = <Map<String, dynamic>>[];
    final api = PdApi(
      base: Uri.parse('https://paired.test'),
      client: MockClient((request) async {
        if (request.url.path.endsWith('/document-annotations/extract')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          extractBodies.add(body);
          return http.Response(
            jsonEncode({'contentHash': 'h1', 'scanned': false, 'items': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/api/preview/site/open') {
          return http.Response(
            jsonEncode({'id': 's1', 'entry': 'report-large.html'}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path == '/api/preview/discover') {
          return http.Response(
            jsonEncode({'projects': [], 'running': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.url.path.endsWith('/document-annotations')) {
          return http.Response(
            jsonEncode({'contentHash': 'h1', 'scanned': false, 'items': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );

    const ws = Workspace(id: 'w', name: 'Project', rootPath: '/project', readOnly: false);
    final ctrl = DocumentAnnotationController(api: api, ws: ws, path: 'big.pdf');
    addTearDown(ctrl.dispose);

    // 1. 先增强第 5 页（覆盖 3..7 页），再翻到第 6 页（4..5 已有条目，自动后移补齐到 8..10 页，不重复扫描 4..7 页）
    await ctrl.extractVisible(null, page: 5, totalPages: 20);
    await ctrl.extractVisible(null, page: 6, totalPages: 20);
    expect(extractBodies, hasLength(2));
    expect(extractBodies[0]['pages'], [3, 4, 5, 6, 7]);
    expect(extractBodies[1]['pages'], [8, 9, 10]);

    // 同一页再次触发：当前后移区间均已扫描时跳过请求
    await ctrl.extractVisible(null, page: 6, totalPages: 20);
    expect(extractBodies, hasLength(2));

    // 验证第 3 页在 1-2 页已有/没有条目时的自动后移与居中行为
    expect(DocumentAnnotationController.candidatePdfPages(3, 20), [1, 2, 3, 4, 5]);
    expect(DocumentAnnotationController.candidatePdfPages(3, 20, skipPages: {1, 2}), [3, 4, 5, 6, 7]);
    expect(DocumentAnnotationController.candidatePdfPages(3, 20, skipPages: {1}), [2, 3, 4, 5, 6]);

    // 2. 验证 3MB 的非 index.html 文件点击后进入 WebBrowserPage 而不是跳转外部软件打开
    const host = PairedHost(
      id: 'h1',
      name: '测试电脑',
      addresses: ['127.0.0.1'],
      port: 8443,
      fingerprint: 'aa',
      deviceId: 'd1',
      lastUsed: 1,
    );
    final conn = HostConnection(
      host: host,
      token: 'tk',
      cursors: () => {},
      apis: (_, _) => api,
    )..debugOnline(
        '127.0.0.1',
        const HostStatus(
          name: '测试电脑',
          os: 'darwin',
          version: '1.0',
          apiVersion: '1',
          fingerprint: 'aa',
          agents: [],
          features: Features(agents: true, terminal: true, fileEdit: true),
          addresses: [HostAddress(ip: '127.0.0.1', kind: 'lan')],
          port: 8443,
          deviceId: 'd1',
        ),
      );
    final app = AppState(
      settings: settings,
      db: db,
      vault: MemoryVault(),
      paths: AppPaths(temp: tmp, received: tmp),
      signals: FakeSignals(),
      discovery: FakeDiscovery.new,
    )..scope = HostScope(host, conn, SessionsStore(db: db, hostId: host.id, api: () => api), TransferManager(
        db: db,
        hostId: host.id,
        conn: conn,
        saver: DownloadsSaver(DirSaver(() async => tmp)),
        tempDir: () async => tmp,
        options: () => const QueueOptions(),
      ));
    addTearDown(app.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: app),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => unawaited(
                  openWorkspaceFile(
                    context,
                    ws: ws,
                    entry: const FileEntry(
                      name: 'report-large.html',
                      path: 'reports/report-large.html',
                      isDir: false,
                      size: 3 * 1024 * 1024,
                      modTime: 1,
                    ),
                    siblings: const [],
                  ),
                ),
                child: const Text('openLargeHtml'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('openLargeHtml'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();

    expect(find.byType(WebBrowserPage), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  });

  test('PDF 光点归一化坐标投影随平移缩放准确移动，且 HTML 空窗口会兜底拉取源码文本', () async {
    // 1. 解析 positions 并校验滚动平移 + 双指缩放后的屏幕投影精度
    final item = DocAnnotationItem.fromJson({
      'id': 'p1',
      'scopeKey': 'doc:k',
      'kind': 'doc',
      'anchorText': 'DMA',
      'question': '什么是 DMA？',
      'positions': [
        {'page': 2, 'nx': 0.5, 'ny': 0.25},
      ],
    });
    expect(item.positions, hasLength(1));
    const pageRect = Rect.fromLTWH(8, 820, 374, 520);
    final pos = item.positions.single;

    final p0 = projectPdfAnnoPoint(Matrix4.identity(), pageRect, pos);
    expect(p0, const Offset(195.0, 950.0));

    final zoomed = Matrix4.translationValues(-40, -1000, 0)..scaleByDouble(2.0, 2.0, 1.0, 1.0);
    final pZoom = projectPdfAnnoPoint(zoomed, pageRect, pos);
    expect(pZoom, const Offset(350.0, 900.0));

    // 2. HTML 视口脚本返回空且源码懒加载尚未拉取时，自动从 document-source 兜底拆窗增强
    final extractCalls = <Map<String, dynamic>>[];
    final api = PdApi(
      base: Uri.parse('https://paired.test'),
      client: MockClient((req) async {
        if (req.url.path.endsWith('/document-source')) {
          return http.Response(
            jsonEncode({'text': 'HTML 正文：使用 WebSocket 与 Shadow DOM 渲染隔离批注。'}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path.endsWith('/document-annotations/extract')) {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          extractCalls.add(body);
          return http.Response(
            jsonEncode({
              'contentHash': 'h-html',
              'scanned': false,
              'items': [
                {
                  'id': 'a1',
                  'scopeKey': 'vis:ws',
                  'kind': 'visible',
                  'anchorText': 'Shadow DOM',
                  'question': '为什么用 Shadow DOM？',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );
    const ws = Workspace(id: 'w1', name: 'Web', rootPath: '/web', readOnly: false);
    final ctrl = DocumentAnnotationController(api: api, ws: ws, path: 'page.html');
    addTearDown(ctrl.dispose);

    await ctrl.extractVisible(null, windows: const []);
    expect(extractCalls, hasLength(1));
    expect((extractCalls.single['windows'] as List).join(), contains('Shadow DOM'));
    expect(ctrl.items.single.anchorText, 'Shadow DOM');
  });

  testWidgets('侧边光点显隐按钮、长按/右键菜单（含增强与复制）且快滑不误触侧边按钮', (tester) async {
    SharedPreferences.setMockInitialValues({'doc.anno.auto': false});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final db = (await tester.runAsync(openTestDb))!;
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pd_dots_toggle_')))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.db.close();
        await tmp.delete(recursive: true);
      });
    });

    final api = PdApi(
      base: Uri.parse('https://paired.test'),
      client: MockClient((req) async {
        if (req.url.path.endsWith('/file')) {
          return http.Response.bytes(
            utf8.encode('# 协议说明\n\n本节介绍 WebSocket 与 WebSocket 帧结构。\n'),
            200,
            headers: {'etag': '"md1"'},
          );
        }
        if (req.url.path.endsWith('/document-annotations')) {
          return http.Response(
            jsonEncode({
              'contentHash': 'h-md',
              'scanned': true,
              'items': [
                {'id': 'd1', 'scopeKey': 'doc:ws', 'kind': 'doc', 'anchorText': 'WebSocket', 'question': '什么是 WebSocket？'},
                {'id': 'd2', 'scopeKey': 'doc:sub', 'kind': 'doc', 'anchorText': 'Web', 'question': '什么是 Web？'},
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );

    const host = PairedHost(id: 'h1', name: 'PC', addresses: ['127.0.0.1'], port: 8443, fingerprint: 'ff', lastUsed: 1);
    final conn = HostConnection(host: host, token: 'tk', cursors: () => {}, apis: (_, _) => api)
      ..debugOnline(
        '127.0.0.1',
        const HostStatus(
          name: 'PC',
          os: 'darwin',
          version: '1.0',
          apiVersion: '1',
          fingerprint: 'ff',
          agents: [],
          features: Features(agents: true, terminal: true, fileEdit: true),
          addresses: [HostAddress(ip: '127.0.0.1', kind: 'lan')],
          port: 8443,
          deviceId: 'd1',
        ),
      );
    final app = AppState(
      settings: settings,
      db: db,
      vault: MemoryVault(),
      paths: AppPaths(temp: tmp, received: tmp),
      signals: FakeSignals(),
      discovery: FakeDiscovery.new,
    )..scope = HostScope(
        host,
        conn,
        SessionsStore(db: db, hostId: host.id, api: () => api),
        TransferManager(
          db: db,
          hostId: host.id,
          conn: conn,
          saver: DownloadsSaver(DirSaver(() async => tmp)),
          tempDir: () async => tmp,
          options: () => const QueueOptions(),
        ),
      );
    addTearDown(app.dispose);

    const ws = Workspace(id: 'w', name: 'Docs', rootPath: '/docs', readOnly: false);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: app),
        ],
        child: const MaterialApp(
          home: MarkdownReaderPage(
            ws: ws,
            entry: FileEntry(name: 'proto.md', path: 'proto.md', isDir: false, size: 64, modTime: 1),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));

    // 1. 只应为较长的 WebSocket 显示 1 个光点，不因包含子串 "Web" 再在旁边多出一个兜底光点；侧边只保留一个整合悬浮按钮
    expect(find.byType(GlowingAnnoDot), findsNothing);
    expect(find.byTooltip('隐藏光点'), findsNothing);

    // 2. 点击侧边悬浮按钮打开菜单（隐藏光点、AI 增强阅读），可切换显隐状态
    await tester.tap(find.byTooltip('AI 增强阅读'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('隐藏光点'), findsOneWidget);
    expect(find.text('AI 增强阅读'), findsOneWidget);
    await tester.tap(find.text('隐藏光点'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.byTooltip('AI 增强阅读'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('显示光点'), findsOneWidget);
    await tester.tap(find.text('显示光点'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 3. 电脑端右键段落弹出菜单（AI 解读、问 AI、复制、全选）；手机长按保持原生自由选区不被拦截
    await tester.tap(find.textContaining('本节介绍', findRichText: true).first, buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('AI 解读'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    Navigator.of(tester.element(find.text('复制'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 4. 在侧边悬浮按钮上快速滑动，不应误触打开菜单
    await tester.fling(find.byTooltip('AI 增强阅读'), const Offset(0, -180), 1200);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('隐藏光点'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  });

  test('formatAnswerMarkdown 将圆点与内联关键词条目规范为标准 Markdown 列表', () {
    final normalized = DocumentAnnotationController.formatAnswerMarkdown(
      '• **核心定义**：用于建立双工通信。 - **协议特点**：全双工低延迟。\n1、**握手流程**：通过 HTTP Upgrade 升级。',
    );
    expect(normalized, contains('- **核心定义**：用于建立双工通信。'));
    expect(normalized, contains('\n- **协议特点**：全双工低延迟。'));
    expect(normalized, contains('1. **握手流程**：通过 HTTP Upgrade 升级。'));
  });

  testWidgets('生成中重复点击防重并弹出气泡提示与动画，结果按关键词 Markdown 列表渲染', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final db = (await tester.runAsync(openTestDb))!;
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pdbusy')))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.db.close();
        await tmp.delete(recursive: true);
      });
    });

    final extractGate = Completer<void>();
    var extractCalls = 0;
    final api = PdApi(
      base: Uri.parse('https://paired.test'),
      client: MockClient((req) async {
        final p = req.url.path;
        if (p.endsWith('/file')) {
          return http.Response.bytes(
            utf8.encode('# 异步流程\n\nDMA 控制器用于高效传输内存块。\n'),
            200,
            headers: {'etag': '"md-busy"'},
          );
        }
        if (p == '/api/document-ai') {
          return http.Response(
            jsonEncode({
              'annotation': {
                'autoOnFirstOpen': false,
                'explainOnDoubleTap': true,
                'activeModeId': 'terms',
                'density': 'medium',
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (p.endsWith('/document-annotations')) {
          return http.Response(
            jsonEncode({
              'contentHash': 'h-busy',
              'scanned': true,
              'items': [
                {
                  'id': 'a1',
                  'scopeKey': 'doc:dma',
                  'kind': 'doc',
                  'anchorText': 'DMA 控制器',
                  'question': '什么是 DMA 控制器？',
                  'answer': '- **核心含义**：绕过 CPU 直接搬运内存数据的硬件单元。\n- **文档作用**：减少中断开销并提高大块数据吞吐量。',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (p.endsWith('/document-annotations/extract')) {
          extractCalls++;
          await extractGate.future;
          return http.Response(
            jsonEncode({'contentHash': 'h-busy', 'scanned': true, 'items': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );

    const host = PairedHost(id: 'h1', name: 'PC', addresses: ['127.0.0.1'], port: 8443, fingerprint: 'ff', lastUsed: 1);
    final conn = HostConnection(host: host, token: 'tk', cursors: () => {}, apis: (_, _) => api)
      ..debugOnline(
        '127.0.0.1',
        const HostStatus(
          name: 'PC',
          os: 'darwin',
          version: '1.0',
          apiVersion: '1',
          fingerprint: 'ff',
          agents: [],
          features: Features(agents: true, terminal: true, fileEdit: true),
          addresses: [HostAddress(ip: '127.0.0.1', kind: 'lan')],
          port: 8443,
          deviceId: 'd1',
        ),
      );
    final app = AppState(
      settings: settings,
      db: db,
      vault: MemoryVault(),
      paths: AppPaths(temp: tmp, received: tmp),
      signals: FakeSignals(),
      discovery: FakeDiscovery.new,
    )..scope = HostScope(
        host,
        conn,
        SessionsStore(db: db, hostId: host.id, api: () => api),
        TransferManager(
          db: db,
          hostId: host.id,
          conn: conn,
          saver: DownloadsSaver(DirSaver(() async => tmp)),
          tempDir: () async => tmp,
          options: () => const QueueOptions(),
        ),
      );
    addTearDown(app.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: app),
        ],
        child: const MaterialApp(
          home: MarkdownReaderPage(
            ws: Workspace(id: 'w', name: 'Docs', rootPath: '/docs', readOnly: false),
            entry: FileEntry(name: 'dma.md', path: 'dma.md', isDir: false, size: 64, modTime: 1),
          ),
        ),
      ),
    );
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
      if (find.textContaining('DMA 控制器', findRichText: true).evaluate().isNotEmpty &&
          find.byTooltip('AI 增强阅读').evaluate().isNotEmpty) {
        break;
      }
    }

    // 打开列表页，确认以关键词列表渲染（核心含义 / 文档作用）
    await tester.tap(find.bySemanticsLabel('AI 增强阅读').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(DocAnnotationListPage), findsOneWidget);
    expect(find.textContaining('核心含义', findRichText: true), findsOneWidget);
    expect(find.textContaining('文档作用', findRichText: true), findsOneWidget);

    // 触发“重新生成”，生成期间侧栏/页面显示加载指示；再次点击不重复发请求并提示防重气泡
    await tester.tap(find.bySemanticsLabel('重新生成'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(extractCalls, 1);
    expect(find.text('正在重新生成 AI 增强阅读…'), findsOneWidget);
    expect(find.text('正在生成 AI 增强阅读…'), findsOneWidget);

    // 再次重复点击“重新生成”
    await tester.tap(find.bySemanticsLabel('重新生成'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(extractCalls, 1);
    expect(find.text('正在生成 AI 增强阅读，请勿重复点击'), findsOneWidget);

    extractGate.complete();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  });

  testWidgets('已有批注时打开文档不再转圈自动生成，快捷菜单提供光点显隐、增强附近内容、AI增强阅读三个选项', (tester) async {
    SharedPreferences.setMockInitialValues({'doc.anno.auto': true});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final db = (await tester.runAsync(openTestDb))!;
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pd_three_menu_')))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.db.close();
        await tmp.delete(recursive: true);
      });
    });

    final extractCalls = <Map<String, dynamic>>[];
    final htmlBody = '<html><body>${List.generate(60, (i) => '<p>第$i段讲解 WebSocket 与 HTTP/2 多路复用原理。</p>').join()}</body></html>';
    final api = PdApi(
      base: Uri.parse('https://127.0.0.1:8443'),
      client: MockClient((req) async {
        final path = req.url.path;
        if (path.endsWith('/document-ai') || path.endsWith('/document-annotations/config')) {
          return http.Response(
            jsonEncode({
              'annotation': {
                'autoOnFirstOpen': true,
                'explainOnDoubleTap': true,
                'density': 'medium',
                'activeModeId': 'terms',
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path.endsWith('/document-annotations/extract')) {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          extractCalls.add(body);
          return http.Response(
            jsonEncode({
              'contentHash': 'h1',
              'scanned': false,
              'items': [
                {
                  'id': 'a1',
                  'scopeKey': 'vis:1',
                  'kind': 'visible',
                  'anchorText': 'WebSocket',
                  'question': 'WebSocket 是什么？',
                  'answer': '',
                },
                {
                  'id': 'a2',
                  'scopeKey': 'vis:2',
                  'kind': 'visible',
                  'anchorText': 'HTTP/2',
                  'question': 'HTTP/2 多路复用解决什么问题？',
                  'answer': '',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path.endsWith('/document-annotations')) {
          return http.Response(
            jsonEncode({
              'contentHash': 'h1',
              'scanned': false,
              'items': [
                {
                  'id': 'a1',
                  'scopeKey': 'vis:1',
                  'kind': 'visible',
                  'anchorText': 'WebSocket',
                  'question': 'WebSocket 是什么？',
                  'answer': '',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );
    const host = PairedHost(
      id: 'h_three_menu',
      name: 'PC',
      addresses: ['127.0.0.1'],
      port: 8443,
      fingerprint: 'aa',
      deviceId: 'd1',
      lastUsed: 1,
    );
    final conn = HostConnection(
      host: host,
      token: 'tk',
      cursors: () => {},
      apis: (_, _) => api,
    )..debugOnline(
        '127.0.0.1',
        const HostStatus(
          name: 'PC',
          os: 'darwin',
          version: '1.0',
          apiVersion: '1',
          fingerprint: 'aa',
          agents: [],
          features: Features(agents: true, terminal: true, fileEdit: true),
          addresses: [HostAddress(ip: '127.0.0.1', kind: 'lan')],
          port: 8443,
          deviceId: 'd1',
        ),
      );
    final sessions = SessionsStore(db: db, hostId: host.id, api: () => api);
    final transfers = TransferManager(
      db: db,
      hostId: host.id,
      conn: conn,
      saver: DownloadsSaver(DirSaver(() async => tmp)),
      tempDir: () async => tmp,
      options: () => const QueueOptions(),
    );
    final app = AppState(
      settings: settings,
      db: db,
      vault: MemoryVault(),
      paths: AppPaths(temp: tmp, received: tmp),
      signals: FakeSignals(),
      discovery: FakeDiscovery.new,
    )..scope = HostScope(host, conn, sessions, transfers);
    addTearDown(app.dispose);
    const ws = Workspace(id: 'w_three', name: 'Docs', rootPath: '/docs', readOnly: false);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: app),
        ],
        child: MaterialApp(
          home: HtmlPreviewPage(
            title: 'guide.html',
            html: htmlBody,
            ws: ws,
            path: 'guide.html',
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 80));

    // 1. 服务端已有局部批注时，尽管 autoAnnotation=true 且 scanned=false，打开文档绝不能再次自动生成或转圈
    expect(extractCalls, isEmpty);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // 2. 点击悬浮按钮应提供 3 个选项：隐藏光点、增强附近内容、AI 增强阅读
    await tester.tap(find.byTooltip('AI 增强阅读').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('隐藏光点'), findsOneWidget);
    expect(find.text('增强附近内容'), findsOneWidget);
    expect(find.text('AI 增强阅读'), findsOneWidget);

    // 3. 点击“增强附近内容”直接发起 visible 提取，而不弹出 AI 提问弹窗
    await tester.tap(find.text('增强附近内容'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 120));
    expect(extractCalls, hasLength(1));
    expect(extractCalls.single['mode'], 'visible');
    expect(find.text('生成 AI 增强阅读'), findsNothing);
    expect(find.text('扫描全文'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  });

  testWidgets('侧重模式全部包含无序列表关键词格式要求且支持一键重置提示词为初始状态', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());
    for (final m in DocumentAnnotationConfig.defaultModes) {
      expect(m.prompt, contains('- **关键词**：内容'));
    }

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: const MaterialApp(home: AnnotationSettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    final promptField = find.widgetWithText(TextField, DocumentAnnotationConfig.defaultModes.first.prompt);
    expect(promptField, findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '临时改乱的自定义提示词');
    await tester.pump();
    expect(find.text('临时改乱的自定义提示词'), findsOneWidget);

    await tester.ensureVisible(find.text('重置提示词'));
    await tester.tap(find.text('重置提示词'));
    await tester.pump();

    expect(find.text(DocumentAnnotationConfig.defaultModes.first.prompt), findsOneWidget);
    expect(find.text('已重置为初始提示词'), findsOneWidget);
  });

  test('非知识锚点过滤文件名与网页按钮标签，HTML 文本提取自动剥离按钮与标题控件', () async {
    for (final noise in ['quiz.html', 'quiz', '需复习', '需复习 (8)', '加入复习', '隐藏答案', '筛选', '上一题', '下一题', '第2题']) {
      expect(DocumentAnnotationController.isNonKnowledgeAnchor('dir/quiz.html', noise), isTrue, reason: noise);
    }
    for (final valid in ['三次握手', 'SYN 标志位', 'WebSocket', 'Page Program']) {
      expect(DocumentAnnotationController.isNonKnowledgeAnchor('dir/quiz.html', valid), isFalse, reason: valid);
    }

    const html = '<html><head><title>quiz.html</title></head><body>'
        '<nav><button>筛选</button><button>上一题</button></nav>'
        '<button>加入复习</button><button>隐藏答案</button>'
        '<p>题目：HTTP/2 多路复用解决了队头阻塞问题。</p>'
        '</body></html>';
    final wins = await extractVisibleHtmlWindows(null, html, null);
    final joined = wins.join('\n');
    expect(joined, contains('HTTP/2 多路复用'));
    expect(joined, isNot(contains('加入复习')));
    expect(joined, isNot(contains('隐藏答案')));
    expect(joined, isNot(contains('上一题')));
    expect(joined, isNot(contains('筛选')));

    final grouped = DocumentAnnotationController.formatAnswerMarkdown(
      '##### **重定位后的地址**\n\n'
      '- **统一加偏移**：重定位后所有地址都要加 0x18747000；\n\n'
      '##### **literal 里的旧值** - **问题**：0x9FF4B2C8 里存的还是老的 0x8785DCF8；',
    );
    expect(grouped, contains('##### **重定位后的地址**'));
    expect(grouped, contains('\n\n##### **literal 里的旧值**'));
    expect(grouped, contains('- **统一加偏移**：'));
  });

  testWidgets('滚动到未增强区域自动异步生成且关闭开关或隐藏光点后停止触发', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance())..autoAnnotation = true;
    final extractCalls = <Map<String, dynamic>>[];
    final api = apiFor((req) {
      final path = req.url.path;
      if (path.endsWith('/document-annotations/extract')) {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        extractCalls.add(body);
        return {
          'contentHash': 'h1',
          'scanned': false,
          'items': [
            {
              'id': 'a1',
              'scopeKey': 'vis:1',
              'kind': 'visible',
              'anchorText': 'WebSocket',
              'question': 'WebSocket 是什么？',
              'answer': '',
            },
            {
              'id': 'a2',
              'scopeKey': 'vis:2',
              'kind': 'visible',
              'anchorText': 'kqueue',
              'question': 'kqueue 如何工作？',
              'answer': '',
            },
          ],
        };
      }
      if (path.endsWith('/document-annotations')) {
        return {
          'contentHash': 'h1',
          'scanned': false,
          'items': [
            {
              'id': 'a1',
              'scopeKey': 'vis:1',
              'kind': 'visible',
              'anchorText': 'WebSocket',
              'question': 'WebSocket 是什么？',
              'answer': '',
            },
          ],
        };
      }
      return {};
    });

    final ctrl = DocumentAnnotationController(
      api: api,
      ws: const Workspace(id: 'w1', name: 'docs', rootPath: '/docs', readOnly: false),
      path: 'guide.md',
    )..config = settings.annotationConfig;
    await ctrl.sync(extractIfNeeded: false);
    expect(ctrl.items.length, 1);

    late BuildContext capturedCtx;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          home: Builder(
            builder: (ctx) {
              capturedCtx = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // 1、停留在已有批注（WebSocket）的区域时，不重复生成
    ctrl.scheduleAutoVisible(
      capturedCtx,
      delay: const Duration(milliseconds: 50),
      visibleWindows: () => ['这一段讲解 WebSocket 握手过程。'],
    );
    await tester.pump(const Duration(milliseconds: 120));
    expect(extractCalls, isEmpty);

    // 2、滑动到未增强的区域（kqueue）后，自动异步提取该区域
    ctrl.scheduleAutoVisible(
      capturedCtx,
      delay: const Duration(milliseconds: 50),
      visibleWindows: () => ['这一段深入讲解 kqueue 事件驱动机制。'],
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(extractCalls.length, 1);
    expect(extractCalls.single['mode'], 'visible');
    expect('${extractCalls.single['windows']}', contains('kqueue'));
    expect(ctrl.items.length, 2);

    // 3、隐藏光点后，滑到新区域不触发；重新显示后关闭自动生成开关同样不触发
    ctrl.toggleDots();
    ctrl.scheduleAutoVisible(
      capturedCtx,
      delay: const Duration(milliseconds: 50),
      visibleWindows: () => ['这一段讲解 io_uring 环形缓冲区。'],
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(extractCalls.length, 1);

    ctrl.toggleDots();
    settings.autoAnnotation = false;
    ctrl.scheduleAutoVisible(
      capturedCtx,
      delay: const Duration(milliseconds: 50),
      visibleWindows: () => ['这一段讲解 epoll 水平触发与边缘触发。'],
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(extractCalls.length, 1);

    ctrl.dispose();
  });

  testWidgets('手机竖屏 AI 弹窗保持竖屏展示、平板电脑横屏保持宽屏比例', (tester) async {
    final item = DocAnnotationItem(
      id: 'a1',
      scopeKey: 'doc:a1',
      kind: 'doc',
      anchorText: '重定位',
      question: '重定位后的地址和 literal 里的旧值有什么区别？',
      answer: '##### **重定位后的地址**\n\n- **统一加偏移**：所有代码段地址都要加上加载偏移量。\n- **相对寻址**：PC 相对偏移指令无需逐条改写。\n- **对齐要求**：节区对齐必须保持与链接脚本一致。\n\n##### **literal 里的旧值**\n\n- **显式修正**：读取旧值后再加上偏移量写回内存。\n- **绝对地址**：文字池保存链接期固定地址。\n- **全局引用**：全局变量指针依赖文字池修正结果。\n- **常见易错点**：漏修文字池会导致运行时跳飞或访问旧地址。\n- **排查技巧**：反汇编核对 LDR 目标地址与实际内存值。',
      followUps: [DocAnnoFollowUp(question: '为什么要手动修正 literal？')],
    );
    final api = apiFor((_) => {'turns': []});

    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Future<void> checkSurface(Size screenSize, {required bool expectLandscape}) async {
      tester.view.physicalSize = screenSize;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                FloatingAnnotationPanel(
                  items: [item],
                  activeId: item.id,
                  stages: {item.id: 2},
                  busyKeys: const {},
                  config: const DocumentAnnotationConfig(),
                  useBlur: false,
                  onSelect: (_) {},
                  onTapQuestion: (_) {},
                  onFollowUp: (_, _) {},
                  onRegenerate: () {},
                  onClose: () {},
                ),
                FloatingQuickAiWindow(
                  api: api,
                  ws: const Workspace(id: 'w1', name: 'docs', rootPath: '/docs', readOnly: false),
                  path: 'a.md',
                  onClose: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final annoBox = tester.getSize(
        find.descendant(of: find.byType(FloatingAnnotationPanel), matching: find.byType(ClipRRect)).first,
      );
      final qaiRender = tester.getSize(
        find.descendant(of: find.byType(FloatingQuickAiWindow), matching: find.byType(ClipRRect)).first,
      );
      if (expectLandscape) {
        expect(annoBox.width / annoBox.height, greaterThan(1.15));
        expect(qaiRender.width / qaiRender.height, greaterThan(1.35));
      } else {
        expect(annoBox.height / annoBox.width, greaterThan(1.1));
        expect(qaiRender.height / qaiRender.width, greaterThan(1.1));
      }
    }

    await checkSurface(const Size(390, 844), expectLandscape: false);
    await checkSurface(const Size(1000, 760), expectLandscape: true);
  });

  testWidgets('悬浮按钮闲置后自动贴边半隐藏且点击遮罩外面可关闭', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var open = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Stack(
              children: [
                FloatingEdgeFab(
                  icon: Icons.bookmark_border,
                  tooltip: 'AI 增强阅读',
                  defaultRight: true,
                  active: open,
                  onTap: () => setState(() => open = true),
                ),
                if (open) FloatingDismissBarrier(onTap: () => setState(() => open = false)),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final initialRect = tester.getRect(find.byType(GestureDetector).first);
    expect(initialRect.right, closeTo(382.0, 1.0));

    await tester.pump(const Duration(milliseconds: 2400));
    await tester.pump(const Duration(milliseconds: 250));
    final tuckedRect = tester.getRect(find.byType(GestureDetector).first);
    expect(tuckedRect.right, greaterThan(390.0));

    await tester.tap(find.byIcon(Icons.bookmark_border));
    await tester.pump();
    expect(find.byType(FloatingDismissBarrier), findsOneWidget);

    await tester.tapAt(const Offset(40, 40));
    await tester.pump();
    expect(find.byType(FloatingDismissBarrier), findsNothing);
  });
}
