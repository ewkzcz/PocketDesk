/**
 * 网页、前端项目与图表多标签浏览器：
 * - 单/多文件 HTML、Vue/React/Vite 前端工程（静态 dist 与开发服务代理）、SVG 与 Mermaid 渲染
 * - 支持多标签页切换管理、地址栏访问外部网址（如百度）、以及「安卓浏览器尺寸 ↔ 电脑浏览器尺寸」实时切换
 * - 通过本地回环认证代理安全加载配对电脑工作区资源与自签名开发端口，同时兼容无 WebView 平台的组件测试
 */
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/app_state.dart';
import '../../core/connection.dart';
import '../../data/models.dart';
import '../../l10n/app_locale.dart';
import '../../net/api.dart';
import '../chat/mermaid.dart';
import '../tokens.dart';
import 'document_tools.dart';
import '../widgets.dart';

const String kAndroidBrowserUA =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
const String kDesktopBrowserUA =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

/** BrowserViewportMode：浏览器渲染尺寸与 UA 模式 */
enum BrowserViewportMode { android, desktop }

/** isHtmlPath：判断文件扩展名是否为可实时渲染的 HTML / SVG */
bool isHtmlPath(String path) {
  final low = path.toLowerCase();
  return low.endsWith('.html') || low.endsWith('.htm') || low.endsWith('.svg');
}

/** isMermaidPath：是否为 Mermaid 图表文件 */
bool isMermaidPath(String path) {
  final low = path.toLowerCase();
  return low.endsWith('.mmd') || low.endsWith('.mermaid');
}

/** isHtmlCode：判断代码块是否为可实时渲染的 HTML / SVG 内容 */
bool isHtmlCode(String code, {String language = ''}) {
  final lang = language.trim().toLowerCase();
  if (lang == 'html' || lang == 'htm' || lang == 'svg') return true;
  if (lang.isNotEmpty) return false;
  final trimmed = code.trimLeft().toLowerCase();
  return trimmed.startsWith('<!doctype html') || trimmed.startsWith('<html') || trimmed.startsWith('<svg');
}

/** webErrorText：把网页加载失败的底层错误换成用户能看懂的说明 */
String webErrorText(WebResourceError error) {
  switch (error.errorType) {
    case WebResourceErrorType.hostLookup:
    case WebResourceErrorType.connect:
    case WebResourceErrorType.timeout:
    case WebResourceErrorType.io:
      return pdTr('网络暂时不可用，请检查连接后重试');
    default:
      return pdTr('网页暂时打不开，请稍后重试');
  }
}

/** wrapHtmlPreviewDoc：把独立 SVG 包成自适应居中的 HTML 文档；完整 HTML 保持原样 */
String wrapHtmlPreviewDoc(String raw, {bool desktopViewport = false}) {
  final trimmed = raw.trimLeft().toLowerCase();
  final vp = desktopViewport ? 'width=1280,initial-scale=0.8' : 'width=device-width,initial-scale=1';
  if (trimmed.startsWith('<svg') && !trimmed.contains('<html')) {
    return '''<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="$vp">
<style>
  html, body { margin: 0; width: 100%; height: 100%; display: flex; align-items: center; justify-content: center; background: #ffffff; overflow: auto; }
  svg { max-width: 100%; max-height: 100%; height: auto; }
</style>
</head>
<body>$raw</body>
</html>''';
  }
  return raw;
}

/** normalizeBrowserUrl：把用户输入整理为可打开的网址（关键词自动用百度搜索） */
String normalizeBrowserUrl(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return '';
  if (t.startsWith('http://') || t.startsWith('https://') || t.startsWith('about:')) {
    return t;
  }
  if (t.startsWith('localhost') || t.startsWith('127.0.0.1') || RegExp(r'^[\w.-]+\.[a-zA-Z]{2,}(/.*)?$').hasMatch(t)) {
    final scheme = (t.startsWith('localhost') || t.startsWith('127.0.0.1')) ? 'http://' : 'https://';
    return '$scheme$t';
  }
  return 'https://www.baidu.com/s?wd=${Uri.encodeQueryComponent(t)}';
}

/**
 * PreviewLoopbackProxy：本机回环 HTTP/WebSocket 认证代理，让系统 WebView 能无缝访问自签名电脑工作区与 Vite HMR
 */
class PreviewLoopbackProxy {
  PreviewLoopbackProxy._(this._conn, this._server, this._client, this.remotePrefix);

  final HostConnection _conn;
  final HttpServer _server;
  final HttpClient _client;
  final String remotePrefix;

  int get port => _server.port;
  String get origin => 'http://127.0.0.1:$port';

  static Future<PreviewLoopbackProxy> start(HostConnection conn, {String remotePrefix = ''}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = conn.httpClient();
    final prefix = remotePrefix.endsWith('/') && remotePrefix.length > 1 ? remotePrefix.substring(0, remotePrefix.length - 1) : remotePrefix;
    final p = PreviewLoopbackProxy._(conn, server, client, prefix);
    server.listen(p._handle, onError: (_) {});
    return p;
  }

  String _remotePath(String path) => remotePrefix.isEmpty ? path : '$remotePrefix${path == '/' ? '/' : path}';

  Future<void> _handle(HttpRequest req) async {
    try {
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        await _handleWs(req);
        return;
      }
      final base = _conn.baseFor(_conn.address);
      final target = base.replace(path: _remotePath(req.uri.path), query: req.uri.query.isEmpty ? null : req.uri.query);
      final outReq = await _client.openUrl(req.method, target);
      req.headers.forEach((name, values) {
        final low = name.toLowerCase();
        if (low == 'host' || low == 'content-length' || low == 'connection' || low == 'accept-encoding') return;
        for (final v in values) {
          outReq.headers.add(name, v);
        }
      });
      outReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${_conn.token}');
      if (req.method != 'GET' && req.method != 'HEAD') {
        await outReq.addStream(req);
      }
      final resp = await outReq.close();
      req.response.statusCode = resp.statusCode;
      resp.headers.forEach((name, values) {
        final low = name.toLowerCase();
        if (low == 'transfer-encoding' || low == 'content-length' || low == 'content-encoding' || low == 'x-frame-options') return;
        for (final v in values) {
          req.response.headers.add(name, v);
        }
      });
      // 开发服务把重定向写成 http://localhost:5173/... 时，改回本机代理根路径，避免手机跳到自己的 localhost
      final loc = resp.headers.value(HttpHeaders.locationHeader);
      if (loc != null) {
        final u = Uri.tryParse(loc);
        if (u != null && (u.host == 'localhost' || u.host == '127.0.0.1')) {
          req.response.headers.set(HttpHeaders.locationHeader, '${u.path}${u.hasQuery ? '?${u.query}' : ''}');
        }
      }
      await resp.pipe(req.response);
    } catch (e) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        req.response.write('Preview proxy error: $e');
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleWs(HttpRequest req) async {
    final base = _conn.baseFor(_conn.address);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    final target = base.replace(scheme: scheme, path: _remotePath(req.uri.path), query: req.uri.query.isEmpty ? null : req.uri.query);
    final localWs = await WebSocketTransformer.upgrade(req);
    WebSocket? remoteWs;
    try {
      remoteWs = await WebSocket.connect(
        target.toString(),
        headers: {HttpHeaders.authorizationHeader: 'Bearer ${_conn.token}'},
        customClient: _client,
      );
      localWs.listen((d) => remoteWs?.add(d), onDone: () => remoteWs?.close(), onError: (_) => remoteWs?.close());
      remoteWs.listen((d) => localWs.add(d), onDone: () => localWs.close(), onError: (_) => localWs.close());
    } catch (_) {
      await localWs.close();
      await remoteWs?.close();
    }
  }

