/**
 * 全局状态：已配对电脑列表与当前电脑，把连接、会话、传输、网络电量变化与局域网发现串联起来。
 */
library;

import '../l10n/app_locale.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/local_db.dart';
import '../data/models.dart';
import '../net/events.dart';
import '../net/lan_bypass.dart';
import 'app_log.dart';
import 'connection.dart';
import 'device_signals.dart';
import 'library_store.dart';
import 'discovery.dart';
import 'phone_space.dart';
import 'sessions_store.dart';
import 'settings.dart';
import 'transfer_manager.dart';
import 'vault.dart';

/** AppPaths：本地目录 */
class AppPaths {
  const AppPaths({required this.temp, required this.received, this.offline});

  /** 下载中的临时文件 */
  final Directory temp;

  /** 收到的文件（按日期分文件夹） */
  final Directory received;

  /** 手机端离线缓存目录 */
  final Directory? offline;

  Directory get offlineDir =>
      offline ?? Directory('${temp.path}${Platform.pathSeparator}offline_cache');
}

/** ConnectionFactory：创建连接，测试时替换 */
typedef ConnectionFactory = HostConnection Function(PairedHost host, String token, Map<String, int> Function() cursors);

/** DiscoveryFactory：创建局域网发现，测试时替换 */
typedef DiscoveryFactory = Discovery Function();

/**
 * HostScope：当前电脑的连接、会话与传输
 */
class HostScope {
  HostScope(this.host, this.conn, this.sessions, this.transfers);

  final PairedHost host;
  final HostConnection conn;
  final SessionsStore sessions;
  final TransferManager transfers;

  /** 资料库：收藏、剪切板、提示词 */
  late final LibraryStore library = LibraryStore(api: () => conn.api);
  final List<StreamSubscription<dynamic>> subs = [];
  LinkState lastLink = LinkState.offline;

  /** dispose：释放 */
  void dispose() {
    for (final s in subs) {
      s.cancel();
    }
    transfers.dispose();
    library.dispose();
    sessions.dispose();
    conn.dispose();
  }
}

/**
 * AppState：全局状态
 */
class AppState extends ChangeNotifier {
  AppState({
    required this.settings,
    required this.db,
    required this.vault,
    required this.paths,
    required this.signals,
    ConnectionFactory? connections,
    DiscoveryFactory? discovery,
    PhoneSpace? phone,
  })  : phone = phone ?? PhoneSpace(settings: settings, fallbackRoot: paths.received),
        _connections = connections ?? ((h, t, c) => HostConnection(host: h, token: t, cursors: c)),
        _discovery = discovery ?? Discovery.new;

  final AppSettings settings;
  final LocalDb db;
  final Vault vault;
  final AppPaths paths;
  final DeviceSignals signals;

  /** 手机工作空间：电脑桌面端可管理，电脑发来的文件也存到这里 */
  final PhoneSpace phone;
  final ConnectionFactory _connections;
  final DiscoveryFactory _discovery;

  List<PairedHost> hosts = [];
  HostScope? scope;
  NetState net = const NetState();
  bool ready = false;
  StreamSubscription<({NetState state, bool networkChanged})>? _signalSub;
  Discovery? _disc;
  StreamSubscription<Found>? _discSub;
  DateTime _lastDiscoverAt = DateTime.fromMillisecondsSinceEpoch(0);

  /** 当前电脑（未配对时为空） */
  PairedHost? get host => scope?.host;

  /**
   * init：读取已配对电脑并连接上次使用的那台
   */
  Future<void> init() async {
    LanBypass.allowProxy = settings.allowProxy;
    hosts = await db.hosts();
    net = await signals.current();
    _signalSub = signals.changes().listen(_onSignal);
    final pick = hosts.where((h) => h.id == settings.currentHost).firstOrNull ?? hosts.firstOrNull;
    if (pick != null) await _open(pick);
    ready = true;
    notifyListeners();
  }

