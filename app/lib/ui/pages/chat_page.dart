/**
 * 聊天页：与 Agent 或文件传输助手对话。消息在底部、上滑加载更早记录、不在底部时显示新消息浮标；支持斜杠指令、附件、语音、快捷短语、审批、长按菜单与多选。
 */
library;

import '../../l10n/app_locale.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:scroll_to_index/scroll_to_index.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/auth_gate.dart';
import '../../core/library_store.dart';
import '../../core/transfer_manager.dart';
import '../../data/chat.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../../transfer/naming.dart' as naming;
import '../../transfer/task.dart';
import '../agents.dart';
import '../chat/commands.dart';
import '../chat/input_bar.dart';
import '../chat/items.dart';
import '../chat/select_text_page.dart';
import '../pick.dart';
import '../share.dart';
import '../styles.dart';
import '../tokens.dart';
import '../widgets.dart';
import '../file_kinds.dart';
import '../viewers/document_assist.dart';
import '../viewers/fetch.dart';
import '../viewers/html_preview.dart';
import '../viewers/open_file.dart';
import 'agent_pickers.dart';
import 'diff_page.dart';
import 'dir_picker.dart';
import 'document_ai_page.dart';
import 'inspector_page.dart';
import 'session_actions.dart';
import 'library_pages.dart' show favoriteText, showPromptPicker;
import 'preset_pages.dart';
import '../../core/presets.dart';
import 'session_settings_page.dart';
import 'settings_pages.dart' show TransferSettingsPage;
import 'terminal_page.dart';
import 'transfer_page.dart' show openLocal;

/**
 * ChatPage：聊天页
 */
class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.sessionId,
    this.draft = '',
    this.focusApproval = '',
  });

  final String sessionId;

  /** 打开后直接弹出这条待审批（从通知进入时），空为不弹 */
  final String focusApproval;

  /** 打开时预填到输入框的文字（如从文件页发来的路径） */
  final String draft;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