  Future<void> close() async {
    await _server.close(force: true);
    _client.close(force: true);
  }
}

/** HtmlPreviewView：嵌入式 WebView 实时渲染组件（兼容旧调用方） */
class HtmlPreviewView extends StatefulWidget {
  const HtmlPreviewView({super.key, required this.html, this.viewportMode = BrowserViewportMode.android});

  final String html;
  final BrowserViewportMode viewportMode;

  @override
  State<HtmlPreviewView> createState() => _HtmlPreviewViewState();
}

class _HtmlPreviewViewState extends State<HtmlPreviewView> {
  WebViewController? _web;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  void _initController() {
    if (WebViewPlatform.instance == null) return;
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(widget.viewportMode == BrowserViewportMode.desktop ? kDesktopBrowserUA : kAndroidBrowserUA)
      ..setBackgroundColor(Colors.white)
      ..loadHtmlString(wrapHtmlPreviewDoc(widget.html, desktopViewport: widget.viewportMode == BrowserViewportMode.desktop));
  }

  @override
  void didUpdateWidget(HtmlPreviewView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final web = _web;
    if (web == null) return;
    if (oldWidget.viewportMode != widget.viewportMode) {
      unawaited(web.setUserAgent(widget.viewportMode == BrowserViewportMode.desktop ? kDesktopBrowserUA : kAndroidBrowserUA));
    }
    if (oldWidget.html != widget.html || oldWidget.viewportMode != widget.viewportMode) {
      unawaited(web.loadHtmlString(wrapHtmlPreviewDoc(widget.html, desktopViewport: widget.viewportMode == BrowserViewportMode.desktop)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final web = _web;
    if (web == null) {
      return EmptyHint(
        icon: LucideIcons.eye300,
        text: pdTr('HTML 实时渲染仅在真机页面环境中启用'),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: c.divider, width: 0.5),
      ),
      child: WebViewWidget(controller: web),
    );
  }
}

/**
 * WorkspaceHtmlPreviewView：按工作区真实站点根渲染 HTML / SVG，加载同目录的 CSS、JS 与 /assets 依赖
 * 嵌入代码审查等页面；电脑不可达时退回传入的源码，至少保留原来的单文件渲染能力。
 */
class WorkspaceHtmlPreviewView extends StatefulWidget {
  const WorkspaceHtmlPreviewView({
    super.key,
    required this.wsId,
    required this.relPath,
    this.base = '',
    this.fallbackHtml = '',
    this.viewportMode = BrowserViewportMode.android,
  });

  final String wsId;
  final String relPath;
  final String base;
  final String fallbackHtml;
  final BrowserViewportMode viewportMode;

  @override
  State<WorkspaceHtmlPreviewView> createState() => _WorkspaceHtmlPreviewViewState();
}

class _WorkspaceHtmlPreviewViewState extends State<WorkspaceHtmlPreviewView> {
  WebViewController? _web;
  PreviewLoopbackProxy? _proxy;
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void didUpdateWidget(covariant WorkspaceHtmlPreviewView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wsId != widget.wsId || oldWidget.relPath != widget.relPath || oldWidget.base != widget.base) {
      unawaited(_restart());
    } else if (oldWidget.viewportMode != widget.viewportMode) {
      unawaited(_applyViewport());
    }
  }

  @override
  void dispose() {
    unawaited(_proxy?.close());
    super.dispose();
  }

  Future<void> _restart() async {
    final old = _proxy;
    _proxy = null;
    _web = null;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = '';
      });
    }
    await old?.close();
    if (!mounted) return;
    await _start();
  }

  Future<void> _start() async {
    if (!mounted) return;
    if (WebViewPlatform.instance == null) {
      _fallback();
      return;
    }
    final conn = context.read<AppState>().scope?.conn;
    final api = conn?.api;
    if (conn == null || api == null) {
      _fallback();
      return;
    }
    try {
      final site = await api.previewSiteOpen(widget.wsId, widget.relPath, base: widget.base);
      final entry = '${site['entry'] ?? widget.relPath.split('/').last}';
      final proxy = await PreviewLoopbackProxy.start(conn, remotePrefix: '/api/preview/site/${site['id']}');
      if (!mounted) {
        await proxy.close();
        return;
      }
      final web = _newWeb();
      await web.loadRequest(Uri.parse('${proxy.origin}/${_previewPath(entry)}'));
      if (!mounted) {
        await proxy.close();
        return;
      }
      setState(() {
        _proxy = proxy;
        _web = web;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        if (widget.fallbackHtml.isNotEmpty) {
          _fallback();
        } else {
          setState(() {
            _loading = false;
            _error = e is ApiException ? e.message : pdTr('网页暂时打不开，请稍后重试');
          });
        }
      }
    }
  }

  WebViewController _newWeb() {
    final ua = widget.viewportMode == BrowserViewportMode.desktop ? kDesktopBrowserUA : kAndroidBrowserUA;
    return WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(ua)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(NavigationDelegate(
        onWebResourceError: (e) {
          if (e.isForMainFrame == false || !mounted) return;
          setState(() => _error = webErrorText(e));
        },
      ));
  }

  void _fallback() {
    if (!mounted) return;
    final web = _newWeb();
    unawaited(web.loadHtmlString(wrapHtmlPreviewDoc(widget.fallbackHtml, desktopViewport: widget.viewportMode == BrowserViewportMode.desktop)));
    setState(() {
      _web = web;
      _loading = false;
      _error = '';
    });
  }

  Future<void> _applyViewport() async {
    final web = _web;
    if (web == null) return;
    final ua = widget.viewportMode == BrowserViewportMode.desktop ? kDesktopBrowserUA : kAndroidBrowserUA;
    await web.setUserAgent(ua);
    await web.reload();
  }

  @override
  Widget build(BuildContext context) {
    if (WebViewPlatform.instance == null) {
      return HtmlPreviewView(html: widget.fallbackHtml, viewportMode: widget.viewportMode);
    }
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: context.pd.accent));
    }
    if (_error.isNotEmpty) {
      return EmptyHint(
        icon: LucideIcons.wifiOff300,
        text: _error,
        action: pdTr('重新加载'),
        onAction: _restart,
      );
    }
    if (_web == null) {
      return EmptyHint(icon: LucideIcons.globe300, text: pdTr('电脑不在线'));
    }
    return _ViewportStage(
      mode: widget.viewportMode,
      fitDesktop: true,
      child: WebViewWidget(controller: _web!),
    );
  }
}

