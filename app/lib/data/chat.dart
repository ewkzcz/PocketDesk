/**
 * 聊天记录模型：把会话事件按序号归并为气泡、工具卡片、审批卡片、改动卡片、系统提示与文件消息。
 */
library;

import '../l10n/app_locale.dart';

import 'models.dart';

/** ChatItem：聊天中的一项 */
sealed class ChatItem {
  ChatItem(this.seq, this.at) : seqs = {seq};

  /** 产生此项的第一个事件序号 */
  final int seq;

  /** seqs：归并成此项的全部事件序号 */
  final Set<int> seqs;

  /** 事件时间（毫秒） */
  final int at;
}

/** UserItem：我发出的消息 */
class UserItem extends ChatItem {
  UserItem(super.seq, super.at, {required this.text, this.attachments = const [], this.queued = false, this.cancelled = false, this.clientId = '', this.fileName = '', this.skills = const []});

  String text;
  final List<String> attachments;
  bool queued;
  bool cancelled;
  final String clientId;
  final String fileName;

  /** skills：这条消息使用的 skill */
  final List<String> skills;
}

/** AgentItem：Agent 的回复文本 */
class AgentItem extends ChatItem {
  AgentItem(super.seq, super.at, {required this.id, required this.text, this.streaming = true});

  final String id;
  String text;
  bool streaming;
}

/** ThinkingItem：思考过程，默认折叠 */
class ThinkingItem extends ChatItem {
  ThinkingItem(super.seq, super.at, {required this.id, this.text = ''});

  final String id;
  String text;
  bool done = false;
}

/** ToolItem：工具调用卡片 */
class ToolItem extends ChatItem {
  ToolItem(super.seq, super.at, {required this.id, required this.name, required this.kind, required this.summary, this.input = const {}});

  final String id;
  String name;
  String kind;
  String summary;
  Map<String, dynamic> input;
  String output = '';
  bool isError = false;
  bool done = false;
}

/** 审批状态 */
abstract final class ApprovalStatus {
  static const pending = 'pending';
  static const allowed = 'allowed';
  static const denied = 'denied';
  static const expired = 'expired';
}

/** ApprovalItem：审批卡片 */
class ApprovalItem extends ChatItem {
  ApprovalItem(super.seq, super.at, {required this.id, required this.tool, required this.kind, required this.summary, this.input = const {}, this.expiresAt = 0});

  final String id;
  final String tool;
  final String kind;
  final String summary;
  final Map<String, dynamic> input;
  final int expiresAt;
  String status = ApprovalStatus.pending;
  bool always = false;
}

/** DiffItem：本轮改动卡片 */
class DiffItem extends ChatItem {
  DiffItem(super.seq, super.at, {required this.files, required this.git});

  final List<FileChange> files;
  final bool git;
}

/** SystemItem：灰色居中的系统提示，出错时为红色并可重试 */
class SystemItem extends ChatItem {
  SystemItem(super.seq, super.at, {required this.text, this.error = false, this.retryable = false});

  final String text;
  final bool error;
  final bool retryable;
}

/** FileItem：文件消息（文件传输助手，本机与跨电脑同步统一格式） */
class FileItem extends ChatItem {
  FileItem(
    super.seq,
    super.at, {
    required this.up,
    required this.name,
    required this.size,
    this.relPath = '',
    this.path = '',
    this.outboxId = '',
    this.relayId = '',
    this.relayStatus = '',
    this.from = '',
    this.mime = '',
    this.sha256 = '',
  });

  final bool up;
  final String name;
  int size;
  final String relPath;

  /** path：文件在电脑上的完整路径（手机发出的与电脑发来的都在电脑收件目录的日期文件夹） */
  String path;
  String outboxId;
  final String relayId;
  String relayStatus;
  final String from;
  final String mime;
  String sha256;
}

/** Usage：累计用量 */
class Usage {
  int inputTokens = 0;
  int outputTokens = 0;
  double costUsd = 0;
  int turns = 0;
}

/**
 * ChatLog：一个会话的聊天记录，按序号幂等地合并事件
 */
class ChatLog {
  ChatLog(this.sessionId);

  final String sessionId;
  final List<ChatItem> items = [];
  final Map<String, ChatItem> _byKey = {};
  final Usage usage = Usage();
  int lastSeq = 0;
  int firstSeq = 0;
  int clearedThrough = 0;
  int lastDiffSeq = 0;
  String state = SessionState.idle;
  String model = '';

