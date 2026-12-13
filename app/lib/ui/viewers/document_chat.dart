library;

import 'dart:async';
import 'dart:io';

import '../../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/models.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
import '../chat/items.dart' show TypingDots;
import '../chat/markdown.dart';
import '../pages/document_ai_page.dart';
import '../pick.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'open_file.dart';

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
  Timer? _pendingUiTimer;
  String _draftSystemPrompt = '';
  String _lastQuestion = '';
  List<DocumentPromptPreset> _presets = const [];
  List<Picked> _attachments = [];
  Map<String, dynamic>? _followUp;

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
    _pendingUiTimer?.cancel();
    _providerClient?.close();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /** _schedulePendingUi：合并流式片段刷新，用户离开底部时不强行跟随 */
  void _schedulePendingUi() {
    if (_pendingUiTimer != null) return;
    _pendingUiTimer = Timer(const Duration(milliseconds: 50), () {
      _pendingUiTimer = null;
      if (!mounted) return;
      final follow = !_scroll.hasClients || _scroll.position.extentAfter < 120;
      setState(() {});
      if (follow) _followMessages();
    });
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
      _error = pdError(Json.str(active['error']));
    }
  }

  Future<void> _resumePending() async {
    if (_busy || _chat == null) return;
    await _run(() async {
      try {
        final result = await resumeSharedDocument(
          widget.api,
          '$_active/turns',
          _query,
          (kind, text) {
            if (!mounted || _pending == null) return;
            if (kind == 'answer:set') {
              _pending!['answer'] = text;
            } else if (kind == 'reasoning:set') {
              _pending!['reasoning'] = text;
            } else {
              _pending![kind] = Json.str(_pending![kind]) + text;
            }
            _schedulePendingUi();
          },
        );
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
      await _request(
        'POST',
        _list,
        body: {
          'maxTurns': 50,
          if (_draftSystemPrompt.isNotEmpty) 'systemPrompt': _draftSystemPrompt,
        },
      ),
    );
    if (mounted) {
      _chat = result;
      _draftSystemPrompt = '';
    }
    await _loadHistory();
  }

  Future<void> _send() async {
    final question = _input.text.trim();
    if (question.isEmpty || _count >= _limit) return;
    _lastQuestion = question;
    await _run(() async {
      if (_chat == null) await _new();
      if (!mounted) return;
      final extraContext = await _extractAttachments();
      if (!mounted) return;
      final model = await DirectDocumentModel.load();
      if (!mounted) return;
      setState(
        () => _pending = {'question': question, 'answer': '', 'reasoning': ''},
      );
      _followMessages();
      void add(String kind, String text) {
        if (!mounted) return;
        _pending![kind] = Json.str(_pending![kind]) + text;
        _schedulePendingUi();
      }

      try {
        if (model == null) {
          final sharedQuestion = extraContext.isEmpty
              ? question
              : '$question\n\n附件内容：\n$extraContext';
          final result = await askSharedDocument(
            widget.api,
            '$_active/turns',
            _query,
            sharedQuestion,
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
              chatSystemPrompt: Json.str(_chat?['systemPrompt']),
              extraContext: extraContext,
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
            // 手机直连失败时改用电脑端配置，避免把模型格式差异直接暴露给用户
            if (e.code == 'invalid_question' || !mounted) rethrow;
            setState(() {
              _pending = {'question': question, 'answer': '', 'reasoning': ''};
            });
            toast(context, pdTr('手机直连失败，已改用电脑端模型'));
            try {
              result = await askSharedDocument(
                widget.api,
                '$_active/turns',
                _query,
                question,
                add,
              );
            } on ApiException catch (shared) {
              if (shared.code == 'document_ai_not_configured') throw e;
              rethrow;
            }
          }
          if (mounted) _chat = result;
        }
        if (mounted) {
          _input.clear();
          setState(() {
            _attachments = [];
            _followUp = null;
          });
        }
      } finally {
        _providerClient?.close();
        _providerClient = null;
        if (mounted) setState(() => _pending = null);
      }
    });
  }

  Future<void> _knowledge() async {
    final action = await showModalBottomSheet<({String path, bool create})>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _KnowledgeDocsSheet(
        api: widget.api,
        wsId: widget.ws.id,
        sourcePath: widget.path,
      ),
    );
    if (!mounted || action == null) return;
    if (action.create) {
      await _createKnowledge();
      return;
    }
    if (action.path.isEmpty) return;
    await openWorkspaceFile(
      context,
      ws: widget.ws,
      entry: FileEntry(
        name: action.path.split('/').last,
        path: action.path,
        isDir: false,
        size: 0,
        modTime: 0,
      ),
      siblings: const [],
    );
  }

  Future<void> _createKnowledge() async {
    final chat = _chat;
    if (chat == null || _count == 0) {
      toast(context, pdTr('当前文档对话还没有内容'));
      return;
    }
    final options = await _knowledgeDialog();
    if (!mounted || options == null) return;
    Map<String, dynamic>? created;
    await _run(() async {
      created = await widget.api.documentKnowledge(
        widget.ws.id,
        widget.path,
        Json.str(chat['id']),
        prompt: options.prompt,
        sourceText: options.sourceText,
      );
    });
    final result = created;
    if (!mounted || result == null) return;
    final path = Json.str(result['path']);
    final name = Json.str(result['name'], path.split('/').last);
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(pdTr('知识库已生成')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(pdTr('文件路径'), style: TextStyle(color: context.pd.text3)),
            const SizedBox(height: 6),
            SelectableText(path),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(pdTr('稍后')),
          ),
          FilledButton(
            onPressed: path.isEmpty ? null : () => Navigator.pop(ctx, true),
            child: Text(pdTr('打开知识库')),
          ),
        ],
      ),
    );
    if (open == true && mounted && path.isNotEmpty) {
      await openWorkspaceFile(
        context,
        ws: widget.ws,
        entry: FileEntry(
          name: name.isEmpty ? path.split('/').last : name,
          path: path,
          isDir: false,
          size: 0,
          modTime: 0,
        ),
        siblings: const [],
      );
    }
  }

  Future<({String prompt, String sourceText})?> _knowledgeDialog() =>
      showDialog<({String prompt, String sourceText})>(
        context: context,
        builder: (_) => _KnowledgeDialog(
          turns: Json.list(_chat?['turns']).map(Json.map).toList(),
          target: _knowledgeTarget,
        ),
      );

  String get _knowledgeTarget => '知识库/';

  Future<void> _pickAttachments({required bool images}) async {
    final picked = images
        ? await pickImages()
        : await pickFiles(Directory.systemTemp);
    if (!mounted || picked.isEmpty) return;
    setState(() => _attachments = [..._attachments, ...picked]);
  }

  Future<String> _extractAttachments() async {
    if (_attachments.isEmpty && _followUp == null) return '';
    final parts = <String>[];
    if (_followUp != null) {
      parts.add(
        '### 上一轮问答\n问题：${Json.str(_followUp!['question'])}\n回答：${Json.str(_followUp!['answer'])}',
      );
    }
    for (final item in _attachments) {
      final text = await widget.api.documentExtract(widget.ws.id, item.path);
      if (text.trim().isEmpty) continue;
      final clipped = text.length > 32000
          ? '${text.substring(0, 32000)}\n[附件内容已截断]'
          : text;
      parts.add('### ${item.name}\n$clipped');
    }
    return parts.join('\n\n');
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

  Future<void> _loadPromptPresets() async {
    final direct = await DirectDocumentModel.load();
    if (direct != null && direct.promptPresets.isNotEmpty) {
      if (mounted) _presets = direct.promptPresets;
      return;
    }
    try {
      final cfg = Json.map(await widget.api.json('GET', '/api/document-ai'));
      if (mounted)
        _presets = DocumentPromptPreset.listFrom(cfg['promptPresets']);
    } on ApiException {
      // 忽略读取失败，保留已有列表
    }
  }

  Future<void> _savePromptPreset(DocumentPromptPreset preset) async {
    final next = [..._presets, preset];
    final direct = await DirectDocumentModel.load();
    if (direct != null) {
      await DirectDocumentModel.save(
        DirectDocumentModel(
          direct.endpoint,
          direct.model,
          direct.format,
          direct.key,
          bearerAuth: direct.bearerAuth,
          contextTurns: direct.contextTurns,
          systemPrompt: direct.systemPrompt,
          promptPresets: next,
        ),
      );
    } else {
      final cfg = Json.map(await widget.api.json('GET', '/api/document-ai'));
      await widget.api.json(
        'PUT',
        '/api/document-ai',
        body: {
          'endpoint': Json.str(cfg['endpoint']),
          'model': Json.str(cfg['model']),
          'format': Json.str(cfg['format'], 'chat_completions'),
          'key': '',
          'contextTurns': Json.integer(cfg['contextTurns'], 20),
          'promptPresets': [for (final p in next) p.toJson()],
        },
      );
    }
    if (mounted) setState(() => _presets = next);
  }

  Future<void> _pickPrompt() async {
    await _loadPromptPresets();
    if (!mounted) return;
    final c = _chat;
    final current = c != null
        ? Json.str(c['systemPrompt'])
        : _draftSystemPrompt;
    final ctrl = TextEditingController(text: current);
    final applied = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(pdTr('文档 AI 系统提示词')),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_presets.isNotEmpty) ...[
                    Text(
                      pdTr('已保存预设（点击应用）'),
                      style: TextStyle(fontSize: 12, color: context.pd.text3),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final p in _presets)
                          ActionChip(
                            label: Text(p.name),
                            onPressed: () {
                              ctrl.text = p.prompt;
                              setLocal(() {});
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],
                  Row(
                    children: [
                      Text(
                        pdTr('当前对话系统提示词'),
                        style: TextStyle(fontSize: 12, color: context.pd.text3),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          ctrl.clear();
                          setLocal(() {});
                        },
                        child: Text(
                          pdTr('恢复默认'),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                  TextField(
                    controller: ctrl,
                    minLines: 4,
                    maxLines: 8,
                    maxLength: 8000,
                    decoration: InputDecoration(
                      hintText: pdTr('留空使用 AI 配置里的默认系统提示词（默认支持围绕文档学习探索与知识扩展）'),
                      counterText: '',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final text = ctrl.text.trim();
                if (text.isEmpty) {
                  toast(ctx, pdTr('请先填写系统提示词内容'));
                  return;
                }
                final preset = await showDocPromptPresetDialog(
                  ctx,
                  initialPrompt: text,
                );
                if (preset != null) {
                  await _savePromptPreset(preset);
                  setLocal(() {});
                  if (ctx.mounted) toast(ctx, pdTr('已保存'));
                }
              },
              child: Text(pdTr('存为预设')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(pdTr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: Text(pdTr('应用')),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (applied == null || !mounted) return;
    if (c == null) {
      setState(() => _draftSystemPrompt = applied);
      return;
    }
    await _run(() async {
      final result = Json.map(
        await _request(
          'PATCH',
          _active,
          body: {
            'title': Json.str(c['title']),
            'maxTurns': _limit,
            'systemPrompt': applied,
          },
        ),
      );
      if (mounted) _chat = result;
    });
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
              : SelectionArea(
                  child: ListView.builder(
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
                                child: Text(Json.str(turns[i]['question'])),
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
                                  child: Text(Json.str(turns[i]['reasoning'])),
                                ),
                              ],
                            ),
                          if (turns[i] == _pending &&
                              Json.str(turns[i]['answer']).isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const TypingDots(),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      Json.str(turns[i]['reasoning']).isNotEmpty
                                          ? pdTr('正在整理回答…')
                                          : pdTr('正在思考并生成回答…'),
                                      style: TextStyle(
                                        fontSize: PdFont.summary,
                                        color: c.text3,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else if (turns[i] == _pending)
                            Text(Json.str(turns[i]['answer']))
                          else
                            MdText(
                              Json.str(turns[i]['answer']),
                              ws: widget.ws,
                              docPath: widget.path,
                              dir: widget.path.contains('/')
                                  ? widget.path.substring(
                                      0,
                                      widget.path.lastIndexOf('/'),
                                    )
                                  : '',
                            ),
                          if (turns[i] != _pending &&
                              Json.str(turns[i]['answer']).isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  TextButton.icon(
                                    onPressed: () async {
                                      await Clipboard.setData(
                                        ClipboardData(
                                          text: Json.str(turns[i]['answer']),
                                        ),
                                      );
                                      if (mounted) toast(context, pdTr('已复制'));
                                    },
                                    icon: const Icon(
                                      LucideIcons.copy300,
                                      size: 15,
                                    ),
                                    label: Text(pdTr('复制')),
                                  ),
                                  TextButton.icon(
                                    onPressed: _busy
                                        ? null
                                        : () => setState(() {
                                            _followUp =
                                                Map<String, dynamic>.from(
                                                  turns[i],
                                                );
                                            _input.text = pdTr('请继续深入解释上面的回答。');
                                            _input.selection =
                                                TextSelection.collapsed(
                                                  offset: _input.text.length,
                                                );
                                          }),
                                    icon: const Icon(
                                      LucideIcons.messageCirclePlus300,
                                      size: 15,
                                    ),
                                    label: Text(pdTr('追问')),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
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
                if (_lastQuestion.isNotEmpty && !_needsModel)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            _input.text = _lastQuestion;
                            _input.selection = TextSelection.collapsed(
                              offset: _input.text.length,
                            );
                            _send();
                          },
                    child: Text(pdTr('重试')),
                  ),
              ],
            ),
          ),
        if (_attachments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _attachments.length; i++)
                    InputChip(
                      label: Text(
                        _attachments[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onDeleted: _busy
                          ? null
                          : () => setState(() => _attachments.removeAt(i)),
                    ),
                ],
              ),
            ),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            child: Row(
              children: [
                IconButton(
                  onPressed: _busy || _count >= _limit
                      ? null
                      : () => _pickAttachments(images: true),
                  tooltip: pdTr('上传图片'),
                  icon: const Icon(LucideIcons.image300),
                ),
                IconButton(
                  onPressed: _busy || _count >= _limit
                      ? null
                      : () => _pickAttachments(images: false),
                  tooltip: pdTr('上传文件'),
                  icon: const Icon(LucideIcons.paperclip300),
                ),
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
            icon: LucideIcons.slidersHorizontal300,
            tooltip: pdTr('系统提示词预设'),
            onTap: _busy ? null : _pickPrompt,
          ),
          PdIconButton(
            icon: LucideIcons.bookOpen300,
            tooltip: pdTr('关联知识库'),
            onTap: _busy ? null : _knowledge,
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

class _KnowledgeDocsSheet extends StatefulWidget {
  const _KnowledgeDocsSheet({
    required this.api,
    required this.wsId,
    required this.sourcePath,
  });

  final PdApi api;
  final String wsId;
  final String sourcePath;

  @override
  State<_KnowledgeDocsSheet> createState() => _KnowledgeDocsSheetState();
}

class _KnowledgeDocsSheetState extends State<_KnowledgeDocsSheet> {
  final _search = TextEditingController();
  List<Map<String, dynamic>> _docs = const [];
  bool _loading = true;
  String _error = '';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await widget.api.documentKnowledgeDocs(
        widget.wsId,
        sourcePath: widget.sourcePath,
        query: _search.text.trim(),
      );
      if (mounted) {
        setState(() {
          _docs = list;
          _loading = false;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = pdTr(e.message);
          _loading = false;
        });
      }
    }
  }

  void _searchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _load);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.76,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          14,
          16,
          12 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(LucideIcons.bookOpen300, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    pdTr('关联知识库'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () =>
                      Navigator.pop(context, (path: '', create: true)),
                  icon: const Icon(LucideIcons.plus300, size: 18),
                  label: Text(pdTr('新建知识库')),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _search,
              onChanged: _searchChanged,
              decoration: InputDecoration(
                hintText: pdTr('搜索知识库'),
                prefixIcon: const Icon(LucideIcons.search300, size: 18),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _search.clear();
                          _load();
                        },
                        tooltip: pdTr('清空'),
                        icon: const Icon(LucideIcons.x300, size: 16),
                      ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${pdTr('来源：')}${widget.sourcePath}',
              style: TextStyle(fontSize: 12, color: c.text3),
            ),
            const SizedBox(height: 6),
            if (_loading)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            else if (_error.isNotEmpty)
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error, style: TextStyle(color: c.danger)),
                      const SizedBox(height: 8),
                      TextButton(onPressed: _load, child: Text(pdTr('重试'))),
                    ],
                  ),
                ),
              )
            else if (_docs.isEmpty)
              Expanded(
                child: EmptyHint(
                  icon: LucideIcons.bookOpen300,
                  text: pdTr('没有关联的知识库'),
                ),
              )
            else
              Expanded(
                child: ListView.separated(
                  itemCount: _docs.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: c.divider),
                  itemBuilder: (context, i) {
                    final doc = _docs[i];
                    final path = Json.str(doc['path']);
                    final name = Json.str(doc['name'], path.split('/').last);
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: const Icon(LucideIcons.bookOpen300, size: 20),
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(
                        LucideIcons.chevronRight300,
                        size: 18,
                      ),
                      onTap: () =>
                          Navigator.pop(context, (path: path, create: false)),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _KnowledgeDialog extends StatefulWidget {
  const _KnowledgeDialog({required this.turns, required this.target});

  final List<Map<String, dynamic>> turns;
  final String target;

  @override
  State<_KnowledgeDialog> createState() => _KnowledgeDialogState();
}

class _KnowledgeDialogState extends State<_KnowledgeDialog> {
  final _source = TextEditingController();
  final _prompt = TextEditingController();
  final _selected = <int>{};

  @override
  void dispose() {
    _source.dispose();
    _prompt.dispose();
    super.dispose();
  }

  String _selectedSource() {
    final parts = <String>[];
    final indexes = _selected.toList()..sort();
    for (final i in indexes) {
      if (i < 0 || i >= widget.turns.length) continue;
      final turn = widget.turns[i];
      final question = Json.str(turn['question']).trim();
      final answer = Json.str(turn['answer']).trim();
      if (question.isEmpty && answer.isEmpty) continue;
      parts.add(
        '${question.isEmpty ? '' : '问题：$question\n'}${answer.isEmpty ? '' : '回答：$answer'}',
      );
    }
    return parts.join('\n\n');
  }

  void _toggle(int index, bool checked) {
    setState(() {
      if (checked) {
        _selected.add(index);
      } else {
        _selected.remove(index);
      }
      _source.text = _selectedSource();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final media = MediaQuery.of(context);
    // 弹窗高度跟屏幕可见区域走：对话列表和下方编辑区分开滚动，列表不会再被挤到只剩一两行
    final height = ((media.size.height - media.viewInsets.bottom) * 0.78).clamp(200.0, 560.0);
    return AlertDialog(
      title: Text(pdTr('整理为知识库')),
      content: SizedBox(
        width: 520,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              pdTr('选择要整理的问答，也可以在下面修改内容'),
              style: TextStyle(fontSize: 12, color: c.text3),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: c.divider, width: 0.8),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.builder(
                  key: const ValueKey('knowledge-turn-list'),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: widget.turns.length,
                  itemBuilder: (context, i) {
                    final turn = widget.turns[i];
                    final question = Json.str(turn['question']);
                    final answer = Json.str(turn['answer']);
                    return CheckboxListTile(
                      value: _selected.contains(i),
                      onChanged: (value) => _toggle(i, value ?? false),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      dense: true,
                      title: Text(
                        question.isEmpty ? pdTr('第 ZX0XZ 轮', [i + 1]) : question,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        answer,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pdTr('整理内容'),
                      style: TextStyle(fontSize: 12, color: c.text3),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _source,
                      minLines: 4,
                      maxLines: 8,
                      maxLength: 64000,
                      decoration: InputDecoration(
                        hintText: pdTr('只整理这里的内容'),
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      pdTr('补充要求（可留空）'),
                      style: TextStyle(fontSize: 12, color: c.text3),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _prompt,
                      minLines: 2,
                      maxLines: 4,
                      maxLength: 4000,
                      decoration: InputDecoration(
                        hintText: pdTr('例如：按主题整理'),
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${pdTr('保存到：')}${widget.target}${pdTr('（文件名由 AI 生成）')}',
                      style: TextStyle(fontSize: 12, color: c.text3),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(pdTr('取消')),
        ),
        FilledButton(
          onPressed: () {
            final source = _source.text.trim();
            if (source.isEmpty) {
              toast(context, pdTr('请先选择或填写要整理的内容'));
              return;
            }
            Navigator.pop(context, (
              prompt: _prompt.text.trim(),
              sourceText: source,
            ));
          },
          child: Text(pdTr('生成文档')),
        ),
      ],
    );
  }
}
