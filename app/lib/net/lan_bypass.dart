/**
 * 局域网直连通道：手机开启代理或 VPN 时，绕过代理与 TUN 虚拟网卡直连物理局域网，同时保留系统路由兜底。
 */
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/** LanNetworkStatus：底层网络接口摘要 */
typedef LanNetworkStatus = ({bool vpn, bool wifi});

/** LanTunnel：原生局域网隧道句柄 */
typedef LanTunnel = ({int id, int port});

/** isTailscaleAddress：是否为 Tailscale 地址（100.64.0.0/10、fd7a:115c:a1e0::/48 或 *.ts.net） */
bool isTailscaleAddress(String host) {
  final clean = _stripHost(host);
  final a = InternetAddress.tryParse(clean);
  if (a == null) return clean.toLowerCase().endsWith('.ts.net');
  if (a.type == InternetAddressType.IPv4) {
    final b = a.rawAddress;
    return b[0] == 100 && (b[1] & 0xC0) == 64;
  }
  return clean.toLowerCase().startsWith('fd7a:115c:a1e0');
}

/** isPrivateLanHost：是否为可通过本地物理网卡直连的私有/链路本地 IP（排除回环、Tailscale 与 Clash Fake-IP） */
bool isPrivateLanHost(String host) {
  final clean = _stripHost(host);
  final ip = InternetAddress.tryParse(clean);
  if (ip == null || ip.isLoopback || isTailscaleAddress(clean)) return false;
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4) {
    if (b[0] == 10) return true;
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
    if (b[0] == 192 && b[1] == 168) return true;
    if (b[0] == 169 && b[1] == 254) return true;
    return false;
  }
  // IPv6：唯一本地地址（fc00::/7，已排除 Tailscale）与链路本地地址（fe80::/10）
  if ((b[0] & 0xfe) == 0xfc) return true;
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true;
  return false;
}

/** _stripHost：去掉方括号与 IPv6 区域编号 */
String _stripHost(String host) {
  var s = host.trim();
  if (s.startsWith('[') && s.endsWith(']') && s.length >= 2) {
    s = s.substring(1, s.length - 1);
  }
  final pct = s.indexOf('%');
  return pct > 0 ? s.substring(0, pct) : s;
}

/**
 * LanBypass：处理手机端开启梯子时的局域网直连与网络状态识别
 */
class LanBypass {
  static const _channel = MethodChannel('pocketdesk/network');

  /** allowProxy：是否允许连接电脑时走系统代理或梯子（默认关闭，局域网直连并绕开梯子） */
  static bool allowProxy = false;

  /** 测试时替换平台判断 */
  @visibleForTesting
  static bool Function()? isMobileOverride;

  /** 测试时替换底层网络状态查询 */
  @visibleForTesting
  static Future<LanNetworkStatus> Function()? statusOverride;

  /** 测试时替换原生直连隧道建立 */
  @visibleForTesting
  static Future<LanTunnel?> Function(String host, int port, Duration timeout)? openTunnelOverride;

  /** 测试时替换原生隧道关闭 */
  @visibleForTesting
  static Future<void> Function(int id)? closeTunnelOverride;

  /** 测试时替换回环连接 */
  @visibleForTesting
  static Future<Socket> Function(Object host, int port)? loopbackConnectOverride;

  /** 测试时替换系统默认 Socket.startConnect */
  @visibleForTesting
  static Future<ConnectionTask<Socket>> Function(Object host, int port)? defaultStartConnectOverride;

  /** _isMobile：当前是否运行在移动端平台 */
  static bool get _isMobile => isMobileOverride?.call() ?? (Platform.isAndroid || Platform.isIOS);

