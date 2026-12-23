/**
 * 连接管理：按「局域网 → Tailscale」顺序探测电脑的各个地址，选延迟最低的可用地址，网络变化后自动重连。
 */
library;

import '../l10n/app_locale.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/io_client.dart';

import '../data/models.dart';
import '../net/api.dart';
import '../net/events.dart';
import '../net/pinning.dart';
import '../transfer/tus.dart';
import 'safe_notifier.dart';

/** isTailscale：是否为 Tailscale 地址（100.64.0.0/10 或 fd7a:115c:a1e0::/48） */
bool isTailscale(String ip) {
  final a = InternetAddress.tryParse(ip);
  if (a == null) return ip.endsWith('.ts.net');
  if (a.type == InternetAddressType.IPv4) {
    final b = a.rawAddress;
    return b[0] == 100 && (b[1] & 0xC0) == 64;
  }
  return ip.toLowerCase().startsWith('fd7a:115c:a1e0');
}

/** Probe：一次探测结果 */
class Probe {
  const Probe(this.address, this.latency, this.status);

  final String address;
  final Duration latency;
  final HostStatus status;
}

/** ClientFactory：按指纹创建证书固定的 HttpClient，测试时可替换 */
typedef ClientFactory = HttpClient Function(String fingerprint);

/** ApiFactory：按地址创建接口客户端，测试时可替换 */
typedef ApiFactory = PdApi Function(Uri base, String token);

/**
 * HostConnection：与一台电脑的连接
 */
class HostConnection extends ChangeNotifier with SafeNotifier {
  HostConnection({
    required this.host,
    required this.token,
    required this.cursors,
    ClientFactory? clients,
    this.sockets,
    this.apis,
    this.scheme = 'https',
    this.onOfflineRetry,
  })  : _clients = clients ?? ((fp) => pinnedHttpClient(fp));

  PairedHost host;
  final String token;
  final Map<String, int> Function() cursors;
  final ClientFactory _clients;

  /** 测试时替换 WebSocket 创建方式 */
  final SocketFactory? sockets;

  /** 测试时替换接口客户端 */
  final ApiFactory? apis;
  final String scheme;

  /** 离线重试时通知外部刷新局域网发现 */
  VoidCallback? onOfflineRetry;

  PdApi? _api;
  EventChannel? _events;
  StreamSubscription<LinkState>? _stateSub;
  HostStatus? status;
  String address = '';
  Duration latency = Duration.zero;
  LinkState link = LinkState.offline;
  bool probing = false;
  String lastError = '';

  /** manualAddress：手动选定的连接地址，为空时按局域网优先、延迟最低自动选择 */
  String manualAddress = '';
  Timer? _reprobe;
  Timer? _lanUpgrade;
  int _reprobeSec = 3;
  int _networkGen = 0;

  /** 重新探测期间又收到网络变化，等这一轮结束后再补一次 */
  bool _probeAgain = false;

  /** 走 Tailscale 时试探局域网的间隔，测试时缩短 */
  @visibleForTesting
  Duration lanUpgradeEvery = const Duration(seconds: 30);
  final _eventsOut = StreamController<PdEvent>.broadcast();
  StreamSubscription<PdEvent>? _eventSub;

  /** api：当前可用的接口客户端（未连接时抛错） */
  PdApi get api {
    final a = _api;
    if (a == null) throw ApiException(0, 'offline', pdTr('电脑不在线'));
    return a;
  }

  /** hasApi：是否已选定地址 */
  bool get hasApi => _api != null;

  /** events：事件流（跨重连保持同一个流） */
  Stream<PdEvent> get events => _eventsOut.stream;

  /** send：通过实时连接向电脑发消息 */
  void send(Map<String, dynamic> m) => _events?.send(m);

  /** pingNow：主动检查实时连接是否存活 */
  void pingNow() => _events?.pingNow();

  /** online：事件通道已连通 */
  bool get online => link == LinkState.online;

