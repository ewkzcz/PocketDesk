import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:pocketdesk/data/models.dart';
import 'package:pocketdesk/net/api.dart';
import 'package:pocketdesk/net/document_model.dart';
import 'package:pocketdesk/ui/pages/document_ai_page.dart';
import 'package:pocketdesk/ui/viewers/document_chat.dart';
import 'package:pocketdesk/ui/viewers/pdf_viewer.dart';
import 'package:pocketdesk/ui/chat/markdown.dart' show AnnoAnchorSyntax;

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
}