String _previewPath(String rel) => rel.split('/').where((s) => s.isNotEmpty).map(Uri.encodeComponent).join('/');

/** HtmlPreviewPage：单文档 HTML / SVG 实时渲染与源码切换页（可一键转入多标签浏览器） */
class HtmlPreviewPage extends StatefulWidget {
  const HtmlPreviewPage({super.key, required this.title, required this.html, this.sessionId = '', this.wsId = '', this.relPath = '', this.ws, this.path = ''});

  final String title;
  final String html;
  final String sessionId;

  /** wsId/relPath：电脑端工作区文件时走真实站点根渲染，保证同目录 CSS/JS 能加载 */
  final String wsId;
  final String relPath;

  /** ws/path：提供问文档 AI 入口 */
  final Workspace? ws;
  final String path;

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  bool _source = false;
  BrowserViewportMode _mode = BrowserViewportMode.android;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Scaffold(
      appBar: PdBar(
        title: widget.title,
        actions: [
          if (widget.ws != null && widget.path.isNotEmpty) DocumentTools(ws: widget.ws!, path: widget.path, chat: true),
          PdIconButton(
            icon: _mode == BrowserViewportMode.android ? LucideIcons.smartphone300 : LucideIcons.monitor300,
            tooltip: _mode == BrowserViewportMode.android ? pdTr('安卓浏览器尺寸') : pdTr('电脑浏览器尺寸'),
            onTap: () => setState(() => _mode = _mode == BrowserViewportMode.android ? BrowserViewportMode.desktop : BrowserViewportMode.android),
          ),
          PdIconButton(
            icon: LucideIcons.globe300,
            tooltip: pdTr('在浏览器标签页打开'),
            onTap: () => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
              builder: (_) => widget.wsId.isNotEmpty && widget.relPath.isNotEmpty
                  ? WebBrowserPage(sessionId: widget.sessionId, workspaceId: widget.wsId, initialWsId: widget.wsId, initialRelPath: widget.relPath, initialTitle: widget.title)
                  : WebBrowserPage(sessionId: widget.sessionId, initialTitle: widget.title, initialHtml: widget.html),
            )),
          ),
          PdIconButton(
            icon: _source ? LucideIcons.eye300 : LucideIcons.code300,
            tooltip: _source ? pdTr('HTML 渲染') : pdTr('查看源码'),
            onTap: () => setState(() => _source = !_source),
          ),
          PdIconButton(
            icon: LucideIcons.copy300,
            tooltip: pdTr('复制代码'),
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: widget.html));
              if (context.mounted) toast(context, pdTr('已复制'));
            },
          ),
        ],
      ),
      backgroundColor: _source ? c.card : Colors.white,
      body: _source
          ? SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                widget.html,
                style: TextStyle(fontSize: 12.5, height: 1.5, color: c.text, fontFamily: PdFont.mono, fontFamilyFallback: PdFont.monoFallback),
              ),
            )
          : widget.wsId.isNotEmpty && widget.relPath.isNotEmpty
              ? WorkspaceHtmlPreviewView(wsId: widget.wsId, relPath: widget.relPath, fallbackHtml: widget.html, viewportMode: _mode)
              : HtmlPreviewView(html: widget.html, viewportMode: _mode),
    );
  }
}

/** _TabKind：浏览器标签类型 */
enum _TabKind { start, url, ws, port, html, mermaid }

class _BrowserTab {
  _BrowserTab({
    required this.id,
    required this.title,
    required this.kind,
    this.url = '',
    this.wsId = '',
    this.relPath = '',
    this.port = 0,
    this.html = '',
    this.devId = '',
    this.siteId = '',
    this.entry = '',
  });

  final String id;
  String title;
  _TabKind kind;
  String url;
  String wsId;
  String relPath;
  int port;
  String html;
  String devId;
  String siteId;
  String entry;
  String loadedUri = '';
  String error = '';

  IconData get icon => switch (kind) {
        _TabKind.start => LucideIcons.layoutGrid300,
        _TabKind.url => LucideIcons.globe300,
        _TabKind.ws => LucideIcons.fileCode300,
        _TabKind.port => LucideIcons.flame300,
        _TabKind.html => LucideIcons.codeXml300,
        _TabKind.mermaid => LucideIcons.gitFork300,
      };
}

/** _BrowserTabStore：在会话切换期间保留已打开的浏览器标签 */
class _BrowserTabStore {
  static final List<_BrowserTab> tabs = [];
  static String activeId = '';
  static BrowserViewportMode viewport = BrowserViewportMode.android;
  static bool fitDesktop = true;
  static int _seq = 1;

  static String nextId() => 'tab-${_seq++}';
}

/** _TabProxyStore：代理端口按标签常驻，重新进入预览页时保持同一个本地源，localStorage 不会丢 */
class _TabProxyEntry {
  _TabProxyEntry(this.conn, this.proxy);
  final HostConnection conn;
  final PreviewLoopbackProxy proxy;
}

class _TabProxyStore {
  static final Map<String, _TabProxyEntry> _items = {};

  static _TabProxyEntry? get(String tabId) => _items[tabId];

  static void put(String tabId, HostConnection conn, PreviewLoopbackProxy proxy) => _items[tabId] = _TabProxyEntry(conn, proxy);

  static Future<void> close(String tabId) async {
    final entry = _items.remove(tabId);
    await entry?.proxy.close();
  }
}

/** _WebViewStore：页面切换时复用同一个 WebView，返回聊天再进来不重新加载 */
class _WebViewStore {
  static final Map<String, WebViewController> _items = {};

  static WebViewController? get(String tabId) => _items[tabId];

  static void put(String tabId, WebViewController controller) => _items[tabId] = controller;

  static void remove(String tabId) => _items.remove(tabId);
}

/**
 * WebBrowserPage：多标签网页、前端项目与图表浏览器（安卓/电脑双尺寸切换）
 */
class WebBrowserPage extends StatefulWidget {
  const WebBrowserPage({
    super.key,
    this.sessionId = '',
    this.workspaceId = '',
    this.cwd = '',
    this.initialUrl = '',
    this.initialTitle = '',
    this.initialHtml = '',
    this.initialMermaid = '',
    this.initialWsId = '',
    this.initialRelPath = '',
    this.initialPort = 0,
    this.initialDevId = '',
    this.ws,
  });

  final String sessionId;
  final String workspaceId;
  final String cwd;
  final Workspace? ws;
  final String initialUrl;
  final String initialTitle;
  final String initialHtml;
  final String initialMermaid;
  final String initialWsId;
  final String initialRelPath;
  final int initialPort;
  final String initialDevId;