  /** kindLabel：连接方式 */
  String get kindLabel => address.isEmpty ? '' : (isTailscale(address) ? 'Tailscale' : pdTr('局域网'));

  /** baseFor：某地址的服务地址 */
  Uri baseFor(String addr) => Uri(scheme: scheme, host: addr, port: host.port);

  /** newApi：为某地址创建接口客户端 */
  PdApi newApi(String addr) => apis?.call(baseFor(addr), token) ?? PdApi(base: baseFor(addr), client: IOClient(_clients(host.fingerprint)), token: token);

  /** tus：当前地址的上传客户端 */
  TusClient tus() => TusClient(base: api.base, token: token, client: _clients(host.fingerprint));

  /** httpClient：下载使用的 HttpClient */
  HttpClient httpClient() => _clients(host.fingerprint);

  /**
   * probeAll：并行探测全部地址
   *
   * 处理流程：
   * 1、每个地址请求 /api/host，超时 6 秒（网络抖动时留出足够时间）
   * 2、手动选定了地址时只探测它；否则局域网地址优先，同类地址中选延迟最低的
   */
  Future<Probe?> probeAll() async {
    final manual = host.addresses.contains(manualAddress) ? manualAddress : '';
    return _probe(manual.isEmpty ? host.addresses : [manual], manual: manual);
  }

  /** _probe：并发探测给定地址，局域网优先、同类中选延迟最低；Tailscale 已通时只短暂等待局域网，不被失联旧地址拖满 6 秒 */
  Future<Probe?> _probe(List<String> addrs, {String manual = ''}) async {
    if (addrs.isEmpty) return null;
    final done = Completer<Probe?>();
    final ok = <Probe>[];
    var pendingLan = addrs.where((a) => !isTailscale(a)).length;
    var pendingAll = addrs.length;
    Timer? grace;

    void finish() {
      if (done.isCompleted) return;
      grace?.cancel();
      if (ok.isEmpty) {
        if (manual.isNotEmpty && lastError.isEmpty) lastError = pdTr('连不上指定的地址，可在「已配对的电脑」里改回自动选择');
        done.complete(null);
        return;
      }
      ok.sort((a, b) {
        final ta = isTailscale(a.address) ? 1 : 0;
        final tb = isTailscale(b.address) ? 1 : 0;
        if (ta != tb) return ta - tb;
        return a.latency.compareTo(b.latency);
      });
      done.complete(ok.first);
    }

    for (final addr in addrs) {
      final lan = !isTailscale(addr);
      unawaited(() async {
        final a = newApi(addr);
        final sw = Stopwatch()..start();
        Probe? res;
        try {
          final st = await a.host(wait: const Duration(seconds: 6));
          res = Probe(addr, sw.elapsed, st);
        } on ApiException catch (e) {
          if (e.status == 401) lastError = pdTr('这台手机已被电脑端吊销，请重新配对');
          if (e.code == 'cert') lastError = pdTr('电脑证书与配对时不一致，已拒绝连接');
        } catch (_) {
        } finally {
          a.client.close();
        }
        if (done.isCompleted) return;
        pendingAll--;
        if (lan) pendingLan--;
        if (res != null) {
          ok.add(res);
          if (lan) {
            if (pendingLan <= 0) {
              finish();
              return;
            }
            grace?.cancel();
            grace = Timer(const Duration(milliseconds: 150), finish);
          } else if (pendingLan <= 0) {
            finish();
            return;
          } else {
            grace ??= Timer(const Duration(milliseconds: 1200), finish);
          }
        }
        if (pendingAll <= 0) finish();
      }());
    }
    return done.future;
  }

