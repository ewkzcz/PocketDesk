import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/models.dart';
import '../../l10n/app_locale.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
import '../agents.dart';
import '../tokens.dart';
import '../widgets.dart';

class DocumentAIPage extends StatefulWidget {
  const DocumentAIPage({super.key, this.api});

  final PdApi? api;

  @override
  State<DocumentAIPage> createState() => _DocumentAIPageState();
}

class _DocumentAIPageState extends State<DocumentAIPage> {
  static const _formats = {
    'chat_completions': 'Chat Completions',
    'responses': 'Responses',
    'messages': 'Anthropic Messages',
  };

  final _endpoint = TextEditingController();
  final _model = TextEditingController();
  final _key = TextEditingController();
  final _context = TextEditingController(text: '20');
  String _format = 'chat_completions';
  String _savedEndpoint = '';
  String _savedFormat = 'chat_completions';
  bool _hasKey = false;
  bool _direct = true;
  bool _bearerAuth = false;
  DirectDocumentModel? _local;
  Map<String, dynamic>? _shared;
  bool _busy = false;
  bool _showKey = false;
  bool _loaded = false;
  ({
    String kind,
    String id,
    String name,
    String endpoint,
    String format,
    bool hasKey,
  })?
  _import;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _endpoint.dispose();
    _model.dispose();
    _key.dispose();
    _context.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on ApiException catch (e) {
      if (mounted) toast(context, pdTr(e.message));
    } catch (_) {
      if (mounted) toast(context, pdTr('无法读取或保存 AI 配置'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _apply(Map<String, dynamic> value) {
    _endpoint.text = Json.str(value['endpoint']);
    _model.text = Json.str(value['model']);
    final format = Json.str(value['format']);
    _format = _formats.containsKey(format) ? format : 'chat_completions';
    _bearerAuth = Json.boolean(value['bearerAuth']);
    _context.text = '${Json.integer(value['contextTurns'], 20)}';
    _key.clear();
  }

  Future<void> _load() => _run(() async {
    _local = await DirectDocumentModel.load();
    if (!mounted) return;
    if (_local != null) {
      _applyDirect();
      _loaded = true;
      return;
    }
    final api = widget.api;
    try {
      if (api != null) {
        _shared = Json.map(await api.json('GET', '/api/document-ai'));
      }
    } on ApiException {
      // 手机直连可以在电脑离线时配置。
    }
    if (!mounted) return;
    _direct = Json.str(_shared?['endpoint']).isEmpty;
    if (!_direct) _applyShared();
    _loaded = true;
  });

  void _applyDirect() {
    final local = _local;
    _apply(
      local == null
          ? {}
          : {
              'endpoint': local.endpoint,
              'model': local.model,
              'format': local.format,
              'bearerAuth': local.bearerAuth,
              'contextTurns': local.contextTurns,
            },
    );
  }

  void _applyShared() {
    final value = _shared ?? {};
    _apply(value);
    _savedEndpoint = _endpoint.text;
    _savedFormat = _format;
    _hasKey = Json.boolean(value['hasKey']);
  }

  Future<void> _setDirect(bool direct) => _run(() async {
    if (!direct && _shared == null) {
      _shared = Json.map(await widget.api!.json('GET', '/api/document-ai'));
    }
    if (!mounted) return;
    _direct = direct;
    _import = null;
    if (direct) {
      _applyDirect();
    } else {
      _applyShared();
    }
  });

  Future<void> _chooseProvider() => _run(() async {
    final choices = await Future.wait([
      for (final kind in agentKinds)
        widget.api!
            .providers(kind)
            .catchError((Object _) => (available: false, list: <ProviderInfo>[])),
    ]);
    if (!mounted) return;
    final providers = <(String, ProviderInfo)>[
      for (var i = 0; i < agentKinds.length; i++)
        for (final p in choices[i].list) (agentKinds[i], p),
    ];
    if (providers.isEmpty) {
      toast(context, pdTr('没有可选的 CC Switch 供应商，可手动填写'));
      return;
    }
    final index = await actionSheet(context, [
      for (final (kind, p) in providers)
        SheetAction(
          p.name,
          icon: LucideIcons.server300,
          subtitle: [
            agentFor(kind).label,
            if (p.host.isNotEmpty) p.host,
          ].join(' · '),
        ),
    ], title: pdTr('从 CC Switch 选择'));
    if (index == null || !mounted) return;
    final (kind, provider) = providers[index];
    final draft = Json.map(
      await widget.api!.json(
        'GET',
        '/api/document-ai/provider',
        query: {'kind': kind, 'id': provider.id},
      ),
    );
    if (!mounted) return;
    final confirmed = await confirm(
      context,
      title: pdTr('用 CC Switch 配置覆盖表单？'),
      message: '${provider.name}\n${Json.str(draft['endpoint'])}',
      ok: pdTr('覆盖并填入'),
    );
    if (!confirmed || !mounted) return;
    final contextText = _context.text;
    _apply(draft);
    // 导入供应商只覆盖接口信息，保留用户已经设置好的上下文轮数
    _context.text = contextText;
    _import = (
      kind: kind,
      id: provider.id,
      name: provider.name,
      endpoint: _endpoint.text,
      format: _format,
      hasKey: Json.boolean(draft['hasKey']),
    );
  });

  Future<void> _save() => _run(() async {
    if (_endpoint.text.trim().isEmpty || _model.text.trim().isEmpty) {
      toast(context, pdTr('请填写模型接口地址和模型名称'));
      return;
    }
    final turns = int.tryParse(_context.text.trim()) ?? 0;
    if (turns < 1 || turns > 100) {
      toast(context, pdTr('请输入 1 到 100 之间的上下文轮数'));
      return;
    }
    final imported = _import;
    if (_direct) {
      final previous = _local;
      final endpoint = _endpoint.text.trim();
      final keep =
          imported == null &&
          previous?.endpoint == endpoint &&
          previous?.format == _format;
      final value = DirectDocumentModel(
        endpoint,
        _model.text.trim(),
        _format,
        _key.text.trim().isEmpty && keep ? previous!.key : _key.text.trim(),
        bearerAuth: _bearerAuth,
        contextTurns: turns,
      );
      if (value.uri == null) {
        if (mounted) toast(context, pdTr('请填写 HTTP / HTTPS 模型接口地址和模型名称'));
        return;
      }
      await DirectDocumentModel.save(value);
    } else {
      await widget.api!.json(
        'PUT',
        '/api/document-ai',
        body: {
          'endpoint': _endpoint.text.trim(),
          'model': _model.text.trim(),
          'format': _format,
          'key': _key.text.trim(),
          'contextTurns': turns,
          if (imported != null) ...{
            'providerKind': imported.kind,
            'providerId': imported.id,
            'confirmImport': true,
          },
        },
      );
      await DirectDocumentModel.save(null);
    }
    if (!mounted) return;
    toast(context, pdTr('已保存'));
    Navigator.of(context).pop(true);
  });

  void _endpointChanged() {
    final imported = _import;
    if (imported != null &&
        (imported.endpoint != _endpoint.text.trim() ||
            imported.format != _format)) {
      _import = null;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final imported = _import;
    final hasKey = _direct
        ? imported == null &&
              _local?.endpoint == _endpoint.text.trim() &&
              _local?.format == _format &&
              (_local?.key.isNotEmpty ?? false)
        : imported?.hasKey ??
              (_hasKey &&
                  _endpoint.text.trim() == _savedEndpoint &&
                  _format == _savedFormat);
    final configured = _endpoint.text.trim().isNotEmpty && _model.text.trim().isNotEmpty;
    return Scaffold(
      appBar: PdBar(title: pdTr('AI 配置')),
      body: !_loaded && _busy
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                _card(c, [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(pdTr('手机直连模型')),
                    value: _direct,
                    onChanged: _busy || widget.api == null ? null : _setDirect,
                  ),
                  if (widget.api != null) ...[
                    const SizedBox(height: 4),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _chooseProvider,
                        icon: const Icon(LucideIcons.server300, size: 16),
                        label: Text(pdTr('从 CC Switch 选择')),
                      ),
                    ),
                  ],
                  if (imported != null) ...[
                    const SizedBox(height: 8),
                    Text(imported.name, style: TextStyle(fontSize: 12, color: c.text3)),
                  ],
                ]),
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                  child: Row(
                    children: [
                      Text(pdTr('模型服务'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: configured ? c.accentSoft : c.chip,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          pdTr(configured ? '已配置' : '未配置'),
                          style: TextStyle(fontSize: 11, color: configured ? c.accent : c.text3),
                        ),
                      ),
                    ],
                  ),
                ),
                _card(c, [
                  _field(c, pdTr('接口格式'), DropdownButtonFormField<String>(
                    key: ValueKey(_format),
                    initialValue: _format,
                    decoration: const InputDecoration(),
                    items: [
                      for (final e in _formats.entries)
                        DropdownMenuItem(value: e.key, child: Text(e.value)),
                    ],
                    onChanged: _busy
                        ? null
                        : (format) {
                            if (format == null) return;
                            _format = format;
                            _endpointChanged();
                          },
                  )),
                  const SizedBox(height: 16),
                  _field(c, pdTr('模型接口地址'), TextField(
                    controller: _endpoint,
                    enabled: !_busy,
                    onChanged: (_) => _endpointChanged(),
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: const InputDecoration(hintText: 'http(s)://…/v1/…'),
                  )),
                  const SizedBox(height: 16),
                  _field(c, pdTr('模型名称'), TextField(
                    controller: _model,
                    enabled: !_busy,
                    autocorrect: false,
                    decoration: const InputDecoration(hintText: '如 gpt-4o / deepseek-chat'),
                  )),
                  const SizedBox(height: 16),
                  _field(c, pdTr('上下文轮数（1–100）'), TextField(
                    controller: _context,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      hintText: '20',
                      helperText: pdTr('每次请求携带最近多少轮历史对话'),
                    ),
                  )),
                  if (_direct && _format == 'messages') ...[
                    const SizedBox(height: 4),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(pdTr('使用 Bearer 认证')),
                      value: _bearerAuth,
                      onChanged: _busy ? null : (value) => setState(() => _bearerAuth = value),
                    ),
                  ],
                  const SizedBox(height: 16),
                  _field(
                    c,
                    pdTr('API 密钥'),
                    TextField(
                      controller: _key,
                      enabled: !_busy,
                      obscureText: !_showKey,
                      autocorrect: false,
                      decoration: InputDecoration(
                        hintText: pdTr(
                          hasKey
                              ? '留空保留现有密钥'
                              : _direct && imported?.hasKey == true
                              ? '请输入手机使用的 API 密钥'
                              : '按供应商要求填写',
                        ),
                        suffixIcon: IconButton(
                          tooltip: pdTr(_showKey ? '隐藏密钥' : '显示密钥'),
                          onPressed: () => setState(() => _showKey = !_showKey),
                          icon: Icon(_showKey ? LucideIcons.eyeOff300 : LucideIcons.eye300, size: 18),
                        ),
                      ),
                    ),
                    trailing: hasKey
                        ? Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(6)),
                            child: Text(pdTr('已填写'), style: TextStyle(fontSize: 11, color: c.accent)),
                          )
                        : null,
                  ),
                ]),
                const SizedBox(height: 12),
                Text(
                  pdTr(
                    _direct
                        ? '手机直接将文档和问题发给模型，问答记录与电脑同步。'
                        : '文档和问题通过电脑发给模型，问答记录与电脑同步。',
                  ),
                  style: TextStyle(fontSize: 12, color: c.text3),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _busy ? null : _save,
                    child: Text(pdTr('保存')),
                  ),
                ),
              ],
            ),
    );
  }

  /** _card：卡片容器，内边距与电脑端一致 */
  Widget _card(PdColors c, List<Widget> children) {
    return Material(
      color: c.card,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.divider, width: 0.8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      ),
    );
  }

  /** _field：标签在上、输入框在下的表单项，标签与电脑端同字号同色 */
  Widget _field(PdColors c, String label, Widget child, {Widget? trailing}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: c.text3, fontWeight: FontWeight.w500)),
            if (trailing != null) ...[const SizedBox(width: 8), trailing],
          ],
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
  }
}