  @override
  State<WebBrowserPage> createState() => _WebBrowserPageState();
}

class _WebBrowserPageState extends State<WebBrowserPage> {
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  bool _discoverLoading = false;
  Workspace? _activeWs;
  final Map<String, Workspace> _wsCache = {};
  List<Map<String, dynamic>> _projects = [];
  List<Map<String, dynamic>> _running = [];
  bool _startingDev = false;
  bool _showSource = false;
  bool _fullscreen = false;
  Timer? _pollTimer;

  PdApi? get _api => context.read<AppState>().scope?.conn.api;
  HostConnection? get _conn => context.read<AppState>().scope?.conn;

  _BrowserTab? get _active =>
      _BrowserTabStore.tabs.where((t) => t.id == _BrowserTabStore.activeId).firstOrNull ?? _BrowserTabStore.tabs.firstOrNull;

  @override
  void initState() {
    super.initState();
    _ensureInitialTab();
    _syncUrlField();
    unawaited(_initProxyAndDiscover());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    // 退出浏览器时清理全部标签与代理，下次进入是干净的起始页
    for (final t in List<_BrowserTab>.from(_BrowserTabStore.tabs)) {
      unawaited(_TabProxyStore.close(t.id));
      _WebViewStore.remove(t.id);
    }
    _BrowserTabStore.tabs.clear();
    _BrowserTabStore.activeId = '';
    _urlCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _ensureInitialTab() {
    if (widget.initialMermaid.isNotEmpty) {
      final t = _BrowserTab(
        id: _BrowserTabStore.nextId(),
        title: widget.initialTitle.isEmpty ? 'Mermaid' : widget.initialTitle,
        kind: _TabKind.mermaid,
        html: widget.initialMermaid,
      );
      _BrowserTabStore.tabs.add(t);
      _BrowserTabStore.activeId = t.id;
    } else if (widget.initialHtml.isNotEmpty) {
      final t = _BrowserTab(
        id: _BrowserTabStore.nextId(),
        title: widget.initialTitle.isEmpty ? pdTr('HTML 渲染') : widget.initialTitle,
        kind: _TabKind.html,
        html: widget.initialHtml,
      );
      _BrowserTabStore.tabs.add(t);
      _BrowserTabStore.activeId = t.id;
    } else if (widget.initialUrl.isNotEmpty) {
      final norm = normalizeBrowserUrl(widget.initialUrl);
      final t = _BrowserTab(
        id: _BrowserTabStore.nextId(),
        title: widget.initialTitle.isEmpty ? (Uri.tryParse(norm)?.host ?? norm) : widget.initialTitle,
        kind: _TabKind.url,
        url: norm,
      );
      _BrowserTabStore.tabs.add(t);
      _BrowserTabStore.activeId = t.id;
    } else if (widget.initialPort > 0) {
      final t = _BrowserTab(
        id: _BrowserTabStore.nextId(),
        title: widget.initialTitle.isEmpty ? ':${widget.initialPort}' : widget.initialTitle,
        kind: _TabKind.port,
        port: widget.initialPort,
        devId: widget.initialDevId,
      );
      _BrowserTabStore.tabs.add(t);
      _BrowserTabStore.activeId = t.id;
    } else if (widget.initialDevId.isNotEmpty) {
      // 开发服务还在启动，等 _pollDevPort 拿到端口后再开标签
    } else if (widget.initialWsId.isNotEmpty && widget.initialRelPath.isNotEmpty) {
      // 文件预览等入口等代理就绪后再按工作区文件打开，避免先闪一个空白起始页
    } else if (_BrowserTabStore.tabs.isEmpty) {
      final t = _BrowserTab(id: _BrowserTabStore.nextId(), title: pdTr('工作区与网页'), kind: _TabKind.start);
      _BrowserTabStore.tabs.add(t);
      _BrowserTabStore.activeId = t.id;
    }
  }

  Future<void> _initProxyAndDiscover() async {
    final conn = _conn;
    if (conn != null && conn.hasApi) {
      if (widget.initialDevId.isNotEmpty && widget.initialPort <= 0) {
        _pollDevPort(widget.initialDevId, widget.initialTitle);
      } else if (widget.initialWsId.isNotEmpty && widget.initialRelPath.isNotEmpty) {
        await _openWorkspaceFile({
          'wsId': widget.initialWsId,
          'relPath': widget.initialRelPath,
          'name': widget.initialTitle,
          'kind': isMermaidPath(widget.initialRelPath) ? 'mermaid' : 'html',
        });
      } else {
        final active = _active;
        if (active != null && (active.kind == _TabKind.ws || active.kind == _TabKind.port)) {
          await _prepareTab(active);
        }
      }
    }
    await _discover();
  }

  Future<void> _discover() async {
    final api = _api;
    if (api == null) return;
    if (mounted) setState(() => _discoverLoading = true);
    try {
      final res = await api.previewDiscover(sessionId: widget.sessionId, wsId: widget.workspaceId, cwd: widget.cwd);
      if (!mounted) return;
      setState(() {
        _projects = Json.list(res['projects']).map((e) => Json.map(e)).toList();
        _running = Json.list(res['running']).map((e) => Json.map(e)).toList();
      });
      if (_BrowserTabStore.tabs.length == 1 && _BrowserTabStore.tabs.first.kind == _TabKind.start) {
        if (_running.isNotEmpty && ((_running.first['port'] as num?)?.toInt() ?? 0) > 0) {
          _openPort((_running.first['port'] as num).toInt(), title: '${_running.first['name'] ?? 'App'}', devId: '${_running.first['id'] ?? ''}');
        } else if (_projects.isNotEmpty && '${_projects.first['distPath'] ?? ''}'.isNotEmpty) {
          await _openWorkspaceFile({'wsId': _projects.first['wsId'], 'relPath': _projects.first['distPath'], 'name': '${_projects.first['name']}', 'kind': 'html'});
        }
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _discoverLoading = false);
    }
  }

  void _syncUrlField() {
    final t = _active;
    if (t == null) return;
    _urlCtrl.text = switch (t.kind) {
      _TabKind.start => '',
      _TabKind.url => t.url,
      _TabKind.ws => '/${t.relPath}',
      _TabKind.port => 'http://localhost:${t.port}/',
      _TabKind.html => t.title,
      _TabKind.mermaid => 'mermaid://${t.title}',
    };
  }

  String _resolvedUriFor(_BrowserTab t) {
    final proxy = _TabProxyStore.get(t.id)?.proxy;
    return switch (t.kind) {
      _TabKind.url => t.url,
      _TabKind.ws => proxy == null ? '' : '${proxy.origin}/${_encodeRel(t.entry)}',
      _TabKind.port => proxy == null ? '' : '${proxy.origin}/',
      _ => '',
    };
  }

  String _encodeRel(String rel) => rel.split('/').where((s) => s.isNotEmpty).map(Uri.encodeComponent).join('/');

  /** _ensureTabProxy：每个工作区文件 / 开发端口使用独立回环端口，让 /assets 等根路径依赖正确落到对应站点根 */
  Future<void> _ensureTabProxy(_BrowserTab t) async {
    // 没有 WebView（组件测试、无网页引擎的平台）就不需要本地代理
    if (WebViewPlatform.instance == null) return;
    final conn = _conn;
    if (conn == null || !conn.hasApi) return;
    final prefix = switch (t.kind) {
      _TabKind.ws => t.siteId.isEmpty ? '' : '/api/preview/site/${t.siteId}',
      _TabKind.port => '/api/preview/port/${t.port}',
      _ => '',
    };
    if (prefix.isEmpty) return;
    final existing = _TabProxyStore.get(t.id);
    if (existing != null && existing.conn == conn && existing.proxy.remotePrefix == prefix) return;
    if (existing != null) await _TabProxyStore.close(t.id);
    try {
      final proxy = await PreviewLoopbackProxy.start(conn, remotePrefix: prefix);
      if (!mounted || !_BrowserTabStore.tabs.any((x) => x.id == t.id) || _TabProxyStore.get(t.id) != null) {
        await proxy.close();
        return;
      }
      _TabProxyStore.put(t.id, conn, proxy);
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _prepareTab(_BrowserTab t) async {
    await _ensureTabProxy(t);
    if (!mounted) return;
    if (t.kind == _TabKind.ws) {
      await _ensureWorkspace(t.wsId);
    } else if (_activeWs != null) {
      setState(() => _activeWs = null);
    }
    final ctrl = _controllerFor(t);
    if (ctrl != null) _loadTabIntoController(t, ctrl);
    if (mounted) setState(() {});
  }

  /** _ensureWorkspace：网页标签需要工作区对象才能显示「问文档」 */
  Future<void> _ensureWorkspace(String id) async {
    if (id.isEmpty) return;
    final cached = _wsCache[id] ?? (widget.ws?.id == id ? widget.ws : null);
    if (cached != null) {
      _wsCache[id] = cached;
      if (mounted && _activeWs?.id != id) setState(() => _activeWs = cached);
      return;
    }
    final api = _api;
    if (api == null) return;
    try {
      final list = await api.workspaces();
      final ws = list.where((w) => w.id == id).firstOrNull;
      if (ws == null) return;
      _wsCache[id] = ws;
      if (mounted) setState(() => _activeWs = ws);
    } catch (_) {}
  }

  /** _toggleSource：源码与渲染切换；工作区文件的源码按需读取，避免每次打开都多拉一次文件 */
  Future<void> _toggleSource() async {
    final t = _active;
    if (t == null) return;
    if (!_showSource && t.kind == _TabKind.ws && t.html.isEmpty) {
      final api = _api;
      if (api != null && t.wsId.isNotEmpty && t.relPath.isNotEmpty) {
        try {
          final f = await api.readFile(t.wsId, t.relPath);
          t.html = utf8.decode(f.bytes, allowMalformed: true);
        } catch (_) {}
      }
    }
    if (mounted) setState(() => _showSource = !_showSource);
  }

  WebViewController? _controllerFor(_BrowserTab t) {
    if (WebViewPlatform.instance == null) return null;
    final existing = _WebViewStore.get(t.id);
    if (existing != null) return existing;
    final ua = _BrowserTabStore.viewport == BrowserViewportMode.desktop ? kDesktopBrowserUA : kAndroidBrowserUA;
    late final WebViewController ctrl;
    ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(ua)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (t.error.isEmpty || !mounted) return;
          setState(() => t.error = '');
        },
        onWebResourceError: (e) {
          if (e.isForMainFrame == false || !mounted) return;
          setState(() => t.error = webErrorText(e));
        },
        onPageFinished: (url) async {
          if (!mounted) return;
          if (_BrowserTabStore.viewport == BrowserViewportMode.desktop) {
            unawaited(_applyDesktopViewportScript(ctrl));
          }
          final title = await ctrl.getTitle().catchError((_) => null);
          if (!mounted) return;
          setState(() {
            if (title != null && title.trim().isNotEmpty && t.kind == _TabKind.url) {
              t.title = title.trim();
            }
            if (t.kind == _TabKind.url && url.startsWith('http')) {
              t.url = url;
              t.loadedUri = url;
              if (_active?.id == t.id) _urlCtrl.text = url;
            }
          });
        },
      ));
    _WebViewStore.put(t.id, ctrl);
    _loadTabIntoController(t, ctrl);
    return ctrl;
  }