  /** _options：传输设置 */
  QueueOptions _options() => QueueOptions(
        concurrency: settings.concurrency,
        wifiOnly: settings.wifiOnly,
        pauseOnLowBattery: settings.pauseOnLowBattery,
        autoReceive: settings.autoReceive,
      );

  /**
   * _open：打开一台电脑
   *
   * 处理流程：
   * 1、读取令牌（没有令牌视为需要重新配对）
   * 2、创建连接、会话仓库与传输队列并恢复本地数据
   * 3、订阅事件与连接状态，开始连接并启动局域网发现
   */
  Future<void> _open(PairedHost h) async {
    scope?.dispose();
    scope = null;
    // 1、令牌
    final token = await vault.token(h.id);
    if (token == null || token.isEmpty) {
      AppLog.w('app', '电脑 ${h.name} 缺少令牌');
      notifyListeners();
      return;
    }
    // 2、创建
    late final SessionsStore sessions;
    late final HostConnection conn;
    conn = _connections(h, token, () => sessions.cursors())..manualAddress = settings.manualAddress(h.id);
    sessions = SessionsStore(db: db, hostId: h.id, api: () => conn.api)..onRead = _clearNotify;
    final transfers = TransferManager(
      db: db,
      hostId: h.id,
      conn: conn,
      saver: PhoneSpaceSaver(phone, DownloadsSaver(DirSaver(() async => paths.received))),
      tempDir: () async => paths.temp.create(recursive: true),
      options: _options,
    );
    final s = HostScope(h, conn, sessions, transfers);
    conn.onOfflineRetry = () => _refreshDiscovery(s);
    scope = s;
    settings.currentHost = h.id;
    await sessions.init();
    transfers.net = net;
    await transfers.load();
    // 3、订阅与连接
    s.subs.add(conn.events.listen((e) => _onEvent(s, e)));
    conn.addListener(() => _onConn(s));
    unawaited(conn.connect());
    _lastDiscoverAt = DateTime.now();
    unawaited(_discover(s));
    notifyListeners();
  }

  /** foreground：App 在前台（后台时新消息与待审批弹系统通知） */
  bool foreground = true;

  /** onBanner：App 在前台时顶部弹出提醒（由界面设置） */
  void Function({required String kind, required String title, required String body, required String session, String approval})? onBanner;

  /** _onEvent：分发实时事件，并按需提醒（待审批、任务完成、后台新消息） */
  void _onEvent(HostScope s, PdEvent e) {
    final before = e.session.isEmpty ? 0 : s.sessions.unread(e.session);
    final prev = e.session.isEmpty ? null : s.sessions.byId(e.session)?.state;
    s.sessions.onEvent(e);
    if (e.session.isNotEmpty) _remind(s, e, before, prev);
    switch (e.type) {
      case 'outbox.new':
        unawaited(s.transfers.pollOutbox());
      case 'host.status':
        unawaited(s.conn.refreshStatus());
      case 'library.changed':
        unawaited(s.library.refresh(Json.str(e.data['kind'])));
      case 'phone.req':
        unawaited(_phoneReq(s, e.data));
    }
  }

