/**
 * 接口封装：与电脑端服务通信的全部 REST 调用，统一错误处理与令牌携带。
 */
library;

import '../l10n/app_locale.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../data/models.dart';

/** ApiException：接口错误，code 与电脑端约定一致 */
class ApiException implements Exception {
  ApiException(this.status, this.code, this._message, {this.etag = ''});

  final int status;
  final String code;
  final String _message;
  String get message => pdError(_message);
  final String etag;

  /** 是否为网络不可达（没有收到任何响应） */
  bool get offline => status == 0;

  @override
  String toString() => message;
}

/** SaveResult：保存文件结果 */
class SaveResult {
  const SaveResult(this.etag);

  final String etag;
}

/**
 * PdApi：一台电脑的接口客户端
 */
class PdApi {
  PdApi({required this.base, required this.client, this.token = ''});

  /** 电脑地址，如 https://192.168.1.5:8443 */
  final Uri base;

  /** 已做证书固定的 HTTP 客户端 */
  final http.Client client;

  /** 设备令牌 */
  String token;

  /** 默认超时：长任务留足时间，网络慢时不要过早报失败 */
  static const timeout = Duration(seconds: 300);

  /** uri：拼接路径与参数 */
  Uri uri(String path, [Map<String, String>? query]) => base.replace(
    path: path,
    queryParameters: (query == null || query.isEmpty) ? null : query,
  );

  /** headers：公共请求头 */
  Map<String, String> headers([Map<String, String>? extra]) => {
    if (token.isNotEmpty) 'Authorization': 'Bearer $token',
    ...?extra,
  };