  Future<void> _applyDesktopViewportScript(WebViewController ctrl) async {
    try {
      await ctrl.runJavaScript(
        "(function(){var m=document.querySelector('meta[name=viewport]');if(!m){m=document.createElement('meta');m.name='viewport';document.head&&document.head.appendChild(m);}m.setAttribute('content','width=1280,initial-scale=0.8');})();",
      );
    } catch (_) {}
  }

  void _loadTabIntoController(_BrowserTab t, WebViewController ctrl, {bool force = false}) {
    if (t.kind == _TabKind.html) {
      final key = 'html:${t.html.hashCode}';
      if (!force && t.loadedUri == key) return;
      t.loadedUri = key;
      unawaited(ctrl.loadHtmlString(wrapHtmlPreviewDoc(t.html, desktopViewport: _BrowserTabStore.viewport == BrowserViewportMode.desktop)));
      return;
    }
    final uri = _resolvedUriFor(t);
    if (uri.isEmpty) {
      // 电脑不在线或本地代理还没就绪：不要留下浏览器自己的错误页
      if (t.kind == _TabKind.ws || t.kind == _TabKind.port) {
        t.error = pdTr('电脑暂时不在线，请检查网络后重试');
      }
      return;
    }
    if (!force && t.loadedUri == uri) return;
    t.loadedUri = uri;
    unawaited(ctrl.loadRequest(Uri.parse(uri)));
  }

  Future<void> _setViewport(BrowserViewportMode mode) async {
    setState(() => _BrowserTabStore.viewport = mode);
    final ua = mode == BrowserViewportMode.desktop ? kDesktopBrowserUA : kAndroidBrowserUA;
    for (final tab in _BrowserTabStore.tabs) {
      final ctrl = _WebViewStore.get(tab.id);
      if (ctrl == null) continue;
      await ctrl.setUserAgent(ua);
      if (tab.kind == _TabKind.html) {
        await ctrl.loadHtmlString(wrapHtmlPreviewDoc(tab.html, desktopViewport: mode == BrowserViewportMode.desktop));
      } else if (tab.kind == _TabKind.url || tab.kind == _TabKind.ws || tab.kind == _TabKind.port) {
        _loadTabIntoController(tab, ctrl, force: true);
      }
    }
  }