  /**
   * _remind：提醒规则（关闭提醒的会话一律不提醒）
   *
   * 处理流程：
   * 1、识别待审批与本轮完成（执行中回到空闲，打断的不算）
   * 2、后台：弹系统通知，点通知直接进入会话；待审批走单独的响铃渠道
   * 3、前台：待审批与完成时响铃振动，不在该会话里时顶部弹出提醒
   */
  void _remind(HostScope s, PdEvent e, int before, String? prev) {
    final info = s.sessions.byId(e.session);
    if (info?.muted ?? false) return;
    // 重连后补拉到的旧事件（超过 10 分钟，待审批也已过期）不再提醒
    if (e.createdAt > 0 && DateTime.now().millisecondsSinceEpoch - e.createdAt > 10 * 60 * 1000) return;
    // 1、类型
    final approval = e.type == 'approval.request';
    final done = e.type == 'state' && Json.str(e.data['state']) == SessionState.idle && (prev == SessionState.running || prev == SessionState.awaiting);
    final approvalId = approval ? Json.str(e.data['id']) : '';
    final title = info == null ? 'PocketDesk' : (info.isAssistant ? pdTr('文件传输助手') : (info.title.trim().isEmpty ? 'PocketDesk' : info.title.trim()));
    // 2、后台
    if (!foreground) {
      final after = s.sessions.unread(e.session);
      if (approval) {
        unawaited(_notify(s, e.session, after, title: pdTr('需要审批 · ZX0XZ', [title]), body: Json.str(e.data['summary']), approval: approvalId));
      } else if (done) {
        unawaited(_notify(s, e.session, after, title: pdTr('已完成 · ZX0XZ', [title])));
      } else if (after > before) {
        unawaited(_notify(s, e.session, after));
      }
      return;
    }
    // 3、前台
    if (!approval && !done) return;
    final viewing = s.sessions.viewing == e.session;
    if (viewing && done) return;
    unawaited(phone.device.alert().catchError((Object _) {}));
    if (!viewing) {
      onBanner?.call(
        kind: info?.kind ?? '',
        title: approval ? pdTr('需要审批 · ZX0XZ', [title]) : pdTr('已完成 · ZX0XZ', [title]),
        body: approval ? Json.str(e.data['summary']) : (info?.preview ?? ''),
        session: e.session,
        approval: approvalId,
      );
    }
  }

  /** _notifyId：会话对应的通知编号 */
  static int _notifyId(String session) => session.hashCode & 0x3fffffff;

  /** _notify：一个会话一条通知，数字为未读数（桌面图标角标）；点通知进入该会话，待审批时弹出审批 */
  Future<void> _notify(HostScope s, String id, int count, {String? title, String? body, String approval = ''}) async {
    final info = s.sessions.byId(id);
    final name = info == null ? 'PocketDesk' : (info.isAssistant ? pdTr('文件传输助手') : (info.title.trim().isEmpty ? 'PocketDesk' : info.title.trim()));
    final t = title ?? (count > 1 ? pdTr('ZX0XZ（ZX1XZ 条）', [name, count]) : name);
    final b = (body ?? '').isNotEmpty ? body! : (info?.preview ?? pdTr('有新消息'));
    final link = 'pocketdesk://open?session=${Uri.encodeQueryComponent(id)}${approval.isEmpty ? '' : '&approval=${Uri.encodeQueryComponent(approval)}'}';
    try {
      await phone.device.notify(_notifyId(id), t, b, count, link: link, urgent: approval.isNotEmpty);
    } catch (e) {
      AppLog.w('notify', '通知失败：$e');
    }
  }

  /** _clearNotify：会话已读后清除它的通知 */
  void _clearNotify(String id) {
    unawaited(phone.device.cancelNotify(_notifyId(id)).catchError((Object _) {}));
  }

  /** _phoneReq：处理电脑桌面端对手机工作空间的请求并应答 */
  Future<void> _phoneReq(HostScope s, Map<String, dynamic> d) async {
    final id = Json.str(d['id']);
    try {
      final data = await phone.handle(Json.str(d['op']), Json.map(d['args']), s.conn);
      s.conn.send({'type': 'phone.res', 'id': id, 'ok': true, 'data': data});
    } on PhoneFsError catch (e) {
      s.conn.send({'type': 'phone.res', 'id': id, 'ok': false, 'error': e.message});
    } on FileSystemException catch (e) {
      AppLog.w('phone', pdTr('手机文件操作失败：ZX0XZ', [e]));
      s.conn.send({'type': 'phone.res', 'id': id, 'ok': false, 'error': e.osError?.errorCode == 13 ? pdTr('手机没有授权访问这个文件夹') : pdTr('手机上操作失败：ZX0XZ', [e.message])});
    } catch (e) {
      AppLog.w('phone', pdTr('手机文件操作失败：ZX0XZ', [e]));
      s.conn.send({'type': 'phone.res', 'id': id, 'ok': false, 'error': pdTr('手机上操作失败')});
    }
  }

