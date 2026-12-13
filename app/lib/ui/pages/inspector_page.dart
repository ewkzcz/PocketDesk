/**
 * 会话检查器（参照 Claude 桌面端右侧栏）：展示环境、上下文多段分布与明细、MCP 工具、记忆文件、连接与扩展、压缩会话、命令记录及文件改动摘要。
 */
library;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/auth_gate.dart';
import '../../data/chat.dart';
import '../../data/models.dart';
import '../../l10n/app_locale.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'diff_page.dart';
import 'files_page.dart';
import 'terminal_page.dart';

enum _InspectorTab { overview, commands }

class SessionInspectorPage extends StatefulWidget {
  const SessionInspectorPage({super.key, required this.sessionId, this.ws});

  final String sessionId;
  final Workspace? ws;

  @override
  State<SessionInspectorPage> createState() => _SessionInspectorPageState();
}

class _SessionInspectorPageState extends State<SessionInspectorPage> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String _error = '';
  _InspectorTab _tab = _InspectorTab.overview;
  bool _mcpOpen = false;
  bool _memOpen = false;
  bool _skillsOpen = false;
  bool _connOpen = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final api = context.read<AppState>().scope!.conn.api;
      final res = await api.sessionInspector(widget.sessionId);
      if (mounted) setState(() => _data = res);
    } catch (e) {
      if (mounted) setState(() => _error = pdError('$e'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _fmtTokens(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(n % 1000000 == 0 ? 0 : 1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  Future<void> _compact() async {
    final api = context.read<AppState>().scope?.conn.api;
    if (api == null) return;
    try {
      await api.sendMessage(widget.sessionId, '/compact');
      if (mounted) {
        toast(context, pdTr('已发送压缩上下文指令'));
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
    }
  }

  Future<void> _openTerminal() async {
    final scope = context.read<AppState>().scope;
    final s = scope?.sessions.byId(widget.sessionId);
    if (scope == null || s == null) return;
    if (!await context.read<AuthGate>().ensure(pdTr('验证身份以打开终端')) || !mounted) return;
    try {
      final t = await scope.conn.api.createSession('terminal', s.workspaceId, s.cwd, cols: 80, rows: 24);
      scope.sessions.upsert(t);
      if (mounted) await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TerminalPage(sessionId: t.id)));
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
    }
  }

  void _openDiff() {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DiffPage(sessionId: widget.sessionId, ws: widget.ws)));
  }

  void _openFiles() {
    final env = Json.map(_data?['environment']);
    final dir = Json.str(env['absCwd']);
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FilesPage(openDir: dir)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Scaffold(
      appBar: PdBar(
        title: pdTr('会话检查器'),
        actions: [
          PdIconButton(icon: LucideIcons.fileDiff300, tooltip: pdTr('代码审查'), onTap: _openDiff),
          PdIconButton(icon: LucideIcons.folder300, tooltip: pdTr('工作区文件'), onTap: _openFiles),
          PdIconButton(icon: LucideIcons.refreshCw300, tooltip: pdTr('刷新'), onTap: _load),
        ],
      ),
      body: Column(
        children: [
          Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: c.bar,
              border: Border(bottom: BorderSide(color: c.divider, width: 0.6)),
            ),
            child: Row(
              children: [
                _tabPill(pdTr('概览与上下文'), _tab == _InspectorTab.overview, () => setState(() => _tab = _InspectorTab.overview)),
                const SizedBox(width: 8),
                _tabPill(pdTr('命令记录'), _tab == _InspectorTab.commands, () => setState(() => _tab = _InspectorTab.commands)),
              ],
            ),
          ),
          Expanded(
            child: _tab == _InspectorTab.commands
                ? _buildCommands(context)
                : (_loading && _data == null
                    ? Center(child: CircularProgressIndicator(color: c.accent))
                    : (_error.isNotEmpty && _data == null
                        ? EmptyHint(icon: LucideIcons.circleAlert300, text: _error, action: pdTr('重试'), onAction: _load)
                        : _buildOverview(context))),
          ),
        ],
      ),
    );
  }

  Widget _tabPill(String label, bool active, VoidCallback onTap) {
    final c = context.pd;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: active ? c.accent.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(label, style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w600 : FontWeight.w500, color: active ? c.accent : c.text3)),
      ),
    );
  }

  Widget _buildOverview(BuildContext context) {
    final c = context.pd;
    final d = _data ?? const <String, dynamic>{};
    final env = Json.map(d['environment']);
    final ctx = Json.map(d['context']);
    final bd = Json.map(ctx['breakdown']);
    final ch = Json.map(d['changes']);
    final conn = Json.map(d['connectors']);

    final win = Json.integer(ctx['contextWindow'], 200000).clamp(1, 10000000);
    final used = Json.integer(ctx['usedTokens']);
    final free = Json.integer(ctx['freeTokens']);
    final compactBuf = Json.integer(ctx['compactBufferTokens']);
    final pct = Json.integer(ctx['percent']);
    final canCompact = Json.boolean(ctx['canCompact']);

    final segs = [
      (color: const Color(0xFF3B82F6), label: pdTr('对话消息'), val: Json.integer(bd['messages'])),
      (color: const Color(0xFFF97316), label: pdTr('MCP 工具'), val: Json.integer(bd['mcpTools'])),
      (color: const Color(0xFF10B981), label: pdTr('系统工具'), val: Json.integer(bd['systemTools'])),
      (color: const Color(0xFFEAB308), label: pdTr('系统提示词'), val: Json.integer(bd['systemPrompt'])),
      (color: const Color(0xFF8B5CF6), label: 'Skills', val: Json.integer(bd['skills'])),
      (color: const Color(0xFF64748B), label: pdTr('记忆文件'), val: Json.integer(bd['memoryFiles'])),
    ];

    final mcpServers = Json.list(ctx['mcpServers']).map(Json.map).toList();
    final memoryFiles = Json.list(ctx['memoryFiles']).map(Json.map).toList();
    final skills = Json.list(ctx['skills']).map((e) => e.toString()).toList();
    final connItems = Json.list(conn['items']).map(Json.map).toList();

    Widget card({required Widget child}) => Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.divider, width: 0.7),
          ),
          child: child,
        );

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(pdTr('环境'), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text3)),
              const SizedBox(height: 10),
              _envRow(c, LucideIcons.monitor300, Json.str(env['hostName']).isEmpty ? pdTr('本机电脑') : Json.str(env['hostName'])),
              InkWell(
                onTap: _openFiles,
                child: _envRow(
                  c,
                  LucideIcons.folder300,
                  '${Json.str(env['workspaceName']).isEmpty ? pdTr('工作区') : Json.str(env['workspaceName'])}${Json.str(env['cwd']) != '.' && Json.str(env['cwd']).isNotEmpty ? ' · ${Json.str(env['cwd'])}' : ''}',
                  trailing: Icon(LucideIcons.chevronRight300, size: 15, color: c.text4),
                ),
              ),
              if (Json.boolean(env['gitRepo']))
                _envRow(c, LucideIcons.gitBranch300, Json.str(env['branch']).isEmpty ? 'HEAD' : Json.str(env['branch']), mono: true),
            ],
          ),
        ),
        card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('$pct% ${pdTr('已用')}', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
                  Text('${_fmtTokens(used)} / ${_fmtTokens(win)}', style: TextStyle(fontSize: 12, color: c.text3, fontFamily: PdFont.mono)),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: Container(
                  height: 8,
                  color: c.divider,
                  child: Row(
                    children: [
                      for (final s in segs)
                        if (s.val > 0)
                          Flexible(
                            flex: ((s.val * 1000) / win).ceil().clamp(1, 1000),
                            child: Container(color: s.color),
                          ),
                      if (free > 0)
                        Flexible(
                          flex: ((free * 1000) / win).ceil().clamp(1, 1000),
                          child: const SizedBox.expand(),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              for (final s in segs) _legendRow(c, s.color, s.label, _fmtTokens(s.val), '${(s.val * 100 / win).toStringAsFixed(1)}%'),
              Divider(height: 14, color: c.divider),
              _legendRow(c, c.text3.withValues(alpha: 0.5), pdTr('压缩缓冲'), _fmtTokens(compactBuf), '${(compactBuf * 100 / win).toStringAsFixed(1)}%'),
              _legendRow(c, c.divider, pdTr('可用余量'), _fmtTokens(free), '${(free * 100 / win).toStringAsFixed(1)}%'),
              const SizedBox(height: 6),
              _disclosureRow(
                c,
                pdTr('MCP 工具'),
                '${Json.integer(ctx['mcpToolsTotal'])}',
                _mcpOpen,
                () => setState(() => _mcpOpen = !_mcpOpen),
                [
                  if (mcpServers.isEmpty)
                    Padding(padding: const EdgeInsets.only(left: 20, bottom: 6), child: Text(pdTr('未配置 MCP 工具'), style: TextStyle(fontSize: 12, color: c.text3)))
                  else
                    for (final srv in mcpServers)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 2, 4, 4),
                        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                          Text(Json.str(srv['name']), style: TextStyle(fontSize: 12.5, color: c.text)),
                          Text('${Json.str(srv['source'])} · ${Json.integer(srv['toolsCount'])} ${pdTr('工具')}', style: TextStyle(fontSize: 12, color: c.text3)),
                        ]),
                      ),
                ],
              ),
              _disclosureRow(
                c,
                pdTr('记忆文件'),
                '${memoryFiles.length}',
                _memOpen,
                () => setState(() => _memOpen = !_memOpen),
                [
                  if (memoryFiles.isEmpty)
                    Padding(padding: const EdgeInsets.only(left: 20, bottom: 6), child: Text(pdTr('未检测到 CLAUDE.md / AGENTS.md'), style: TextStyle(fontSize: 12, color: c.text3)))
                  else
                    for (final mf in memoryFiles)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 2, 4, 4),
                        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                          Flexible(child: Text(Json.str(mf['name']), overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: c.text))),
                          Text('${_fmtTokens(Json.integer(mf['tokens']))} tok', style: TextStyle(fontSize: 12, color: c.text3, fontFamily: PdFont.mono)),
                        ]),
                      ),
                ],
              ),
              _disclosureRow(
                c,
                'Skills',
                '${skills.length}',
                _skillsOpen,
                () => setState(() => _skillsOpen = !_skillsOpen),
                [
                  if (skills.isEmpty)
                    Padding(padding: const EdgeInsets.only(left: 20, bottom: 6), child: Text(pdTr('暂无启用的 Skill'), style: TextStyle(fontSize: 12, color: c.text3)))
                  else
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 2, 4, 6),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final sk in skills)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(color: c.bar, borderRadius: BorderRadius.circular(6)),
                              child: Text(sk, style: TextStyle(fontSize: 12, color: c.text2)),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
              if (canCompact) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton.icon(
                    onPressed: _compact,
                    icon: const Icon(LucideIcons.minimize2300, size: 15),
                    label: Text(pdTr('压缩会话（Compact）')),
                  ),
                ),
              ],
            ],
          ),
        ),
        card(
          child: _disclosureRow(
            c,
            pdTr('连接与扩展'),
            '${Json.integer(conn['count'])} ${pdTr('已连接')}',
            _connOpen,
            () => setState(() => _connOpen = !_connOpen),
            [
              if (connItems.isEmpty)
                Padding(padding: const EdgeInsets.only(left: 20, bottom: 4), child: Text(pdTr('暂无外部连接'), style: TextStyle(fontSize: 12, color: c.text3)))
              else
                for (final item in connItems)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 2, 4, 4),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Text(Json.str(item['name']), style: TextStyle(fontSize: 12.5, color: c.text)),
                      Text(Json.str(item['detail']), style: TextStyle(fontSize: 12, color: c.text3)),
                    ]),
                  ),
            ],
          ),
        ),
        card(
          child: Row(
            children: [
              Icon(LucideIcons.fileDiff300, size: 16, color: c.text2),
              const SizedBox(width: 8),
              Text('+${Json.integer(ch['added'])}', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.accent, fontFamily: PdFont.mono)),
              const SizedBox(width: 6),
              Text('-${Json.integer(ch['removed'])}', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.danger, fontFamily: PdFont.mono)),
              const SizedBox(width: 8),
              Expanded(child: Text('(${Json.integer(ch['count'])} ${pdTr('个文件')})', style: TextStyle(fontSize: 12, color: c.text3))),
              OutlinedButton(onPressed: _openDiff, child: Text(pdTr('审查改动'))),
            ],
          ),
        ),
      ],
    );
  }

  Widget _envRow(PdColors c, IconData ic, String txt, {bool mono = false, Widget? trailing}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Icon(ic, size: 16, color: c.text3),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                txt,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, color: c.text, fontFamily: mono ? PdFont.mono : null),
              ),
            ),
            ?trailing,
          ],
        ),
      );

  Widget _legendRow(PdColors c, Color dot, String name, String tok, String pct) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 8),
            Expanded(child: Text(name, style: TextStyle(fontSize: 12.5, color: c.text2))),
            Text(tok, style: TextStyle(fontSize: 12.5, color: c.text, fontFamily: PdFont.mono)),
            const SizedBox(width: 12),
            SizedBox(width: 44, child: Text(pct, textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: c.text3, fontFamily: PdFont.mono))),
          ],
        ),
      );

  Widget _disclosureRow(PdColors c, String title, String badge, bool open, VoidCallback onTap, List<Widget> children) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
              child: Row(
                children: [
                  Icon(open ? LucideIcons.chevronDown300 : LucideIcons.chevronRight300, size: 14, color: c.text3),
                  const SizedBox(width: 6),
                  Expanded(child: Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.text2))),
                  Text(badge, style: TextStyle(fontSize: 12, color: c.text3, fontFamily: PdFont.mono)),
                ],
              ),
            ),
          ),
          if (open) ...children,
        ],
      );

  Widget _buildCommands(BuildContext context) {
    final c = context.pd;
    final scope = context.read<AppState>().scope;
    final log = scope?.sessions.loadedLog(widget.sessionId);
    final cmds = (log?.items ?? const <ChatItem>[])
        .whereType<ToolItem>()
        .where((t) => t.kind == 'command' || t.kind == 'exec' || t.kind == 'bash' || t.kind == 'shell')
        .toList()
        .reversed
        .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(pdTr('本会话命令（ZX0XZ）', [cmds.length]), style: TextStyle(fontSize: 12.5, color: c.text3)),
              if (scope?.conn.status?.features.terminal ?? true)
                TextButton.icon(
                  onPressed: _openTerminal,
                  icon: const Icon(LucideIcons.terminal300, size: 15),
                  label: Text(pdTr('打开终端')),
                ),
            ],
          ),
        ),
        Expanded(
          child: cmds.isEmpty
              ? EmptyHint(icon: LucideIcons.terminal300, text: pdTr('本会话暂未执行命令'))
              : ListView.separated(
                  padding: const EdgeInsets.all(14),
                  itemCount: cmds.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final cmd = cmds[i];
                    final cmdStr = cmd.input['command'] is String ? cmd.input['command'] as String : cmd.summary;
                    return Container(
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: cmd.isError ? c.danger.withValues(alpha: 0.45) : c.divider, width: 0.8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            child: Row(
                              children: [
                                Icon(cmd.done ? (cmd.isError ? LucideIcons.circleX300 : LucideIcons.check300) : LucideIcons.loader300,
                                    size: 14, color: cmd.isError ? c.danger : (cmd.done ? c.accent : c.text3)),
                                const SizedBox(width: 8),
                                Expanded(child: Text(cmdStr, style: TextStyle(fontSize: 12.5, fontFamily: PdFont.mono, color: c.text))),
                              ],
                            ),
                          ),
                          if (cmd.output.isNotEmpty) ...[
                            Container(height: PdSize.divider, color: c.divider),
                            Padding(
                              padding: const EdgeInsets.all(10),
                              child: SelectableText(
                                cmd.output.length > 2000 ? '${cmd.output.substring(0, 2000)}\n…' : cmd.output,
                                style: TextStyle(fontSize: 11.5, height: 1.45, fontFamily: PdFont.mono, color: c.text2),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