  /**
   * status：查询是否存在活跃 VPN 与物理 Wi-Fi/以太网接口
   *
   * 处理流程：
   * 1、非移动端直接返回全 false
   * 2、通过原生通道读取实时网卡状态，异常时静默退回 false
   */
  static Future<LanNetworkStatus> status() async {
    if (statusOverride != null) return statusOverride!();
    if (!_isMobile) return (vpn: false, wifi: false);
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('networkStatus');
      return (vpn: raw?['vpn'] == true, wifi: raw?['wifi'] == true);
    } catch (_) {
      return (vpn: false, wifi: false);
    }
  }

  /**
   * connectionFactory：生成支持 TLS 证书校验与移动端局域网绕过的 HttpClient.connectionFactory
   *
   * 处理流程：
   * 1、直连模式下对 https/wss 负责升级为 SecureSocket，保持证书固定校验完整生效
   * 2、移动端访问私有局域网 IP 时先走绕过 VPN 的物理网卡直连，并保留系统路由兜底
   */
  static Future<ConnectionTask<Socket>> Function(Uri uri, String? proxyHost, int? proxyPort) connectionFactory({
    SecurityContext? context,
    bool Function(X509Certificate cert, String host, int port)? onBadCertificate,
    bool Function()? allowProxyOverride,
    Duration directTimeout = const Duration(seconds: 4),
    Duration fallbackDelay = const Duration(milliseconds: 250),
  }) {
    return (Uri uri, String? proxyHost, int? proxyPort) async {
      final port = uri.hasPort ? uri.port : (uri.scheme == 'https' || uri.scheme == 'wss' ? 443 : 80);
      final isSecure = uri.scheme == 'https' || uri.scheme == 'wss';
      final useProxy = allowProxyOverride?.call() ?? allowProxy;
      // 1、显式代理场景仅建立明文 TCP，由 HttpClient 发起 CONNECT 后再做 TLS
      if (proxyHost != null && proxyHost.isNotEmpty) {
        return _startDefaultConnect(proxyHost, proxyPort ?? port);
      }
      // 2、开启允许代理、非移动端或非私有局域网 IP 时，直接按系统路由建连
      if (useProxy || !_isMobile || !isPrivateLanHost(uri.host)) {
        if (!isSecure) return _startDefaultConnect(uri.host, port);
        final task = await SecureSocket.startConnect(
          uri.host,
          port,
          context: context,
          onBadCertificate: onBadCertificate == null ? null : (cert) => onBadCertificate(cert, uri.host, port),
        );
        return ConnectionTask.fromSocket<Socket>(task.socket, task.cancel);
      }
      // 3、移动端私有局域网 IP：原生物理网卡直连 + 系统默认路由兜底，并在需要时升级 TLS
      final rawTask = await _connectWithFallback(uri.host, port, directTimeout, fallbackDelay);
      if (!isSecure) return rawTask;
      return _secureRawTask(rawTask, uri.host, port, context: context, onBadCertificate: onBadCertificate);
    };
  }

  /**
   * connect：建立原始 TCP 连接（不自动做 TLS 握手），供测试与明文场景直接调用
   */
  static Future<ConnectionTask<Socket>> connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort, {
    bool Function()? allowProxyOverride,
    Duration directTimeout = const Duration(seconds: 4),
    Duration fallbackDelay = const Duration(milliseconds: 250),
  }) {
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' || uri.scheme == 'wss' ? 443 : 80);
    final useProxy = allowProxyOverride?.call() ?? allowProxy;
    if (proxyHost != null && proxyHost.isNotEmpty) {
      return _startDefaultConnect(proxyHost, proxyPort ?? port);
    }
    if (useProxy || !_isMobile || !isPrivateLanHost(uri.host)) {
      return _startDefaultConnect(uri.host, port);
    }
    return _connectWithFallback(uri.host, port, directTimeout, fallbackDelay);
  }

  /** _secureRawTask：把已建立的原始 TCP 连接任务升级为带证书校验的 SecureSocket 任务 */
  static ConnectionTask<Socket> _secureRawTask(
    ConnectionTask<Socket> rawTask,
    String host,
    int port, {
    SecurityContext? context,
    bool Function(X509Certificate cert, String host, int port)? onBadCertificate,
  }) {
    var canceled = false;
    Socket? activeRaw;
    final secured = rawTask.socket.then((raw) async {
      if (canceled) {
        raw.destroy();
        throw const SocketException('Connection attempt cancelled');
      }
      activeRaw = raw;
      try {
        return await SecureSocket.secure(
          raw,
          host: host,
          context: context,
          onBadCertificate: onBadCertificate == null ? null : (cert) => onBadCertificate(cert, host, port),
        );
      } catch (_) {
        raw.destroy();
        rethrow;
      }
    });
    return ConnectionTask.fromSocket<Socket>(secured, () {
      canceled = true;
      rawTask.cancel();
      activeRaw?.destroy();
    });
  }

  /** _connectWithFallback：优先走绕过 VPN 的物理网卡隧道，并保留系统默认路由兜底 */
  static Future<ConnectionTask<Socket>> _connectWithFallback(
    String host,
    int port,
    Duration directTimeout,
    Duration fallbackDelay,
  ) async {
    final completer = Completer<Socket>();
    Timer? fallbackTimer;
    ConnectionTask<Socket>? fallbackTask;
    int? tunnelId;
    var canceled = false;
    var bypassFinished = false;
    var fallbackFinished = false;
    Object? lastError;

    void finishErrorIfBothDone() {
      if (completer.isCompleted) return;
      if (bypassFinished && fallbackFinished) {
        completer.completeError(lastError ?? SocketException('Failed to connect $host:$port'));
      }
    }

    void startFallback() {
      if (canceled || completer.isCompleted || fallbackTask != null) return;
      fallbackTimer?.cancel();
      fallbackTimer = null;
      unawaited(() async {
        try {
          final task = await _startDefaultConnect(host, port);
          if (canceled || completer.isCompleted) {
            task.cancel();
            unawaited(task.socket.then((s) => s.destroy(), onError: (_) {}));
            return;
          }
          fallbackTask = task;
          final sock = await task.socket;
          if (canceled || completer.isCompleted) {
            sock.destroy();
            return;
          }
          fallbackTimer?.cancel();
          if (tunnelId != null) unawaited(_closeTunnel(tunnelId!));
          completer.complete(sock);
        } catch (e) {
          lastError ??= e;
          fallbackFinished = true;
          finishErrorIfBothDone();
        }
      }());
    }

    fallbackTimer = Timer(fallbackDelay, startFallback);

    unawaited(() async {
      try {
        final tunnel = await _openTunnel(host, port, directTimeout);
        if (canceled || completer.isCompleted) {
          if (tunnel != null) unawaited(_closeTunnel(tunnel.id));
          return;
        }
        if (tunnel == null) {
          bypassFinished = true;
          startFallback();
          return;
        }
        tunnelId = tunnel.id;
        final sock = await _connectLoopback(tunnel.port);
        if (canceled || completer.isCompleted) {
          sock.destroy();
          unawaited(_closeTunnel(tunnel.id));
          return;
        }
        fallbackTimer?.cancel();
        fallbackTask?.cancel();
        unawaited(fallbackTask?.socket.then((s) => s.destroy(), onError: (_) {}) ?? Future<void>.value());
        completer.complete(sock);
      } catch (e) {
        lastError = e;
        bypassFinished = true;
        if (tunnelId != null) unawaited(_closeTunnel(tunnelId!));
        startFallback();
        finishErrorIfBothDone();
      }
    }());

    return ConnectionTask.fromSocket(completer.future, () {
      canceled = true;
      fallbackTimer?.cancel();
      fallbackTask?.cancel();
      if (tunnelId != null) unawaited(_closeTunnel(tunnelId!));
      if (!completer.isCompleted) {
        completer.completeError(const SocketException('Connection attempt cancelled'));
      }
    });
  }

  /** _startDefaultConnect：调用系统默认 Socket.startConnect */
  static Future<ConnectionTask<Socket>> _startDefaultConnect(Object host, int port) {
    final override = defaultStartConnectOverride;
    if (override != null) return override(host, port);
    return Socket.startConnect(host, port);
  }

  /** _connectLoopback：连接原生层开启的本机回环端口 */
  static Future<Socket> _connectLoopback(int port) {
    final override = loopbackConnectOverride;
    if (override != null) return override(InternetAddress.loopbackIPv4, port);
    return Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 3));
  }

  /** _openTunnel：请求原生层建立直连物理网卡的 TCP 隧道，未开 VPN 或无物理网卡时返回 null */
  static Future<LanTunnel?> _openTunnel(String host, int port, Duration timeout) async {
    final override = openTunnelOverride;
    if (override != null) return override(host, port, timeout);
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('connectLan', {
        'host': host,
        'port': port,
        'timeoutMs': timeout.inMilliseconds,
      });
      if (res == null) return null;
      final id = res['id'];
      final localPort = res['port'];
      if (id is int && localPort is int && localPort > 0) {
        return (id: id, port: localPort);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /** _closeTunnel：关闭原生层隧道 */
  static Future<void> _closeTunnel(int id) async {
    final override = closeTunnelOverride;
    if (override != null) {
      await override(id);
      return;
    }
    try {
      await _channel.invokeMethod<void>('closeLan', {'id': id});
    } catch (_) {
      // 隧道已结束或通道不可用时忽略
    }
  }
}