/** _Entry：列表中的一行（聊天项，以及是否在它前面显示时间） */
typedef _Entry = ({
  ChatItem item,
  List<ChatItem> group,
  bool time,
  bool avatar,
});

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  HostScope? _scope;
  ChatLog? _log;
  List<_Entry>? _entriesCache;
  ChatLog? _entriesCacheLog;
  int _entriesCacheLen = -1;
  int _entriesCacheHidden = -1;
  bool _entriesCacheSelecting = false;

  /** 在手机上删除的消息（按起始序号） */
  Set<int> _hidden = {};
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = AutoScrollController();
  final _rand = Random();
  List<Workspace> _workspaces = [];
  List<String> _phrases = [];
  int _seen = 0;
  int _newCount = 0;
  bool _atBottom = true;
  int _autoPreviewSeq = 0;
  bool _autoPreviewing = false;
  int _fillHistoryBudget = 6;
  bool _loadingEarlier = false;
  String _quote = '';
  final List<TransferTask> _pending = [];
  bool _selecting = false;
  final Set<ChatItem> _selected = {};

  /** 正在接收的其他电脑文件 */
  final Set<String> _acceptingRelay = {};
  Timer? _draftTimer;
  Timer? _waitSync;
  Timer? _uiTimer;
  bool _sending = false;
  bool _histOpen = false;
  List<_Entry>? _frozenEntries;
  bool _frozenWaiting = false;
  bool _frozenProgress = false;
  double _frozenBottomPad = 8;
  bool _hasFrozenDelta = false;
  List<_Entry> _lastLiveEntries = const [];
  bool _lastLiveWaiting = false;
  bool _lastLiveProgress = false;
  double _lastBottomPad = 8;

  /** 随下一条消息使用的 skill */
  List<SkillInfo> _skills = [];

  /** 所选模型供应商的名称（顶栏显示） */
  String _providerName = '';
  String _providerFor = '';

  String get _id => widget.sessionId;
  SessionInfo? get _session => _scope?.sessions.byId(_id);

  @override
  void initState() {
    super.initState();
    _scope = context.read<AppState>().scope;
    WidgetsBinding.instance.addObserver(this);
    final scope = _scope;
    if (scope == null) return;
    scope.sessions.open(_id);
    scope.sessions.addListener(_onStore);
    scope.transfers.addListener(_onTransfers);
    _scroll.addListener(_onScroll);
    _input.addListener(_onInput);
    // 模板会话要用到自定义模板的参数定义
    if (_session?.isPreset ?? false)
      unawaited(scope.library.refresh(LibraryKind.presets));
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _uiTimer?.cancel();
    final scope = _scope;
    if (scope != null) {
      scope.sessions.close(_id);
      scope.sessions.removeListener(_onStore);
      scope.transfers.removeListener(_onTransfers);
      _draftTimer?.cancel();
      _waitSync?.cancel();
      unawaited(scope.sessions.db.saveDraft(scope.host.id, _id, _input.text));
    }
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /**
   * _load：读取草稿、聊天记录、工作区与快捷短语
   */
  Future<void> _load() async {
    final scope = _scope!;
    final db = scope.sessions.db;
    _input.text = widget.draft.isNotEmpty
        ? widget.draft
        : await db.draft(scope.host.id, _id);
    if (scope.sessions.byId(_id) == null) {
      try {
        await scope.sessions.refresh();
      } catch (_) {
        // 离线时使用缓存
      }
    }
    final log = await scope.sessions.log(_id);
    _hidden = await db.hiddenItems(scope.host.id, _id);
    if (!mounted) return;
    setState(() {
      _log = log;
      _seen = log.items.length;
    });
    // 进入聊天时把已有改动记为“已处理”，只在页面打开期间产生新改动时才自动弹预览
    _autoPreviewSeq = log.lastDiffSeq;
    _fillHistoryBudget = 6;
    _maybeFillHistory();
    _phrases = await db.phrases();
    // 从通知进入时直接弹出待审批
    if (widget.focusApproval.isNotEmpty) unawaited(_focusApproval());
    // 接入过电脑上的会话时，补上电脑上新增的对话
    if (scope.sessions.byId(_id)?.isAgent ?? false)
      unawaited(scope.conn.api.syncSession(_id).catchError((Object _) {}));
    try {
      _workspaces = await scope.conn.api.workspaces();
      if (mounted) setState(() {});
    } catch (_) {
      // 离线时顶栏显示相对路径
    }
  }

  /**
   * _focusApproval：从通知进入时弹出那条待审批，直接在弹窗里允许或拒绝
   *
   * 处理流程：
   * 1、等聊天记录里出现这条审批（刚连上时可能还在补拉）
   * 2、仍待处理就弹出审批卡片，已处理则提示
   */
  Future<void> _focusApproval() async {
    // 1、等待
    ApprovalItem? a;
    for (var i = 0; i < 40 && mounted; i++) {
      a = _log?.items
          .whereType<ApprovalItem>()
          .where(
            (x) => widget.focusApproval == '*'
                ? x.status == ApprovalStatus.pending
                : x.id == widget.focusApproval,
          )
          .lastOrNull;
      if (a != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!mounted || a == null) return;
    // 2、弹出
    if (a.status != ApprovalStatus.pending) {
      toast(context, pdTr('这条审批已处理'));
      return;
    }
    final item = a;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.pd.page,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
          child: ApprovalCard(
            item: item,
            onDecide: (x) {
              Navigator.of(ctx).pop();
              unawaited(_decide(item, x));
            },
          ),
        ),
      ),
    );
  }

  /** _cloneItem：深拷贝可变聊天项快照，避免上滑查看历史时后台 SSE 流式增量改变当前视图高度 */
  ChatItem _cloneItem(ChatItem it) => switch (it) {
    final UserItem u => UserItem(
      u.seq,
      u.at,
      text: u.text,
      attachments: List<String>.of(u.attachments),
      queued: u.queued,
      cancelled: u.cancelled,
      clientId: u.clientId,
      fileName: u.fileName,
      skills: List<String>.of(u.skills),
    ),
    final AgentItem a => AgentItem(
      a.seq,
      a.at,
      id: a.id,
      text: a.text,
      streaming: a.streaming,
    ),
    final ThinkingItem t => ThinkingItem(
      t.seq,
      t.at,
      id: t.id,
      text: t.text,
    )..done = t.done,
    final ToolItem t =>
      ToolItem(
          t.seq,
          t.at,
          id: t.id,
          name: t.name,
          kind: t.kind,
          summary: t.summary,
          input: Map<String, dynamic>.of(t.input),
        )
        ..output = t.output
        ..isError = t.isError
        ..done = t.done,
    final ApprovalItem a =>
      ApprovalItem(
          a.seq,
          a.at,
          id: a.id,
          tool: a.tool,
          kind: a.kind,
          summary: a.summary,
          input: Map<String, dynamic>.of(a.input),
          expiresAt: a.expiresAt,
        )
        ..status = a.status
        ..always = a.always,
    _ => it,
  };

  List<_Entry> _snapshotEntries(List<_Entry> src) => [
    for (final e in src)
      (
        item: _cloneItem(e.item),
        group: e.group.isEmpty
            ? const []
            : List<ChatItem>.unmodifiable([
                for (final g in e.group) _cloneItem(g),
              ]),
        time: e.time,
        avatar: e.avatar,
      ),
  ];

  /** _scheduleUi：把流式增量的重绘合并到 50ms，避免每个 token 都重建整页 */
  void _scheduleUi() {
    if (!mounted || _uiTimer != null) return;
    _uiTimer = Timer(const Duration(milliseconds: 50), () {
      _uiTimer = null;
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_onForeground());
  }

  /** _onForeground：回到前台时重连并自愈聊天记录，必要时补上离开期间的事件 */
  Future<void> _onForeground() async {
    final scope = _scope;
    if (!mounted || scope == null) return;
    scope.conn.pingNow();
    try {
      await scope.sessions.refresh();
    } catch (_) {}
    try {
      final log = await scope.sessions.log(_id);
      if (!mounted) return;
      setState(() {
        _log = log;
        _seen = log.items.length;
        _fillHistoryBudget = 6;
      });
      _maybeFillHistory();
      _autoPreviewCheck();
    } catch (_) {}
  }

  /** _onStore：新消息到达；不在底部时冻结视图避免抖动并累计浮标数 */
  void _onStore() {
    final log = _log;
    if (log == null || !mounted) return;
    final n = log.items.length;
    if (!_atBottom) {
      if (n > _seen) _newCount += n - _seen;
      _hasFrozenDelta = true;
    }
    _seen = n;
    _scheduleUi();
    _autoPreviewCheck();
  }

  /** _autoPreviewCheck：Agent 一轮结束且有网页改动时自动打开渲染页 */
  void _autoPreviewCheck() {
    final log = _log;
    final s = _session;
    if (log == null || s == null) return;
    final seq = log.lastDiffSeq;
    if (seq == 0 || seq <= _autoPreviewSeq) return;
    if (s.state == SessionState.running) return;
    unawaited(_maybeAutoPreview(seq));
  }

  Future<void> _maybeAutoPreview(int seq) async {
    if (_autoPreviewing || !mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent || !_atBottom) return;
    final api = _scope?.conn.api;
    final s = _session;
    if (api == null || s == null) return;
    _autoPreviewing = true;
    _autoPreviewSeq = seq;
    try {
      final target = await api.previewAuto(_id);
      if (!mounted || target == null) return;
      final kind = '${target['kind'] ?? ''}';
      Widget? page;
      if (kind == 'site') {
        final site = Json.map(target['site']);
        final wsId = '${site['wsId'] ?? ''}';
        final rel = '${site['relPath'] ?? ''}';
        if (wsId.isEmpty || rel.isEmpty) return;
        page = WebBrowserPage(
          sessionId: _id,
          workspaceId: s.workspaceId,
          cwd: s.cwd,
          initialWsId: wsId,
          initialRelPath: rel,
          initialTitle: rel.split('/').last,
        );
      } else if (kind == 'dev') {
        final dev = Json.map(target['dev']);
        final proj = target['project'] is Map
            ? Json.map(target['project'])
            : const <String, dynamic>{};
        final port = (dev['port'] as num?)?.toInt() ?? 0;
        final devId = '${dev['id'] ?? ''}';
        final name = '${proj['name'] ?? dev['name'] ?? ''}';
        if (devId.isEmpty && port <= 0) return;
        page = WebBrowserPage(
          sessionId: _id,
          workspaceId: s.workspaceId,
          cwd: s.cwd,
          initialPort: port,
          initialDevId: devId,
          initialTitle: name,
        );
      }
      if (page == null) return;
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => page!));
    } catch (_) {
      // 自动预览失败不打断聊天，用户仍可点右上角浏览器
    } finally {
      _autoPreviewing = false;
    }
  }

  /** _onTransfers：传输进度变化时重绘，文件气泡里的进度与状态依赖传输任务 */
  void _onTransfers() {
    _scheduleUi();
  }

  /** _onScroll：记录是否在底部，离开底部时锁定当前视图位置，接近顶部时加载更早的消息 */
  void _onScroll() {
    final p = _scroll.position;
    final bottom = _atBottom ? p.pixels <= 24.0 : p.pixels <= 12.0;
    if (bottom != _atBottom) {
      setState(() {
        _atBottom = bottom;
        if (bottom) {
          _newCount = 0;
          _hasFrozenDelta = false;
          _frozenEntries = null;
        } else {
          _frozenEntries = _snapshotEntries(_lastLiveEntries);
          _frozenWaiting = _lastLiveWaiting;
          _frozenProgress = _lastLiveProgress;
          _frozenBottomPad = _lastBottomPad;
        }
      });
    }
    if (bottom) _autoPreviewCheck();
    if (p.pixels > p.maxScrollExtent - 400) unawaited(_loadEarlier());
  }

  /** _maybeFillHistory：首屏内容太短、列表滚不动时自动补几页，避免“上滑”根本没有滚动条 */
  void _maybeFillHistory() {
    if (!mounted || _fillHistoryBudget <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final log = _log;
      if (log == null || !log.hasMoreBefore) return;
      if (_scroll.position.maxScrollExtent <= 0) {
        _fillHistoryBudget--;
        unawaited(_loadEarlier());
      }
    });
  }

  /** _loadEarlier：上滑加载更早的消息 */
  Future<void> _loadEarlier() async {
    final log = _log;
    if (_loadingEarlier || log == null || !log.hasMoreBefore) return;
    setState(() => _loadingEarlier = true);
    var grew = false;
    try {
      grew = await _scope!.sessions.loadEarlier(_id);
      _seen = log.items.length;
      if (!_atBottom && _frozenEntries != null) {
        final frozen = _frozenEntries!;
        final minSeq = frozen.isEmpty ? 1 << 30 : frozen.first.item.seq;
        final live = _entries(log);
        final olderEntries = _snapshotEntries([
          for (final e in live)
            if (e.item.seq < minSeq) e,
        ]);
        if (olderEntries.isNotEmpty)
          _frozenEntries = [...olderEntries, ...frozen];
      }
    } catch (_) {
      // 离线时保持已有记录
    } finally {
      if (mounted) setState(() => _loadingEarlier = false);
      if (grew) _maybeFillHistory();
    }
  }

  /** _syncWaiting：处于等待响应状态时定期探测连接并补拉缺失事件，避免假死超过 1 分钟 */
  void _syncWaiting(bool waiting) {
    if (!waiting) {
      _waitSync?.cancel();
      _waitSync = null;
      return;
    }
    _waitSync ??= Timer.periodic(const Duration(seconds: 6), (_) {
      final scope = _scope;
      if (!mounted || scope == null || !scope.conn.hasApi) return;
      scope.conn.pingNow();
      unawaited(scope.sessions.catchUp(_id));
      unawaited(scope.sessions.refresh().catchError((Object _) {}));
    });
  }

  /** _onInput：草稿延迟保存 */
  void _onInput() {
    _draftTimer?.cancel();
    _draftTimer = Timer(
      const Duration(seconds: 1),
      () => _scope?.sessions.db.saveDraft(_scope!.host.id, _id, _input.text),
    );
    setState(() {});
  }

  /** _toBottom：滚到最新并恢复实时跟随 */
  void _toBottom() {
    setState(() {
      _atBottom = true;
      _newCount = 0;
      _hasFrozenDelta = false;
      _frozenEntries = null;
    });
    if (_scroll.hasClients)
      _scroll.animateTo(0, duration: PdMotion.normal, curve: PdMotion.curve);
  }

  PdApi get _api => _scope!.conn.api;

  /** 上一次发送失败的内容与编号，重发同一内容时沿用 */
  String _retryKey = '';
  String _retryId = '';

  /** _clientId：消息去重 ID */
  String _clientId() =>
      '${DateTime.now().microsecondsSinceEpoch}${_rand.nextInt(1 << 30)}';

  /** _ws：当前会话的工作区 */
  Workspace? get _ws =>
      _workspaces.where((w) => w.id == _session?.workspaceId).firstOrNull;

  /**
   * _send：发送输入框内容
   *
   * 处理流程：
   * 1、斜杠指令直接执行
   * 2、等待附件上传完成，取得附件路径
   * 3、拼上引用，发送给电脑；失败时恢复输入与附件，重发同一内容沿用同一编号
   */
  Future<void> _send() async {
    final s = _session;
    if (s == null || _sending) return;
    var text = _input.text.trim();
    if (text.isEmpty && _pending.isEmpty) return;
    // 1、指令
    if (s.isAgent && text.startsWith('/') && _pending.isEmpty) {
      final name = text.split(RegExp(r'\s')).first.toLowerCase();
      if (slashCommands.any((c) => c.name == name) && name != '/compact') {
        _input.clear();
        await _runCommand(name, text.substring(name.length).trim());
        return;
      }
    }
    setState(() => _sending = true);
    try {
      // 2、附件
      final attachments = <String>[];
      for (final t in List.of(_pending)) {
        final done = await _scope!.transfers.wait(t);
        if (done.status != TaskStatus.done) {
          if (mounted)
            toast(
              context,
              pdTr('附件「ZX0XZ」上传失败', [TransferManager.displayName(t)]),
            );
          return;
        }
        attachments.add('.pocketdesk/inbox/${done.dateFolder}/${done.result}');
      }
      // 3、发送
      if (_quote.isNotEmpty)
        text = '${_quote.split('\n').map((l) => '> $l').join('\n')}\n\n$text';
      final saved = _input.text;
      _input.clear();
      final quote = _quote;
      final pending = List.of(_pending);
      setState(() {
        _pending.clear();
        _quote = '';
      });
      // 同一内容重试时沿用同一编号：上次其实已送达（只是响应丢了）时电脑端不会重复执行
      final key = '$text|${attachments.join('|')}';
      if (key != _retryKey) {
        _retryKey = key;
        _retryId = _clientId();
      }
      try {
        if (s.isAssistant) {
          await _api.assistantText(text, clientId: _retryId);
        } else {
          await _api.sendMessage(
            _id,
            text,
            attachments: attachments,
            clientId: _retryId,
            skills: _skills,
          );
          if (mounted) setState(() => _skills = []);
        }
        _retryKey = '';
        _toBottom();
      } on ApiException catch (e) {
        _input.text = saved;
        setState(() {
          _quote = quote;
          _pending.addAll(pending);
        });
        if (mounted)
          toast(
            context,
            e.offline ? pdTr('网络不稳定，消息可能未发送，可直接重发（不会重复）') : e.message,
          );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /**
   * _runCommand：执行斜杠指令
   */
  Future<void> _runCommand(String name, String arg) async {
    final s = _session!;
    try {
      switch (name) {
        case '/stop':
          await _api.interrupt(_id);
        case '/diff':
          await _openDiff(null, const []);
        case '/model':
          await switchModel(context, s);
        case '/provider':
          await switchProvider(context, s);
        case '/skills':
          await _pickSkills();
        case '/cd':
          await _changeDir();
        case '/new':
          final n = await _api.createSession(
            s.kind,
            s.workspaceId,
            s.cwd,
            model: s.model,
          );
          _scope!.sessions.upsert(n);
          if (mounted)
            await Navigator.of(context).pushReplacement(
              MaterialPageRoute<void>(
                builder: (_) => ChatPage(sessionId: n.id),
              ),
            );
        case '/resume':
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ExternalSessionsPage(kind: s.kind),
            ),
          );
        case '/status':
          await _showInfo(pdTr('会话状态'), [
            ('Agent', agentFor(s.kind).label),
            (pdTr('模型'), s.model.isEmpty ? pdTr('默认') : s.model),
            (pdTr('供应商'), s.provider.isEmpty ? pdTr('跟随电脑设置') : s.provider),
            (pdTr('工作目录'), s.cwd.isEmpty ? pdTr('工作区根目录') : s.cwd),
            (pdTr('状态'), _stateLabel(s.state)),
            (pdTr('审批'), s.autoApprove ? pdTr('免审批') : pdTr('需要确认')),
            (pdTr('提醒'), s.muted ? pdTr('已关闭') : pdTr('已开启')),
          ]);
        case '/usage':
          final u = _log?.usage;
          await _showInfo(pdTr('本会话用量'), [
            (pdTr('轮数'), '${u?.turns ?? 0}'),
            (pdTr('输入'), '${u?.inputTokens ?? 0} tokens'),
            (pdTr('输出'), '${u?.outputTokens ?? 0} tokens'),
            if ((u?.costUsd ?? 0) > 0)
              (pdTr('费用'), '\$${u!.costUsd.toStringAsFixed(4)}'),
          ]);
      }
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  /** _stateLabel：会话状态的中文名 */
  String _stateLabel(String state) => switch (state) {
    SessionState.running => pdTr('执行中'),
    SessionState.awaiting => pdTr('等待审批'),
    SessionState.interrupted => pdTr('已打断'),
    SessionState.error => pdTr('出错'),
    SessionState.exited => pdTr('已结束'),
    _ => pdTr('空闲'),
  };

  /** _showInfo：弹出一组「名称：内容」 */
  Future<void> _showInfo(String title, List<(String, String)> rows) {
    final c = context.pd;
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 72,
                      child: Text(r.$1, style: TextStyle(color: c.text2)),
                    ),
                    Expanded(child: SelectableText(r.$2)),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(foregroundColor: c.accent),
            child: Text(pdTr('好')),
          ),
        ],
      ),
    );
  }

  /** _pickSkills：选择随下一条消息使用的 skill */
  Future<void> _pickSkills() async {
    final s = _session;
    if (s == null) return;
    if (!supportsProvider(s)) {
      toast(context, pdTr('这个 Agent 暂不支持 skill'));
      return;
    }
    final picked = await Navigator.of(context).push<List<SkillInfo>>(
      MaterialPageRoute(
        builder: (_) => SkillsPage(session: s, picked: _skills),
      ),
    );
    if (picked != null && mounted) setState(() => _skills = picked);
  }

  /** _modelMenu：模型与供应商 */
  Future<void> _modelMenu(SessionInfo s) async {
    if (!supportsProvider(s)) return switchModel(context, s);
    final i = await actionSheet(context, [
      SheetAction(pdTr('切换模型'), icon: LucideIcons.cpu300),
      SheetAction(pdTr('模型供应商'), icon: LucideIcons.server300),
    ]);
    if (!mounted) return;
    if (i == 0) {
      await switchModel(context, s);
    } else if (i == 1) {
      await switchProvider(context, s);
    }
  }

  /** _changeDir：切换工作目录（限工作区内） */
  Future<void> _changeDir() async {
    final ws = _ws;
    if (ws == null) {
      toast(context, pdTr('电脑不在线'));
      return;
    }
    final dir = await pickDir(
      context,
      ws: ws,
      start: _session!.cwd,
      title: pdTr('切换工作目录'),
    );
    if (dir == null) return;
    _scope!.sessions.upsert(await _api.patchSession(_id, cwd: dir));
    if (mounted) toast(context, pdTr('工作目录已切换'));
  }

  /** _openDiff：查看改动 */
  Future<void> _openDiff(FileChange? file, List<FileChange> files) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            DiffPage(sessionId: _id, initial: file, files: files, ws: _ws),
      ),
    );
  }

  /** _attach：添加附件（文件传输助手直接发送，Agent 会话先上传到工作目录） */
  Future<void> _attach(List<Picked> files) async {
    final s = _session;
    if (s == null || files.isEmpty) return;
    // 文件传输助手里的文件直接发给电脑，发送前先确认
    if (s.isAssistant &&
        !await confirmSend(context, [for (final f in files) f.name]))
      return;
    if (!mounted) return;
    final m = _scope!.transfers;
    for (final f in files) {
      final t = await m.upload(
        f.path,
        name: f.name,
        mime: f.mime,
        target: s.isAssistant ? 'assistant' : 'session:$_id',
      );
      if (!s.isAssistant) _pending.add(t);
    }
    if (mounted) {
      setState(() {});
      if (s.isAssistant) toast(context, pdTr('正在发送到电脑'));
    }
  }

  /** _pasteImage：发送剪贴板里的图片 */
  Future<void> _pasteImage() async {
    String? path;
    try {
      path = await context.read<AppState>().phone.device.clipboardImage();
    } catch (_) {
      path = null;
    }
    if (!mounted) return;
    if (path == null) {
      toast(context, pdTr('剪贴板里没有图片'));
      return;
    }
    await _attach([
      (path: path, name: path.split('/').last, mime: naming.mimeForName(path)),
    ]);
  }

  /** _imageInserted：输入法插入的图片存到缓存后发送 */
  Future<void> _imageInserted(KeyboardInsertedContent c) async {
    final data = c.data;
    if (data == null || data.isEmpty) return;
    final ext = c.mimeType.split('/').last.replaceAll('jpeg', 'jpg');
    final dir = Directory('${context.read<AppState>().paths.temp.path}/paste');
    await dir.create(recursive: true);
    final f = File(
      pdTr('ZX0XZ/粘贴图片-ZX1XZ.ZX2XZ', [
        dir.path,
        DateTime.now().millisecondsSinceEpoch,
        ext,
      ]),
    );
    await f.writeAsBytes(data);
    await _attach([
      (path: f.path, name: f.path.split('/').last, mime: c.mimeType),
    ]);
  }

  /**
   * _panel：扩展面板操作
   */
  Future<void> _panel(String key) async {
    final s = _session;
    if (s == null) return;
    final cache = context.read<AppState>().paths.temp;
    try {
      switch (key) {
        case 'album':
          await _attach(await pickImages());
        case 'camera':
          await _attach(await takePhoto());
        case 'file':
          await _attach(await pickFiles(cache));
        case 'wsfile':
          final ws = _ws;
          if (ws == null) {
            toast(context, pdTr('电脑不在线'));
            return;
          }
          final p = await pickWorkspaceFile(context, ws: ws, start: s.cwd);
          if (p != null) _insert('`$p` ');
        case 'phrases':
          await _phrasesSheet();
        case 'prompts':
          final t = await showPromptPicker(context);
          if (t != null && mounted) _insert(t);
        case 'model':
          await _modelMenu(s);
        case 'skills':
          await _pickSkills();
        case 'stop':
          await _api.interrupt(_id);
        case 'terminal':
          if (!await context.read<AuthGate>().ensure(pdTr('验证身份以打开终端')) ||
              !mounted)
            return;
          final t = await _api.createSession(
            'terminal',
            s.workspaceId,
            s.cwd,
            cols: 80,
            rows: 24,
          );
          _scope!.sessions.upsert(t);
          if (mounted)
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => TerminalPage(sessionId: t.id),
              ),
            );
      }
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    } on PlatformException {
      if (mounted) toast(context, pdTr('没有权限，请在系统设置中允许'));
    }
  }

  /** _insert：在光标处插入文字 */
  void _insert(String text) {
    final sel = _input.selection;
    final t = _input.text;
    final at = sel.isValid ? sel.start : t.length;
    _input.text =
        t.substring(0, at) +
        text +
        t.substring(sel.isValid ? sel.end : t.length);
    _input.selection = TextSelection.collapsed(offset: at + text.length);
    _focus.requestFocus();
  }

  /** _phrasesSheet：快捷短语（点一下直接发送，可添加、删除） */
  Future<void> _phrasesSheet() async {
    final db = _scope!.sessions.db;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _PhrasesSheet(
        phrases: _phrases,
        current: _input.text.trim(),
        onAdd: (p) async {
          await db.addPhrase(p);
          _phrases = await db.phrases();
          return _phrases;
        },
        onRemove: (p) async {
          await db.removePhrase(p);
          _phrases = await db.phrases();
          return _phrases;
        },
      ),
    );
    if (picked == null || !mounted) return;
    _input.text = picked;
    await _send();
  }

  /** _decide：审批 */
  Future<void> _decide(ApprovalItem a, String action) async {
    try {
      await _api.decide(a.id, action);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  /** _textOf：可复制的文字 */
  static String _textOf(ChatItem it) => switch (it) {
    final UserItem u => u.text,
    final AgentItem a => a.text,
    final SystemItem s => s.text,
    final ThinkingItem t => t.text,
    final ToolItem t => [
      t.summary,
      if (t.input.isNotEmpty) _toolInput(t.input),
      if (t.output.isNotEmpty) t.output,
    ].join('\n\n'),
    _ => '',
  };

  /** _toolInput：工具参数的文字 */
  static String _toolInput(Map<String, dynamic> input) {
    final cmd = input['command'];
    return cmd is String && input.length <= 2
        ? cmd
        : const JsonEncoder.withIndent('  ').convert(input);
  }

  /**
   * _itemMenu：长按菜单（复制、选择文字、复制全部对话、引用回复、多选、转发、存为 md、删除）
   */
  Future<void> _itemMenu(ChatItem it) async {
    final text = _textOf(it);
    if (text.isEmpty) return;
    unawaited(HapticFeedback.selectionClick());
    final labels = [
      '复制',
      '收藏',
      '选择文字',
      '复制全部对话',
      '引用回复',
      '多选',
      '转发到其他会话',
      '存为 md 文件',
      '删除',
    ];
    final i = await actionSheet(context, [
      SheetAction(pdTr('复制'), icon: LucideIcons.copy300),
      SheetAction(pdTr('收藏'), icon: LucideIcons.star300),
      SheetAction(pdTr('选择文字'), icon: LucideIcons.textCursorInput300),
      SheetAction(pdTr('复制全部对话'), icon: LucideIcons.copyPlus300),
      SheetAction(pdTr('引用回复'), icon: LucideIcons.messageSquareQuote300),
      SheetAction(pdTr('多选'), icon: LucideIcons.listChecks300),
      SheetAction(pdTr('转发到其他会话'), icon: LucideIcons.forward300),
      SheetAction(pdTr('存为 md 文件'), icon: LucideIcons.fileDown300),
      SheetAction(pdTr('删除'), icon: LucideIcons.trash2300, danger: true),
    ]);
    if (i == null || !mounted) return;
    switch (labels[i]) {
      case '复制':
        await _copy([it]);
      case '收藏':
        final s = _session;
        await favoriteText(
          context,
          text: text,
          source: s == null ? '' : sessionTitle(s),
        );
      case '选择文字':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => SelectTextPage(
              text: text,
              markdown: it is AgentItem || it is UserItem,
            ),
          ),
        );
      case '复制全部对话':
        await _copy(
          (_log?.items ?? const <ChatItem>[]).where(
            (e) => !_hidden.contains(e.seq),
          ),
        );
      case '引用回复':
        setState(
          () =>
              _quote = text.length > 200 ? '${text.substring(0, 200)}…' : text,
        );
        _focus.requestFocus();
      case '多选':
        setState(() {
          _selecting = true;
          _selected
            ..clear()
            ..add(it);
        });
      case '转发到其他会话':
        await _forward([it]);
      case '存为 md 文件':
        await _saveMd([it]);
      case '删除':
        await _remove([it]);
    }
  }

  /** _taskForFile：按 outboxId 与 SHA-256 查找对应的传输任务，避免旧消息复用同编号新文件的状态 */
  TransferTask? _taskForFile(FileItem f) {
    final src = 'outbox:${f.outboxId}';
    return _scope!.transfers.tasks.where((t) {
      if (t.source != src) return false;
      if (f.sha256.isNotEmpty && t.sha256.isNotEmpty && t.sha256 != f.sha256)
        return false;
      return true;
    }).firstOrNull;
  }

  /** _localFile：文件消息在手机上的文件（图片用缩略图缓存，电脑发来且已接收的用接收结果），没有时返回空 */
  Future<File?> _localFile(FileItem f) async {
    if (viewKindOf(f.name) == ViewKind.image ||
        viewKindOf(f.name) == ViewKind.svg)
      return await (_thumbs[f.seq] ??= _thumb(f));
    if (f.up) return null;
    final t = _taskForFile(f);
    final file = t != null && t.status == TaskStatus.done
        ? File(t.result)
        : null;
    return file != null && await file.exists() ? file : null;
  }

  /**
   * _fileMenu：长按文件或图片的菜单（打开、复制图片、分享、复制文件名、删除）
   *
   * 复制图片、分享需要文件已在手机上：图片会先取一份缩略图缓存，电脑发来的文件需要先接收。
   */
  Future<void> _fileMenu(FileItem f) async {
    unawaited(HapticFeedback.selectionClick());
    final image = viewKindOf(f.name) == ViewKind.image;
    final acts = <(SheetAction, Future<void> Function())>[
      (
        SheetAction(pdTr('打开'), icon: LucideIcons.externalLink300),
        () => _fileTap(f),
      ),
      if (image)
        (
          SheetAction(pdTr('复制图片'), icon: LucideIcons.copy300),
          () async {
            final file = await _localFile(f);
            if (!mounted) return;
            if (file == null) return toast(context, pdTr('图片还没有取到手机上，稍后再试'));
            final ok = await context.read<AppState>().phone.device.copyImage(
              file.path,
              mime: naming.mimeForName(f.name),
            );
            if (mounted) toast(context, ok ? pdTr('已复制图片') : pdTr('复制失败'));
          },
        ),
      (
        SheetAction(pdTr('分享'), icon: LucideIcons.share2300),
        () async {
          final file = await _localFile(f);
          if (!mounted) return;
          if (file == null)
            return toast(
              context,
              f.up ? pdTr('先点开文件预览后再分享') : pdTr('文件还没接收，先点一下接收'),
            );
          await shareFile(file.path, title: f.name);
        },
      ),
      (
        SheetAction(pdTr('复制文件名'), icon: LucideIcons.fileText300),
        () async {
          await Clipboard.setData(ClipboardData(text: f.name));
          if (mounted) toast(context, pdTr('已复制'));
        },
      ),
      (
        SheetAction(pdTr('删除'), icon: LucideIcons.trash2300, danger: true),
        () async => _remove([f]),
      ),
    ];
    final i = await actionSheet(context, [
      for (final a in acts) a.$1,
    ], title: f.name);
    if (i != null && mounted) await acts[i].$2();
  }

  /** _joined：多条消息合并为文字 */
  String _joined(Iterable<ChatItem> items) {
    final order = _log?.items ?? const [];
    final sorted = items.toList()
      ..sort((a, b) => order.indexOf(a).compareTo(order.indexOf(b)));
    return sorted.map(_textOf).where((t) => t.isNotEmpty).join('\n\n');
  }

  Future<void> _copy(Iterable<ChatItem> items) async {
    await Clipboard.setData(ClipboardData(text: _joined(items)));
    if (mounted) toast(context, pdTr('已复制'));
  }

  /** _forward：转发到其他会话 */
  Future<void> _forward(Iterable<ChatItem> items) async {
    final text = _joined(items);
    final targets = _scope!.sessions.sessions
        .where((s) => s.id != _id && (s.isAgent || s.isAssistant))
        .toList();
    if (targets.isEmpty) {
      toast(context, pdTr('没有其他会话'));
      return;
    }
    final i = await actionSheet(context, [
      for (final s in targets) SheetAction(sessionTitle(s)),
    ], title: pdTr('转发到'));
    if (i == null) return;
    try {
      final t = targets[i];
      if (t.isAssistant) {
        await _api.assistantText(text, clientId: _clientId());
      } else {
        await _api.sendMessage(t.id, text, clientId: _clientId());
      }
      if (mounted) toast(context, pdTr('已转发'));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  /** _saveMd：存为 md 文件并分享 */
  Future<void> _saveMd(Iterable<ChatItem> items) async {
    final dir = context.read<AppState>().paths.temp;
    await dir.create(recursive: true);
    final now = DateTime.now();
    final name = pdTr('消息-ZX0XZZX1XZZX2XZ-ZX3XZ.md', [
      now.year,
      now.month.toString().padLeft(2, '0'),
      now.day.toString().padLeft(2, '0'),
      now.millisecondsSinceEpoch % 100000,
    ]);
    final f = File('${dir.path}${Platform.pathSeparator}$name');
    await f.writeAsString(_joined(items));
    await shareFile(f.path, title: name);
  }

  /** _deleteMessageFromServer：删除消息，所有设备同步移除 */
  Future<void> _deleteMessageFromServer(ChatItem it) async {
    final seqs = it.seqs.toList();
    if (seqs.isEmpty) return;
    final ok = await confirm(
      context,
      title: pdTr('删除这条消息？'),
      message: pdTr('删除后会在所有设备上移除这条消息。'),
      ok: pdTr('删除'),
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      await _api.deleteSessionEvents(_id, seqs);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
      return;
    } catch (_) {
      if (mounted) toast(context, pdTr('删除失败'));
      return;
    }
    if (!mounted) return;
    setState(() {
      _hidden.addAll(seqs);
      _hidden.add(it.seq);
      _selecting = false;
      _selected.clear();
    });
    unawaited(_scope!.sessions.db.hideItems(_scope!.host.id, _id, [...seqs, it.seq]));
    if (mounted) toast(context, pdTr('已删除'));
  }

  /** _remove：只从手机上隐藏消息 */
  Future<void> _remove(Iterable<ChatItem> items) async {
    final seqs = items.map((e) => e.seq).toList();
    if (seqs.isEmpty ||
        !await confirm(
          context,
          title: pdTr('删除消息？'),
          message: pdTr('只删除本机上的消息。'),
          ok: pdTr('删除'),
          danger: true,
        ) ||
        !mounted)
      return;
    setState(() {
      _hidden.addAll(seqs);
      _selecting = false;
      _selected.clear();
    });
    unawaited(_scope!.sessions.db.hideItems(_scope!.host.id, _id, seqs));
  }

  /**
   * _fileTap：点击文件消息
   *
   * 处理流程：
   * 1、发到电脑的文件：从电脑上读取，用 App 内阅读器预览
   * 2、电脑发来的：已收到时打开手机上的文件，否则开始接收
   */
  Future<void> _fileTap(FileItem f) async {
    final m = _scope!.transfers;
    // 1、发到电脑的
    if (f.up) {
      await _previewOnComputer(f);
      return;
    }
    final t = _taskForFile(f);
    if (t != null && t.status == TaskStatus.done) {
      await openLocal(context, t.result);
    } else if ((t == null || t.status == TaskStatus.failed) &&
        f.outboxId.isNotEmpty) {
      await m.download('outbox:${f.outboxId}', f.name, f.size, sha: f.sha256);
      if (mounted) toast(context, pdTr('开始接收'));
    } else if (t != null) {
      toast(context, pdTr('正在接收，可在「传输」中查看进度'));
    }
  }

  /**
   * _previewOnComputer：通过「此电脑」读取文件并在 App 内预览
   *
   * 处理流程：
   * 1、较早的消息没有完整路径时，用当前收件目录拼出位置
   * 2、换算为「此电脑」中的相对路径后按类型打开
   */
  Future<void> _previewOnComputer(FileItem f) async {
    if (f.path.isEmpty && f.relPath.isEmpty) {
      toast(context, pdTr('已发送到电脑'));
      return;
    }
    try {
      // 1、完整路径
      var abs = f.path;
      if (abs.isEmpty) {
        final inbox = (await _api.dirs()).inbox;
        final sep = inbox.contains('\\') ? '\\' : '/';
        abs = '$inbox$sep${f.relPath.replaceAll('/', sep)}';
      }
      // 2、打开
      final list = await _api.workspaces();
      final pc = list.where((w) => w.system).firstOrNull;
      final rel = pc?.relOf(abs) ?? '';
      if (!mounted) return;
      if (pc == null || rel.isEmpty) {
        toast(context, pdTr('已保存到电脑：ZX0XZ', [abs]));
        return;
      }
      await openWorkspaceFile(
        context,
        ws: pc,
        entry: FileEntry(
          name: f.name,
          path: rel,
          isDir: false,
          size: f.size,
          modTime: 0,
        ),
        siblings: const [],
      );
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  /** _savedTo：发到电脑的文件所在文件夹，取最后两级（如 Inbox/20260927） */
  static String _savedTo(FileItem f) {
    final parts = f.path.replaceAll('\\', '/').split('/')..removeLast();
    return parts.length >= 2
        ? parts.sublist(parts.length - 2).join('/')
        : parts.join('/');
  }

  /** 图片消息的缩略图，按消息序号缓存，避免每次重绘都重新读取 */
  final Map<int, Future<File?>> _thumbs = {};

  /** _fileBubble：图片显示缩略图，其他文件显示卡片 */
  /** _relayCard：其他电脑发来的文件，确认后才下载到本机 */
  Widget _relayCard(RelayFileItem r) {
    final c = context.pd;
    final busy = _acceptingRelay.contains(r.id);
    final pending = r.status == 'pending';
    final status = switch (r.status) {
      'done' => pdTr('已接收'),
      'ignored' => pdTr('已忽略'),
      _ => '',
    };
    return Container(
      width: min(bubbleMax(context), 300),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(context.style.smallRadius + 2),
        border: Border.all(color: c.divider, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(LucideIcons.fileDown300, size: 20, color: c.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  r.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: PdFont.item,
                    fontWeight: FontWeight.w500,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${pdTr('来自 ZX0XZ', [r.from])} · ${_relaySize(r.size)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: PdFont.time, color: c.text3),
          ),
          if (pending) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                if (busy)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.accent)),
                      const SizedBox(width: 6),
                      Text(pdTr('接收中…'), style: TextStyle(fontSize: PdFont.summary, color: c.text3)),
                    ]),
                  )
                else
                  FilledButton.tonal(
                    onPressed: () => _acceptRelay(r),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: Text(pdTr('接收')),
                  ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: busy ? null : () => _ignoreRelay(r),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  child: Text(pdTr('忽略')),
                ),
              ],
            ),
          ] else if (status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(status, style: TextStyle(fontSize: PdFont.time, color: c.text3)),
            ),
        ],
      ),
    );
  }

  /** _relaySize：文件大小 */
  String _relaySize(int n) {
    if (n < 1024) return '$n B';
    if (n < 1 << 20) return '${(n / 1024).toStringAsFixed(1)} KB';
    if (n < 1 << 30) return '${(n / (1 << 20)).toStringAsFixed(1)} MB';
    return '${(n / (1 << 30)).toStringAsFixed(2)} GB';
  }

  /** _acceptRelay：确认接收其他电脑发来的文件 */
  Future<void> _acceptRelay(RelayFileItem r) async {
    final scope = _scope;
    if (scope == null || _acceptingRelay.contains(r.id)) return;
    setState(() => _acceptingRelay.add(r.id));
    try {
      await scope.conn.api.relayAccept(r.id);
      if (!mounted) return;
      setState(() => r.status = 'done');
      toast(context, pdTr('已接收 ZX0XZ', [r.name]));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    } finally {
      if (mounted) setState(() => _acceptingRelay.remove(r.id));
    }
  }

  /** _ignoreRelay：忽略其他电脑发来的文件 */
  Future<void> _ignoreRelay(RelayFileItem r) async {
    final scope = _scope;
    if (scope == null) return;
    try {
      await scope.conn.api.relayIgnore(r.id);
      if (mounted) setState(() => r.status = 'ignored');
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  Widget _fileBubble(FileItem f) {
    final card = FileBubble(
      item: f,
      status: _fileStatus(f),
      onTap: () => _fileTap(f),
    );
    final kind = viewKindOf(f.name);
    if (kind != ViewKind.image && kind != ViewKind.svg) return card;
    final image = _thumbs[f.seq] ??= _thumb(f);
    final bubble = kind == ViewKind.svg
        ? SvgBubble(image: image, fallback: card, onTap: () => _fileTap(f))
        : ImageBubble(image: image, fallback: card, onTap: () => _fileTap(f));
    return f.up
        ? Row(mainAxisAlignment: MainAxisAlignment.end, children: [bubble])
        : bubble;
  }

  /**
   * _thumb：图片在手机上的文件
   *
   * 处理流程：
   * 1、电脑发来的：已接收的直接用手机上的文件
   * 2、发到电脑的：通过「此电脑」取一份到缓存
   */
  Future<File?> _thumb(FileItem f) async {
    final scope = _scope!;
    final app = context.read<AppState>();
    // 1、电脑发来的
    if (!f.up) {
      final t = _taskForFile(f);
      if (t == null || t.status != TaskStatus.done) {
        _thumbs.removeWhere((k, _) => k == f.seq);
        return null;
      }
      final file = File(t.result);
      return await file.exists() ? file : null;
    }
    // 2、发到电脑的
    try {
      var abs = f.path;
      if (abs.isEmpty && f.relPath.isNotEmpty) {
        final inbox = (await _api.dirs()).inbox;
        final sep = inbox.contains('\\') ? '\\' : '/';
        abs = '$inbox$sep${f.relPath.replaceAll('/', sep)}';
      }
      final list = _workspaces.isNotEmpty
          ? _workspaces
          : await _api.workspaces();
      final pc = list.where((w) => w.system).firstOrNull;
      final rel = pc?.relOf(abs) ?? '';
      if (pc == null || rel.isEmpty) return null;
      return (await fetchWsFile(
        scope,
        pc.id,
        rel,
        cacheFileFor(app, pc.id, rel, sub: 'thumb'),
      )).file;
    } catch (_) {
      _thumbs.removeWhere((k, _) => k == f.seq);
      return null;
    }
  }

  /** _fileStatus：文件消息的状态文字 */
  String _fileStatus(FileItem f) {
    if (f.up) {
      if (f.path.isNotEmpty) return pdTr('已存到电脑 ZX0XZ', [_savedTo(f)]);
      final i = f.relPath.lastIndexOf('/');
      return i > 0
          ? pdTr('已存到电脑 ZX0XZ', [f.relPath.substring(0, i)])
          : pdTr('已发送');
    }
    final t = _taskForFile(f);
    if (t == null) return pdTr('点击接收');
    return switch (t.status) {
      TaskStatus.done => pdTr('已保存到手机'),
      TaskStatus.running => pdTr('接收中 ZX0XZ%', [(t.progress * 100).round()]),
      TaskStatus.failed => pdTr('接收失败'),
      _ => pdTr('等待接收'),
    };
  }

  /** _cachedEntries：流式增量只改已有项文字时复用上一次的行结构，避免每帧重新遍历全部消息 */
  List<_Entry> _cachedEntries(ChatLog log) {
    if (_entriesCache != null &&
        identical(_entriesCacheLog, log) &&
        _entriesCacheLen == log.items.length &&
        _entriesCacheHidden == _hidden.length &&
        _entriesCacheSelecting == _selecting) {
      return _entriesCache!;
    }
    final list = _entries(log);
    _entriesCache = list;
    _entriesCacheLog = log;
    _entriesCacheLen = log.items.length;
    _entriesCacheHidden = _hidden.length;
    _entriesCacheSelecting = _selecting;
    return list;
  }

  /** _entries：生成列表行，非多选模式下把连续多个思考/工具步骤归并为执行过程组 */
  List<_Entry> _entries(ChatLog log) {
    final visible = [
      for (final it in log.items)
        if (!_hidden.contains(it.seq)) it,
    ];
    final out = <_Entry>[];
    var lastAt = 0;
    var lastAgent = false;
    var buf = <ChatItem>[];

    void emitItem(ChatItem it, List<ChatItem> group) {
      final time = it.at > 0 && it.at - lastAt > 5 * 60 * 1000;
      if (it.at > 0) lastAt = it.at;
      final agentSide =
          it is AgentItem ||
          it is ThinkingItem ||
          it is ToolItem ||
          it is ApprovalItem ||
          it is DiffItem ||
          (it is FileItem && !it.up);
      out.add((
        item: it,
        group: group,
        time: time,
        avatar: agentSide && (!lastAgent || time),
      ));
      lastAgent = agentSide;
    }

    void flushBuf() {
      if (buf.isEmpty) return;
      if (!_selecting && buf.length >= 2) {
        emitItem(buf.first, List<ChatItem>.unmodifiable(buf));
      } else {
        for (final step in buf) {
          emitItem(step, const []);
        }
      }
      buf = [];
    }

    for (final it in visible) {
      if (!_selecting && (it is ThinkingItem || it is ToolItem)) {
        buf.add(it);
      } else {
        flushBuf();
        emitItem(it, const []);
      }
    }
    flushBuf();
    return out;
  }

  /** _itemWidget：一项聊天内容 */
  Widget _itemWidget(_Entry e, SessionInfo s, {bool live = false}) {
    final it = e.item;
    final kind = s.kind;
    Widget agent(Widget child) => AgentRow(
      kind: kind,
      showAvatar: e.avatar,
      avatar: presetAvatarFor(s, size: PdSize.chatAvatar),
      child: child,
    );
    final msgActions = s.isAssistant || s.isAgent || s.isAIChat;
    final w = e.group.length >= 2
        ? agent(WorkGroupCard(steps: e.group, live: live))
        : switch (it) {
            final UserItem u => UserBubble(
              item: u,
              markdown: s.isAssistant,
              showActions: msgActions,
              onForceQueued: u.queued && u.clientId.isNotEmpty
                  ? () => _forceQueued(u)
                  : null,
              onEditQueued: u.queued && u.clientId.isNotEmpty
                  ? () => _editQueued(u)
                  : null,
              onCancelQueued: u.queued && u.clientId.isNotEmpty
                  ? () => _cancelQueued(u)
                  : null,
              onDelete: () => _deleteMessageFromServer(it),
            ),
            final AgentItem a => agent(
              AgentBubble(
                item: a,
                showActions: msgActions,
                onDelete: () => _deleteMessageFromServer(it),
              ),
            ),
            final ThinkingItem t => agent(ThinkingBlock(item: t)),
            final ToolItem t => agent(ToolCard(item: t)),
            final ApprovalItem a => agent(
              ApprovalCard(item: a, onDecide: (x) => _decide(a, x)),
            ),
            final DiffItem d => agent(
              DiffCard(item: d, onOpen: (f) => _openDiff(f, d.files)),
            ),
            final SystemItem m => SystemNote(
              item: m,
              onRetry: () => _api.retry(_id).catchError((Object _) {}),
            ),
            final FileItem f => f.up ? _fileBubble(f) : agent(_fileBubble(f)),
            final RelayFileItem r => agent(_relayCard(r)),
          };
    final selectable =
        it is UserItem ||
        it is AgentItem ||
        it is ToolItem ||
        it is ThinkingItem;
    Widget row = GestureDetector(
      onLongPress: !_selecting
          ? (selectable
                ? () => _itemMenu(it)
                : (it is FileItem ? () => _fileMenu(it) : null))
          : null,
      onTap: _selecting && selectable
          ? () => setState(() {
              if (!_selected.remove(it)) _selected.add(it);
            })
          : null,
      child: w,
    );
    if (_selecting && selectable) {
      row = Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Icon(
              _selected.contains(it)
                  ? LucideIcons.circleCheck300
                  : LucideIcons.circle300,
              size: 22,
              color: _selected.contains(it)
                  ? context.pd.accent
                  : context.pd.text4,
            ),
          ),
          Expanded(child: row),
        ],
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(vertical: context.style.flatAgent ? 10 : 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [if (e.time) TimeDivider(it.at), row],
      ),
    );
  }

  /** _lastUserText：最近一条我发出的文字（换 Agent 处理时可以带过去） */
  String _lastUserText() {
    final items = _log?.items ?? const <ChatItem>[];
    for (var i = items.length - 1; i >= 0; i--) {
      final it = items[i];
      if (it is UserItem &&
          it.text.trim().isNotEmpty &&
          !_hidden.contains(it.seq))
        return it.text;
    }
    return '';
  }

  /** _presetChips：模板会话输入栏上方显示当前参数，点一下修改 */
  Widget _presetChips(SessionInfo s) {
    final ref = PresetRef.parse(s.preset);
    if (ref == null) return const SizedBox.shrink();
    final t = findPreset(_scope?.library, ref.id);
    final byKey = {
      for (final p in t?.params ?? const <PresetParam>[]) p.key: p,
    };
    final sep = PdLocale.language == 'zh' ? '：' : ': ';
    return SizedBox(
      height: 42,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        children: [
          for (final e in ref.params.entries)
            if (e.value.trim().isNotEmpty && byKey.containsKey(e.key)) ...[
              () {
                final p = byKey[e.key]!;
                final label = t!.tr(p.label);
                final val =
                    p.type == PresetParamType.choice ||
                        p.type == PresetParamType.toggle
                    ? t.tr(e.value)
                    : e.value;
                return QuickChip(
                  label: '$label$sep$val',
                  onTap: () =>
                      showPresetSheet(context, s, lastInput: _lastUserText()),
                );
              }(),
              const SizedBox(width: 8),
            ],
          QuickChip(
            label: pdTr('换 Agent'),
            icon: LucideIcons.repeat2300,
            onTap: () =>
                showPresetSheet(context, s, lastInput: _lastUserText()),
          ),
        ],
      ),
    );
  }

  /** _panelItems：扩展面板内容 */
  List<PanelItem> _panelItems(SessionInfo s) => [
    if (!s.isAIChat) PanelItem('album', pdTr('相册'), LucideIcons.image300),
    if (!s.isAIChat) PanelItem('camera', pdTr('拍摄'), LucideIcons.camera300),
    if (!s.isAIChat) PanelItem('file', pdTr('文件'), LucideIcons.file300),
    if (s.isAgent)
      PanelItem('wsfile', pdTr('工作区文件'), LucideIcons.folderOpen300),
    PanelItem('phrases', pdTr('快捷短语'), LucideIcons.messageSquareText300),
    PanelItem(
      'prompts',
      pdTr('提示词'),
      LucideIcons.bookMarked300,
      art: (color) => PromptIcon(color: color),
    ),
    if (s.isAgent)
      PanelItem(
        'model',
        supportsProvider(s) ? pdTr('模型与供应商') : pdTr('切换模型'),
        LucideIcons.cpu300,
      ),
    if (supportsProvider(s))
      const PanelItem('skills', 'Skills', LucideIcons.sparkles300),
    if (s.isAgent || s.isAIChat)
      PanelItem('stop', pdTr('打断'), LucideIcons.circleStop300),
    if (s.isAgent && (_scope?.conn.status?.features.terminal ?? false))
      PanelItem('terminal', pdTr('终端'), LucideIcons.squareTerminal300),
  ];

  /** _subtitle：顶栏小字（工作目录与模型） */
  String _subtitle(SessionInfo s) {
    if (s.isAssistant) return _scope?.host.name ?? '';
    if (s.isAIChat)
      return [pdTr('纯 AI 多轮对话'), if (s.muted) pdTr('已关闭提醒')].join(' · ');
    final ws = _ws?.name ?? '';
    final dir = s.cwd == '.' || s.cwd.isEmpty
        ? ws
        : (ws.isEmpty ? s.cwd : '$ws/${s.cwd}');
    if (_providerFor != s.provider) {
      _providerFor = s.provider;
      _providerName = '';
      if (s.provider.isNotEmpty) {
        unawaited(
          providerName(_api, s).then((n) {
            if (mounted && _providerFor == s.provider)
              setState(() => _providerName = n);
          }),
        );
      }
    }
    return [
      dir,
      _providerName,
      s.model,
      if (s.autoApprove) pdTr('免审批'),
      if (s.muted) pdTr('已关闭提醒'),
    ].where((x) => x.isNotEmpty).join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final scope = _scope;
    final s = _session;
    final log = _log;
    if (scope == null || s == null || log == null) {
      return Scaffold(
        appBar: const PdBar(title: ''),
        body: Center(child: CircularProgressIndicator(color: c.accent)),
      );
    }
    final entries = _cachedEntries(log);
    final cmds = s.isAgent
        ? matchCommands(_input.text)
        : const <SlashCommand>[];
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (did, _) {
        if (!did) setState(() => _selecting = false);
      },
      child: Scaffold(
        appBar: _selecting
            ? PdBar(
                title: pdTr('已选择 ZX0XZ 条', [_selected.length]),
                leading: PdIconButton(
                  icon: LucideIcons.x300,
                  tooltip: pdTr('取消'),
                  onTap: () => setState(() => _selecting = false),
                ),
              )
            : PdBar(
                title: sessionTitle(s),
                subtitle: _subtitle(s),
                actions: [
                  if (s.isAssistant)
                    PdIconButton(
                      icon: LucideIcons.folderCog300,
                      tooltip: pdTr('收发目录'),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const TransferSettingsPage(),
                        ),
                      ),
                    ),
                  if (s.isAIChat)
                    PdIconButton(
                      icon: LucideIcons.sparkles300,
                      tooltip: pdTr('AI 配置'),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<bool>(
                          builder: (_) => DocumentAIPage(api: _api),
                        ),
                      ),
                    ),
                  if (s.isPreset)
                    PdIconButton(
                      icon: LucideIcons.slidersHorizontal300,
                      tooltip: pdTr('模板参数'),
                      onTap: () => showPresetSheet(
                        context,
                        s,
                        lastInput: _lastUserText(),
                      ),
                    ),
                  if (s.isAgent) ...[
                    PdIconButton(
                      icon: LucideIcons.panelRight300,
                      tooltip: pdTr('会话检查器'),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              SessionInspectorPage(sessionId: _id, ws: _ws),
                        ),
                      ),
                    ),
                    PdIconButton(
                      icon: LucideIcons.gitCompare300,
                      tooltip: pdTr('代码审查'),
                      onTap: () => _openDiff(null, const []),
                    ),
                  ],
                  PdIconButton(
                    icon: LucideIcons.globe300,
                    tooltip: pdTr('网页渲染浏览器'),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => WebBrowserPage(
                          sessionId: s.isAgent ? _id : '',
                          workspaceId: s.workspaceId,
                          cwd: s.cwd,
                        ),
                      ),
                    ),
                  ),
                  PdIconButton(
                    icon: LucideIcons.ellipsis300,
                    tooltip: pdTr('会话设置'),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            SessionSettingsPage(sessionId: _id, ws: _ws),
                      ),
                    ),
                  ),
                ],
              ),
        body: Column(
          children: [
            if (!scope.conn.online)
              _OfflineStrip(onRetry: () => scope.conn.connect()),
            Expanded(
              child: GestureDetector(
                onTap: () => _focus.unfocus(),
                child: Stack(
                  children: [
                    Builder(
                      builder: (context) {
                        var liveWaiting = false;
                        var liveProgress = false;
                        if (s.state == SessionState.running) {
                          var hasActive = false;
                          for (var wi = entries.length - 1; wi >= 0; wi--) {
                            final entry = entries[wi];
                            final it = entry.item;
                            if (it is UserItem) break;
                            if (entry.group.isNotEmpty) {
                              if (entry.group.any(
                                (g) =>
                                    (g is ThinkingItem && !g.done) ||
                                    (g is ToolItem && !g.done),
                              )) {
                                hasActive = true;
                                break;
                              }
                              liveProgress = true;
                              continue;
                            }
                            if ((it is AgentItem && it.streaming) ||
                                (it is ThinkingItem && !it.done) ||
                                (it is ToolItem && !it.done) ||
                                (it is ApprovalItem &&
                                    it.status == ApprovalStatus.pending)) {
                              hasActive = true;
                              break;
                            }
                            if (it is AgentItem ||
                                it is ThinkingItem ||
                                it is ToolItem)
                              liveProgress = true;
                          }
                          liveWaiting = !hasActive;
                        }
                        _syncWaiting(liveWaiting);
                        final liveBottomPad = (!_selecting && s.busy)
                            ? 54.0
                            : 8.0;
                        _lastLiveEntries = entries;
                        _lastLiveWaiting = liveWaiting;
                        _lastLiveProgress = liveProgress;
                        _lastBottomPad = liveBottomPad;

                        final viewEntries = _atBottom
                            ? entries
                            : (_frozenEntries ?? entries);
                        final showWaiting = _atBottom
                            ? liveWaiting
                            : _frozenWaiting;
                        final sawProgress = _atBottom
                            ? liveProgress
                            : _frozenProgress;
                        final effectiveBottomPad = _atBottom
                            ? liveBottomPad
                            : _frozenBottomPad;
                        final extra = showWaiting ? 1 : 0;
                        final histTurns = <({int entryIndex, String q, String a})>[];
                        {
                          var curQ = '';
                          var curA = '';
                          var curIdx = -1;
                          void flushTurn() {
                            if (curIdx >= 0 && curQ.trim().isNotEmpty) {
                              histTurns.add((entryIndex: curIdx, q: curQ, a: curA.replaceAll(RegExp(r'\s+'), ' ').trim()));
                            }
                          }
                          for (var hi = 0; hi < entries.length; hi++) {
                            final hit = entries[hi].item;
                            if (hit is UserItem && !_hidden.contains(hit.seq)) {
                              flushTurn();
                              curQ = hit.text;
                              curA = '';
                              curIdx = hi;
                            } else if (hit is AgentItem && curIdx >= 0) {
                              if (hit.text.trim().isNotEmpty) {
                                curA = curA.isEmpty ? hit.text : '$curA $hit.text';
                              }
                            }
                          }
                          flushTurn();
                        }
                        final listView = ListView.builder(
                          controller: _scroll,
                          reverse: true,
                          padding: EdgeInsets.fromLTRB(
                            context.style.flatAgent ? 16 : 12,
                            8,
                            context.style.flatAgent ? 16 : 12,
                            effectiveBottomPad,
                          ),
                          itemCount: viewEntries.length + 1 + extra,
                          itemBuilder: (context, i) {
                            if (showWaiting && i == 0) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 6,
                                ),
                                child: AgentRow(
                                  kind: s.kind,
                                  avatar: presetAvatarFor(
                                    s,
                                    size: PdSize.chatAvatar,
                                  ),
                                  child: WaitingBubble(
                                    label: sawProgress
                                        ? pdTr('正在继续处理…')
                                        : pdTr('正在等待响应…'),
                                  ),
                                ),
                              );
                            }
                            final idx = i - extra;
                            if (idx == viewEntries.length) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: Center(
                                  child: _loadingEarlier
                                      ? SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: c.text3,
                                          ),
                                        )
                                      : GestureDetector(
                                          onTap: log.hasMoreBefore
                                              ? () => unawaited(_loadEarlier())
                                              : null,
                                          child: Padding(
                                            padding: const EdgeInsets.all(4),
                                            child: Text(
                                              log.hasMoreBefore
                                                  ? pdTr('上滑加载更早的消息')
                                                  : (viewEntries.isEmpty &&
                                                            !showWaiting
                                                        ? pdTr('发一条消息开始吧')
                                                        : ''),
                                              style: TextStyle(
                                                fontSize: PdFont.tiny,
                                                color: c.text4,
                                              ),
                                            ),
                                          ),
                                        ),
                                ),
                              );
                            }
                            final e = viewEntries[viewEntries.length - 1 - idx];
                            return AutoScrollTag(
                              key: ValueKey('chat-item-$i'),
                              controller: _scroll,
                              index: i,
                              child: KeyedSubtree(
                              key: ValueKey(
                                '${e.item.runtimeType}:${e.item.seq}',
                              ),
                              child: _itemWidget(
                                e,
                                s,
                                live:
                                    idx == 0 && s.state == SessionState.running,
                              ),
                              ),
                            );
                          },
                        );
                        final histEntries = <FloatingHistoryEntry>[
                          for (final t in histTurns)
                            FloatingHistoryEntry(
                              title: t.q,
                              subtitle: t.a,
                              meta: '${histTurns.indexOf(t) + 1} / ${histTurns.length}',
                              active: false,
                              onTap: () {
                                final builderIndex = viewEntries.length - 1 - t.entryIndex + extra;
                                setState(() => _histOpen = false);
                                unawaited(_scroll.scrollToIndex(builderIndex, preferPosition: AutoScrollPosition.end, duration: const Duration(milliseconds: 1)));
                              },
                            ),
                        ];
                        return Stack(
                          children: [
                            listView,
                            if (histEntries.isNotEmpty)
                              FloatingEdgeFab(
                                icon: LucideIcons.history300,
                                tooltip: pdTr('AI 历史'),
                                defaultRight: false,
                                defaultTopFraction: 0.22,
                                active: _histOpen,
                                onTap: () => setState(() => _histOpen = !_histOpen),
                              ),
                            if (_histOpen && histEntries.isNotEmpty)
                              FloatingDismissBarrier(onTap: () => setState(() => _histOpen = false)),
                            if (_histOpen && histEntries.isNotEmpty)
                              FloatingHistoryOverlay(
                                onClose: () => setState(() => _histOpen = false),
                                entries: histEntries,
                              ),
                          ],
                        );
                      },
                    ),
                    if (!_selecting && s.busy)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: _BusyStrip(
                          awaiting: s.state == SessionState.awaiting,
                          onStop: _confirmInterrupt,
                        ),
                      ),
                    if ((_newCount > 0 || _hasFrozenDelta) && !_atBottom)
                      Positioned(
                        right: 12,
                        bottom: (!_selecting && s.busy) ? 56 : 12,
                        child: GestureDetector(
                          onTap: _toBottom,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: c.card,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: c.divider, width: 0.8),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x1C000000),
                                  blurRadius: 10,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.arrowDown300,
                                  size: 14,
                                  color: c.accent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  _newCount > 0
                                      ? pdTr('ZX0XZ 条新消息', [_newCount])
                                      : pdTr('回到底部'),
                                  style: TextStyle(
                                    fontSize: PdFont.time,
                                    color: c.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (_selecting)
              _SelectBar(
                enabled: _selected.isNotEmpty,
                onCopy: () => _copy(_selected),
                onForward: () => _forward(_selected),
                onSave: () => _saveMd(_selected),
                onDelete: () => _remove(_selected),
              )
            else ...[
              if (cmds.isNotEmpty)
                CommandPopup(
                  items: cmds,
                  onPick: (cmd) {
                    _input.text = '${cmd.name} ';
                    _input.selection = TextSelection.collapsed(
                      offset: _input.text.length,
                    );
                    if (cmd.name != '/compact') unawaited(_send());
                  },
                )
              else if (_skills.isNotEmpty)
                SizedBox(
                  height: 42,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                    children: [
                      for (final k in _skills) ...[
                        QuickChip(
                          label: k.name,
                          icon: LucideIcons.sparkles300,
                          trailing: LucideIcons.x300,
                          accent: true,
                          onTap: () => setState(
                            () => _skills = [
                              for (final x in _skills)
                                if (x.path != k.path) x,
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      QuickChip(
                        label: pdTr('修改'),
                        icon: LucideIcons.pencil300,
                        onTap: _pickSkills,
                      ),
                    ],
                  ),
                )
              else if (s.isPreset && _input.text.isEmpty)
                _presetChips(s)
              else if (s.isAgent && _input.text.isEmpty)
                SizedBox(
                  height: 42,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                    children: [
                      QuickChip(
                        label: pdTr('/diff 查看改动'),
                        onTap: () => _runCommand('/diff', ''),
                      ),
                      const SizedBox(width: 8),
                      QuickChip(
                        label: pdTr('/model 切换模型'),
                        onTap: () => _runCommand('/model', ''),
                      ),
                      if (supportsProvider(s)) ...[
                        const SizedBox(width: 8),
                        QuickChip(
                          label: pdTr('/skills 选用 skill'),
                          onTap: () => _runCommand('/skills', ''),
                        ),
                      ],
                    ],
                  ),
                ),
              ChatInputBar(
                controller: _input,
                focus: _focus,
                onSend: _send,
                panel: _panelItems(s),
                onPanel: _panel,
                showSlash: s.isAgent,
                quote: _quote,
                onClearQuote: () => setState(() => _quote = ''),
                onPasteImage: _pasteImage,
                onImageInserted: _imageInserted,
                attachments: [
                  for (final t in _pending)
                    (
                      name: TransferManager.displayName(t),
                      status: t.status == TaskStatus.done
                          ? ''
                          : (t.status == TaskStatus.failed
                                ? pdTr('失败')
                                : '${(t.progress * 100).round()}%'),
                      remove: () {
                        setState(() => _pending.remove(t));
                        unawaited(_scope!.transfers.cancel(t));
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /** _confirmInterrupt：打断前二次确认，防止误触中断当前执行 */
  Future<void> _confirmInterrupt() async {
    final ok = await confirm(
      context,
      title: pdTr('确认打断当前执行？'),
      message: pdTr('打断后当前正在生成的回复和工具调用会立即停止。'),
      ok: pdTr('确认打断'),
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      await _api.interrupt(_id);
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
    }
  }

  void _syncFrozenAfterAction() {
    final log = _log;
    if (!_atBottom && log != null && mounted) {
      setState(() => _frozenEntries = _snapshotEntries(_entries(log)));
    }
  }

  Future<void> _forceQueued(UserItem u) async {
    final ok = await confirm(
      context,
      title: pdTr('确认强制提交？'),
      message: pdTr('将立即打断当前正在执行的任务，并优先发送这条排队消息。'),
      ok: pdTr('强制提交'),
    );
    if (!ok || !mounted) return;
    try {
      await _api.forceQueued(_id, u.clientId);
      _syncFrozenAfterAction();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  Future<void> _editQueued(UserItem u) async {
    final next = await inputDialog(
      context,
      title: pdTr('编辑排队消息'),
      initial: u.text,
      hint: pdTr('修改等待发送的内容'),
      maxLines: 5,
    );
    if (next == null || next.trim().isEmpty || next == u.text || !mounted)
      return;
    try {
      await _api.editQueued(_id, u.clientId, next);
      _syncFrozenAfterAction();
      if (mounted) toast(context, pdTr('已更新排队内容'));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  Future<void> _cancelQueued(UserItem u) async {
    try {
      await _api.cancelQueued(_id, u.clientId);
      _syncFrozenAfterAction();
      if (mounted) toast(context, pdTr('已撤销该排队请求'));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }
}

/** _OfflineStrip：离线提示 */
class _OfflineStrip extends StatelessWidget {
  const _OfflineStrip({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Container(
      decoration: BoxDecoration(
        color: c.warnBg,
        border: Border(
          bottom: BorderSide(
            color: c.warnBorder.withValues(alpha: 0.6),
            width: 0.6,
          ),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onRetry,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: PdSize.gutter,
              vertical: 8,
            ),
            child: Row(
              children: [
                Icon(LucideIcons.wifiOff300, size: 15, color: c.warnText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    pdTr('电脑不在线，重连后自动补齐消息'),
                    style: TextStyle(fontSize: PdFont.time, color: c.warnText),
                  ),
                ),
                Text(
                  pdTr('重试'),
                  style: TextStyle(
                    fontSize: PdFont.time,
                    fontWeight: FontWeight.w500,
                    color: c.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BusyStrip extends StatelessWidget {
  const _BusyStrip({required this.awaiting, required this.onStop});

  final bool awaiting;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(top: BorderSide(color: c.divider, width: 0.5)),
      ),
      child: Row(
        children: [
          if (awaiting)
            Icon(LucideIcons.shieldAlert300, size: 15, color: c.danger)
          else
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: c.accent,
              ),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              awaiting ? pdTr('等待你确认') : pdTr('正在执行…'),
              style: TextStyle(
                fontSize: PdFont.summary,
                color: awaiting ? c.danger : c.text2,
              ),
            ),
          ),
          OutlinedButton.icon(
            onPressed: onStop,
            style: OutlinedButton.styleFrom(
              foregroundColor: c.danger,
              backgroundColor: c.danger.withValues(alpha: 0.08),
              side: BorderSide(color: c.danger.withValues(alpha: 0.35)),
              minimumSize: const Size(80, 34),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(17),
              ),
            ),
            icon: const Icon(LucideIcons.circleStop300, size: 16),
            label: Text(
              pdTr('打断'),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/** _SelectBar：多选操作栏 */
class _SelectBar extends StatelessWidget {
  const _SelectBar({
    required this.enabled,
    required this.onCopy,
    required this.onForward,
    required this.onSave,
    required this.onDelete,
  });

  final bool enabled;
  final VoidCallback onCopy;
  final VoidCallback onForward;
  final VoidCallback onSave;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    Widget btn(
      IconData i,
      String label,
      VoidCallback f, {
      bool danger = false,
    }) => Expanded(
      child: InkWell(
        onTap: enabled ? f : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Icon(
                i,
                size: 22,
                color: !enabled ? c.text4 : (danger ? c.danger : c.text2),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  fontSize: PdFont.tiny,
                  color: !enabled ? c.text4 : c.text3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: c.bar,
        border: Border(
          top: BorderSide(color: c.divider, width: PdSize.divider),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            btn(LucideIcons.copy300, pdTr('复制'), onCopy),
            btn(LucideIcons.forward300, pdTr('转发'), onForward),
            btn(LucideIcons.fileDown300, pdTr('存为 md'), onSave),
            btn(LucideIcons.trash2300, pdTr('删除'), onDelete, danger: true),
          ],
        ),
      ),
    );
  }
}

/**
 * _PhrasesSheet：快捷短语
 */
class _PhrasesSheet extends StatefulWidget {
  const _PhrasesSheet({
    required this.phrases,
    required this.current,
    required this.onAdd,
    required this.onRemove,
  });

  final List<String> phrases;
  final String current;
  final Future<List<String>> Function(String) onAdd;
  final Future<List<String>> Function(String) onRemove;

  @override
  State<_PhrasesSheet> createState() => _PhrasesSheetState();
}

class _PhrasesSheetState extends State<_PhrasesSheet> {
  late List<String> _list = widget.phrases;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      pdTr('快捷短语'),
                      style: TextStyle(
                        fontSize: PdFont.listTitle,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final p = await inputDialog(
                        context,
                        title: pdTr('添加快捷短语'),
                        initial: widget.current,
                        maxLines: 4,
                        ok: pdTr('添加'),
                      );
                      if (p == null || p.trim().isEmpty) return;
                      final l = await widget.onAdd(p.trim());
                      if (mounted) setState(() => _list = l);
                    },
                    icon: const Icon(LucideIcons.plus300, size: 18),
                    label: Text(pdTr('添加')),
                  ),
                ],
              ),
            ),
            if (_list.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  pdTr('保存常用的提示词，点一下就能发送'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: c.text3, fontSize: 14),
                ),
              ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _list.length,
                separatorBuilder: (_, _) => const InsetDivider(),
                itemBuilder: (_, i) => PdCell(
                  title: _list[i],
                  arrow: false,
                  onTap: () => Navigator.pop(context, _list[i]),
                  trailing: PdIconButton(
                    icon: LucideIcons.trash2300,
                    tooltip: pdTr('删除'),
                    size: 18,
                    color: c.text3,
                    onTap: () async {
                      final phrase = _list[i];
                      if (!await confirm(
                            context,
                            title: pdTr('删除快捷短语？'),
                            message: phrase,
                            ok: pdTr('删除'),
                            danger: true,
                          ) ||
                          !mounted)
                        return;
                      final l = await widget.onRemove(phrase);
                      if (mounted) setState(() => _list = l);
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