  /** _onConn：连接状态变化，上线后刷新会话并恢复传输 */
  void _onConn(HostScope s) {
    if (scope != s) return;
    final link = s.conn.link;
    if (link != s.lastLink) {
      s.lastLink = link;
      if (link == LinkState.online) {
        AppLog.i('conn', pdTr('已连接 ZX0XZ', [s.conn.kindLabel]));
        unawaited(_learnAddresses(s));
        unawaited(s.sessions.refresh().catchError((Object _) {}));
        unawaited(s.library.refresh(LibraryKind.presets).catchError((Object _) {}));
        s.transfers.onConnected();
      }
    }
    s.transfers.pump();
    notifyListeners();
  }

  /**
   * _learnAddresses：记住电脑当前的全部地址
   * 配对后才装好 Tailscale 等情况下，下次不在同一网络时也能连上
   */
  Future<void> _learnAddresses(HostScope s) async {
    final st = s.conn.status;
    if (st == null) return;
    var changed = false;
    for (final a in st.addresses) {
      if (s.conn.addAddress(a.ip, front: false)) changed = true;
    }
    if (changed) await _saveAddresses(s);
  }

  /** _saveAddresses：保存当前电脑的地址列表 */
  Future<void> _saveAddresses(HostScope s) async {
    await db.saveHost(s.conn.host);
    hosts = await db.hosts();
    notifyListeners();
  }

  /** addAddress：手动添加连接地址（如 Tailscale 名称或自建隧道地址），并立即重新探测 */
  Future<bool> addAddress(String address) async {
    final s = scope;
    if (s == null || !s.conn.addAddress(address, front: false)) return false;
    await _saveAddresses(s);
    unawaited(s.conn.networkChanged());
    return true;
  }

  /** removeAddress：删除一个连接地址 */
  Future<bool> removeAddress(String address) async {
    final s = scope;
    if (s == null || !s.conn.removeAddress(address)) return false;
    if (settings.manualAddress(s.host.id) == address) settings.setManualAddress(s.host.id, '');
    await _saveAddresses(s);
    return true;
  }

  /**
   * useAddress：手动指定连接地址（空为自动选择）并立即连接
   *
   * 连不上时恢复原来的选择，返回 false
   */
  Future<bool> useAddress(String address) async {
    final s = scope;
    if (s == null) return false;
    final before = s.conn.manualAddress;
    s.conn.manualAddress = address;
    final ok = await s.conn.reconnect();
    if (ok) {
      settings.setManualAddress(s.host.id, address);
    } else {
      s.conn.manualAddress = before;
    }
    notifyListeners();
    return ok;
  }

  /** reconnect：手动点击连接当前电脑 */
  Future<bool> reconnect() async => await scope?.conn.reconnect() ?? false;

  /** _onSignal：网络或电量变化 */
  void _onSignal(({NetState state, bool networkChanged}) x) {
    net = x.state;
    final s = scope;
    if (s != null) {
      s.transfers.setNet(x.state);
      if (x.networkChanged && x.state.online) {
        _refreshDiscovery(s);
        unawaited(s.conn.networkChanged());
      }
    }
    notifyListeners();
  }

  /** _refreshDiscovery：网络切换或离线重探时防抖刷新局域网发现 */
  void _refreshDiscovery(HostScope s) {
    if (scope != s) return;
    final now = DateTime.now();
    if (now.difference(_lastDiscoverAt) < const Duration(seconds: 10)) return;
    _lastDiscoverAt = now;
    unawaited(_discover(s));
  }

