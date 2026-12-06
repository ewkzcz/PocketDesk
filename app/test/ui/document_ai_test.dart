import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketdesk/data/models.dart';
import 'package:pocketdesk/net/api.dart';
import 'package:pocketdesk/net/document_model.dart';
import 'package:pocketdesk/ui/pages/document_ai_page.dart';
import 'package:pocketdesk/ui/viewers/document_chat.dart';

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
    await tester.scrollUntilVisible(find.text('保存'), 200, scrollable: find.byType(Scrollable).first);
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
          'data: {"type":"message_stop"}\n\n',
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
                    MaterialPageRoute<bool>(builder: (_) => DocumentAIPage(api: api)),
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
    expect(directSaved?.endpoint, 'http://192.168.1.50:11434/v1/chat/completions');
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
}
