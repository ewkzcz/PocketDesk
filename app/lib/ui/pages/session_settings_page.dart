/**
 * 会话设置：改名、置顶、消息提醒、模型与供应商、skill、工作目录、用量与费用、查看改动、删除手机上的记录。
 */
library;

import '../../l10n/app_locale.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../agents.dart';
import '../styles.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'agent_pickers.dart';
import 'ai_assistant_dialog.dart';
import 'diff_page.dart';
import 'dir_picker.dart';
import 'session_actions.dart';

/**
 * SessionSettingsPage：会话设置
 */
class SessionSettingsPage extends StatelessWidget {
  const SessionSettingsPage({super.key, required this.sessionId, this.ws});

  final String sessionId;
  final Workspace? ws;

  /** _patch：修改会话并提示错误 */
  Future<void> _patch(BuildContext context, Future<SessionInfo> Function(PdApi api) f) async {
    final scope = context.read<AppState>().scope!;
    try {
      scope.sessions.upsert(await f(scope.conn.api));
    } on ApiException catch (e) {
      if (context.mounted) toast(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = context.watch<AppState>().scope;
    if (scope == null) return Scaffold(appBar: PdBar(title: pdTr('会话设置')));
    return ListenableBuilder(
      listenable: scope.sessions,
      builder: (context, _) {
        final s = scope.sessions.byId(sessionId);
        if (s == null) return Scaffold(appBar: PdBar(title: pdTr('会话设置')));
        final log = scope.sessions.loadedLog(sessionId);
        final usage = log?.usage;
        final c = context.pd;
        final st = context.style;
        return Scaffold(
          appBar: PdBar(title: pdTr('会话设置')),
          body: ListView(padding: const EdgeInsets.only(top: 12), children: [
            Container(
              decoration: st.inset ? st.card(c) : BoxDecoration(color: c.card),
              margin: st.inset ? const EdgeInsets.fromLTRB(14, 0, 14, 16) : const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(PdSize.gutter),
              child: Row(children: [
                AgentAvatar(s.kind),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(sessionTitle(s), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: PdFont.listTitle, fontWeight: FontWeight.w500, color: c.text)),
                    const SizedBox(height: 4),
                    Text(agentFor(s.kind).label, style: TextStyle(fontSize: PdFont.time, color: c.text3)),
                  ]),
                ),
              ]),
            ),
            PdGroup(children: [
              if (!s.isAssistant)
                PdCell(
                  title: pdTr('会话名称'),
                  value: s.title,
                  onTap: () async {
                    final t = await inputDialog(context, title: pdTr('修改会话名称'), initial: s.title);
                    if (t != null && t.trim().isNotEmpty && context.mounted) await _patch(context, (api) => api.patchSession(sessionId, title: t.trim()));
                  },
                ),
              PdCell(
                title: pdTr('置顶聊天'),
                trailing: Switch(value: s.pinned, onChanged: (v) => _patch(context, (api) => api.patchSession(sessionId, pinned: v))),
              ),
              if (s.isAgent)
                PdCell(
                  title: pdTr('消息提醒'),
                  subtitle: pdTr('需要审批和任务完成时弹出通知并响铃，点通知直接打开这个会话'),
                  trailing: Switch(value: !s.muted, onChanged: (v) => _patch(context, (api) => api.patchSession(sessionId, muted: !v))),
                ),
            ]),
            if (s.isAIChat)
              PdGroup(children: [
                PdCell(
                  title: pdTr('AI 助手'),
                  subtitle: pdTr('设置助手名称和角色预设提示词，每轮对话都会带上'),
                  value: s.instruction.trim().isEmpty ? pdTr('未设置') : pdTr('已设置'),
                  onTap: () async {
                    final draft = await showAiAssistantDialog(
                      context,
                      name: s.title,
                      prompt: s.instruction,
                    );
                    if (draft == null || !context.mounted) return;
                    await _patch(
                      context,
                      (api) => api.patchSession(
                        sessionId,
                        title: draft.name.isEmpty ? null : draft.name,
                        instruction: draft.prompt,
                      ),
                    );
                  },
                ),
              ]),
            if (s.isAgent)
              PdGroup(children: [
                PdCell(title: pdTr('模型'), value: s.model.isEmpty ? pdTr('默认') : s.model, onTap: () => switchModel(context, s)),
                if (supportsProvider(s))
                  FutureBuilder<String>(
                    key: ValueKey(s.provider),
                    future: providerName(scope.conn.api, s),
                    builder: (context, snap) => PdCell(
                      title: pdTr('模型供应商'),
                      subtitle: pdTr('来自电脑上的 CC Switch，只对这个会话生效'),
                      value: s.provider.isEmpty ? pdTr('跟随电脑') : (snap.data ?? ''),
                      onTap: () => switchProvider(context, s),
                    ),
                  ),
                if (supportsProvider(s))
                  PdCell(
                    title: 'Skills',
                    subtitle: pdTr('查看说明、启用或停用'),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SkillsPage(session: s))),
                  ),
                PdCell(
                  title: pdTr('工作目录'),
                  value: [ws?.name ?? '', if (s.cwd != '.' && s.cwd.isNotEmpty) s.cwd].where((x) => x.isNotEmpty).join('/'),
                  onTap: ws == null
                      ? null
                      : () async {
                          final d = await pickDir(context, ws: ws!, start: s.cwd, title: pdTr('切换工作目录'));
                          if (d != null && context.mounted) await _patch(context, (api) => api.patchSession(sessionId, cwd: d));
                        },
                ),
                PdCell(title: pdTr('查看本会话改动'), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DiffPage(sessionId: sessionId, ws: ws)))),
              ]),
            if (s.isAgent && usage != null)
              PdGroup(
                header: pdTr('用量（手机已加载的记录）'),
                children: [
                  PdCell(title: pdTr('对话轮数'), value: '${usage.turns}', arrow: false),
                  PdCell(title: pdTr('输入 / 输出 tokens'), value: '${usage.inputTokens} / ${usage.outputTokens}', arrow: false),
                  if (usage.costUsd > 0) PdCell(title: pdTr('费用'), value: '\$${usage.costUsd.toStringAsFixed(4)}', arrow: false),
                ],
              ),
            PdGroup(children: [
              if (s.isAssistant)
                PdCell(
                  title: pdTr('清空传输历史'),
                  danger: true,
                  arrow: false,
                  onTap: () async {
                    if (!await confirm(context, title: pdTr('清空传输历史？'), message: pdTr('这会清空所有设备上的传输聊天记录，已收发的文件会保留。'), ok: pdTr('清空'), danger: true) || !context.mounted) return;
                    try {
                      await scope.sessions.clearAssistantHistory();
                      if (context.mounted) toast(context, pdTr('已清空传输历史'));
                    } on ApiException catch (e) {
                      if (context.mounted) toast(context, e.message);
                    }
                  },
                ),
              PdCell(
                title: pdTr('删除聊天'),
                danger: true,
                arrow: false,
                onTap: () async {
                  final ok = await confirm(context, title: pdTr('删除聊天'), message: pdTr('删除后会在电脑和手机上一起移除这条聊天记录。'), ok: pdTr('删除'), danger: true);
                  if (!ok || !context.mounted) return;
                  try {
                    await scope.sessions.hide(sessionId);
                    if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                  } on ApiException catch (e) {
                    if (context.mounted) toast(context, e.message);
                  } catch (_) {
                    if (context.mounted) toast(context, pdTr('删除失败'));
                  }
                },
              ),
            ]),
          ]),
        );
      },
    );
  }
}
