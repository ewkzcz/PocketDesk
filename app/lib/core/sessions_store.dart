/**
 * 会话仓库：会话列表、未读、置顶、手机端删除、聊天记录的缓存与补拉，实时事件分发到对应会话。
 */
library;

import '../l10n/app_locale.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/chat.dart';
import '../data/local_db.dart';
import '../data/models.dart';
import '../net/api.dart';
import 'app_log.dart';
import 'safe_notifier.dart';

/** SessionsStore：一台电脑的会话数据 */
class SessionsStore extends ChangeNotifier with SafeNotifier {
  SessionsStore({required this.db, required this.hostId, required this.api});

  final LocalDb db;
  final String hostId;

  /** 取当前接口客户端（连接切换地址后会变化） */
  final PdApi Function() api;

  List<DocumentPin> documentPins = const [];
  Map<String, Workspace> workspaces = const {};

  bool isDocumentPinned(String id, String path) =>
      documentPins.any((pin) => pin.workspaceId == id && pin.path == path);

  Future<void> refreshDocumentPins() async {
    try {
      final data = await api().json('GET', '/api/document-pins');
      documentPins = Json.list(data)
          .map((e) => DocumentPin.fromJson(Json.map(e)))
          .toList();
      if (documentPins.any((pin) => !workspaces.containsKey(pin.workspaceId))) {
        await refreshWorkspaces();
      }
      notifyListeners();
    } on ApiException {
      // 旧版电脑端没有置顶文件接口。
    }
  }

  /** syncWorkspaces：同步工作区缓存，避免页面各自拉取后与消息页不一致 */
  void syncWorkspaces(List<Workspace> list) {
    final next = {for (final ws in list) ws.id: ws};
    if (next.length == workspaces.length &&
        next.entries.every(
          (e) =>
              workspaces[e.key]?.name == e.value.name &&
              workspaces[e.key]?.rootPath == e.value.rootPath &&
              workspaces[e.key]?.readOnly == e.value.readOnly &&
              workspaces[e.key]?.isDefault == e.value.isDefault,
        )) {
      return;
    }
    workspaces = next;
    notifyListeners();
  }

  Future<void> refreshWorkspaces() async {
    try {
      workspaces = {for (final ws in await api().workspaces()) ws.id: ws};
      notifyListeners();
    } on ApiException {
      // 离线时继续展示上一次读取的工作区名称。
    }
  }

  Future<void> setDocumentPin(
    String id,
    String path,
    bool pinned, {
    bool isDir = false,
  }) async {
    await api().json(
      'PUT',
      '/api/ws/${Uri.encodeComponent(id)}/document-pin',
      query: {'path': path},
      body: {'pinned': pinned, 'isDir': isDir},
    );
    await refreshDocumentPins();
  }

  List<SessionInfo> _all = [];
  Set<String> _hidden = {};
  Map<String, int> _unread = {};
  final Map<String, ChatLog> _logs = {};
  final Map<String, int> _cursors = {};

  /** 各会话已计入摘要与未读的最大序号 */
  final Map<String, int> _seen = {};

  /** 正在补拉的会话，以及补拉期间又发现缺口、需要再拉一次的会话 */
  final Set<String> _catching = {};
  final Set<String> _catchAgain = {};
  final Map<String, List<PdEvent>> _pendingCache = {};
  Timer? _flush;
  Timer? _notifyTimer;
  String? viewing;

  /** onRead：会话标为已读时回调（清除系统通知） */
  void Function(String id)? onRead;
  bool loaded = false;
  String query = '';

  /**
   * init：读取手机上删除的会话、未读数与缓存游标
   */
  Future<void> init() async {
    _hidden = await db.hiddenSessions(hostId);
    _unread = await db.unreadCounts(hostId);
    _cursors.addAll(await db.lastSeqs(hostId));
    _seen.addAll(_cursors);
  }

