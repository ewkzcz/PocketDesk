library;

import 'dart:async';

import '../../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/models.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
import '../chat/items.dart' show TypingDots;
import '../chat/markdown.dart';
import '../pages/document_ai_page.dart';
import '../tokens.dart';
import '../widgets.dart';

class DocumentChatPage extends StatefulWidget {
  const DocumentChatPage({
    super.key,
    required this.ws,
    required this.path,
    required this.api,
  });

  final Workspace ws;
  final String path;
  final PdApi api;

  @override
  State<DocumentChatPage> createState() => _DocumentChatPageState();
}

class _DocumentChatPageState extends State<DocumentChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  Map<String, dynamic>? _chat;
  List<Map<String, dynamic>> _history = [];
  bool _busy = false;
  bool _historyLoaded = false;
  bool _needsModel = false;
  String _error = '';
  http.Client? _providerClient;
  Map<String, dynamic>? _pending;
  bool _scrollScheduled = false;

  String get _name => widget.path.split('/').last;
  String get _base => '/api/ws/${Uri.encodeComponent(widget.ws.id)}';
  Map<String, String> get _query => {'path': widget.path};
  String get _list => '$_base/document-chats';
  String get _active => '$_list/${Uri.encodeComponent(Json.str(_chat?['id']))}';
  int get _limit => Json.integer(_chat?['maxTurns'], 50);
  int get _count => Json.list(_chat?['turns']).length;

  @override
  void initState() {
    super.initState();
    _loadChat();
  }

  @override
  void dispose() {
    _providerClient?.close();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<dynamic> _request(String method, String path, {Object? body}) =>
      widget.api.json(
        method,
        path,
        query: _query,
        body: body,
        wait: const Duration(seconds: 125),
      );

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
      _needsModel = false;
    });
    try {
      await action();
      _followMessages();
    } on ApiException catch (e) {
      if (mounted) {
        _error = pdTr(e.message);
        _needsModel = e.code == 'document_ai_not_configured';
      }
    } catch (_) {
      if (mounted) _error = pdTr('暂时无法打开文档对话');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _followMessages() {
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _modelSettings() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => DocumentAIPage(api: widget.api)),
    );
    if (saved == true && mounted) {
      setState(() {
        _needsModel = false;
        _error = '';
      });
    }
  }

  Future<void> _loadHistory() async {
    final list = Json.list(await _request('GET', _list)).map(Json.map).toList();
    if (mounted) _history = list;
  }

  Future<void> _restoreLatest() async {
    await _loadHistory();
    if (_history.isEmpty || !mounted) return;
    await _open(Json.str(_history.first['id']));
  }

  Future<void> _open(String id, {bool activate = false}) async {
    final url = '$_list/${Uri.encodeComponent(id)}';
    final result = Json.map(
      await _request(activate ? 'POST' : 'GET', activate ? '$url/open' : url),
    );
    if (!mounted) return;
    _chat = result;
    final active = Json.map(result['activeTurn']);
    if (active['running'] == true) {
      _pending = {
        'question': Json.str(active['question']),
        'reasoning': Json.str(active['reasoning']),
        'answer': Json.str(active['answer']),
      };
      _followMessages();
      unawaited(Future.microtask(_resumePending));
    } else if (Json.str(active['error']).isNotEmpty) {
      _error = pdTr(Json.str(active['error']));
    }
  }

  Future<void> _resumePending() async {
    if (_busy || _chat == null) return;
    await _run(() async {
      try {
        final result = await resumeSharedDocument(widget.api, '$_active/turns', _query, (kind, text) {
          if (!mounted || _pending == null) return;
          setState(() {
            if (kind == 'answer:set') {
              _pending!['answer'] = text;
            } else if (kind == 'reasoning:set') {
              _pending!['reasoning'] = text;
            } else {
              _pending![kind] = Json.str(_pending![kind]) + text;
            }
          });
          if (!_scroll.hasClients || _scroll.position.extentAfter < 120) _followMessages();
        });
        if (mounted) _chat = result;
      } on ApiException catch (e) {
        if (e.code != 'no_active_run') rethrow;
      } finally {
        if (mounted) setState(() => _pending = null);
      }
    });
  }

  Future<void> _new() async {
    final result = Json.map(
      await _request('POST', _list, body: {'maxTurns': 50}),
    );
    if (mounted) _chat = result;
    await _loadHistory();
  }

  Future<void> _send() async {
    final question = _input.text.trim();
    if (question.isEmpty || _count >= _limit) return;
    await _run(() async {
      if (_chat == null) await _new();
      if (!mounted) return;
      final model = await DirectDocumentModel.load();
      if (!mounted) return;
      setState(
        () => _pending = {'question': question, 'answer': '', 'reasoning': ''},
      );
      _followMessages();
      void add(String kind, String text) {
        if (!mounted) return;
        setState(() => _pending![kind] = Json.str(_pending![kind]) + text);
        if (!_scroll.hasClients || _scroll.position.extentAfter < 120) {
          _followMessages();
        }
      }

      try {
        if (model == null) {
          final result = await askSharedDocument(
            widget.api,
            '$_active/turns',
            _query,
            question,
            add,
          );
          if (mounted) _chat = result;
        } else {
          if (question.runes.length > 4000) {
            throw ApiException(
              400,
              'invalid_question',
              pdTr('问题须为 1 到 4000 个字符'),
            );
          }
          final source = Json.str(
            Json.map(await _request('GET', '$_base/document-source'))['text'],
          );
          if (!mounted) return;
          final client = _providerClient = http.Client();
          Map<String, dynamic> result;
          try {
            final turn = await model.ask(
              client: client,
              name: _name,
              source: source,
              history: Json.list(_chat?['turns']),
              question: question,
              onDelta: add,
            );
            if (!mounted) return;
            result = Json.map(
              await _request(
                'POST',
                '$_active/direct-turns',
                body: {...turn, 'expectedTurns': _count},
              ),
            );
          } on ApiException catch (e) {
            // 手机直连的密钥无效时改用电脑端配置，避免直接报 401
            if (e.status != 401 && e.status != 403) rethrow;
            if (!mounted) return;
            toast(context, pdTr('手机直连密钥无效，已改用电脑端配置'));
            result = await askSharedDocument(widget.api, '$_active/turns', _query, question, add);
          }
          if (mounted) _chat = result;
        }
        if (mounted) _input.clear();
      } finally {
        _providerClient?.close();
        _providerClient = null;
        if (mounted) setState(() => _pending = null);
      }
    });
  }

  String _label(Map<String, dynamic> chat) {
    final title = Json.str(chat['title']);
    return title.isNotEmpty ? title : pdTr('新建对话');
  }

  Future<void> _showHistory() async {
    await _run(_loadHistory);
    if (!mounted || _history.isEmpty) return;
    final index = await actionSheet(context, [
      for (final c in _history)
        SheetAction(
          _label(c),
          icon: Json.str(c['id']) == Json.str(_chat?['id'])
              ? LucideIcons.check300
              : LucideIcons.messageSquare300,
        ),
    ], title: pdTr('文档对话历史'));
    if (!mounted || index == null) return;
    await _run(() => _open(Json.str(_history[index]['id']), activate: true));
  }

  Future<void> _settings() async {
    final c = _chat;
    if (c == null) return;
    final title = await inputDialog(
      context,
      title: pdTr('对话名称'),
      initial: Json.str(c['title']),
    );
    if (!mounted || title == null) return;
    final raw = await inputDialog(
      context,
      title: pdTr('最大对话轮数（1–50）'),
      initial: '$_limit',
    );
    if (!mounted || raw == null) return;
    final limit = int.tryParse(raw.trim()) ?? 0;
    if (limit < 1 || limit > 50) {
      toast(context, pdTr('请输入 1 到 50 之间的整数'));
      return;
    }
    await _run(() async {
      final result = Json.map(
        await _request(
          'PATCH',
          _active,
          body: {'title': title, 'maxTurns': limit},
        ),
      );
      if (mounted) _chat = result;
    });
  }

  Future<void> _delete() async {
    if (_chat == null) return;
    final ok = await confirm(
      context,
      title: pdTr('删除这条文档对话？'),
      message: pdTr('此对话的问答记录将被清除。'),
      ok: pdTr('删除'),
      danger: true,
    );
    if (!ok || !mounted) return;
    await _run(() async {
      await _request('DELETE', _active);
      _chat = null;
      await _restoreLatest();
    });
  }

  void _loadChat() {
    if (_historyLoaded || _busy) return;
    _run(() async {
      await _restoreLatest();
      _historyLoaded = true;
    });
  }

  Widget _conversation() {
    final c = context.pd;
    final turns = [...Json.list(_chat?['turns']).map(Json.map), ?_pending];
    return Column(
      children: [
        if (_chat != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _label(_chat!),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text('$_count / $_limit', style: TextStyle(color: c.text3)),
              ],
            ),
          ),
        Expanded(
          child: turns.isEmpty && !_busy
              ? EmptyHint(
                  icon: LucideIcons.messagesSquare300,
                  text: pdTr('输入关于这份文档的问题'),
                )
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(16),
                  itemCount: turns.length,
                  itemBuilder: (context, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: c.bubbleMine,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: SelectableText(
                                Json.str(turns[i]['question']),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (Json.str(turns[i]['reasoning']).isNotEmpty)
                          ExpansionTile(
                            key: ValueKey((_chat?['id'], i)),
                            tilePadding: EdgeInsets.zero,
                            dense: true,
                            title: Text(pdTr('模型思考')),
                            children: [
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: SelectableText(
                                  Json.str(turns[i]['reasoning']),
                                ),
                              ),
                            ],
                          ),
                        if (turns[i] == _pending && Json.str(turns[i]['answer']).isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              const TypingDots(),
                              const SizedBox(width: 8),
                              Flexible(child: Text(Json.str(turns[i]['reasoning']).isNotEmpty ? pdTr('正在整理回答…') : pdTr('正在思考并生成回答…'), style: TextStyle(fontSize: PdFont.summary, color: c.text3))),
                            ]),
                          )
                        else if (turns[i] == _pending)
                          SelectableText(Json.str(turns[i]['answer']))
                        else
                          MdText(Json.str(turns[i]['answer'])),
                      ],
                    ),
                  ),
                ),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_error, style: TextStyle(color: c.danger)),
                if (_needsModel)
                  TextButton(
                    onPressed: _modelSettings,
                    child: Text(pdTr('设置 AI 配置')),
                  ),
              ],
            ),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    enabled: !_busy && _count < _limit,
                    minLines: 1,
                    maxLines: 4,
                    decoration: InputDecoration(
                      hintText: _count < _limit
                          ? pdTr('问这份文档…')
                          : pdTr('已达到上限，请新建对话'),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _busy || _count >= _limit ? null : _send,
                  tooltip: pdTr('发送'),
                  icon: const Icon(LucideIcons.send300),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: PdBar(
        title: _name,
        actions: [
          PdIconButton(
            icon: LucideIcons.arrowLeft300,
            tooltip: pdTr('返回'),
            onTap: () => Navigator.of(context).maybePop(),
          ),
          PdIconButton(
            icon: LucideIcons.history300,
            tooltip: pdTr('文档对话历史'),
            onTap: _busy ? null : _showHistory,
          ),
          PopupMenuButton<String>(
            enabled: !_busy,
            tooltip: pdTr('管理文档对话'),
            onSelected: (action) {
              switch (action) {
                case 'new':
                  _run(_new);
                case 'settings':
                  _settings();
                case 'delete':
                  _delete();
                case 'reload':
                  _run(_restoreLatest);
                case 'model':
                  _modelSettings();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'new', child: Text(pdTr('新建对话'))),
              PopupMenuItem(value: 'reload', child: Text(pdTr('重新加载'))),
              PopupMenuItem(value: 'model', child: Text(pdTr('设置 AI 配置'))),
              if (_chat != null)
                PopupMenuItem(value: 'settings', child: Text(pdTr('对话设置'))),
              if (_chat != null)
                PopupMenuItem(value: 'delete', child: Text(pdTr('删除对话'))),
            ],
          ),
        ],
      ),
      body: _conversation(),
    );
  }
}