  void _selectTab(String id) {
    setState(() {
      _BrowserTabStore.activeId = id;
      _showSource = false;
    });
    _syncUrlField();
    final t = _active;
    if (t != null && t.kind != _TabKind.start && t.kind != _TabKind.mermaid) {
      unawaited(_prepareTab(t));
    }
  }

  void _addStartTab() {
    final t = _BrowserTab(id: _BrowserTabStore.nextId(), title: pdTr('新标签页'), kind: _TabKind.start);
    setState(() {
      _BrowserTabStore.tabs.add(t);
      _BrowserTabStore.activeId = t.id;
      _showSource = false;
    });
    _syncUrlField();
  }

  void _closeTab(String id) {
    unawaited(_TabProxyStore.close(id));
    _WebViewStore.remove(id);
    setState(() {
      _BrowserTabStore.tabs.removeWhere((t) => t.id == id);
      if (_BrowserTabStore.tabs.isEmpty) {
        final t = _BrowserTab(id: _BrowserTabStore.nextId(), title: pdTr('工作区与网页'), kind: _TabKind.start);
        _BrowserTabStore.tabs.add(t);
        _BrowserTabStore.activeId = t.id;
      } else if (_BrowserTabStore.activeId == id) {
        _BrowserTabStore.activeId = _BrowserTabStore.tabs.last.id;
      }
    });
    _syncUrlField();
  }

  void _openUrl(String raw, {String? title, bool newTab = false}) {
    final input = raw.trim();
    if (input.isEmpty) return;
    // 本地端口快捷写法 http://localhost:5173 自动走电脑代理端口
    final localMatch = RegExp(r'^https?://(?:localhost|127\.0\.0\.1):(\d+)(/.*)?$', caseSensitive: false).firstMatch(input);
    if (localMatch != null) {
      final port = int.tryParse(localMatch.group(1) ?? '') ?? 0;
      if (port >= 1024 && port <= 65535) {
        _openPort(port, title: title ?? 'localhost:$port', newTab: newTab);
        return;
      }
    }
    final norm = normalizeBrowserUrl(input);
    final label = title ?? (Uri.tryParse(norm)?.host.isNotEmpty == true ? Uri.parse(norm).host : norm);
    _BrowserTab target;
    if (newTab || _active == null || _active!.kind != _TabKind.start) {
      target = _BrowserTab(id: _BrowserTabStore.nextId(), title: label, kind: _TabKind.url, url: norm);
      _BrowserTabStore.tabs.add(target);
      _BrowserTabStore.activeId = target.id;
    } else {
      target = _active!;
      target.kind = _TabKind.url;
      target.url = norm;
      target.title = label;
    }
    setState(() => _showSource = false);
    _syncUrlField();
    unawaited(_prepareTab(target));
  }

  void _openPort(int port, {String title = '', String devId = '', bool newTab = true}) {
    final existing = _BrowserTabStore.tabs.where((x) => x.kind == _TabKind.port && x.port == port).firstOrNull;
    if (existing != null) {
      existing.devId = devId;
      if (title.isNotEmpty) existing.title = title;
      setState(() {
        _BrowserTabStore.activeId = existing.id;
        _showSource = false;
      });
      _syncUrlField();
      unawaited(_prepareTab(existing));
      return;
    }
    final t = (newTab || _active == null) ? _BrowserTab(id: _BrowserTabStore.nextId(), title: title.isEmpty ? ':$port' : title, kind: _TabKind.port, port: port, devId: devId) : _active!;
    t.kind = _TabKind.port;
    t.port = port;
    t.devId = devId;
    if (title.isNotEmpty) t.title = title;
    if (!_BrowserTabStore.tabs.contains(t)) {
      _BrowserTabStore.tabs.add(t);
    }
    setState(() {
      _BrowserTabStore.activeId = t.id;
      _showSource = false;
    });
    _syncUrlField();
    unawaited(_prepareTab(t));
  }

  Future<void> _openWorkspaceFile(Map<String, dynamic> f) async {
    final wsId = '${f['wsId'] ?? ''}';
    final rel = '${f['relPath'] ?? ''}';
    final name = '${f['name'] ?? rel.split('/').last}';
    final kind = '${f['kind'] ?? 'html'}';
    if (kind == 'mermaid') {
      final existing = _BrowserTabStore.tabs.where((x) => x.kind == _TabKind.mermaid && x.wsId == wsId && x.relPath == rel).firstOrNull;
      if (existing != null) {
        setState(() {
          _BrowserTabStore.activeId = existing.id;
          _showSource = false;
        });
        _syncUrlField();
        return;
      }
      final api = _api;
      if (api == null) return;
      try {
        final fRes = await api.readFile(wsId, rel);
        final code = utf8.decode(fRes.bytes);
        if (!mounted) return;
        final tab = _BrowserTab(id: _BrowserTabStore.nextId(), title: name, kind: _TabKind.mermaid, wsId: wsId, relPath: rel, html: code);
        setState(() {
          _BrowserTabStore.tabs.add(tab);
          _BrowserTabStore.activeId = tab.id;
          _showSource = false;
        });
        _syncUrlField();
      } catch (e) {
        if (mounted) toast(context, pdError('$e'));
      }
      return;
    }
    final api = _api;
    if (api == null) return;
    Map<String, dynamic> site;
    try {
      site = await api.previewSiteOpen(wsId, rel);
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
      return;
    }
    if (!mounted) return;
    final entry = '${site['entry'] ?? rel.split('/').last}';
    final siteId = '${site['id'] ?? ''}';
    final existing = _BrowserTabStore.tabs.where((x) => x.kind == _TabKind.ws && x.wsId == wsId && x.relPath == rel).firstOrNull;
    if (existing != null) {
      // 同一个文件复用原标签和 WebView，避免每次进来都重新加载
      existing.siteId = siteId;
      existing.entry = entry;
      existing.title = name;
      setState(() {
        _BrowserTabStore.activeId = existing.id;
        _showSource = false;
      });
      _syncUrlField();
      await _prepareTab(existing);
      return;
    }
    final tab = _BrowserTab(
      id: _BrowserTabStore.nextId(),
      title: name,
      kind: _TabKind.ws,
      wsId: wsId,
      relPath: rel,
      siteId: siteId,
      entry: entry,
    );
    setState(() {
      _BrowserTabStore.tabs.add(tab);
      _BrowserTabStore.activeId = tab.id;
      _showSource = false;
    });
    _syncUrlField();
    await _prepareTab(tab);
  }

  Future<void> _startProject(Map<String, dynamic> proj) async {
    final api = _api;
    if (api == null || _startingDev) return;
    setState(() => _startingDev = true);
    try {
      final dev = await api.previewDevStart('${proj['wsId']}', '${proj['relDir']}', script: '${proj['defaultScript'] ?? 'dev'}');
      await _discover();
      final port = (dev['port'] as num?)?.toInt() ?? 0;
      final id = '${dev['id'] ?? ''}';
      final name = '${proj['name'] ?? 'App'}';
      if (port > 0) {
        _openPort(port, title: name, devId: id, newTab: true);
      } else if (id.isNotEmpty) {
        if (mounted) toast(context, pdTr('正在启动前端开发服务，请稍候…'));
        _pollDevPort(id, name);
      }
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
    } finally {
      if (mounted) setState(() => _startingDev = false);
    }
  }