  /** sessions：可见会话（置顶优先、按更新时间倒序，支持搜索） */
  List<SessionInfo> get sessions {
    final q = query.trim().toLowerCase();
    final list = _all.where((s) => !_hidden.contains(s.id)).where((s) {
      if (q.isEmpty) return true;
      if (s.title.toLowerCase().contains(q) ||
          s.preview.toLowerCase().contains(q))
        return true;
      if ([
        workspaces[s.workspaceId]?.name ?? '',
        s.cwd,
      ].join(' ').toLowerCase().contains(q))
        return true;
      final log = _logs[s.id];
      if (log == null) return false;
      return log.items.any(
        (it) => switch (it) {
          final UserItem u => u.text.toLowerCase().contains(q),
          final AgentItem a => a.text.toLowerCase().contains(q),
          _ => false,
        },
      );
    }).toList();
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  /** byId：取会话 */
  SessionInfo? byId(String id) => _all.where((s) => s.id == id).firstOrNull;

  /** unread：未读数 */
  int unread(String id) => _unread[id] ?? 0;

  /** totalUnread：全部未读（底部 Tab 角标） */
  int get totalUnread => sessions.fold(0, (s, x) => s + unread(x.id));

  /** cursors：各会话最后收到的序号，连接时发给电脑补发 */
  Map<String, int> cursors() =>
      Map.of(_cursors)..removeWhere((k, _) => _hidden.contains(k));

  /**
   * refresh：从电脑拉取会话列表
   */
  Future<void> refresh() async {
    unawaited(refreshWorkspaces());
    unawaited(refreshDocumentPins());
    final list = await api().sessions();
    _all = list;
    loaded = true;
    // 升级前只在本机删除的会话同步到电脑，电脑和手机一起隐藏
    for (final id in _hidden.where((id) => list.any((s) => s.id == id))) {
      unawaited(api().hideSession(id).catchError(_logDb));
    }
    for (final s in list) {
      unawaited(db.saveSessionCache(hostId, s).catchError(_logDb));
      // 已打开的会话落后时立即补齐（落后太多只取最近一段，否则增量补拉）
      final log = _logs[s.id];
      if (log != null) {
        if (s.lastSeq - log.lastSeq > _gapLimit) {
          unawaited(_resync(s.id, s.lastSeq));
        } else if (s.lastSeq > log.lastSeq) {
          unawaited(catchUp(s.id));
        }
      }
    }
    notifyListeners();
  }

  /** _resync：用最近 200 条替换已打开会话的聊天记录 */
  Future<void> _resync(String id, int remote) async {
    try {
      final recent = await api().events(id, before: remote + 1, limit: 200);
      _logs[id]?.reset(recent);
      if (recent.isNotEmpty) _cursors[id] = recent.last.seq;
      await db.clearEvents(hostId, id);
      await db.cacheEvents(hostId, id, recent);
      notifyListeners();
    } catch (e) {
      _logDb(e);
    }
  }

  /** upsert：新建或更新一个会话 */
  void upsert(SessionInfo s) {
    if (s.hidden) return;
    final wasHidden = _hidden.remove(s.id);
    final i = _all.indexWhere((x) => x.id == s.id);
    if (i >= 0) {
      _all[i] = s;
    } else {
      _all.add(s);
    }
    if (wasHidden) unawaited(db.unhideSession(hostId, s.id).catchError(_logDb));
    notifyListeners();
  }

  /** 缓存落后超过这么多条时，只取最近一段，不从头补拉 */
  static const _gapLimit = 1000;

  /**
   * log：取会话的聊天记录，首次打开时先读缓存再向电脑补拉缺失部分
   *
   * 处理流程：
   * 1、已加载直接返回
   * 2、读取本地缓存
   * 3、没有缓存或缓存落后太多时，只取最近 200 条（更早的上滑时再加载），避免一次拉取全部历史
   * 4、从最后序号起分页补拉，写入缓存
   */
  /** _refreshExisting：已打开的会话落后或为空时补拉，页面重新进入/回到前台也会走这里 */
  Future<void> _refreshExisting(String id, ChatLog log) async {
    final remote = byId(id)?.lastSeq ?? 0;
    if (log.items.isNotEmpty && remote <= log.lastSeq) return;
    if (log.items.isEmpty || remote - log.lastSeq > _gapLimit) {
      await _resync(id, remote);
    } else if (remote > log.lastSeq) {
      await catchUp(id);
    }
  }

  Future<ChatLog> log(String id) async {
    // 1、已加载：如果缓存为空或落后，先自愈一次，避免离开一段时间回来一直停在旧页
    final existing = _logs[id];
    if (existing != null) {
      await _refreshExisting(id, existing);
      return existing;
    }
    var log = ChatLog(id);
    _logs[id] = log;
    // 2、缓存
    for (final e in await db.cachedEvents(hostId, id)) {
      log.apply(e);
    }
    // 3、最近一段
    final remote = byId(id)?.lastSeq ?? 0;
    if (remote - log.lastSeq > _gapLimit ||
        (log.lastSeq == 0 && remote > 200)) {
      try {
        final recent = await api().events(id, before: remote + 1, limit: 200);
        log = ChatLog(id)..prepend(recent);
        _logs[id] = log;
        // 旧缓存与最近一段不连续，丢弃后只缓存最近一段
        await db.clearEvents(hostId, id).catchError(_logDb);
        await db.cacheEvents(hostId, id, recent).catchError(_logDb);
      } on ApiException {
        // 离线时先展示缓存
      }
    }
    // 4、补拉
    await catchUp(id);
    return log;
  }

  /**
   * catchUp：补拉某会话 lastSeq 之后的事件
   *
   * 处理流程：
   * 1、同一会话同时只补拉一次，期间再次请求的在结束后重拉
   * 2、分页拉取并按序号合并，写入缓存
   */
  Future<void> catchUp(String id) async {
    final log = _logs[id];
    if (log == null) return;
    // 1、合并并发请求
    if (!_catching.add(id)) {
      _catchAgain.add(id);
      return;
    }
    try {
      do {
        _catchAgain.remove(id);
        // 2、分页拉取
        while (true) {
          final evs = await api().events(id, after: log.lastSeq, limit: 500);
          for (final e in evs) {
            log.apply(e);
          }
          _cursors[id] = log.lastSeq;
          if (log.lastSeq > (_seen[id] ?? 0)) _seen[id] = log.lastSeq;
          await db.cacheEvents(hostId, id, evs).catchError(_logDb);
          if (evs.length < 500) break;
        }
      } while (_catchAgain.contains(id));
      notifyListeners();
    } on ApiException {
      // 离线时先展示缓存，重连就绪后会再次补拉
      notifyListeners();
    } finally {
      _catching.remove(id);
    }
  }

  /** loadEarlier：上滑加载更早的 200 条 */
  Future<bool> loadEarlier(String id) async {
    final log = _logs[id];
    if (log == null || !log.hasMoreBefore) return false;
    final evs = await api().events(id, before: log.firstSeq, limit: 200);
    if (evs.isEmpty) {
      log.firstSeq = 1;
      return false;
    }
    log.prepend(evs);
    // 上滑加载过的更早消息也写入本地缓存，下次打开或离线时不用重新拉取
    await db.cacheEvents(hostId, id, evs).catchError(_logDb);
    notifyListeners();
    return true;
  }

  /** loaded：已加载的聊天记录（不触发加载） */
  ChatLog? loadedLog(String id) => _logs[id];

  /**
   * onEvent：处理实时事件
   *
   * 处理流程：
   * 1、全局事件：会话新建、更新、终端摘要变化；重连就绪后刷新列表并补齐已打开的会话
   * 2、会话事件：按序号去重；已打开的会话出现序号缺口时向电脑补拉（含本条），不直接拼接；
   *    未打开的会话只在序号连续时写入缓存并推进游标，有缺口时留到打开时补拉
   * 3、更新列表摘要与状态；不在该会话界面时累加未读（按已处理的最大序号去重），删除过的会话收到新消息时重新显示
   * 4、批量写入缓存
   */
  void onEvent(PdEvent e) {
    // 1、全局事件
    if (e.session.isEmpty) {
      switch (e.type) {
        case 'document.pins':
          unawaited(refreshDocumentPins());
        case 'session.created' || 'session.updated':
          upsert(SessionInfo.fromJson(e.data));
        case 'session.hidden':
          final sid = Json.str(e.data['id']);
          if (sid.isNotEmpty) {
            _hidden.add(sid);
            _logs.remove(sid);
            _cursors.remove(sid);
            _unread.remove(sid);
            _seen.remove(sid);
            notifyListeners();
            unawaited(db.hideSession(hostId, sid).catchError(_logDb));
          }
        case 'session.events_deleted':
          final sid = Json.str(e.data['session']);
          final raw = e.data['seqs'];
          final seqs = raw is List
              ? raw.map((x) => (x as num).toInt()).toSet()
              : <int>{};
          if (sid.isNotEmpty && seqs.isNotEmpty) {
            if (_logs[sid]?.removeSeqs(seqs) ?? false) notifyListeners();
            unawaited(db.deleteEvents(hostId, sid, seqs).catchError(_logDb));
          }
        case 'session.preview':
          _patch(
            Json.str(e.data['session']),
            (s) => s.copyWith(preview: Json.str(e.data['preview'])),
          );
        case 'ready':
          unawaited(refresh().catchError((Object _) {}));
          for (final id in _logs.keys.toList()) {
            unawaited(catchUp(id));
          }
      }
      return;
    }
    // 2、去重与缺口
    final id = e.session;
    // 已删除的会话不再处理后续消息，避免重新出现或累计未读
    if (_hidden.contains(id)) return;
    if (e.type == 'history.cleared') {
      if (e.seq <= (_seen[id] ?? 0)) return;
      _pendingCache.remove(id);
      _cursors[id] = e.seq;
      _unread.remove(id);
      unawaited(db.setUnread(hostId, id, 0).catchError(_logDb));
      unawaited(db.cacheEvents(hostId, id, [e]).catchError(_logDb));
    }
    final log = _logs[id];
    var cache = false;
    if (log != null) {
      if (e.seq <= log.lastSeq) return;
      if (e.type != 'history.cleared' &&
          log.lastSeq > 0 &&
          e.seq > log.lastSeq + 1) {
        unawaited(catchUp(id));
      } else {
        log.apply(e);
        _cursors[id] = log.lastSeq;
        cache = true;
      }
    } else {
      final cursor = _cursors[id] ?? 0;
      if (cursor == 0 || e.seq == cursor + 1) {
        _cursors[id] = e.seq;
        cache = true;
      }
    }
    // 3、摘要与未读（同一序号只处理一次，重连补发不会重复计数）
    if (e.seq <= (_seen[id] ?? 0)) {
      if (cache) _queueCache(e);
      return;
    }
    _seen[id] = e.seq;
    final known = byId(id) != null;
    _patch(id, (s) => _summarize(s, e));
    if (!known) unawaited(refresh().catchError((Object _) {}));
    if (viewing != id && _countsUnread(e)) {
      _unread[id] = unread(id) + 1;
      unawaited(db.setUnread(hostId, id, _unread[id]!).catchError(_logDb));
    }
    // 4、缓存（终止/状态/清除事件立即落盘，流式增量短延迟合并写入，确保切换或崩溃后可完整恢复）
    if (cache) _queueCache(e);
    final critical = switch (e.type) {
      'msg.delta' || 'thinking' || 'tool.start' || 'tool.update' || 'tool.end' || 'usage' => false,
      _ => true,
    };
    if (critical) {
      _notifyTimer?.cancel();
      _notifyTimer = null;
      notifyListeners();
    } else {
      _notifySoon();
    }
  }

  /** _notifySoon：流式增量合并通知，避免每个 token 都重绘会话列表与聊天页 */
  void _notifySoon() {
    if (_notifyTimer != null) return;
    _notifyTimer = Timer(const Duration(milliseconds: 50), () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  /** _queueCache：事件加入待写缓存；终止/状态变化事件立即落盘，其余 500 毫秒批量写入 */
  void _queueCache(PdEvent e) {
    (_pendingCache[e.session] ??= []).add(e);
    final immediate = switch (e.type) {
      'msg.done' || 'state' || 'error' || 'diff.summary' || 'history.cleared' || 'relay.file' => true,
      _ => false,
    };
    if (immediate) {
      _flush?.cancel();
      _flush = null;
      unawaited(_flushCache());
      return;
    }
    _flush ??= Timer(const Duration(milliseconds: 500), _flushCache);
  }

  /** _logDb：本地缓存写入失败只记录日志，不影响界面 */
  static void _logDb(Object e) => AppLog.w('db', '缓存写入失败：$e');

  /** _flushCache：批量写缓存，避免流式片段逐条写库 */
  Future<void> _flushCache() async {
    _flush = null;
    final pending = Map.of(_pendingCache);
    _pendingCache.clear();
    for (final entry in pending.entries) {
      await db.cacheEvents(hostId, entry.key, entry.value).catchError(_logDb);
    }
  }

  /** _countsUnread：哪些事件算作新消息 */
  static bool _countsUnread(PdEvent e) => switch (e.type) {
    'msg.done' || 'msg.host' || 'msg.peer' || 'relay.file' || 'approval.request' || 'error' => true,
    'file' => Json.str(e.data['direction']) == 'down',
    _ => false,
  };

  /** _summarize：根据事件更新列表中的状态与摘要（与电脑端规则一致） */
  static SessionInfo _summarize(SessionInfo s, PdEvent e) {
    final d = e.data;
    final at = e.createdAt > 0
        ? e.createdAt
        : DateTime.now().millisecondsSinceEpoch;
    String one(String t, int n) {
      final flat = t.replaceAll(RegExp(r'\s+'), ' ').trim();
      return flat.length > n ? '${flat.substring(0, n)}…' : flat;
    }

    return switch (e.type) {
      'history.cleared' => s.copyWith(
        preview: '',
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'state' => s.copyWith(
        state: Json.str(d['state']),
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'msg.user' => s.copyWith(
        preview: '你：${one(Json.str(d['text']), 60)}',
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'msg.host' => s.copyWith(
        preview: '电脑：${one(Json.str(d['text']), 60)}',
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'msg.done' => s.copyWith(
        preview: one(Json.str(d['text']), 60),
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'approval.request' => s.copyWith(
        preview: '待确认：${one(Json.str(d['summary']), 50)}',
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'error' => s.copyWith(
        preview: '出错：${one(pdError(Json.str(d['message'])), 50)}',
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'msg.peer' => s.copyWith(
        preview: '${Json.str(d['from'])}：${one(Json.str(d['text']), 50)}',
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'relay.file' => s.copyWith(
        preview: _filePreview(Json.str(d['name']), Json.str(d['mime'])),
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'diff.summary' => s.copyWith(
        preview: pdTr('已完成：改动了 ZX0XZ 个文件', [Json.list(d['files']).length]),
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'file' => s.copyWith(
        preview: _filePreview(Json.str(d['name']), Json.str(d['mime'])),
        updatedAt: at,
        lastSeq: e.seq,
      ),
      'session.model' => s.copyWith(
        model: Json.str(d['model']),
        lastSeq: e.seq,
      ),
      _ => s.copyWith(lastSeq: e.seq),
    };
  }

  /** _filePreview：文件消息摘要 */
  static String _filePreview(String name, String mime) {
    final lower = name.toLowerCase();
    final img =
        mime.startsWith('image/') ||
        ['.png', '.jpg', '.jpeg', '.gif', '.webp', '.heic'].any(lower.endsWith);
    return img ? '[图片] $name' : '[文件] $name';
  }

  /** _patch：修改列表中的会话 */
  void _patch(String id, SessionInfo Function(SessionInfo) fn) {
    final i = _all.indexWhere((x) => x.id == id);
    if (i >= 0) _all[i] = fn(_all[i]);
  }

  /** markRead：标为已读 */
  Future<void> markRead(String id) async {
    onRead?.call(id);
    if (unread(id) == 0) return;
    _unread[id] = 0;
    notifyListeners();
    await db.setUnread(hostId, id, 0);
  }

  /** markUnread：标为未读（左滑菜单） */
  Future<void> markUnread(String id) async {
    _unread[id] = 1;
    notifyListeners();
    await db.setUnread(hostId, id, 1);
  }

  /** togglePin：置顶或取消置顶 */
  Future<void> togglePin(String id) async {
    final s = byId(id);
    if (s == null) return;
    _patch(id, (x) => x.copyWith(pinned: !s.pinned));
    notifyListeners();
    try {
      upsert(await api().patchSession(id, pinned: !s.pinned));
    } on ApiException {
      _patch(id, (x) => x.copyWith(pinned: s.pinned));
      notifyListeners();
      rethrow;
    }
  }

  /** clearAssistantHistory：清空传输历史 */
  Future<void> clearAssistantHistory() async {
    final event = await api().json('DELETE', '/api/assistant/events');
    onEvent(PdEvent.fromJson(Json.map(event)));
  }

  /** hide：删除会话记录（电脑和手机同步隐藏，底层 Agent 对话保留） */
  Future<void> hide(String id) async {
    await api().hideSession(id);
    _hidden.add(id);
    _logs.remove(id);
    _cursors.remove(id);
    _unread.remove(id);
    _seen.remove(id);
    notifyListeners();
    await db.hideSession(hostId, id);
  }

  /** showAssistant：重新显示删除过的文件传输助手并返回它；会话列表还没读到时先读一次，读不到返回空 */
  Future<SessionInfo?> showAssistant() async {
    if (!_all.any((s) => s.isAssistant)) {
      try {
        await refresh();
      } catch (_) {
        return null;
      }
    }
    var s = _all.where((x) => x.isAssistant).firstOrNull;
    if (s == null || _hidden.contains(s.id)) {
      try {
        s = await api().unhideSession('assistant');
        upsert(s);
      } catch (_) {
        // 电脑不在线时保持原状
      }
    }
    final found = s;
    if (found == null) return null;
    if (_hidden.remove(found.id)) {
      notifyListeners();
      await db.unhideSession(hostId, found.id);
    }
    return found;
  }

  /** open / close：进入或离开聊天界面，进入时清空未读 */
  void open(String id) {
    viewing = id;
    unawaited(markRead(id));
  }

  /** close：离开聊天界面 */
  void close(String id) {
    if (viewing == id) viewing = null;
  }

  @override
  void dispose() {
    _notifyTimer?.cancel();
    _flush?.cancel();
    unawaited(_flushCache());
    super.dispose();
  }
}