  /**
   * send：发送请求并处理错误
   *
   * 处理流程：
   * 1、发送并等待响应，超时或连接失败转为 offline 错误
   * 2、非 2xx 解析 {"code","message"} 抛出 ApiException
   */
  Future<http.Response> send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Map<String, String>? extra,
    Duration? wait,
  }) async {
    final req = http.Request(method, uri(path, query));
    req.headers.addAll(headers(extra));
    if (body is List<int>) {
      req.bodyBytes = body;
    } else if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    // 1、发送
    http.Response res;
    try {
      res = await http.Response.fromStream(
        await client.send(req).timeout(wait ?? timeout),
      );
    } on TimeoutException {
      throw ApiException(0, 'timeout', pdTr('网络有点慢，连接电脑超时了，请稍后重试'));
    } on SocketException {
      throw ApiException(0, 'offline', pdTr('暂时连不上电脑，请检查网络后重试'));
    } on HandshakeException {
      throw ApiException(0, 'cert', pdTr('电脑证书与配对时不一致'));
    } on IOException {
      throw ApiException(0, 'offline', pdTr('暂时连不上电脑，请检查网络后重试'));
    } on http.ClientException {
      throw ApiException(0, 'offline', pdTr('暂时连不上电脑，请检查网络后重试'));
    }
    // 2、错误
    if (res.statusCode >= 300) {
      var code = 'http_${res.statusCode}';
      var msg = pdTr('操作失败（ZX0XZ）', [res.statusCode]);
      try {
        final j = jsonDecode(utf8.decode(res.bodyBytes));
        if (j is Map) {
          code = Json.str(j['code'], code);
          msg = Json.str(j['message'], msg);
        }
      } on FormatException {
        // 非 JSON 错误体沿用默认提示
      }
      // 电脑端内部异常不把原始信息抛给用户
      if (code == 'internal' || (res.statusCode >= 500 && msg.trim().isEmpty)) {
        msg = pdTr('电脑上处理失败了，请稍后再试');
      }
      throw ApiException(
        res.statusCode,
        code,
        msg,
        etag: res.headers['etag'] ?? '',
      );
    }
    return res;
  }

  /** json：发送并解析 JSON */
  Future<dynamic> json(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Duration? wait,
  }) async {
    final res = await send(method, path, query: query, body: body, wait: wait);
    if (res.bodyBytes.isEmpty) return null;
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  /* ---------- 配对与电脑 ---------- */

  /** pair：提交配对码，最长等待 2 分钟电脑端确认 */
  Future<({String token, String deviceId, String hostName, String fingerprint})>
  pair(
    String code,
    String name,
    String platform, {
    String installId = '',
  }) async {
    final j = Json.map(
      await json(
        'POST',
        '/api/pair',
        body: {
          'code': code,
          'name': name,
          'platform': platform,
          if (installId.isNotEmpty) 'installId': installId,
        },
        wait: const Duration(minutes: 5),
      ),
    );
    final host = Json.map(j['host']);
    return (
      token: Json.str(j['token']),
      deviceId: Json.str(j['deviceId']),
      hostName: Json.str(host['name']),
      fingerprint: Json.str(host['fingerprint']),
    );
  }

  /** host：电脑信息 */
  Future<HostStatus> host({Duration? wait}) async =>
      HostStatus.fromJson(Json.map(await json('GET', '/api/host', wait: wait)));

  /* ---------- 工作区 ---------- */

  /** workspaces：工作区列表 */
  Future<List<Workspace>> workspaces() async =>
      Json.list(await json('GET', '/api/ws'))
          .map((e) => Workspace.fromJson(Json.map(e)))
          .toList();

  /** addWorkspace：把电脑上的文件夹添加为工作区 */
  Future<Workspace> addWorkspace(String path, {String name = ''}) async =>
      Workspace.fromJson(
        Json.map(
          await json(
            'POST',
            '/api/ws',
            body: {'path': path, if (name.isNotEmpty) 'name': name},
          ),
        ),
      );

  /** removeWorkspace：移除工作区（只移除登记，不动文件） */
  Future<void> removeWorkspace(String id) async =>
      json('DELETE', '/api/ws/${Uri.encodeComponent(id)}');

  /** setDefaultWorkspace：更换默认工作目录 */
  Future<void> setDefaultWorkspace(String path) async =>
      json('PUT', '/api/ws/default', body: {'path': path});

  /** dirs：电脑上的收件目录与默认工作目录 */
  Future<({String inbox, String defaultWorkspace})> dirs() async {
    final j = Json.map(await json('GET', '/api/dirs'));
    return (
      inbox: Json.str(j['inboxDir']),
      defaultWorkspace: Json.str(j['defaultWorkspace']),
    );
  }

  /** setDirs：更换电脑上的收件目录，立即生效 */
  Future<void> setDirs({String? inbox}) async =>
      json('PUT', '/api/dirs', body: {'inboxDir': ?inbox});

  /** list：列目录 */
  Future<({List<FileEntry> entries, bool readOnly})> list(
    String ws,
    String path, {
    String sort = '',
    bool desc = false,
    bool hidden = false,
  }) async {
    final j = Json.map(
      await json(
        'GET',
        '/api/ws/${Uri.encodeComponent(ws)}/list',
        query: {
          'path': path,
          if (sort.isNotEmpty) 'sort': sort,
          if (desc) 'order': 'desc',
          if (hidden) 'hidden': '1',
        },
      ),
    );
    return (
      entries: Json.list(j['entries'])
          .map((e) => FileEntry.fromJson(Json.map(e)))
          .toList(),
      readOnly: Json.boolean(j['readOnly']),
    );
  }

  /** readText：读取文本文件，返回内容与 ETag */
  Future<({List<int> bytes, String etag})> readFile(
    String ws,
    String path,
  ) async {
    final res = await send(
      'GET',
      '/api/ws/${Uri.encodeComponent(ws)}/file',
      query: {'path': path},
      wait: const Duration(minutes: 5),
    );
    return (bytes: res.bodyBytes, etag: res.headers['etag'] ?? '');
  }

  /** fileUrl：文件下载地址（供下载器与播放器使用） */
  Uri fileUrl(String ws, String path) =>
      uri('/api/ws/${Uri.encodeComponent(ws)}/file', {'path': path});

  /** saveFile：带 If-Match 保存，冲突时抛出 412 */
  Future<SaveResult> saveFile(
    String ws,
    String path,
    List<int> bytes, {
    String ifMatch = '',
    bool create = false,
  }) async {
    final res = await send(
      'PUT',
      '/api/ws/${Uri.encodeComponent(ws)}/file',
      query: {'path': path, if (create) 'create': '1'},
      body: bytes,
      extra: {if (ifMatch.isNotEmpty) 'If-Match': ifMatch},
      wait: const Duration(minutes: 5),
    );
    return SaveResult(res.headers['etag'] ?? '');
  }

  /** op：文件操作，返回新路径 */
  Future<String> op(
    String ws,
    String op,
    String path, {
    String name = '',
    String dest = '',
  }) async {
    final j = Json.map(
      await json(
        'POST',
        '/api/ws/${Uri.encodeComponent(ws)}/ops',
        body: {'op': op, 'path': path, 'name': name, 'dest': dest},
      ),
    );
    return Json.str(j['path']);
  }

  /** search：全工作区文件名搜索 */
  Future<List<FileEntry>> search(String ws, String q) async {
    final j = Json.map(
      await json(
        'GET',
        '/api/ws/${Uri.encodeComponent(ws)}/search',
        query: {'q': q},
        wait: const Duration(seconds: 60),
      ),
    );
    return Json.list(j['entries'])
        .map((e) => FileEntry.fromJson(Json.map(e)))
        .toList();
  }

  /* ---------- 会话 ---------- */

  /** sessions：会话列表 */
  Future<List<SessionInfo>> sessions() async =>
      Json.list(await json('GET', '/api/sessions'))
          .map((e) => SessionInfo.fromJson(Json.map(e)))
          .toList();

  /** createSession：新建 Agent 或终端会话；通讯录模板会话带上标题、系统提示词与模板参数 */
  Future<SessionInfo> createSession(
    String kind,
    String ws,
    String cwd, {
    String model = '',
    String agentSessionId = '',
    int cols = 0,
    int rows = 0,
    String command = '',
    bool? autoApprove,
    String title = '',
    String instruction = '',
    String preset = '',
  }) async {
    final j = await json(
      'POST',
      '/api/sessions',
      body: {
        'kind': kind,
        'workspaceId': ws,
        'cwd': cwd,
        if (model.isNotEmpty) 'model': model,
        if (agentSessionId.isNotEmpty) 'agentSessionId': agentSessionId,
        if (cols > 0) 'cols': cols,
        if (rows > 0) 'rows': rows,
        if (command.isNotEmpty) 'command': command,
        if (autoApprove != null) 'autoApprove': autoApprove,
        if (title.isNotEmpty) 'title': title,
        if (instruction.isNotEmpty) 'instruction': instruction,
        if (preset.isNotEmpty) 'preset': preset,
      },
    );
    return SessionInfo.fromJson(Json.map(j));
  }

  /** setAgentAutoApprove：更新某 Agent 默认完全权限（免审批）配置 */
  Future<void> setAgentAutoApprove(String kind, bool enabled) => json(
    'PUT',
    '/api/agents/$kind/auto-approve',
    body: {'autoApprove': enabled},
  );

  /** patchSession：改名、置顶、切换模型或目录 */
  Future<SessionInfo> patchSession(
    String id, {
    String? title,
    bool? pinned,
    String? model,
    String? cwd,
    bool? muted,
    String? provider,
    String? instruction,
    String? preset,
  }) async {
    final j = await json(
      'PATCH',
      '/api/sessions/$id',
      body: {
        'title': ?title,
        'pinned': ?pinned,
        'model': ?model,
        'cwd': ?cwd,
        'muted': ?muted,
        'provider': ?provider,
        'instruction': ?instruction,
        'preset': ?preset,
      },
    );
    return SessionInfo.fromJson(Json.map(j));
  }

  /** closeTerminal：结束终端 */
  Future<void> closeTerminal(String id) => send('DELETE', '/api/sessions/$id');

  /** events：按序号补拉或向前加载 */
  Future<List<PdEvent>> events(
    String id, {
    int after = 0,
    int before = 0,
    int limit = 500,
  }) async {
    final j = await json(
      'GET',
      '/api/sessions/$id/events',
      query: {
        if (before > 0) 'before': '$before' else 'after': '$after',
        'limit': '$limit',
      },
    );
    return Json.list(j).map((e) => PdEvent.fromJson(Json.map(e))).toList();
  }

  /** deleteSessionEvents：删除会话中的指定消息事件（所有设备同步移除） */
  Future<void> deleteSessionEvents(String id, List<int> seqs) => send(
    'POST',
    '/api/sessions/$id/events/delete',
    body: {'seqs': seqs},
  );

  /** hideSession：删除会话记录（电脑和手机同步隐藏，底层 Agent 对话保留） */
  Future<void> hideSession(String id) => send('POST', '/api/sessions/$id/hide');

  /** unhideSession：重新显示之前删除的会话 */
  Future<SessionInfo> unhideSession(String id) async {
    final j = await json('POST', '/api/sessions/$id/unhide');
    return SessionInfo.fromJson(Json.map(j));
  }

  /** sendMessage：发送消息 */
  Future<void> sendMessage(
    String id,
    String text, {
    List<String> attachments = const [],
    String clientId = '',
    List<SkillInfo> skills = const [],
    bool force = false,
  }) => send(
    'POST',
    '/api/sessions/$id/messages',
    body: {
      'text': text,
      if (attachments.isNotEmpty) 'attachments': attachments,
      if (clientId.isNotEmpty) 'clientId': clientId,
      if (skills.isNotEmpty)
        'skills': [
          for (final k in skills) {'name': k.name, 'path': k.path},
        ],
      if (force) 'force': true,
    },
    wait: const Duration(seconds: 60),
  );

  /** editQueued：修改排队中的请求文本 */
  Future<void> editQueued(String id, String clientId, String text) => send(
    'PATCH',
    '/api/sessions/$id/queue/${Uri.encodeComponent(clientId)}',
    body: {'text': text},
  );

  /** cancelQueued：撤销排队中的请求 */
  Future<void> cancelQueued(String id, String clientId) => send(
    'DELETE',
    '/api/sessions/$id/queue/${Uri.encodeComponent(clientId)}',
  );

  /** forceQueued：强制提前提交排队中的请求 */
  Future<void> forceQueued(String id, String clientId) => send(
    'POST',
    '/api/sessions/$id/queue/${Uri.encodeComponent(clientId)}/force',
  );

  /** interrupt：打断 */
  Future<void> interrupt(String id) =>
      send('POST', '/api/sessions/$id/interrupt');

  /** retry：重试上一条 */
  Future<void> retry(String id) => send('POST', '/api/sessions/$id/retry');

  /** diffSummary：本会话累计改动 */
  Future<({List<FileChange> files, bool git})> diffSummary(String id) async {
    final j = Json.map(await json('GET', '/api/sessions/$id/diff'));
    return (
      files: Json.list(j['files'])
          .map((e) => FileChange.fromJson(Json.map(e)))
          .toList(),
      git: Json.boolean(j['git']),
    );
  }

  /** reviewData：本会话累计改动以及按轮次拆分的改动清单 */
  Future<
    ({
      List<FileChange> files,
      bool git,
      List<({int seq, int index, String label, List<FileChange> files})> rounds,
    })
  >
  reviewData(String id) async {
    try {
      final j = Json.map(await json('GET', '/api/sessions/$id/review'));
      final files = Json.list(j['files'])
          .map((e) => FileChange.fromJson(Json.map(e)))
          .toList();
      final rounds = [
        for (final r in Json.list(j['rounds']).map(Json.map))
          (
            seq: Json.integer(r['seq']),
            index: Json.integer(r['index']),
            label: Json.str(r['label']),
            files: Json.list(r['files'])
                .map((e) => FileChange.fromJson(Json.map(e)))
                .toList(),
          ),
      ];
      return (files: files, git: Json.boolean(j['git']), rounds: rounds);
    } on ApiException catch (e) {
      if (e.status != 404) rethrow;
      final s = await diffSummary(id);
      return (
        files: s.files,
        git: s.git,
        rounds:
            <({int seq, int index, String label, List<FileChange> files})>[],
      );
    }
  }

  /** diffFile：单个文件差异；带编号时取那一轮保存的差异 */
  Future<String> diffFile(String id, String path, {String ref = ''}) async =>
      Json.str(
        Json.map(
          await json(
            'GET',
            '/api/sessions/$id/diff',
            query: ref.isNotEmpty ? {'ref': ref} : {'path': path},
          ),
        )['diff'],
      );

  /** diffDetail：单个改动文件的完整差异与前后全文 */
  Future<
    ({
      String path,
      String status,
      bool binary,
      bool isHtml,
      bool truncated,
      String diff,
      String before,
      String after,
    })
  >
  diffDetail(String id, String path, {String ref = ''}) async {
    try {
      final q = <String, String>{
        if (path.isNotEmpty) 'path': path,
        if (ref.isNotEmpty) 'ref': ref,
      };
      final j = Json.map(
        await json('GET', '/api/sessions/$id/diff-detail', query: q),
      );
      return (
        path: Json.str(j['path']).isEmpty ? path : Json.str(j['path']),
        status: Json.str(j['status']),
        binary: Json.boolean(j['binary']),
        isHtml: Json.boolean(j['isHtml']),
        truncated: Json.boolean(j['truncated']),
        diff: Json.str(j['diff']),
        before: Json.str(j['before']),
        after: Json.str(j['after']),
      );
    } on ApiException catch (e) {
      if (e.status != 404) rethrow;
      final d = await diffFile(id, path, ref: ref);
      final low = path.toLowerCase();
      return (
        path: path,
        status: '',
        binary: false,
        isHtml:
            low.endsWith('.html') ||
            low.endsWith('.htm') ||
            low.endsWith('.svg'),
        truncated: false,
        diff: d,
        before: '',
        after: '',
      );
    }
  }

  /** sessionInspector：读取右侧/移动端会话检查器数据（环境、上下文构成、连接器、代码改动） */
  Future<Map<String, dynamic>> sessionInspector(String id) async {
    try {
      return Json.map(await json('GET', '/api/sessions/$id/inspector'));
    } on ApiException catch (e) {
      if (e.status != 404) rethrow;
      final sum = await diffSummary(id);
      var added = 0, removed = 0;
      for (final f in sum.files) {
        added += f.added;
        removed += f.removed;
      }
      return {
        'environment': <String, dynamic>{},
        'context': <String, dynamic>{},
        'changes': {
          'count': sum.files.length,
          'added': added,
          'removed': removed,
          'git': sum.git,
        },
        'connectors': {'count': 0, 'items': <Object>[]},
      };
    }
  }

  /** decide：审批 */
  Future<void> decide(String approvalId, String action) =>
      send('POST', '/api/approvals/$approvalId', body: {'action': action});

  /** models：可选模型，指定供应商时包含该供应商配置的模型 */
  Future<List<String>> models(String kind, {String provider = ''}) async =>
      Json.list(
        await json(
          'GET',
          '/api/agents/$kind/models',
          query: provider.isEmpty ? null : {'provider': provider},
        ),
      ).map((e) => e.toString()).toList();

  /** providers：电脑上 CC Switch 里的模型供应商，没装 CC Switch 时 available 为 false */
  Future<({bool available, List<ProviderInfo> list})> providers(
    String kind,
  ) async {
    final j = Json.map(await json('GET', '/api/agents/$kind/providers'));
    return (
      available: Json.boolean(j['available']),
      list: Json.list(j['list'])
          .map((e) => ProviderInfo.fromJson(Json.map(e)))
          .toList(),
    );
  }

  /** skills：会话可用的 skill */
  Future<List<SkillInfo>> skills(String kind, String session) async =>
      Json.list(
        await json(
          'GET',
          '/api/agents/$kind/skills',
          query: {'session': session},
          wait: const Duration(seconds: 60),
        ),
      ).map((e) => SkillInfo.fromJson(Json.map(e))).toList();

  /** skillText：skill 的说明全文 */
  Future<String> skillText(String kind, String session, String path) async =>
      Json.str(
        Json.map(
          await json(
            'GET',
            '/api/agents/$kind/skill',
            query: {'session': session, 'path': path},
            wait: const Duration(seconds: 60),
          ),
        )['text'],
      );

  /** setSkill：启用或停用 skill */
  Future<void> setSkill(
    String kind,
    String session,
    String path,
    bool enabled,
  ) => json(
    'PUT',
    '/api/agents/$kind/skills',
    query: {'session': session},
    body: {'path': path, 'enabled': enabled},
    wait: const Duration(seconds: 60),
  );

  /** external：电脑上最近的 Claude Code 与 Codex 会话 */
  Future<List<ExternalSession>> external() async =>
      Json.list(await json('GET', '/api/external', query: {'limit': '80'}))
          .map((e) => ExternalSession.fromJson(Json.map(e)))
          .toList();

  /** importSession：接着电脑上的会话聊，返回聊天；目录还不是工作区时抛出 no_workspace */
  Future<SessionInfo> importSession(ExternalSession x) async =>
      SessionInfo.fromJson(
        Json.map(
          await json(
            'POST',
            '/api/sessions/import',
            body: {
              'kind': x.kind,
              'agentSessionId': x.id,
              'cwd': x.cwd,
              'title': x.title,
            },
            wait: const Duration(minutes: 2),
          ),
        ),
      );

  /** syncSession：补上电脑上新增的对话 */
  Future<void> syncSession(String id) => send('POST', '/api/sessions/$id/sync');

  /** history：电脑上已有的会话 */
  Future<List<HistoryItem>> history(String kind, String ws, String cwd) async =>
      Json.list(
        await json(
          'GET',
          '/api/agents/$kind/history',
          query: {'workspaceId': ws, 'cwd': cwd},
        ),
      ).map((e) => HistoryItem.fromJson(Json.map(e))).toList();

  /* ---------- 传输 ---------- */

  /** outbox：电脑待发文件 */
  Future<List<OutboxItem>> outbox() async =>
      Json.list(await json('GET', '/api/outbox'))
          .map((e) => OutboxItem.fromJson(Json.map(e)))
          .toList();

  /** outboxUrl：待发文件下载地址 */
  Uri outboxUrl(String id) => uri('/api/outbox/$id/file');

  /** ackOutbox：确认收到 */
  Future<void> ackOutbox(String id) => send('POST', '/api/outbox/$id/ack');

  /** assistantText：文件传输助手发文字 */
  Future<void> assistantText(String text, {String clientId = ''}) => send(
    'POST',
    '/api/assistant/messages',
    body: {'text': text, 'clientId': clientId},
  );

  /** assistantSyncSettings：当前电脑是否接收其他设备的文件、是否自动接收小文件 */
  Future<({bool receive, bool autoSmall})> assistantSyncSettings() async {
    final j = Json.map(await json('GET', '/api/assistant/sync'));
    return (
      receive: Json.boolean(j['receive']),
      autoSmall: Json.boolean(j['autoSmall']),
    );
  }

  /** setAssistantSyncSettings：修改跨设备接收设置 */
  Future<void> setAssistantSyncSettings({
    required bool receive,
    required bool autoSmall,
  }) => json(
    'PUT',
    '/api/assistant/sync',
    body: {'receive': receive, 'autoSmall': autoSmall},
  );

  /** relayAccept：接收其他电脑发来的文件，返回落盘路径与发件箱编号 */
  Future<Map<String, dynamic>> relayAccept(String id) async => Map<String, dynamic>.from(
    await json(
      'POST',
      '/api/assistant/relays/${Uri.encodeComponent(id)}/accept',
      wait: const Duration(minutes: 10),
    ) as Map,
  );

  /** relayIgnore：忽略其他电脑发来的文件 */
  Future<void> relayIgnore(String id) => send(
    'POST',
    '/api/assistant/relays/${Uri.encodeComponent(id)}/ignore',
  );

  /** screenshot：让电脑截一张屏，截图随后作为文件发到手机 */
  Future<void> screenshot() =>
      send('POST', '/api/screenshot', wait: const Duration(seconds: 30));

  /* ---------- 电脑远程控制 ---------- */

  /** controlStatus：查询电脑控制能力、安全状态与持锁信息 */
  Future<ControlState> controlStatus() async =>
      ControlState.fromJson(Json.map(await json('GET', '/api/control/status')));

  /** controlWindows：获取电脑当前可见窗口 */
  Future<List<ControlWindow>> controlWindows() async =>
      Json.list(Json.map(await json('GET', '/api/control/windows'))['windows'])
          .map((e) => ControlWindow.fromJson(Json.map(e)))
          .toList();

  /** controlFocusWindow：激活并置顶指定窗口 */
  Future<void> controlFocusWindow(String id) =>
      send('POST', '/api/control/windows/${Uri.encodeComponent(id)}/focus');

  /** controlLock：申请或续期控制锁与防熄屏 */
  Future<ControlState> controlLock() async =>
      ControlState.fromJson(Json.map(await json('POST', '/api/control/lock')));

  /** controlRelease：主动释放控制锁 */
  Future<void> controlRelease() => send('DELETE', '/api/control/lock');

  /** documentExtract：上传图片或文件并提取文字，供文档 AI 追问使用 */
  Future<String> documentExtract(String wsId, String filePath) async {
    final req = http.MultipartRequest(
      'POST',
      uri('/api/ws/${Uri.encodeComponent(wsId)}/document-extract'),
    );
    req.headers.addAll(headers());
    final name = File(filePath).uri.pathSegments.last;
    req.files.add(
      await http.MultipartFile.fromPath('file', filePath, filename: name),
    );
    final res = await http.Response.fromStream(
      await client.send(req).timeout(const Duration(minutes: 5)),
    );
    if (res.statusCode >= 300) {
      var code = 'http_${res.statusCode}';
      var msg = pdTr('附件解析失败（ZX0XZ）', [res.statusCode]);
      try {
        final j = jsonDecode(utf8.decode(res.bodyBytes));
        if (j is Map) {
          code = Json.str(j['code'], code);
          msg = Json.str(j['message'], msg);
        }
      } on FormatException {
        // 非 JSON 错误体沿用默认提示
      }
      throw ApiException(res.statusCode, code, msg);
    }
    return Json.str(Json.map(jsonDecode(utf8.decode(res.bodyBytes)))['text']);
  }

  /** documentKnowledgeDocs：列出原文档关联的知识库记录 */
  Future<List<Map<String, dynamic>>> documentKnowledgeDocs(
    String wsId, {
    String sourcePath = '',
    String query = '',
  }) async => Json.list(
    await json(
      'GET',
      '/api/ws/${Uri.encodeComponent(wsId)}/knowledge',
      query: {
        if (sourcePath.isNotEmpty) 'source': sourcePath,
        if (query.isNotEmpty) 'q': query,
      },
      wait: const Duration(seconds: 60),
    ),
  ).map(Json.map).toList();

  /** documentKnowledge：把当前文档对话整理成一份新的 Markdown 知识库文档 */
  Future<Map<String, dynamic>> documentKnowledge(
    String wsId,
    String docPath,
    String chatId, {
    required String sourceText,
    String prompt = '',
  }) async => Json.map(
    await json(
      'POST',
      '/api/ws/${Uri.encodeComponent(wsId)}/document-chats/${Uri.encodeComponent(chatId)}/knowledge',
      query: {'path': docPath},
      body: {'prompt': prompt, 'sourceText': sourceText},
      wait: const Duration(minutes: 5),
    ),
  );

  /** searchApps：搜索电脑上已安装的软件 */
  Future<List<PcApp>> searchApps(String query) async {
    final j = Json.map(
      await json(
        'GET',
        '/api/apps',
        query: {if (query.isNotEmpty) 'q': query, 'limit': '50'},
      ),
    );
    return Json.list(j['apps'])
        .map((e) => PcApp.fromJson(Json.map(e)))
        .toList();
  }

  /** openApp：在电脑上打开选中的软件 */
  Future<void> openApp(String path) =>
      send('POST', '/api/apps/open', body: {'path': path});

  /** controlSetEnabled：手机端手动开关远程控制，关闭时电脑端立刻断开并释放按键 */
  Future<ControlState> controlSetEnabled(bool enabled) async =>
      ControlState.fromJson(
        Json.map(
          await json(
            'POST',
            '/api/control/enabled',
            body: {'enabled': enabled},
          ),
        ),
      );

  /** controlScreen：获取压缩屏幕帧用于画面点选 */
  Future<ControlScreenFrame> controlScreen({
    String displayId = '',
    int maxEdge = 1280,
    int quality = 65,
  }) async {
    final res = await send(
      'GET',
      '/api/control/screen',
      query: {
        if (displayId.isNotEmpty) 'displayId': displayId,
        'maxEdge': '$maxEdge',
        'quality': '$quality',
      },
      wait: const Duration(seconds: 30),
    );
    return ControlScreenFrame(
      displayId: res.headers['x-pd-display-id'] ?? displayId,
      logicalWidth: int.tryParse(res.headers['x-pd-logical-width'] ?? '') ?? 0,
      logicalHeight:
          int.tryParse(res.headers['x-pd-logical-height'] ?? '') ?? 0,
      imageWidth: int.tryParse(res.headers['x-pd-image-width'] ?? '') ?? 0,
      imageHeight: int.tryParse(res.headers['x-pd-image-height'] ?? '') ?? 0,
      bytes: res.bodyBytes,
    );
  }

  /** controlUpload：把手机上的图片或文件传到电脑并粘贴到当前焦点窗口 */
  Future<List<String>> controlUpload(
    List<({String path, String name})> files,
  ) async {
    final req = http.MultipartRequest('POST', uri('/api/control/file'));
    req.headers.addAll(headers());
    for (final item in files) {
      req.files.add(
        await http.MultipartFile.fromPath(
          'file',
          item.path,
          filename: item.name,
        ),
      );
    }
    http.Response res;
    try {
      res = await http.Response.fromStream(
        await client.send(req).timeout(const Duration(minutes: 5)),
      );
    } on TimeoutException {
      throw ApiException(0, 'timeout', pdTr('上传超时'));
    } on SocketException {
      throw ApiException(0, 'offline', pdTr('无法连接电脑'));
    } on IOException {
      throw ApiException(0, 'offline', pdTr('无法连接电脑'));
    }
    if (res.statusCode >= 300) {
      var code = 'http_${res.statusCode}';
      var msg = pdTr('上传失败（ZX0XZ）', [res.statusCode]);
      try {
        final j = jsonDecode(utf8.decode(res.bodyBytes));
        if (j is Map) {
          code = Json.str(j['code'], code);
          msg = Json.str(j['message'], msg);
        }
      } on FormatException {
        // 非 JSON 错误体沿用默认提示
      }
      throw ApiException(res.statusCode, code, msg);
    }
    final data = res.bodyBytes.isEmpty
        ? null
        : jsonDecode(utf8.decode(res.bodyBytes));
    return [
      for (final item in Json.list(Json.map(data)['files']).map(Json.map))
        if (Json.str(item['name']).isNotEmpty) Json.str(item['name']),
    ];
  }

  /** exportLogs：电脑端日志压缩包 */
  Future<List<int>> exportLogs() async => (await send(
    'POST',
    '/api/logs',
    wait: const Duration(minutes: 5),
  )).bodyBytes;

  /* ---------- 网页与前端项目预览 ---------- */

  /** previewDiscover：扫描工作区 HTML/SVG/Mermaid 文件与 Vue/React 前端工程 */
  Future<Map<String, dynamic>> previewDiscover({
    String sessionId = '',
    String wsId = '',
    String cwd = '',
  }) async => Json.map(
    await json(
      'GET',
      '/api/preview/discover',
      query: {
        if (sessionId.isNotEmpty) 'session': sessionId,
        if (wsId.isNotEmpty) 'ws': wsId,
        if (cwd.isNotEmpty) 'cwd': cwd,
      },
    ),
  );

  /** previewDevStart：启动前端项目开发服务器 */
  Future<Map<String, dynamic>> previewDevStart(
    String workspaceId,
    String dir, {
    String script = '',
  }) async => Json.map(
    await json(
      'POST',
      '/api/preview/dev/start',
      body: {
        'workspaceId': workspaceId,
        'dir': dir,
        if (script.isNotEmpty) 'script': script,
      },
      wait: const Duration(seconds: 60),
    ),
  );

  /** previewDevStop：停止前端开发服务器 */
  Future<Map<String, dynamic>> previewDevStop(String id) async =>
      Json.map(await json('POST', '/api/preview/dev/stop', body: {'id': id}));

  /** previewDevStatus：查询前端开发服务运行状态与端口 */
  Future<Map<String, dynamic>> previewDevStatus(String id) async =>
      Json.map(await json('GET', '/api/preview/dev/$id'));

  /** previewSiteOpen：为 HTML / SVG 建立独立预览端口，保留 /assets 这类根路径依赖 */
  Future<Map<String, dynamic>> previewSiteOpen(
    String workspaceId,
    String path, {
    String base = '',
  }) async => Json.map(
    await json(
      'POST',
      '/api/preview/site',
      body: {
        'workspaceId': workspaceId,
        'path': path,
        if (base.isNotEmpty) 'base': base,
      },
    ),
  );

  /** previewAuto：Agent 一轮结束后判断有没有需要自动展示的网页 */
  Future<Map<String, dynamic>?> previewAuto(String sessionId) async {
    final res = Json.map(
      await json(
        'POST',
        '/api/preview/auto',
        body: {'sessionId': sessionId},
        wait: const Duration(seconds: 60),
      ),
    );
    final target = res['target'];
    return target is Map ? Json.map(target) : null;
  }

  /* ---------- 资料库：收藏、剪切板、提示词 ---------- */

  /** library：某一类资料（fav、clip、prompt） */
  Future<List<LibraryItem>> library(String kind) async =>
      Json.list(await json('GET', '/api/library', query: {'kind': kind}))
          .map((e) => LibraryItem.fromJson(Json.map(e)))
          .toList();

  /** addLibrary：新增文字资料 */
  Future<LibraryItem> addLibrary(
    String kind, {
    String title = '',
    String body = '',
    String mime = 'text/plain',
    String name = '',
    String meta = '',
    bool pinned = false,
  }) async => LibraryItem.fromJson(
    Json.map(
      await json(
        'POST',
        '/api/library',
        body: {
          'kind': kind,
          'title': title,
          'body': body,
          'mime': mime,
          'name': name,
          'meta': meta,
          'pinned': pinned,
        },
      ),
    ),
  );

  /** addLibraryBlob：新增图片或文件资料（内容放在请求体里，最大 25 MB） */
  Future<LibraryItem> addLibraryBlob(
    String kind,
    List<int> bytes, {
    required String mime,
    String name = '',
    String title = '',
    String meta = '',
  }) async => LibraryItem.fromJson(
    Json.map(
      jsonDecode(
        utf8.decode(
          (await send(
            'POST',
            '/api/library/blob',
            query: {
              'kind': kind,
              'mime': mime,
              'name': Uri.encodeComponent(name),
              'title': title,
              if (meta.isNotEmpty) 'meta': meta,
            },
            body: bytes,
            extra: {'Content-Type': mime},
            wait: const Duration(minutes: 5),
          )).bodyBytes,
        ),
      ),
    ),
  );

  /** libraryBlob：下载资料的图片或文件内容 */
  Future<List<int>> libraryBlob(String id) async => (await send(
    'GET',
    '/api/library/${Uri.encodeComponent(id)}/blob',
    wait: const Duration(minutes: 5),
  )).bodyBytes;

  /** patchLibrary：改标题、正文、说明或置顶 */
  Future<LibraryItem> patchLibrary(
    String id, {
    String? title,
    String? body,
    String? meta,
    bool? pinned,
  }) async => LibraryItem.fromJson(
    Json.map(
      await json(
        'PATCH',
        '/api/library/${Uri.encodeComponent(id)}',
        body: {
          'title': ?title,
          'body': ?body,
          'meta': ?meta,
          'pinned': ?pinned,
        },
      ),
    ),
  );

  /** deleteLibrary：删除一条资料 */
  Future<void> deleteLibrary(String id) =>
      send('DELETE', '/api/library/${Uri.encodeComponent(id)}');

  /** clearLibrary：清空某一类里未置顶的资料 */
  Future<void> clearLibrary(String kind) =>
      send('DELETE', '/api/library', query: {'kind': kind});
}

/** ControlScreenFrame：单帧屏幕图像与逻辑尺寸 */
class ControlScreenFrame {
  const ControlScreenFrame({
    required this.displayId,
    required this.logicalWidth,
    required this.logicalHeight,
    required this.imageWidth,
    required this.imageHeight,
    required this.bytes,
  });

  final String displayId;
  final int logicalWidth;
  final int logicalHeight;
  final int imageWidth;
  final int imageHeight;
  final Uint8List bytes;
}
