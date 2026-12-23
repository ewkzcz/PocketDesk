/**
 * 事件通道：WebSocket 连接电脑，连接后按各会话游标补拉缺失事件，25 秒心跳，断线按指数退避重连。
 */
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../data/models.dart';

/** 连接状态 */
enum LinkState { connecting, online, offline }

/** SocketFactory：创建连接的函数，测试时可替换 */
typedef SocketFactory = WebSocketChannel Function(Uri uri, Map<String, String> headers);

/** defaultSocketFactory：使用证书固定的 HttpClient 建立连接，握手完成后及时释放临时 HttpClient */
SocketFactory pinnedSocketFactory(HttpClient Function() client) => (uri, headers) {
  final c = client();
  final ch = IOWebSocketChannel.connect(uri, headers: headers, customClient: c, connectTimeout: const Duration(seconds: 30));
  unawaited(ch.ready.then((_) => c.close(), onError: (_) => c.close(force: true)));
  return ch;
};

/**
 * EventChannel：一台电脑的事件通道
 */
class EventChannel {
  EventChannel({required this.uri, required this.token, required this.factory, required this.cursors});

  final Uri uri;
  final String token;
  final SocketFactory factory;

  /** 各会话已收到的最后序号，重连时发给电脑补发 */
  final Map<String, int> Function() cursors;

  final _events = StreamController<PdEvent>.broadcast();
  final _state = StreamController<LinkState>.broadcast();
  WebSocketChannel? _ch;
  StreamSubscription<dynamic>? _sub;
  Timer? _ping;
  Timer? _pong;
  Timer? _watchdog;
  Timer? _retry;
  Timer? _grace;
  int _backoff = 1;
  bool _closed = false;
  LinkState _current = LinkState.offline;

  /** events：会话事件与全局事件 */
  Stream<PdEvent> get events => _events.stream;

  /** states：连接状态变化 */
  Stream<LinkState> get states => _state.stream;

  /** state：当前连接状态 */
  LinkState get state => _current;

  /** 心跳间隔、pong 超时与断线判定时长；网络不稳定时给足等待，避免来回跳成离线 */
  static const pingEvery = Duration(seconds: 20);
  static const pongWait = Duration(seconds: 15);
  static const deadAfter = Duration(seconds: 70);

  /** 在线后短暂断开先显示「连接中」，超过这个时间仍连不上才标为离线 */
  static const offlineGrace = Duration(seconds: 10);

  /**
   * connect：建立连接
   *
   * 处理流程：
   * 1、创建 WebSocket 并发送 hello（带游标）
   * 2、收到消息时刷新存活计时，ping 立即回应，其余转为事件
   * 3、连接出错或关闭时安排重连
   */
  void connect() {
    if (_closed) return;
    _teardown();
    _setState(LinkState.connecting);
    try {
      // 1、连接与 hello
      final ch = factory(uri, {'Authorization': 'Bearer $token'});
      _ch = ch;
      // 握手失败会同时出现在 ready 与 stream 上，统一由 stream 的 onError 处理
      unawaited(ch.ready.catchError((Object _) {}));
      ch.sink.add(jsonEncode({'type': 'hello', 'cursors': cursors()}));
      _armWatchdog();
      // 2、消息
      _sub = ch.stream.listen((raw) {
        _pong?.cancel();
        _pong = null;
        _armWatchdog();
        final m = raw is String ? jsonDecode(raw) : null;
        if (m is! Map) return;
        final e = PdEvent.fromJson(m.cast<String, dynamic>());
        switch (e.type) {
          case 'ping':
            _sendRaw({'type': 'pong'});
          case 'pong':
            break;
          case 'ready':
            _backoff = 1;
            _grace?.cancel();
            _grace = null;
            _setState(LinkState.online);
            _startPing();
            _events.add(e);
          default:
            _events.add(e);
        }
      }, onError: (_) => _drop(), onDone: _drop, cancelOnError: true);
    } catch (_) {
      _drop();
    }
  }

  /** send：向电脑发一条消息（如手机文件请求的应答），未连接时丢弃 */
  void send(Map<String, dynamic> m) => _sendRaw(m);

  /** _sendRaw：发送文本帧 */
  void _sendRaw(Map<String, dynamic> m) {
    try {
      _ch?.sink.add(jsonEncode(m));
    } catch (_) {
      // 连接已断开，由重连逻辑处理
    }
  }

  /** _sendPing：发一次心跳并要求短时间内收到回应 */
  void _sendPing() {
    if (_closed || _current != LinkState.online) return;
    _sendRaw({'type': 'ping'});
    _pong ??= Timer(pongWait, _drop);
  }

  /** pingNow：主动探测连接是否仍存活 */
  void pingNow() => _sendPing();

  /** _startPing：定时心跳 */
  void _startPing() {
    _ping?.cancel();
    _ping = Timer.periodic(pingEvery, (_) => _sendPing());
  }

  /** _armWatchdog：30 秒没有任何消息判定断线 */
  void _armWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer(deadAfter, _drop);
  }

  /**
   * _drop：断开并按 1、2、4…30 秒退避重连
   *
   * 处理流程：
   * 1、立即清理当前连接
   * 2、在线过就先进「连接中」，10 秒内连不上再标为离线，避免网络抖动时界面来回跳
   * 3、安排下一次重连
   */
  void _drop() {
    _teardown();
    if (_closed) return;
    if (_current == LinkState.online) {
      _setState(LinkState.connecting);
      _grace?.cancel();
      _grace = Timer(offlineGrace, () {
        _grace = null;
        if (!_closed && _current != LinkState.online) {
          _setState(LinkState.offline);
        }
      });
    } else if (_grace == null) {
      _setState(LinkState.offline);
    }
    _retry?.cancel();
    _retry = Timer(Duration(seconds: _backoff), connect);
    _backoff = (_backoff * 2).clamp(1, 30);
  }

  /** reconnectNow：网络切换后立即重连 */
  void reconnectNow() {
    if (_closed) return;
    _retry?.cancel();
    _grace?.cancel();
    _grace = null;
    _backoff = 1;
    _teardown();
    connect();
  }

  /** _teardown：释放当前连接 */
  void _teardown() {
    _ping?.cancel();
    _pong?.cancel();
    _pong = null;
    _watchdog?.cancel();
    _sub?.cancel();
    _sub = null;
    try {
      _ch?.sink.close();
    } catch (_) {
      // 忽略关闭错误
    }
    _ch = null;
  }

  /** _setState：更新并广播连接状态 */
  void _setState(LinkState s) {
    if (_current == s) return;
    _current = s;
    if (!_state.isClosed) _state.add(s);
  }

  /** close：永久关闭 */
  Future<void> close() async {
    _closed = true;
    _retry?.cancel();
    _grace?.cancel();
    _grace = null;
    _teardown();
    _setState(LinkState.offline);
    await _events.close();
    await _state.close();
  }
}