  /**
   * apply：合并一条事件，返回是否产生了变化
   *
   * 处理流程：
   * 1、丢弃已处理过的序号
   * 2、按事件类型新增或更新聊天项
   * 3、记录首尾序号
   */
  bool apply(PdEvent e) {
    // 1、去重
    if (e.seq <= lastSeq && e.seq != 0) return false;
    // 2、归并
    if (e.type == 'history.cleared') {
      reset(const []);
      clearedThrough = e.seq;
    } else {
      _merge(e, append: true);
    }
    // 3、序号
    if (e.type == 'diff.summary') lastDiffSeq = e.seq;
    if (e.seq > 0) {
      lastSeq = e.seq;
      if (firstSeq == 0) firstSeq = e.seq;
    }
    return true;
  }

  /**
   * prepend：上滑加载更早的事件（按升序传入），插入到最前面
   */
  void prepend(List<PdEvent> older) {
    final marker = older.where((e) => e.type == 'history.cleared').lastOrNull;
    if (marker != null && marker.seq > clearedThrough) clearedThrough = marker.seq;
    final fresh = older.where((e) => e.seq >= clearedThrough && (firstSeq == 0 || e.seq < firstSeq)).toList();
    if (fresh.isEmpty) return;
    final rebuilt = ChatLog(sessionId);
    for (final e in fresh) {
      rebuilt._merge(e, append: true);
    }
    items.insertAll(0, rebuilt.items);
    rebuilt._byKey.forEach((k, v) => _byKey.putIfAbsent(k, () => v));
    if (rebuilt.lastDiffSeq > lastDiffSeq) lastDiffSeq = rebuilt.lastDiffSeq;
    firstSeq = fresh.first.seq;
    if (lastSeq == 0) lastSeq = fresh.last.seq;
  }

  /**
   * reset：用最近一段事件替换全部内容（与电脑相差太多、改为只取最近一段时），保持对象不变以便界面继续引用
   */
  void reset(List<PdEvent> recent) {
    items.clear();
    _byKey.clear();
    usage
      ..inputTokens = 0
      ..outputTokens = 0
      ..costUsd = 0
      ..turns = 0;
    lastSeq = 0;
    firstSeq = 0;
    lastDiffSeq = 0;
    prepend(recent);
  }

  /** removeSeqs：移除其他设备删除的消息（含归并到同一气泡里的事件序号） */
  bool removeSeqs(Iterable<int> seqs) {
    final removed = seqs.toSet();
    if (removed.isEmpty) return false;
    final before = items.length;
    items.removeWhere((it) => it.seqs.any(removed.contains));
    if (items.length == before) return false;
    _byKey.removeWhere((_, it) => !items.contains(it));
    return true;
  }

  /** hasMoreBefore：是否还有更早的事件可以加载 */
  bool get hasMoreBefore => firstSeq > 1 && firstSeq > clearedThrough;

  /** pendingApprovals：未处理的审批数 */
  int get pendingApprovals => items.whereType<ApprovalItem>().where((a) => a.status == ApprovalStatus.pending).length;

  /** _findMatchingDownloadFile：按文件名、内容哈希和大小查找已存在的发往手机文件条目，避免多台电脑重复推同一文件 */
  FileItem? _findMatchingDownloadFile({required String name, required String sha256, required int size}) {
    if (name.isEmpty || sha256.isEmpty) return null;
    final targetSha = sha256.toLowerCase();
    for (final it in items.reversed) {
      if (it is! FileItem || it.up) continue;
      if (it.name != name) continue;
      if (it.sha256.isEmpty || it.sha256.toLowerCase() != targetSha) continue;
      if (size > 0 && it.size > 0 && it.size != size) continue;
      return it;
    }
    return null;
  }