  void _pollDevPort(String id, String name) {
    _pollTimer?.cancel();
    var tries = 0;
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (tm) async {
      tries++;
      if (!mounted || tries > 15) {
        tm.cancel();
        return;
      }
      final api = _api;
      if (api == null) return;
      try {
        final dev = await api.previewDevStatus(id);
        final port = (dev['port'] as num?)?.toInt() ?? 0;
        final running = dev['running'] == true;
        if (port > 0) {
          tm.cancel();
          await _discover();
          if (mounted) _openPort(port, title: name, devId: id, newTab: true);
        } else if (!running) {
          tm.cancel();
          if (mounted) toast(context, pdTr('开发服务启动失败：ZX0XZ', ['${dev['error'] ?? ''}']));
        }
      } catch (_) {}
    });
  }

  Future<void> _stopDev(String id) async {
    final api = _api;
    if (api == null) return;
    try {
      await api.previewDevStop(id);
      await _discover();
      if (mounted) toast(context, pdTr('已停止开发服务'));
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final active = _active;
    final isAndroid = _BrowserTabStore.viewport == BrowserViewportMode.android;
    final content = _buildBody(active, isAndroid);
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (did, _) {
        if (!did && _fullscreen) setState(() => _fullscreen = false);
      },
      child: Scaffold(
      appBar: _fullscreen
          ? null
          : PdBar(
              title: active?.title ?? pdTr('网页渲染浏览器'),
              actions: [
                if (active != null && (active.kind == _TabKind.html || active.kind == _TabKind.mermaid || active.kind == _TabKind.ws))
                  PdIconButton(
                    icon: _showSource ? LucideIcons.eye300 : LucideIcons.code300,
                    tooltip: _showSource ? pdTr('渲染视图') : pdTr('源码'),
                    onTap: _toggleSource,
                  ),
                PdIconButton(
                  icon: LucideIcons.folderCode300,
                  tooltip: pdTr('项目与网页起始页'),
                  onTap: _addStartTab,
                ),
                if (_activeWs != null && active != null && active.kind == _TabKind.ws && active.relPath.isNotEmpty)
                  DocumentTools(ws: _activeWs!, path: active.relPath, chat: true),
                if (active != null && active.kind != _TabKind.start)
                  PdIconButton(icon: LucideIcons.maximize300, tooltip: pdTr('全屏'), onTap: () => setState(() => _fullscreen = true)),
                PdIconButton(icon: LucideIcons.x300, tooltip: pdTr('退出'), onTap: () => Navigator.of(context).maybePop()),
              ],
            ),
      body: Stack(children: [
        if (_fullscreen)
          Positioned.fill(child: SafeArea(top: true, bottom: false, child: content))
        else
          Positioned.fill(child: Column(children: [
        // 1、多标签栏（右侧只保留刷新与安卓/电脑视图切换两个按钮）
        Container(
          height: 40,
          decoration: BoxDecoration(color: c.card, border: Border(bottom: BorderSide(color: c.divider, width: 0.5))),
          child: Row(children: [
            Expanded(
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                children: [
                  for (final t in _BrowserTabStore.tabs)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Material(
                        color: t.id == active?.id ? c.accent.withValues(alpha: 0.14) : c.page,
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _selectTab(t.id),
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 165),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(t.icon, size: 13, color: t.id == active?.id ? c.accent : c.text3),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: t.id == active?.id ? c.accent : c.text2, fontWeight: t.id == active?.id ? FontWeight.w600 : FontWeight.normal),
                                ),
                              ),
                              const SizedBox(width: 4),
                              GestureDetector(
                                onTap: () => _closeTab(t.id),
                                child: Icon(LucideIcons.x300, size: 13, color: c.text4),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            PdIconButton(
              icon: LucideIcons.plus300,
              tooltip: pdTr('新建标签页'),
              onTap: _addStartTab,
            ),
            PdIconButton(
              icon: LucideIcons.refreshCw300,
              tooltip: pdTr('刷新'),
              onTap: () {
                final cur = _active;
                if (cur == null) return;
                if (cur.kind == _TabKind.start) {
                  unawaited(_discover());
                  return;
                }
                _WebViewStore.get(cur.id)?.reload();
              },
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6, left: 2),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _setViewport(isAndroid ? BrowserViewportMode.desktop : BrowserViewportMode.android),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: c.accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(isAndroid ? LucideIcons.smartphone300 : LucideIcons.monitor300, size: 14, color: c.accent),
                    const SizedBox(width: 4),
                    Text(isAndroid ? pdTr('安卓尺寸') : pdTr('电脑尺寸'), style: TextStyle(fontSize: 11.5, color: c.accent, fontWeight: FontWeight.w500)),
                  ]),
                ),
              ),
            ),
          ]),
        ),
        // 3、正文区
        Expanded(child: content),
      ])),
        if (_fullscreen)
          Positioned(
            right: 12,
            bottom: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: IconButton(
                      tooltip: pdTr('刷新'),
                      icon: const Icon(LucideIcons.refreshCw300, color: Colors.white),
                      onPressed: () {
                        final cur = _active;
                        if (cur == null) return;
                        if (cur.kind == _TabKind.start) {
                          unawaited(_discover());
                        } else {
                          _WebViewStore.get(cur.id)?.reload();
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: IconButton(
                      tooltip: isAndroid ? pdTr('电脑尺寸') : pdTr('安卓尺寸'),
                      icon: Icon(isAndroid ? LucideIcons.monitor300 : LucideIcons.smartphone300, color: Colors.white),
                      onPressed: () => _setViewport(isAndroid ? BrowserViewportMode.desktop : BrowserViewportMode.android),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: IconButton(
                      tooltip: pdTr('退出全屏'),
                      icon: const Icon(LucideIcons.minimize300, color: Colors.white),
                      onPressed: () => setState(() => _fullscreen = false),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: IconButton(
                      tooltip: pdTr('退出'),
                      icon: const Icon(LucideIcons.x300, color: Colors.white),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ),
                ]),
              ),
            ),
          ),
      ]),
      ),
    );
  }

  Widget _buildBody(_BrowserTab? active, bool isAndroid) {
    final c = context.pd;
    if (active == null || active.kind == _TabKind.start) {
      return _buildStartPage(c);
    }
    if (_showSource && (active.kind == _TabKind.html || active.kind == _TabKind.mermaid || active.kind == _TabKind.ws)) {
      return Container(
        color: c.card,
        width: double.infinity,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: SelectableText(active.html, style: TextStyle(fontSize: 12.5, height: 1.5, color: c.text, fontFamily: PdFont.mono)),
        ),
      );
    }
    if (active.kind == _TabKind.mermaid) {
      return _ViewportStage(
        mode: _BrowserTabStore.viewport,
        fitDesktop: _BrowserTabStore.fitDesktop,
        child: MermaidView(code: active.html, full: true),
      );
    }
    // 网页加载失败：显示应用内的友好提示，不显示浏览器自己的断网页
    if (active.error.isNotEmpty) {
      return EmptyHint(
        icon: LucideIcons.wifiOff300,
        text: active.error,
        action: pdTr('重新加载'),
        onAction: () {
          setState(() => active.error = '');
          final ctrl = _WebViewStore.get(active.id);
          if (ctrl != null) {
            unawaited(ctrl.reload());
          } else {
            unawaited(_prepareTab(active));
          }
        },
      );
    }
    final ctrl = _controllerFor(active);
    if (ctrl == null) {
      return EmptyHint(
        icon: LucideIcons.globe300,
        text: active.kind == _TabKind.html ? active.html : pdTr('正在查看：ZX0XZ（当前环境无 WebView）', [active.url.isEmpty ? active.relPath : active.url]),
      );
    }
    return _ViewportStage(
      mode: _BrowserTabStore.viewport,
      fitDesktop: _BrowserTabStore.fitDesktop,
      child: WebViewWidget(controller: ctrl),
    );
  }

  Widget _buildStartPage(PdColors c) {
    final hasAny = _running.isNotEmpty || _projects.isNotEmpty;
    if (!hasAny) {
      if (_discoverLoading) {
        return const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)));
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 460),
            padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: c.divider, width: 0.8),
            ),
            child: Row(children: [
              Icon(LucideIcons.search300, size: 18, color: c.text3),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: pdTr('搜索网页或输入网址…'),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  onSubmitted: (v) {
                    if (v.trim().isNotEmpty) _openUrl(v, newTab: false);
                  },
                ),
              ),
              FilledButton(
                onPressed: () {
                  final v = _searchCtrl.text.trim();
                  if (v.isNotEmpty) _openUrl(v, newTab: false);
                },
                style: FilledButton.styleFrom(
                  minimumSize: const Size(56, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                ),
                child: Text(pdTr('搜索')),
              ),
            ]),
          ),
        ),
      );
    }
    final searchBar = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 2, 6, 2),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: c.divider, width: 0.8),
        ),
        child: Row(children: [
          Icon(LucideIcons.search300, size: 17, color: c.text3),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: pdTr('搜索网页或输入网址…'),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
              onSubmitted: (v) {
                if (v.trim().isNotEmpty) _openUrl(v, newTab: false);
              },
            ),
          ),
          FilledButton(
            onPressed: () {
              final v = _searchCtrl.text.trim();
              if (v.isNotEmpty) _openUrl(v, newTab: false);
            },
            style: FilledButton.styleFrom(
              minimumSize: const Size(52, 32),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            ),
            child: Text(pdTr('搜索')),
          ),
        ]),
      ),
    );
    return RefreshIndicator(
      onRefresh: _discover,
      child: ListView(padding: const EdgeInsets.only(top: 4, bottom: 28), children: [
        searchBar,
        if (_discoverLoading) const Padding(padding: EdgeInsets.all(16), child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))),
        if (_running.isNotEmpty)
          PdGroup(header: pdTr('运行中的开发服务'), children: [
            for (final d in _running)
              PdCell(
                icon: LucideIcons.flame300,
                tint: PdTint.favorites,
                title: '${d['name'] ?? 'App'} (:${d['port'] ?? 0})',
                subtitle: '${d['relDir'] ?? '.'} · ${d['script'] ?? 'dev'}',
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (((d['port'] as num?)?.toInt() ?? 0) > 0)
                    TextButton(onPressed: () => _openPort((d['port'] as num).toInt(), title: '${d['name']}', devId: '${d['id']}'), child: Text(pdTr('打开'))),
                  IconButton(icon: Icon(LucideIcons.square300, size: 16, color: c.danger), onPressed: () => _stopDev('${d['id']}')),
                ]),
                onTap: ((d['port'] as num?)?.toInt() ?? 0) > 0 ? () => _openPort((d['port'] as num).toInt(), title: '${d['name']}', devId: '${d['id']}') : null,
              ),
          ]),
        if (_projects.isNotEmpty)
          PdGroup(header: pdTr('Vue / React 前端项目'), children: [
            for (final p in _projects)
              PdCell(
                icon: LucideIcons.layers300,
                tint: PdTint.files,
                title: '${p['name']} (${p['framework']})',
                subtitle: '${p['relDir']}${p['distPath'] != null && '${p['distPath']}'.isNotEmpty ? ' · dist' : ''}',
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (p['distPath'] != null && '${p['distPath']}'.isNotEmpty)
                    TextButton(
                      onPressed: () => _openWorkspaceFile({'wsId': p['wsId'], 'relPath': p['distPath'], 'name': '${p['name']} (dist)', 'kind': 'html'}),
                      child: const Text('dist'),
                    ),
                  FilledButton.tonal(
                    onPressed: _startingDev ? null : () => _startProject(p),
                    child: Text(p['active'] != null ? pdTr('打开') : pdTr('启动')),
                  ),
                ]),
              ),
          ]),
      ]),
    );
  }
}

