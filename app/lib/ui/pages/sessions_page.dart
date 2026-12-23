/**
 * 消息页：会话列表（置顶、状态、未读、左滑操作），顶部搜索，右上角「+」新建会话或扫码配对。
 */
library;

import '../../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/auth_gate.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../../net/events.dart';
import '../agents.dart';
import '../format.dart';
import '../styles.dart';
import '../swipe_row.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'files_page.dart';
import '../viewers/open_file.dart';
import 'agent_pickers.dart';
import 'control_page.dart';
import 'preset_pages.dart';
import 'pair_page.dart';
import 'session_actions.dart';
import 'settings_pages.dart';

/**
 * SessionsPage：会话列表
 */
class SessionsPage extends StatefulWidget {
  const SessionsPage({super.key});

  @override
  State<SessionsPage> createState() => _SessionsPageState();
}

class _SessionsPageState extends State<SessionsPage> {
  final _search = TextEditingController();
  final _plusKey = GlobalKey();
  bool _selecting = false;
  final _selected = <String>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /** _enterSelect：进入多选，可同时选中传入的会话 */
  void _enterSelect([String? id]) {
    SwipeRow.closeAll();
    setState(() {
      _selecting = true;
      _selected.clear();
      if (id != null) _selected.add(id);
    });
  }