  /**
   * _discover：局域网发现，电脑 IP 变化后自动加入新地址
   */
  Future<void> _discover(HostScope s) async {
    await _discSub?.cancel();
    _discSub = null;
    await _disc?.stop();
    if (scope != s) return;
    final d = _discovery();
    _disc = d;
    final prefix = s.host.fingerprint.length >= 16 ? s.host.fingerprint.substring(0, 16) : s.host.fingerprint;
    _discSub = d.found.listen((f) async {
      if (scope != s || f.fpPrefix.toLowerCase() != prefix || f.port != s.host.port) return;
      final added = s.conn.addAddress(f.ip);
      if (added) {
        await db.saveHost(s.conn.host);
      }
      if (!s.conn.online || (added && isTailscale(s.conn.address))) {
        unawaited(s.conn.networkChanged());
      }
    });
    await d.start();
  }

  /** onResume：回到前台后立即检查连接 */
  void onResume() {
    foreground = true;
    final s = scope;
    if (s == null) return;
    if (!s.conn.online) _refreshDiscovery(s);
    unawaited(s.conn.networkChanged());
    unawaited(s.transfers.pollOutbox());
  }

  /** settingsChanged：传输设置变化后重新调度 */
  void settingsChanged() => scope?.transfers.setNet(net);

  /** setAllowProxy：切换是否允许通过代理/梯子连接电脑，并立即刷新当前连接 */
  Future<void> setAllowProxy(bool value) async {
    settings.allowProxy = value;
    LanBypass.allowProxy = value;
    notifyListeners();
    final s = scope;
    if (s != null) {
      unawaited(s.conn.reconnect());
    }
  }

  /** addHost：配对成功后切换到新电脑 */
  Future<void> addHost(PairedHost h) async {
    hosts = await db.hosts();
    await _open(h);
  }

  /** switchHost：切换当前电脑 */
  Future<void> switchHost(String id) async {
    final h = hosts.where((x) => x.id == id).firstOrNull;
    if (h == null || h.id == host?.id) return;
    await _open(h);
  }

  /**
   * removeHost：解除配对，删除本地数据与令牌
   */
  Future<void> removeHost(String id) async {
    if (host?.id == id) {
      scope?.dispose();
      scope = null;
      await _disc?.stop();
      _disc = null;
    }
    await vault.deleteToken(id);
    await db.deleteHost(id);
    hosts = await db.hosts();
    if (scope == null && hosts.isNotEmpty) {
      await _open(hosts.first);
    } else if (hosts.isEmpty) {
      settings.currentHost = '';
    }
    notifyListeners();
  }

  /** shareFiles：系统分享进来的文件发到文件传输助手 */
  Future<int> shareFiles(List<({String path, String mime})> files, {String text = ''}) async {
    final s = scope;
    if (s == null) return 0;
    var n = 0;
    for (final f in files) {
      final name = f.path.split(Platform.pathSeparator).last;
      await s.transfers.upload(f.path, name: name, mime: f.mime, target: 'assistant');
      n++;
    }
    if (text.trim().isNotEmpty) {
      try {
        await s.conn.api.assistantText(text.trim());
        n++;
      } catch (e) {
        // 离线时存为无名文本文件进入传输队列，由电脑端按时间戳命名
        AppLog.w('share', '分享文字改为文件发送：$e');
        await paths.temp.create(recursive: true);
        final f = File('${paths.temp.path}${Platform.pathSeparator}share-${DateTime.now().microsecondsSinceEpoch}.txt');
        await f.writeAsString(text.trim());
        await s.transfers.upload(f.path, mime: 'text/plain', target: 'assistant');
        n++;
      }
    }
    return n;
  }

  @override
  void dispose() {
    _signalSub?.cancel();
    unawaited(_discSub?.cancel());
    unawaited(_disc?.stop());
    scope?.dispose();
    super.dispose();
  }
}