  /**
   * connect：选择地址并建立事件通道，失败时稍后重试
   */
  Future<bool> connect() async {
    if (disposed) return false;
    if (probing) {
      _probeAgain = true;
      return hasApi;
    }
    probing = true;
    lastError = '';
    notifyListeners();
    try {
      final p = await probeAll();
      if (disposed) return false;
      if (p == null) {
        if (lastError.isEmpty) lastError = pdTr('电脑不在线');
        _scheduleReprobe();
        return false;
      }
      _use(p, refreshClient: link != LinkState.online, reconnectEvents: link != LinkState.online);
      return true;
    } finally {
      probing = false;
      notifyListeners();
      if (_probeAgain && !disposed) {
        _probeAgain = false;
        unawaited(connect());
      }
    }
  }

  /**
   * reconnect：马上重新探测并连接（点击连接或切换地址时用），成功返回 true
   */
  Future<bool> reconnect() async {
    if (disposed) return false;
    if (probing) {
      _probeAgain = true;
      return hasApi;
    }
    probing = true;
    lastError = '';
    notifyListeners();
    try {
      final p = await probeAll();
      if (disposed) return false;
      if (p == null) {
        if (lastError.isEmpty) lastError = pdTr('电脑不在线');
        _scheduleReprobe();
        return false;
      }
      _use(p, refreshClient: true, reconnectEvents: true);
      return true;
    } finally {
      probing = false;
      notifyListeners();
      if (_probeAgain && !disposed) {
        _probeAgain = false;
        unawaited(connect());
      }
    }
  }

  /** _use：切换到探测到的地址，按需重建 HTTP 连接池与事件通道 */
  void _use(Probe p, {bool refreshClient = false, bool reconnectEvents = false}) {
    _reprobe?.cancel();
    _reprobe = null;
    lastError = '';
    final changed = p.address != address;
    address = p.address;
    latency = p.latency;
    status = p.status;
    if (changed || _api == null || refreshClient) {
      _api?.client.close();
      _api = newApi(p.address);
    }
    if (changed || _events == null) {
      _openEvents();
    } else if (reconnectEvents || link != LinkState.online) {
      _events?.reconnectNow();
    }
    _syncLanUpgrade();
  }

  /**
   * _syncLanUpgrade：走 Tailscale 时每 30 秒试一次局域网，通了就切过去
   *
   * 电脑连着手机热点等情况下，手机的网络没有变化，不会触发重新探测；一直走 Tailscale 中转会很慢。
   */
  void _syncLanUpgrade() {
    if (manualAddress.isNotEmpty || !isTailscale(address)) {
      _lanUpgrade?.cancel();
      _lanUpgrade = null;
      return;
    }
    _lanUpgrade ??= Timer.periodic(lanUpgradeEvery, (_) => _tryLan());
  }

  /** _tryLan：只探测局域网地址，有可用的就切换 */
  Future<void> _tryLan() async {
    if (disposed || probing || !isTailscale(address)) return;
    final lan = host.addresses.where((a) => !isTailscale(a)).toList();
    if (lan.isEmpty) return;
    final p = await _probe(lan);
    if (p == null || disposed || !isTailscale(address)) return;
    _use(p);
    notifyListeners();
  }

  /** _openEvents：建立事件通道，把事件转发到统一的事件流 */
  void _openEvents() {
    _stateSub?.cancel();
    _eventSub?.cancel();
    _events?.close();
    final wsUri = baseFor(address).replace(scheme: scheme == 'https' ? 'wss' : 'ws', path: '/ws');
    final ch = EventChannel(uri: wsUri, token: token, cursors: cursors, factory: sockets ?? pinnedSocketFactory(() => _clients(host.fingerprint)));
    _events = ch;
    _stateSub = ch.states.listen((s) {
      link = s;
      notifyListeners();
      if (s == LinkState.online) {
        _reprobeSec = 3;
      } else if (s == LinkState.offline) {
        _scheduleReprobe();
      }
    });
    _eventSub = ch.events.listen(_eventsOut.add);
    ch.connect();
  }