  /** _merge：按类型合并 */
  void _merge(PdEvent e, {required bool append}) {
    final d = e.data;
    String str(String k) => Json.str(d[k]);
    void add(String? key, ChatItem it) {
      it.seqs.add(e.seq);
      items.add(it);
      if (key != null) _byKey[key] = it;
    }

    void touch(ChatItem? it) {
      it?.seqs.add(e.seq);
    }

    void closeDangling() {
      for (final e in _byKey.entries) {
        final v = e.value;
        if (v is AgentItem && v.streaming) v.streaming = false;
        if (v is ThinkingItem && !v.done) v.done = true;
        if (v is ToolItem && !v.done) v.done = true;
      }
    }

    switch (e.type) {
      case 'state':
        state = str('state');
        if (state != SessionState.running) closeDangling();
      case 'session.model':
        model = str('model');
      case 'msg.user':
        // 新一轮开始：之前的回复与思考不再续写（有的 Agent 重启后编号从头开始，避免新回复并进旧气泡）
        if (!Json.boolean(d['queued'])) _byKey.removeWhere((k, _) => k.startsWith('m:') || k.startsWith('t:'));
        final f = Json.map(d['file']);
        add(null, UserItem(e.seq, e.createdAt,
            text: str('text'),
            attachments: Json.list(d['attachments']).map((x) => x.toString()).toList(),
            queued: Json.boolean(d['queued']),
            clientId: str('clientId'),
            fileName: Json.str(f['name']),
            skills: Json.list(d['skills']).map((x) => x.toString()).toList()));
      case 'msg.host':
        add(null, AgentItem(e.seq, e.createdAt, id: 'host-${e.seq}', text: str('text'), streaming: false));
      case 'msg.delta':
        final key = 'm:${str('id')}';
        final cur = _byKey[key];
        if (cur is AgentItem) {
          cur.text += str('text');
          touch(cur);
        } else {
          add(key, AgentItem(e.seq, e.createdAt, id: str('id'), text: str('text')));
        }
      case 'msg.done':
        final key = 'm:${str('id')}';
        final cur = _byKey[key];
        if (cur is AgentItem) {
          cur.text = str('text');
          cur.streaming = false;
          touch(cur);
        } else {
          add(key, AgentItem(e.seq, e.createdAt, id: str('id'), text: str('text'), streaming: false));
        }
      case 'thinking':
        final key = 't:${str('id')}';
        var cur = _byKey[key];
        if (cur is! ThinkingItem) {
          if (Json.boolean(d['done']) && str('text').isEmpty) break;
          cur = ThinkingItem(e.seq, e.createdAt, id: str('id'));
          add(key, cur);
        }
        final t = cur;
        touch(t);
        if (Json.boolean(d['delta'])) {
          t.text += str('text');
        } else if (str('text').isNotEmpty) {
          t.text = str('text');
        }
        if (Json.boolean(d['done'])) t.done = true;
      case 'tool.start':
        final tid = str('id');
        final key = 'tool:$tid';
        final cur = _byKey[key];
        if (cur is ToolItem) {
          touch(cur);
          if (str('name').isNotEmpty) cur.name = str('name');
          if (str('kind').isNotEmpty) cur.kind = str('kind');
          if (str('summary').isNotEmpty) cur.summary = str('summary');
          final inp = Json.map(d['input']);
          if (inp.isNotEmpty) cur.input = inp;
        } else {
          add(key, ToolItem(e.seq, e.createdAt,
              id: tid, name: str('name'), kind: str('kind'), summary: str('summary').isEmpty ? str('name') : str('summary'), input: Json.map(d['input'])));
        }
      case 'tool.update':
        final cur = _byKey['tool:${str('id')}'];
        if (cur is ToolItem && d['output'] != null) {
          final out = str('output');
          cur.output = Json.boolean(d['delta']) ? (cur.output + out) : out;
          touch(cur);
        }
      case 'tool.end':
        final cur = _byKey['tool:${str('id')}'];
        if (cur is ToolItem) {
          final out = str('output');
          if (out.isNotEmpty) cur.output = out;
          cur.isError = Json.boolean(d['isError']);
          cur.done = true;
          touch(cur);
        }
      case 'approval.request':
        add('ap:${str('id')}', ApprovalItem(e.seq, e.createdAt,
            id: str('id'), tool: str('tool'), kind: str('kind'), summary: str('summary'), input: Json.map(d['input']), expiresAt: Json.integer(d['expiresAt'])));
      case 'approval.done':
        final cur = _byKey['ap:${str('id')}'];
        if (cur is ApprovalItem) {
          cur.status = str('status');
          cur.always = Json.boolean(d['always']);
        }
      case 'diff.summary':
        add(null, DiffItem(e.seq, e.createdAt, files: Json.list(d['files']).map((x) => FileChange.fromJson(Json.map(x))).toList(), git: Json.boolean(d['git'])));
      case 'usage':
        usage.inputTokens += Json.integer(d['inputTokens']);
        usage.outputTokens += Json.integer(d['outputTokens']);
        final c = d['costUsd'];
        if (c is num) usage.costUsd += c.toDouble();
        usage.turns++;
      case 'error':
        closeDangling();
        add(null, SystemItem(e.seq, e.createdAt, text: pdError(str('message')), error: true, retryable: Json.boolean(d['retryable'])));
      case 'queue.updated':
        final cid = str('clientId');
        for (final it in items.whereType<UserItem>()) {
          if (it.clientId == cid && it.queued) {
            it.text = str('text');
            touch(it);
            break;
          }
        }
      case 'queue.removed':
        final cid = str('clientId');
        for (final it in items.whereType<UserItem>()) {
          if (it.clientId == cid) {
            it.queued = false;
            it.cancelled = true;
            touch(it);
            break;
          }
        }
      case 'queue.promoted':
        final cid = str('clientId');
        for (final it in items.whereType<UserItem>()) {
          if (it.clientId == cid) {
            it.queued = false;
            touch(it);
            break;
          }
        }
      case 'queue.cleared':
        for (final it in items.whereType<UserItem>()) {
          if (it.queued) {
            it.queued = false;
            it.cancelled = true;
          }
        }
      case 'system':
        final text = str('text');
        if (text == '开始处理排队消息' || text == '开始处理优先指令') {
          for (final it in items.whereType<UserItem>()) {
            if (it.queued) {
              it.queued = false;
              break;
            }
          }
        }
        add(null, SystemItem(e.seq, e.createdAt, text: text));
      case 'file' || 'relay.file':
        final isRelayEvent = e.type == 'relay.file';
        if (isRelayEvent) closeDangling();
        final up = !isRelayEvent && str('direction') == 'up';
        final relayId = str('relayId');
        final relayed = isRelayEvent || Json.boolean(d['relayed']) || relayId.isNotEmpty;
        final name = str('name');
        final size = Json.integer(d['size']);
        final relPath = str('relPath');
        final path = str('path');
        final outboxId = str('outboxId');
        final mime = str('mime');
        final sha256 = str('sha256');
        final from = str('from');
        final key = relayId.isNotEmpty ? 'relay:$relayId' : null;
        if (key != null && _byKey[key] is FileItem) {
          final cur = _byKey[key] as FileItem;
          touch(cur);
          if (outboxId.isNotEmpty) cur.outboxId = outboxId;
          if (path.isNotEmpty) cur.path = path;
          if (sha256.isNotEmpty) cur.sha256 = sha256;
          if (size > 0) cur.size = size;
          if (outboxId.isNotEmpty) cur.relayStatus = 'done';
          break;
        }
        final match = !up ? _findMatchingDownloadFile(name: name, sha256: sha256, size: size) : null;
        if (match != null && (relayed || match.relayId.isNotEmpty || match.outboxId.isEmpty)) {
          touch(match);
          if (key != null) _byKey.putIfAbsent(key, () => match);
          if (match.outboxId.isEmpty && outboxId.isNotEmpty) match.outboxId = outboxId;
          if (match.path.isEmpty && path.isNotEmpty) match.path = path;
          if (match.sha256.isEmpty && sha256.isNotEmpty) match.sha256 = sha256;
          if (match.size <= 0 && size > 0) match.size = size;
          if (outboxId.isNotEmpty) match.relayStatus = 'done';
          break;
        }
        add(
          key,
          FileItem(
            e.seq,
            e.createdAt,
            up: up,
            name: name,
            size: size,
            relPath: relPath,
            path: path,
            outboxId: outboxId,
            relayId: relayId,
            relayStatus: isRelayEvent || (relayId.isNotEmpty && outboxId.isEmpty) ? 'pending' : (relayId.isNotEmpty ? 'done' : ''),
            from: from,
            mime: mime,
            sha256: sha256,
          ),
        );
      case 'relay.update':
        final cur = _byKey['relay:${str('relayId')}'];
        if (cur is FileItem) {
          final st = str('status');
          if (st.isNotEmpty) cur.relayStatus = st;
          final p = str('path');
          if (p.isNotEmpty) cur.path = p;
          final oid = str('outboxId');
          if (oid.isNotEmpty) cur.outboxId = oid;
          final sha = str('sha256');
          if (sha.isNotEmpty) cur.sha256 = sha;
          final sz = Json.integer(d['size']);
          if (sz > 0) cur.size = sz;
          touch(cur);
        }
      case 'msg.peer':
        closeDangling();
        add(null, SystemItem(e.seq, e.createdAt,
            text: '${str('from')}：${str('text')}'));
    }
  }
}