/** _ViewportStage：按安卓浏览器（390px 居中或自适应）或电脑浏览器（1280px 桌面视口缩放/滚动）呈现内容 */
class _ViewportStage extends StatelessWidget {
  const _ViewportStage({required this.mode, required this.fitDesktop, required this.child});

  final BrowserViewportMode mode;
  final bool fitDesktop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return LayoutBuilder(builder: (context, box) {
      if (mode == BrowserViewportMode.android) {
        if (box.maxWidth > 520) {
          return Container(
            color: c.page,
            alignment: Alignment.topCenter,
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Container(
              width: 390,
              height: box.maxHeight - 24,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: c.divider, width: 1.5),
              ),
              clipBehavior: Clip.antiAlias,
              child: child,
            ),
          );
        }
        return Container(color: Colors.white, child: child);
      }
      // 电脑浏览器模式：构造 1280px 桌面视口，在手机窄屏下支持整页适配缩放或 1:1 横向滚动
      final targetHeight = box.maxWidth > 0 ? box.maxHeight * (1280 / box.maxWidth).clamp(1.0, 2.5) : box.maxHeight;
      if (box.maxWidth >= 1100) {
        return Container(color: Colors.white, child: child);
      }
      if (fitDesktop) {
        return Container(
          color: c.page,
          width: box.maxWidth,
          height: box.maxHeight,
          child: FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.topCenter,
            child: SizedBox(width: 1280, height: targetHeight, child: child),
          ),
        );
      }
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(width: 1280, height: box.maxHeight, child: child),
      );
    });
  }
}