  /** _exitSelect：退出多选并清空勾选 */
  void _exitSelect() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  /** _toggleSession：切换某个会话的勾选状态 */
  void _toggleSession(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  /** _toggleSelectAll：全选或取消全选当前列表里的会话 */
  void _toggleSelectAll(List<String> ids) {
    final allSelected = ids.isNotEmpty && ids.every(_selected.contains);
    setState(() {
      if (allSelected) {
        _selected.clear();
      } else {
        _selected.addAll(ids);
      }
    });
  }

  /** _deleteSelected：批量删除选中的会话（电脑和手机一起隐藏，底层对话保留） */
  Future<void> _deleteSelected() async {
    final scope = context.read<AppState>().scope;
    if (scope == null || _selected.isEmpty) return;
    final ids = [
      for (final id in _selected)
        if (scope.sessions.byId(id) != null) id,
    ];
    if (ids.isEmpty) {
      _exitSelect();
      return;
    }
    final ok = await confirm(
      context,
      title: pdTr('删除选中的 ZX0XZ 项？', [ids.length]),
      message: pdTr('删除后会在电脑和手机上一起移除这些聊天记录。'),
      ok: pdTr('删除'),
      danger: true,
    );
    if (!ok || !mounted) return;
    var done = 0;
    String? err;
    for (final id in ids) {
      try {
        await scope.sessions.hide(id);
        done++;
      } on ApiException catch (e) {
        err ??= e.message;
        if (e.offline) break;
      } catch (_) {
        err ??= pdTr('删除失败');
      }
    }
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _selecting = false;
    });
    if (err != null) {
      toast(context, err);
    } else if (done > 0) {
      toast(context, pdTr('已删除 ZX0XZ 项', [done]));
    }
  }

  /**
   * _plusMenu：右上角菜单
   *
   * 处理流程：
   * 1、列出电脑上已安装的 Agent（离线时列出全部）
   * 2、依次是「新建终端」「截取电脑屏幕」「扫一扫」
   */
  Future<void> _plusMenu() async {
    final scope = context.read<AppState>().scope;
    final box = _plusKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final pos = box.localToGlobal(Offset(box.size.width, box.size.height));
    // 1、Agent
    final status = scope?.conn.status;
    final installed = status == null
        ? agentKinds
        : [
            for (final k in agentKinds)
              if (status.agents.any((a) => a.kind == k && a.installed)) k,
          ];
    final items = <(String, IconData, Future<void> Function())>[
      // 文件传输助手删除后从这里重新打开
      if (scope != null)
        (pdTr('新建文件传输助手'), LucideIcons.send300, _openAssistant),
      if (scope != null)
        (pdTr('新建 AI 对话'), LucideIcons.sparkles300, _newAIChat),
      // 电脑上没聊完的 Agent 会话，在手机上接着聊
      if (scope != null &&
          (status?.features.agents ?? true) &&
          installed.any((k) => agentKinds.contains(k)))
        (
          pdTr('接着电脑上的会话'),
          LucideIcons.history300,
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const ExternalSessionsPage(),
            ),
          ),
        ),
      if (scope != null && (status?.features.agents ?? true))
        for (final k in installed)
          (
            pdTr('新建 ZX0XZ 会话', [agentFor(k).label]),
            LucideIcons.messageSquarePlus300,
            () => newAgentSession(context, k),
          ),
      // 2、终端、截屏与扫码；终端没开启时点进去会提示去电脑端开启
      if (scope != null)
        (pdTr('新建终端'), LucideIcons.terminal300, () => newTerminal(context)),
      if (scope != null)
        (pdTr('电脑遥控'), LucideIcons.mousePointerClick300, _openControl),
      if (scope != null) (pdTr('截取电脑屏幕'), LucideIcons.monitor300, _screenshot),
      (
        pdTr('扫一扫'),
        LucideIcons.scanLine300,
        () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const PairPage())),
      ),
    ];
    final c = context.pd;
    final menuFg = c.onMenu;
    final i = await showMenu<int>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx - 200, pos.dy, pos.dx - 8, 0),
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 260),
      items: [
        for (var j = 0; j < items.length; j++)
          PopupMenuItem<int>(
            value: j,
            height: 44,
            child: Row(
              children: [
                Icon(items[j].$2, size: 18, color: menuFg.withValues(alpha: 0.85)),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    items[j].$1,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: menuFg,
                      fontSize: PdFont.item,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (i != null && mounted) await items[i].$3();
  }

  /** _openControl：验证身份后进入电脑遥控页 */
  Future<void> _openControl() async {
    final scope = context.read<AppState>().scope;
    if (scope == null) return;
    if (!await context.read<AuthGate>().ensure(pdTr('验证身份以控制电脑')) || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ControlPage()));
  }

  /** _screenshot：验证身份后让电脑截屏，截图稍后在文件传输助手里收到 */
  Future<void> _screenshot() async {
    final scope = context.read<AppState>().scope;
    if (scope == null) return;
    if (!await context.read<AuthGate>().ensure(pdTr('验证身份以截取电脑屏幕')) || !mounted) {
      return;
    }
    try {
      await scope.conn.api.screenshot();
      if (mounted) toast(context, pdTr('已截屏，截图会发到文件传输助手'));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.offline ? pdTr('电脑不在线，稍后再试') : e.message);
    }
  }

  /** _openAssistant：重新显示并打开文件传输助手 */
  Future<void> _openAssistant() async {
    final s = await context.read<AppState>().scope?.sessions.showAssistant();
    if (!mounted) return;
    if (s == null) {
      toast(context, pdTr('电脑不在线，稍后再试'));
      return;
    }
    await openSession(context, s);
  }

  /** _newAIChat：新建纯 AI 多轮对话；助手名称和角色提示词需要时再到会话设置里填写 */
  Future<void> _newAIChat() async {
    final scope = context.read<AppState>().scope;
    if (scope == null) return;
    try {
      final s = await scope.conn.api.createSession('ai', '', '');
      scope.sessions.upsert(s);
      if (mounted) await openSession(context, s);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  Future<void> _openPin(HostScope scope, DocumentPin pin) async {
    var ws = scope.sessions.workspaces[pin.workspaceId];
    if (ws == null) {
      await scope.sessions.refreshWorkspaces();
      ws = scope.sessions.workspaces[pin.workspaceId];
    }
    if (ws == null) {
      if (mounted) toast(context, pdTr('找不到这个工作区'));
      return;
    }
    if (!mounted) return;
    if (pin.isDir) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => FilesPage(workspaceId: ws!.id, openDir: pin.path),
        ),
      );
      return;
    }
    final entry = FileEntry(
      name: pin.name,
      path: pin.path,
      isDir: false,
      size: pin.size,
      modTime: pin.updatedAt,
    );
    await openWorkspaceFile(
      context,
      ws: ws,
      entry: entry,
      siblings: [entry],
      readOnly: ws.readOnly,
    );
  }

  List<Widget> _historyRows(
    BuildContext context,
    HostScope scope,
    String grouping,
    bool oldestFirst,
  ) {
    final store = scope.sessions;
    final q = _search.text.trim().toLowerCase();
    String project(String id, [String cwd = '']) {
      final ws = store.workspaces[id];
      if (ws == null) return pdTr('默认');
      if (ws.system && cwd.isNotEmpty && cwd != '.') {
        return cwd
            .split('/')
            .lastWhere((part) => part.isNotEmpty, orElse: () => ws.name);
      }
      if (ws.isDefault && ws.name == '默认') {
        return ws.rootPath
            .split(RegExp(r'[/\\]'))
            .lastWhere((part) => part.isNotEmpty, orElse: () => ws.name);
      }
      return ws.name;
    }

    final sessions = store.sessions;
    sessions.sort(
      (a, b) => oldestFirst
          ? a.updatedAt.compareTo(b.updatedAt)
          : b.updatedAt.compareTo(a.updatedAt),
    );
    final rows = <Widget>[];
    Widget heading(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: PdFont.summary,
          fontWeight: FontWeight.w600,
          color: context.pd.text3,
        ),
      ),
    );
    Widget row(SessionInfo s) => _SessionRow(
      key: ValueKey(s.id),
      s: s,
      unread: store.unread(s.id),
      last: false,
      project: s.workspaceId.isEmpty ? '' : project(s.workspaceId, s.cwd),
      selecting: _selecting,
      selected: _selected.contains(s.id),
      onToggle: () => _toggleSession(s.id),
      onLongPress: () => _enterSelect(s.id),
    );
    final files = <Widget>[];
    for (final pin in store.documentPins) {
      final name = project(pin.workspaceId);
      if (q.isNotEmpty && !('$name ${pin.path}').toLowerCase().contains(q)) {
        continue;
      }
      Future<void> unpin() async {
        try {
          await store.setDocumentPin(pin.workspaceId, pin.path, false);
        } on ApiException catch (e) {
          if (context.mounted) toast(context, e.message);
        }
      }

      files.add(
        _HistoryRow(
          key: ValueKey((pin.workspaceId, pin.path)),
          avatar: AgentAvatar(pin.isDir ? 'folder' : 'document'),
          title: pin.name,
          project: name,
          updatedAt: pin.updatedAt,
          pinned: true,
          onTap: _selecting ? () {} : () => _openPin(scope, pin),
          actions: _selecting
              ? const []
              : [
                  SwipeAction(pdTr('取消置顶'), context.pd.neutral, unpin, width: 88),
                ],
          status: _selecting
              ? null
              : InkWell(
                  onTap: unpin,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.all(7),
                    child: Icon(
                      LucideIcons.pinOff300,
                      size: 16,
                      color: context.pd.text3,
                      semanticLabel: pin.isDir
                          ? pdTr('取消置顶文件夹')
                          : pdTr('取消置顶文件'),
                    ),
                  ),
                ),
        ),
      );
    }
    if (files.isNotEmpty) rows.addAll([heading(pdTr('文件管理')), ...files]);
    final assistant = sessions.where((s) => s.isAssistant).toList();
    if (assistant.isNotEmpty) {
      rows.add(heading(pdTr('文件传输助手')));
      rows.addAll(assistant.map(row));
    }
    rows.addAll(sessions.where((s) => s.pinned && !s.isAssistant).map(row));
    final groups = <String, List<SessionInfo>>{};
    for (final s in sessions.where((s) => !s.pinned && !s.isAssistant)) {
      final label = switch (grouping) {
        'project' => project(s.workspaceId, s.cwd),
        'day' => MaterialLocalizations.of(
          context,
        ).formatFullDate(DateTime.fromMillisecondsSinceEpoch(s.updatedAt)),
        _ => '',
      };
      (groups[label] ??= []).add(s);
    }
    for (final entry in groups.entries) {
      if (entry.key.isNotEmpty) rows.add(heading(entry.key));
      rows.addAll(entry.value.map(row));
    }
    return rows;
  }

  Future<void> _pickHost(BuildContext context, AppState app) async {
    final current = app.host;
    final hosts = app.hosts;
    if (hosts.length <= 1) return;
    final i = await actionSheet(
      context,
      [
        for (final h in hosts)
          SheetAction(
            h.name,
            icon: h.id == current?.id ? LucideIcons.check300 : LucideIcons.laptop300,
          ),
        SheetAction(pdTr('已配对的电脑'), icon: LucideIcons.settings300),
      ],
      title: pdTr('切换电脑'),
    );
    if (i == null || !context.mounted) return;
    if (i == hosts.length) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ComputersPage()));
      return;
    }
    final picked = hosts[i];
    if (picked.id != current?.id) {
      await app.switchHost(picked.id);
      if (context.mounted) toast(context, pdTr('已切换到 ZX0XZ', [picked.name]));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final scope = app.scope;
    final plus = PdIconButton(
      key: _plusKey,
      icon: LucideIcons.circlePlus300,
      tooltip: pdTr('新建'),
      onTap: _plusMenu,
    );
    if (scope == null) {
      return Scaffold(
        appBar: PdBar(title: 'PocketDesk', actions: [plus]),
        body: !app.ready
            ? const SizedBox.shrink()
            : EmptyHint(
                icon: LucideIcons.monitorSmartphone300,
                text: app.hosts.isEmpty
                    ? pdTr('还没有配对电脑\n在电脑上打开 PocketDesk，选择「配对新手机」')
                    : pdTr('这台电脑需要重新配对'),
                action: pdTr('扫码配对'),
                onAction: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const PairPage()),
                ),
              ),
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([scope.sessions, scope.conn]),
      builder: (context, _) {
        final store = scope.sessions;
        final conn = scope.conn;
        final title = conn.online
            ? 'PocketDesk'
            : (conn.link == LinkState.connecting || conn.probing
                  ? pdTr('连接中…')
                  : pdTr('PocketDesk（未连接）'));
        final grouping = app.settings.historyGrouping;
        final oldestFirst = app.settings.historyOldestFirst;
        final rows = _historyRows(context, scope, grouping, oldestFirst);
        final selectableIds = store.sessions.map((s) => s.id).toList();
        final allSelected =
            selectableIds.isNotEmpty && selectableIds.every(_selected.contains);
        final multi = app.hosts.length > 1;
        final subtitle = multi
            ? (conn.online ? '${scope.host.name} · ${conn.kindLabel}' : scope.host.name)
            : '';
        return PopScope(
          canPop: !_selecting,
          onPopInvokedWithResult: (did, _) {
            if (!did && _selecting) _exitSelect();
          },
          child: Scaffold(
            appBar: _selecting
                ? PdBar(
                    title: pdTr('已选 ZX0XZ 项', [_selected.length]),
                    leading: PdIconButton(
                      icon: LucideIcons.x300,
                      tooltip: pdTr('取消'),
                      onTap: _exitSelect,
                    ),
                    actions: [
                      PdIconButton(
                        icon: LucideIcons.checkCheck300,
                        tooltip: pdTr(allSelected ? '取消全选' : '全选'),
                        color: allSelected ? context.pd.accent : null,
                        onTap: selectableIds.isEmpty
                            ? null
                            : () => _toggleSelectAll(selectableIds),
                      ),
                    ],
                  )
                : PdBar(
                    title: title,
                    subtitle: subtitle,
                    onTitleTap: multi ? () => _pickHost(context, app) : null,
                    actions: [
                      PopupMenuButton<String>(
                        tooltip: pdTr('整理历史会话'),
                        icon: const Icon(LucideIcons.listFilter300),
                        onSelected: (value) {
                          app.settings.setHistoryOrder(
                            value == 'order' ? grouping : value,
                            oldestFirst: value == 'order' ? !oldestFirst : oldestFirst,
                          );
                          setState(() {});
                        },
                        itemBuilder: (_) => [
                          for (final (id, label) in [
                            ('recent', pdTr('按更新时间')),
                            ('project', pdTr('按项目分组')),
                            ('day', pdTr('按天分组')),
                          ])
                            CheckedPopupMenuItem(
                              value: id,
                              checked: grouping == id,
                              child: Text(pdTr(label)),
                            ),
                          const PopupMenuDivider(),
                          PopupMenuItem(
                            value: 'order',
                            child: Text(oldestFirst ? pdTr('最新在前') : pdTr('最早在前')),
                          ),
                        ],
                      ),
                      PdIconButton(
                        icon: LucideIcons.listChecks300,
                        tooltip: pdTr('多选'),
                        onTap: selectableIds.isEmpty ? null : _enterSelect,
                      ),
                      plus,
                    ],
                  ),
            body: Column(
              children: [
                Expanded(
                  child: RefreshIndicator(
                    color: context.pd.accent,
                    onRefresh: () async {
                      if (!conn.online) await conn.connect();
                      try {
                        await store.refresh();
                      } catch (_) {
                        if (context.mounted) toast(context, pdTr('电脑不在线'));
                      }
                    },
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: rows.length + 2,
                      itemBuilder: (context, i) {
                        if (i == 0) {
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                            child: SearchField(
                              controller: _search,
                              hint: pdTr('搜索会话、消息'),
                              onChanged: (v) => setState(() => store.query = v),
                            ),
                          );
                        }
                        if (i == 1) return _Banner(scope: scope);
                        return rows[i - 2];
                      },
                    ),
                  ),
                ),
                if (_selecting)
                  Container(
                    color: context.pd.bar,
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        child: Row(
                          children: [
                            TextButton(
                              onPressed: selectableIds.isEmpty
                                  ? null
                                  : () => _toggleSelectAll(selectableIds),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: const Size(0, 32),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: Text(pdTr(allSelected ? '取消全选' : '全选')),
                            ),
                            const SizedBox(width: 8),
                            const Spacer(),
                            const SizedBox(width: 8),
                            FilledButton.icon(
                              onPressed: _selected.isEmpty ? null : _deleteSelected,
                              style: FilledButton.styleFrom(
                                backgroundColor: context.pd.danger,
                              ),
                              icon: const Icon(LucideIcons.trash2300, size: 16),
                              label: Text(pdTr('删除')),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/** _Banner：连接状态卡片；离线时点一下重新连接，正在连接时显示进度 */
class _Banner extends StatelessWidget {
  const _Banner({required this.scope});

  final HostScope scope;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final conn = scope.conn;
    if (conn.online) return const SizedBox.shrink();
    final connecting = conn.link == LinkState.connecting || conn.probing;
    final title = connecting ? pdTr('正在连接电脑…') : pdTr('电脑暂时不在线');
    final msg = connecting
        ? pdTr('网络恢复后会自动重新连接')
        : (conn.lastError.isNotEmpty
              ? conn.lastError
              : pdTr('消息和任务都还在，重新连上后会自动同步'));
    final tint = connecting ? c.text3 : c.warnText;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Container(
        decoration: BoxDecoration(
          color: connecting ? c.card : c.warnBg,
          borderRadius: BorderRadius.circular(st.cardRadius),
          border: Border.all(
            color: connecting ? c.divider : (st.outlineColor ?? c.divider),
            width: 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: connecting ? null : () => conn.connect(),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: connecting
                          ? c.input
                          : tint.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: connecting
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.accent,
                            ),
                          )
                        : Icon(LucideIcons.wifiOff300, size: 18, color: tint),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: PdFont.item,
                            fontWeight: FontWeight.w600,
                            color: connecting ? c.text : tint,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          msg,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: PdFont.time,
                            color: connecting
                                ? c.text3
                                : tint.withValues(alpha: 0.82),
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!connecting)
                    TextButton.icon(
                      onPressed: () => conn.connect(),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: const Icon(LucideIcons.refreshCw300, size: 15),
                      label: Text(
                        pdTr('重新连接'),
                        style: const TextStyle(fontSize: PdFont.summary),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/**
 * _SessionRow：一行会话
 */
class _SessionRow extends StatelessWidget {
  const _SessionRow({
    super.key,
    required this.s,
    required this.unread,
    required this.last,
    required this.project,
    required this.selecting,
    required this.selected,
    required this.onToggle,
    required this.onLongPress,
  });

  final SessionInfo s;
  final int unread;
  final bool last;
  final String project;
  final bool selecting;
  final bool selected;
  final VoidCallback onToggle;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final scope = context.read<AppState>().scope!;
    final store = scope.sessions;
    // 摘要颜色与前缀跟随状态
    var preview = s.preview;
    var previewColor = c.text3;
    var tag = '';
    if (s.state == SessionState.running) {
      preview = preview.isEmpty ? pdTr('执行中…') : pdTr('执行中 · ZX0XZ', [preview]);
      previewColor = c.accent;
    } else if (s.state == SessionState.awaiting) {
      // 与微信「[有人@我]」一样：红色前缀加正常颜色的摘要
      tag = pdTr('[待审批] ');
      preview = preview.startsWith('待确认：') ? preview.substring(4) : preview;
    } else if (s.state == SessionState.error) {
      previewColor = c.danger;
    }
    Widget? status;
    if (s.state == SessionState.running) {
      status = SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 1.6, color: c.accent),
      );
    } else if (s.state == SessionState.error) {
      status = Icon(LucideIcons.circleAlert300, size: 16, color: c.danger);
    } else if (s.preview.startsWith(pdTr('已完成'))) {
      status = Icon(LucideIcons.check300, size: 16, color: c.accent);
    }
    return _HistoryRow(
      title: sessionTitle(s),
      avatar: Stack(
        clipBehavior: Clip.none,
        children: [
          presetAvatarFor(s) ?? AgentAvatar(s.kind),
          if (unread > 0 || s.state == SessionState.awaiting)
            Positioned(
              top: -6,
              right: -6,
              child: unread > 0 ? CountBadge(unread) : const DotBadge(),
            ),
        ],
      ),
      project: project,
      preview: preview,
      previewColor: previewColor,
      tag: tag,
      pinned: s.pinned,
      updatedAt: s.updatedAt,
      status: status,
      last: last,
      muted: s.muted,
      autoApprove: s.autoApprove,
      mono: s.isTerminal,
      selectMark: selecting
          ? Icon(
              selected ? LucideIcons.circleCheck300 : LucideIcons.circle300,
              size: 20,
              color: selected ? c.accent : c.text4,
            )
          : null,
      onTap: selecting ? onToggle : () => openSession(context, s),
      onLongPress: selecting ? null : onLongPress,
      actions: selecting
          ? const []
          : [
              SwipeAction(s.pinned ? pdTr('取消置顶') : pdTr('置顶'), c.neutral, () async {
                try {
                  await store.togglePin(s.id);
                } catch (_) {
                  if (context.mounted) toast(context, pdTr('电脑不在线，稍后再试'));
                }
              }, width: s.pinned ? 88 : 72),
              SwipeAction(
                unread > 0 ? pdTr('标为已读') : pdTr('标为未读'),
                c.info,
                () => unread > 0 ? store.markRead(s.id) : store.markUnread(s.id),
                width: 88,
              ),
              SwipeAction(pdTr('删除'), c.danger, () async {
                final ok = await confirm(
                  context,
                  title: pdTr('删除该聊天'),
                  message: s.isTerminal
                      ? pdTr('删除后电脑和手机上都不再显示这条记录，电脑上的终端继续运行。')
                      : pdTr('删除后会在电脑和手机上一起移除这条聊天记录。'),
                  ok: pdTr('删除'),
                  danger: true,
                );
                if (!ok) return;
                try {
                  await store.hide(s.id);
                } on ApiException catch (e) {
                  if (context.mounted) toast(context, e.message);
                } catch (_) {
                  if (context.mounted) toast(context, pdTr('删除失败'));
                }
              }),
            ],
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    super.key,
    required this.title,
    required this.avatar,
    required this.onTap,
    required this.actions,
    required this.pinned,
    required this.updatedAt,
    this.status,
    this.project = '',
    this.preview = '',
    this.previewColor,
    this.tag = '',
    this.last = false,
    this.muted = false,
    this.autoApprove = false,
    this.mono = false,
    this.selectMark,
    this.onLongPress,
  });

  final String title;
  final Widget avatar;
  final VoidCallback onTap;
  final List<SwipeAction> actions;
  final bool pinned, last, muted, autoApprove, mono;
  final int updatedAt;
  final Widget? status;
  final String project, preview, tag;
  final Color? previewColor;
  final Widget? selectMark;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final summary = TextStyle(
      fontSize: PdFont.summary,
      color: previewColor ?? c.text3,
      height: 1.3,
      fontFamily: mono ? PdFont.mono : null,
      fontFamilyFallback: mono ? PdFont.monoFallback : null,
    );
    final boxed = st.inset && !st.compactRows;
    final row = SwipeRow(
      onTap: onTap,
      onLongPress: onLongPress,
      actions: actions,
      child: Container(
        color: boxed
            ? (pinned ? c.accent.withValues(alpha: 0.07) : Colors.transparent)
            : (pinned ? (st.compactRows ? c.tool : c.bar) : (st.compactRows ? c.page : c.card)),
        child: Column(
          children: [
            SizedBox(
              height: st.compactRows ? 66 : PdSize.listItem,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: PdSize.gutter),
                child: Row(
                  children: [
                    if (selectMark != null) ...[
                      selectMark!,
                      const SizedBox(width: 10),
                    ],
                    avatar,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: PdFont.listTitle,
                                    fontWeight: st.compactRows ? FontWeight.w500 : FontWeight.w400,
                                    color: c.text,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                              if (muted)
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(
                                    LucideIcons.bellOff300,
                                    size: 14,
                                    color: c.text4,
                                  ),
                                ),
                              if (autoApprove)
                                Container(
                                  margin: const EdgeInsets.only(left: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: c.warnBg,
                                    border: Border.all(color: c.warnBorder.withValues(alpha: 0.6), width: 0.5),
                                    borderRadius: BorderRadius.circular((st.smallRadius * 0.6).clamp(3.0, 6.0)),
                                  ),
                                  child: Text(
                                    pdTr('免审批'),
                                    style: TextStyle(
                                      fontSize: PdFont.tiny,
                                      color: c.warnText,
                                      height: 1.3,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final hasMessage =
                                  preview.isNotEmpty || tag.isNotEmpty;
                              return Row(
                                children: [
                                  if (project.isNotEmpty)
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth:
                                            constraints.maxWidth *
                                            (hasMessage ? 0.42 : 1),
                                      ),
                                      child: Text(
                                        project,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: summary.copyWith(color: c.text3),
                                      ),
                                    ),
                                  if (project.isNotEmpty && hasMessage)
                                    Text(' · ', style: summary),
                                  if (hasMessage || project.isEmpty)
                                    Expanded(
                                      child: Text.rich(
                                        TextSpan(
                                          children: [
                                            if (tag.isNotEmpty)
                                              TextSpan(
                                                text: tag,
                                                style: TextStyle(
                                                  color: c.danger,
                                                ),
                                              ),
                                            TextSpan(
                                              text: hasMessage ? preview : ' ',
                                            ),
                                          ],
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: summary,
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          formatListTime(updatedAt),
                          style: TextStyle(
                            fontSize: PdFont.time,
                            color: c.text4,
                          ),
                        ),
                        const SizedBox(height: 3),
                        if (status != null)
                          status!
                        else
                          const SizedBox(height: 18),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (!last && !boxed)
              Padding(
                padding: const EdgeInsets.only(left: 76),
                child: Container(height: PdSize.divider, color: c.divider),
              ),
          ],
        ),
      ),
    );
    if (!boxed) return row;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 3, 14, 3),
      child: DecoratedBox(
        decoration: st.card(c),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(st.cardRadius),
          child: row,
        ),
      ),
    );
  }
}