  /** _scheduleReprobe：离线时快速退避重新探测（3、6、12、15 秒） */
  void _scheduleReprobe({bool reset = false}) {
    if (reset) _reprobeSec = 3;
    _reprobe?.cancel();
    final wait = Duration(seconds: _reprobeSec);
    _reprobeSec = (_reprobeSec * 2).clamp(3, 15);
    _reprobe = Timer(wait, () async {
      if (disposed) return;
      try {
        final p = await probeAll();
        if (disposed) return;
        if (p != null && (p.address != address || link != LinkState.online)) {
          _use(p, refreshClient: true, reconnectEvents: true);
          notifyListeners();
        } else if (p == null) {
          onOfflineRetry?.call();
          _scheduleReprobe();
        }
      } catch (_) {
        if (!disposed) _scheduleReprobe();
      }
    });
  }

  /**
   * networkChanged：网络切换或回到前台后重新探测并重建连接
   *
   * 处理流程：
   * 1、先探活现有通道，若已失效能更快显式重连
   * 2、并行探测全部地址；失败时用 1 秒间隔连续重试约 10 秒，给切换流量/热点/Tailscale 留出就绪时间
   * 3、选出可用地址后只重建一次 HTTP 连接池与事件通道，避免重复建连互相打断
   */
  Future<void> networkChanged() async {
    if (disposed) return;
    final gen = ++_networkGen;
    _reprobe?.cancel();
    _reprobe = null;
    _reprobeSec = 3;
    _events?.pingNow();
    notifyListeners();
    await _probeAfterNetwork(gen);
  }

  /** _probeAfterNetwork：网络切换后的探测；前几秒网络可能还没就绪，连续快速重试 */
  Future<void> _probeAfterNetwork(int gen) async {
    var attempt = 0;
    while (!disposed && gen == _networkGen && attempt < 10) {
      attempt++;
      final p = await probeAll();
      if (disposed || gen != _networkGen) return;
      if (p != null) {
        _use(p, refreshClient: true, reconnectEvents: true);
        notifyListeners();
        return;
      }
      if (attempt >= 10) break;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (disposed || gen != _networkGen) return;
    onOfflineRetry?.call();
    _events?.pingNow();
    _scheduleReprobe(reset: true);
  }

  /** refreshStatus：重新读取电脑信息（功能开关、Agent） */
  Future<void> refreshStatus() async {
    if (_api == null || disposed) return;
    try {
      status = await api.host(wait: const Duration(seconds: 20));
      notifyListeners();
    } on ApiException {
      // 离线时保持旧信息
    }
  }

  /** debugOnline：测试时直接标记为已连接（不建立事件通道） */
  @visibleForTesting
  void debugOnline(String addr, HostStatus st, {Duration latency = const Duration(milliseconds: 12)}) {
    address = addr;
    status = st;
    this.latency = latency;
    _api = newApi(addr);
    link = LinkState.online;
    notifyListeners();
  }

  /** addAddress：加入新的候选地址（局域网发现的放最前，其余追加在后），已有时返回 false */
  bool addAddress(String ip, {bool front = true}) {
    final a = ip.trim();
    if (a.isEmpty || host.addresses.contains(a)) return false;
    host = host.copyWith(addresses: front ? [a, ...host.addresses] : [...host.addresses, a]);
    return true;
  }

  /** removeAddress：删除一个候选地址（至少保留一个） */
  bool removeAddress(String ip) {
    if (!host.addresses.contains(ip) || host.addresses.length <= 1) return false;
    host = host.copyWith(addresses: host.addresses.where((a) => a != ip).toList());
    if (manualAddress == ip) manualAddress = '';
    notifyListeners();
    return true;
  }

  @override
  void dispose() {
    _networkGen++;
    _reprobe?.cancel();
    _lanUpgrade?.cancel();
    _stateSub?.cancel();
    _eventSub?.cancel();
    _events?.close();
    _api?.client.close();
    _eventsOut.close();
    super.dispose();
  }
}
