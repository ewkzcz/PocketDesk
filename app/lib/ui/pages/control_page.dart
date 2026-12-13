/**
 * 电脑遥控页：支持触控板、屏幕点选（多屏切换与双指缩放）、窗口切换、快捷键与中文直输，退出自动释放按键与防熄屏。
 */
library;

import '../../l10n/app_locale.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../../net/events.dart';
import '../tokens.dart';
import '../widgets.dart';
import '../pick.dart';

enum _ControlViewMode { touchpad, screen }

/**
 * ControlPage：手机控制电脑鼠键、窗口与屏幕
 */
class ControlPage extends StatefulWidget {
  const ControlPage({super.key, this.socketFactory});

  final SocketFactory? socketFactory;

  @override
  State<ControlPage> createState() => _ControlPageState();
}

class _ControlPageState extends State<ControlPage> with WidgetsBindingObserver {
  ControlState? _state;
  String _error = '';
  bool _loading = true;
  bool _connected = false;
  bool _disposed = false;
  _ControlViewMode _mode = _ControlViewMode.screen;
  double _sensitivity = 1.4;
  bool _dragLocked = false;
  bool _zoomScreen = false;
  bool _screenLandscape = false;
  bool _buttonsOnRight = true;
  bool _togglingEnabled = false;
  bool _customKeys = false;
  bool _uploading = false;
  List<Picked> _pendingUploads = [];
  String _uploadStatus = '';
  final Set<String> _comboMods = {};
  final List<String> _comboKeys = [];
  final Set<String> _stickyMods = {};
  final TextEditingController _textCtrl = TextEditingController();
  final FocusNode _textFocus = FocusNode();

  WebSocketChannel? _ch;
  StreamSubscription<dynamic>? _sub;
  Timer? _hbTimer;
  Timer? _moveFlush;
  Timer? _screenTimer;
  double _accDx = 0;
  double _accDy = 0;
  ControlScreenFrame? _frame;
  bool _fetchingFrame = false;
  Offset? _lastImgTap;
  int _switchTick = 0;

  // 触控板指针状态跟踪
  final Map<int, Offset> _pointers = {};
  Offset? _lastCentroid;
  double _travel = 0;
  DateTime _downAt = DateTime.now();
  int _maxFingers = 0;
  Offset? _gestureStart;
  Offset? _gestureLast;
  double _pinchStart = 0;
  double _pinchLast = 0;
  DateTime _lastTapAt = DateTime.fromMillisecondsSinceEpoch(0);

  HostScope? _cachedScope;
  HostScope? get _scope {
    if (mounted) _cachedScope = context.read<AppState>().scope;
    return _cachedScope;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cachedScope = context.read<AppState>().scope;
    _init();
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _teardown();
    _textCtrl.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 切后台或锁屏前立刻释放锁与按下的修饰键，避免目标电脑卡键和长期亮屏
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _teardown();
    } else if (state == AppLifecycleState.resumed &&
        !_connected &&
        !_disposed) {
      _init();
    }
  }

  Future<void> _init() async {
    final scope = _scope;
    if (scope == null) {
      setState(() {
        _loading = false;
        _error = pdTr('请先配对电脑');
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final st = await scope.conn.api.controlStatus();
      if (!mounted || _disposed) return;
      setState(() {
        _state = st;
        _loading = false;
      });
      if (!st.enabled) {
        setState(() => _error = pdTr('电脑端未开启远程控制，点上方「遥控已关」即可开启'));
        return;
      }
      if (st.capabilities.screenLocked) {
        setState(() => _error = pdTr('电脑处于锁屏状态，请先在电脑上解锁'));
        return;
      }
      if (st.capabilities.platform == 'darwin' &&
          !st.capabilities.accessibilityGranted) {
        setState(() => _error = pdTr('电脑端还没有辅助功能权限。请在电脑上打开「系统设置 → 隐私与安全性 → 辅助功能」，把 PocketDesk 打开；如果已经打开，退出并重新打开电脑端后点「重试」。'));
        return;
      }
      _connectSocket(scope);
    } on ApiException catch (e) {
      if (!mounted || _disposed) return;
      setState(() {
        _loading = false;
        _error = e.offline ? pdTr('电脑不在线，稍后再试') : e.message;
      });
    }
  }

  /**
   * _toggleRemoteEnabled：手机端手动开关远程控制
   *
   * 处理流程：
   * 1、请求电脑端改写遥控开关，关闭时电脑端同时收回控制权、松开全部按键
   * 2、关闭后断开控制通道；开启后重新检查权限并连接
   */
  Future<void> _toggleRemoteEnabled(bool on) async {
    final scope = _scope;
    if (scope == null || _togglingEnabled) return;
    setState(() => _togglingEnabled = true);
    try {
      final st = await scope.conn.api.controlSetEnabled(on);
      if (!mounted || _disposed) return;
      if (!on) _teardownSocketOnly();
      setState(() {
        _state = st;
        _connected = false;
        _error = on ? '' : pdTr('遥控已关闭，电脑不会再响应手机操作');
      });
      if (on) await _init();
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    } finally {
      if (mounted) setState(() => _togglingEnabled = false);
    }
  }

  void _connectSocket(HostScope scope) {
    _teardownSocketOnly();
    final base = scope.conn.api.base;
    final uri = base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '/control/ws',
    );
    final factory =
        widget.socketFactory ?? pinnedSocketFactory(scope.conn.httpClient);
    final ch = factory(uri, {
      'Authorization': 'Bearer ${scope.conn.api.token}',
    });
    _ch = ch;
    unawaited(
      ch.ready.then(
        (_) {
          if (_disposed || !mounted) return;
          setState(() {
            _connected = true;
            _error = '';
          });
          _hbTimer?.cancel();
          _hbTimer = Timer.periodic(
            const Duration(seconds: 2),
            (_) => _send({'type': 'heartbeat'}),
          );
          if (_mode == _ControlViewMode.screen) _startScreenPolling();
        },
        onError: (Object e) {
          if (_disposed || !mounted) return;
          setState(() {
            _connected = false;
            _error = pdTr('控制连接已断开');
          });
        },
      ),
    );

    _sub = ch.stream.listen(
      (raw) {
        if (_disposed || !mounted) return;
        try {
          final j = jsonDecode(raw as String);
          if (j is! Map<String, dynamic>) return;
          switch (j['type']) {
            case 'state':
              setState(
                () => _state = ControlState.fromJson(
                  (j['state'] as Map).cast<String, dynamic>(),
                ),
              );
            case 'error':
              final msg = (j['message'] ?? '').toString();
              if (msg.isNotEmpty) toast(context, msg);
              final code = (j['code'] ?? '').toString();
              if (code == 'not_holder' || code == 'feature_disabled') {
                setState(() {
                  _connected = false;
                  _error = msg;
                });
                _teardownSocketOnly();
              }
          }
        } catch (_) {}
      },
      onDone: () {
        if (_disposed || !mounted) return;
        setState(() => _connected = false);
        _stopScreenPolling();
      },
      onError: (Object _) {
        if (_disposed || !mounted) return;
        setState(() {
          _connected = false;
          _error = pdTr('控制连接中断');
        });
        _stopScreenPolling();
      },
    );
  }

  void _teardownSocketOnly() {
    _hbTimer?.cancel();
    _hbTimer = null;
    _moveFlush?.cancel();
    _moveFlush = null;
    _stopScreenPolling();
    try {
      _ch?.sink.add(jsonEncode({'type': 'release_all'}));
    } catch (_) {}
    unawaited(_sub?.cancel());
    _sub = null;
    unawaited(_ch?.sink.close());
    _ch = null;
  }

  void _teardown() {
    _teardownSocketOnly();
    final scope = _cachedScope;
    if (scope != null && _connected && scope.conn.hasApi) {
      scope.conn.api.controlRelease().ignore();
    }
    _connected = false;
    _dragLocked = false;
    _stickyMods.clear();
  }

  void _send(Map<String, dynamic> msg) {
    final ch = _ch;
    if (ch == null || !_connected) return;
    try {
      ch.sink.add(jsonEncode(msg));
    } catch (_) {}
  }

  void _queueRelativeMove(double dx, double dy) {
    _accDx += dx * _sensitivity;
    _accDy += dy * _sensitivity;
    if (_moveFlush != null) return;
    _moveFlush = Timer(const Duration(milliseconds: 16), () {
      _moveFlush = null;
      final mx = _accDx.roundToDouble();
      final my = _accDy.roundToDouble();
      if (mx == 0 && my == 0) return;
      _accDx -= mx;
      _accDy -= my;
      _send({'type': 'move_rel', 'dx': mx, 'dy': my});
    });
  }

  void _startScreenPolling() {
    _stopScreenPolling();
    unawaited(_fetchScreenFrame());
    _screenTimer = Timer.periodic(const Duration(milliseconds: 550), (_) {
      if (_mode == _ControlViewMode.screen && _connected && !_disposed) {
        unawaited(_fetchScreenFrame());
      }
    });
  }

  void _stopScreenPolling() {
    _screenTimer?.cancel();
    _screenTimer = null;
  }

  Future<void> _fetchScreenFrame() async {
    final scope = _scope;
    if (scope == null || _fetchingFrame || _disposed || _pointers.isNotEmpty)
      return;
    _fetchingFrame = true;
    try {
      final f = await scope.conn.api.controlScreen(
        displayId: _state?.activeDisplayId ?? '',
        maxEdge: 1280,
        quality: 65,
      );
      if (!mounted || _disposed) return;
      await precacheImage(MemoryImage(f.bytes), context);
      if (mounted && !_disposed) setState(() => _frame = f);
    } on ApiException catch (e) {
      if (mounted && !_disposed && e.code == 'permission_denied') {
        setState(() => _error = e.message);
      }
    } finally {
      _fetchingFrame = false;
    }
  }

  Future<void> _openWindowsSheet() async {
    final scope = _scope;
    if (scope == null) return;
    try {
      final wins = await scope.conn.api.controlWindows();
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.65,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          pdTr('切换电脑窗口'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        '${wins.length}',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: context.pd.text3,
                        ),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: wins.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              pdTr('暂无可切换窗口'),
                              style: TextStyle(color: context.pd.text3),
                            ),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: wins.length,
                          separatorBuilder: (_, _) =>
                              Divider(height: 1, color: context.pd.divider),
                          itemBuilder: (_, i) {
                            final w = wins[i];
                            return ListTile(
                              dense: true,
                              leading: Icon(
                                LucideIcons.appWindow300,
                                size: 18,
                                color: w.active
                                    ? context.pd.accent
                                    : context.pd.text3,
                              ),
                              title: Text(
                                w.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: w.active
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                              subtitle: Text(
                                w.app +
                                    (w.uipiBlocked ? pdTr(' · 管理员窗口受限') : ''),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: w.uipiBlocked
                                      ? context.pd.warnText
                                      : context.pd.text3,
                                ),
                              ),
                              trailing: w.active
                                  ? Text(
                                      pdTr('当前'),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: context.pd.accent,
                                      ),
                                    )
                                  : null,
                              onTap: () async {
                                Navigator.of(ctx).pop();
                                try {
                                  await scope.conn.api.controlFocusWindow(w.id);
                                  if (mounted) setState(() => _switchTick++);
                                  if (_mode == _ControlViewMode.screen)
                                    unawaited(_fetchScreenFrame());
                                } on ApiException catch (e) {
                                  if (mounted) toast(context, e.message);
                                }
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      );
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  void _toggleMode() {
    setState(() {
      _mode = _mode == _ControlViewMode.touchpad
          ? _ControlViewMode.screen
          : _ControlViewMode.touchpad;
    });
    if (_mode == _ControlViewMode.screen && _connected) {
      _startScreenPolling();
    } else {
      _stopScreenPolling();
    }
  }

  void _sendKeyTap(String key) {
    final mods = _stickyMods.toList();
    if (mods.isNotEmpty) {
      _send({'type': 'shortcut', 'mods': mods, 'key': key});
      setState(() => _stickyMods.clear());
    } else {
      _send({'type': 'key_tap', 'key': key});
    }
  }

  void _sendShortcut(List<String> mods, String key) {
    _send({'type': 'shortcut', 'mods': mods, 'key': key});
  }

  /** _openAppSearch：搜索并打开电脑上的其他软件 */
  Future<void> _openAppSearch() async {
    final scope = _scope;
    if (scope == null) return;
    final picked = await showModalBottomSheet<PcApp>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AppSearchSheet(api: scope.conn.api),
    );
    if (picked == null || !mounted) return;
    try {
      await scope.conn.api.openApp(picked.path);
      if (mounted) toast(context, pdTr('已打开 ZX0XZ', [picked.name]));
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  /** _cycleWindow：让电脑切到上一个或下一个窗口（由电脑端按窗口顺序切换） */
  void _cycleWindow(int dir) {
    _send({'type': dir > 0 ? 'next_window' : 'prev_window'});
    setState(() => _switchTick++);
  }

  void _sendText({bool paste = false}) {
    final txt = _textCtrl.text;
    if (txt.isEmpty) return;
    _send({'type': paste ? 'paste' : 'text', 'text': txt});
    _textCtrl.clear();
  }

  /** _pickControlUploads：先把图片或文件放入输入框上方，确认后一起上传 */
  Future<void> _pickControlUploads({required bool images}) async {
    final picked = images
        ? await pickImages()
        : await pickFiles(context.read<AppState>().paths.temp);
    if (picked.isEmpty || !mounted) return;
    setState(() {
      _pendingUploads = [..._pendingUploads, ...picked];
      _uploadStatus = '';
    });
  }

  /** _uploadControlFiles：上传待发送的图片或文件，由电脑端粘贴到当前焦点窗口 */
  Future<void> _uploadControlFiles() async {
    final scope = _scope;
    if (scope == null || !_connected || _uploading) return;
    final picked = List<Picked>.of(_pendingUploads);
    if (picked.isEmpty) return;
    setState(() {
      _uploading = true;
      _uploadStatus = '正在上传 ${picked.length} 个文件…';
    });
    try {
      final names = await scope.conn.api.controlUpload([
        for (final item in picked) (path: item.path, name: item.name),
      ]);
      if (mounted) {
        setState(() {
          _pendingUploads = [];
          _uploadStatus = pdTr('上传成功：ZX0XZ', [
            names.isEmpty ? '${picked.length} 个文件' : names.join('、'),
          ]);
        });
        toast(
          context,
          names.isEmpty
              ? pdTr('已上传并粘贴')
              : pdTr('已上传并粘贴：ZX0XZ', [names.join('、')]),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _uploadStatus = pdTr('上传失败：ZX0XZ', [e.message]));
        toast(context, e.message);
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _onPointerDown(PointerDownEvent ev) {
    _pointers[ev.pointer] = ev.position;
    if (_pointers.length == 1) {
      _downAt = DateTime.now();
      _travel = 0;
      _maxFingers = 1;
      _gestureStart = null;
      _gestureLast = null;
      _pinchStart = 0;
      _pinchLast = 0;
    } else {
      _maxFingers = math.max(_maxFingers, _pointers.length);
      if (_pointers.length == 2) {
        _pinchStart = _pointerDistance();
        _pinchLast = _pinchStart;
      } else if (_pointers.length == 3) {
        _gestureStart = _centroid();
        _gestureLast = _gestureStart;
        _pinchStart = 0;
      }
    }
    _lastCentroid = _centroid();
  }

  void _onPointerMove(PointerMoveEvent ev) {
    _pointers[ev.pointer] = ev.position;
    final c = _centroid();
    final prev = _lastCentroid;
    _lastCentroid = c;
    if (prev == null) return;
    final d = c - prev;
    _travel += d.distance;
    if (_maxFingers >= 3) {
      // 三指及以上只识别手势，抬起部分手指后也不移动鼠标
      if (_pointers.length >= 3) _gestureLast = c;
    } else if (_maxFingers == 2) {
      // 两指：滚动或捏合；抬起一根手指后不再移动鼠标
      if (_pointers.length == 2) {
        _pinchLast = _pointerDistance();
        _send({
          'type': 'scroll',
          'dx': (-d.dx * 1.4).round(),
          'dy': (d.dy * 1.8).round(),
        });
      }
    } else if (_pointers.length == 1) {
      _queueRelativeMove(d.dx, d.dy);
    }
  }

  void _onPointerUp(PointerEvent ev) {
    _pointers.remove(ev.pointer);
    if (_pointers.isNotEmpty) {
      _lastCentroid = _centroid();
      return;
    }
    _lastCentroid = null;
    final heldMs = DateTime.now().difference(_downAt).inMilliseconds;
    var handled = false;
    // 三指滑动：左右切桌面/工作区，上下打开调度中心/任务视图
    if (_maxFingers >= 3 && _gestureStart != null && _gestureLast != null) {
      final delta = _gestureLast! - _gestureStart!;
      if (delta.distance > 30 && heldMs < 900) {
        _sendThreeFingerGesture(delta);
        handled = true;
      }
    } else if (_maxFingers == 2 && _pinchStart > 0 && _travel < 40) {
      // 双指捏合：缩放当前页面
      final ratio = _pinchLast / _pinchStart;
      if (ratio > 1.3) {
        _sendPinchZoom(true);
        handled = true;
      } else if (ratio < 0.77) {
        _sendPinchZoom(false);
        handled = true;
      }
    }
    if (!handled && _travel < 10 && heldMs < 260) {
      if (_maxFingers == 2) {
        _send({'type': 'click', 'button': 'right'});
      } else if (_maxFingers == 1) {
        final now = DateTime.now();
        if (now.difference(_lastTapAt).inMilliseconds < 280) {
          _send({'type': 'dblclick', 'button': 'left'});
          _lastTapAt = DateTime.fromMillisecondsSinceEpoch(0);
        } else {
          _send({'type': 'click', 'button': 'left'});
          _lastTapAt = now;
        }
      }
    }
    _gestureStart = null;
    _gestureLast = null;
    _pinchStart = 0;
    _pinchLast = 0;
  }

  /** _pointerDistance：两指之间的距离，用于捏合缩放 */
  double _pointerDistance() {
    final pts = _pointers.values.toList();
    if (pts.length < 2) return 0;
    return (pts[0] - pts[1]).distance;
  }

  /** _sendThreeFingerGesture：把三指滑动映射成系统手势 */
  void _sendThreeFingerGesture(Offset delta) {
    final platform = _state?.capabilities.platform ?? '';
    final horizontal = delta.dx.abs() >= delta.dy.abs();
    if (platform == 'darwin') {
      if (horizontal) {
        // 手指向左滑，切到右侧桌面；向右滑，切到左侧桌面
        _sendShortcut(['ctrl'], delta.dx < 0 ? 'right' : 'left');
      } else {
        _sendShortcut(['ctrl'], delta.dy < 0 ? 'up' : 'down');
      }
      return;
    }
    if (platform == 'windows') {
      if (horizontal) {
        _sendShortcut(['cmd', 'ctrl'], delta.dx < 0 ? 'right' : 'left');
      } else if (delta.dy < 0) {
        _sendShortcut(['cmd'], 'tab');
      } else {
        _sendShortcut(['cmd'], 'd');
      }
      return;
    }
    // 其他平台尽量按工作区快捷键处理
    if (horizontal)
      _sendShortcut(['ctrl', 'alt'], delta.dx < 0 ? 'right' : 'left');
  }

  /** _sendPinchZoom：双指捏合缩放 */
  void _sendPinchZoom(bool zoomIn) {
    final platform = _state?.capabilities.platform ?? '';
    final mod = platform == 'darwin' ? 'cmd' : 'ctrl';
    _sendShortcut([mod], zoomIn ? '=' : '-');
  }

  Offset _centroid() {
    if (_pointers.isEmpty) return Offset.zero;
    var sx = 0.0, sy = 0.0;
    for (final p in _pointers.values) {
      sx += p.dx;
      sy += p.dy;
    }
    return Offset(sx / _pointers.length, sy / _pointers.length);
  }

  void _onScreenTap(
    TapUpDetails details,
    BoxConstraints box, {
    bool right = false,
  }) {
    final f = _frame;
    if (f == null || f.imageWidth <= 0 || f.imageHeight <= 0) return;
    final aspect = f.imageWidth / f.imageHeight;
    final boxAspect = box.maxWidth / math.max(1, box.maxHeight);
    double rw, rh, ox, oy;
    if (boxAspect > aspect) {
      rh = box.maxHeight;
      rw = rh * aspect;
      ox = (box.maxWidth - rw) / 2;
      oy = 0;
    } else {
      rw = box.maxWidth;
      rh = rw / aspect;
      ox = 0;
      oy = (box.maxHeight - rh) / 2;
    }
    final lx = details.localPosition.dx - ox;
    final ly = details.localPosition.dy - oy;
    if (lx < 0 || ly < 0 || lx > rw || ly > rh) return;
    final nx = (lx / rw).clamp(0.0, 1.0);
    final ny = (ly / rh).clamp(0.0, 1.0);
    setState(() => _lastImgTap = Offset(ox + lx, oy + ly));
    _send({'type': 'move_abs', 'displayId': f.displayId, 'nx': nx, 'ny': ny});
    _send({'type': 'click', 'button': right ? 'right' : 'left'});
    Future.delayed(const Duration(milliseconds: 180), () {
      if (_mode == _ControlViewMode.screen && mounted && !_disposed)
        unawaited(_fetchScreenFrame());
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final isMac = (_state?.capabilities.platform ?? '') == 'darwin';
    final primaryMod = isMac ? 'cmd' : 'ctrl';
    final primaryLabel = isMac ? 'Cmd' : 'Ctrl';
    final displays = _state?.displays ?? const [];

    return Scaffold(
      appBar: PdBar(
        title: pdTr('电脑遥控'),
        actions: [
          PdIconButton(
            icon: _mode == _ControlViewMode.touchpad
                ? LucideIcons.monitor300
                : LucideIcons.mousePointerClick300,
            tooltip: _mode == _ControlViewMode.touchpad
                ? pdTr('切换到屏幕画面')
                : pdTr('切换到触控板'),
            onTap: _toggleMode,
          ),
          PdIconButton(
            icon: LucideIcons.layers300,
            tooltip: pdTr('切换电脑窗口'),
            onTap: _openWindowsSheet,
          ),
          PdIconButton(
            icon: LucideIcons.refreshCw300,
            tooltip: pdTr('重连'),
            onTap: _init,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _buildStatusStrip(c, displays),
            if (_error.isNotEmpty) _buildErrorBanner(c),
            _buildScrollBar(c),
            Expanded(
              child: _mode == _ControlViewMode.touchpad
                  ? _buildTouchpad(c)
                  : _buildScreenView(c),
            ),
            _buildKeyboardDeck(c, primaryMod, primaryLabel, isMac),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusStrip(PdColors c, List<ControlDisplay> displays) {
    final st = _state;
    final statusTxt = _connected
        ? (st?.overridePaused == true
              ? pdTr('检测到电脑鼠标操作，已暂停远控')
              : (st?.displayAwake == true ? pdTr('已连接 · 保持不熄屏') : pdTr('已连接')))
        : (_loading ? pdTr('正在检查权限…') : pdTr('未连接'));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(bottom: BorderSide(color: c.divider)),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _connected
                  ? (st?.overridePaused == true ? c.warnText : c.accent)
                  : c.text4,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              statusTxt,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: c.text2),
            ),
          ),
          if (displays.length > 1)
            PopupMenuButton<String>(
              tooltip: pdTr('切换显示器'),
              onSelected: (id) {
                _send({'type': 'set_display', 'displayId': id});
                if (_mode == _ControlViewMode.screen)
                  unawaited(_fetchScreenFrame());
              },
              itemBuilder: (_) => [
                for (final d in displays)
                  PopupMenuItem<String>(
                    value: d.id,
                    child: Text('${d.name} (${d.width}×${d.height})'),
                  ),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: c.chip,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  displays
                          .where((d) => d.id == st?.activeDisplayId)
                          .firstOrNull
                          ?.name ??
                      displays.first.name,
                  style: TextStyle(fontSize: 12, color: c.text2),
                ),
              ),
            ),
          const SizedBox(width: 6),
          _buildEnabledToggle(c),
        ],
      ),
    );
  }

  /** _buildEnabledToggle：遥控总开关，手机端手动开启或关闭电脑端远程控制 */
  Widget _buildEnabledToggle(PdColors c) {
    final on = _state?.enabled ?? false;
    return TextButton.icon(
      onPressed: _togglingEnabled ? null : () => _toggleRemoteEnabled(!on),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 26),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: on ? c.accent : c.text3,
      ),
      icon: Icon(
        LucideIcons.power300,
        size: 14,
        color: on ? c.accent : c.text3,
      ),
      label: Text(
        on ? pdTr('遥控已开') : pdTr('遥控已关'),
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  Widget _buildErrorBanner(PdColors c) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      color: c.warnBg,
      child: Row(
        children: [
          Icon(LucideIcons.circleAlert300, size: 16, color: c.warnText),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error,
              style: TextStyle(fontSize: 12.5, color: c.warnText),
            ),
          ),
          TextButton(onPressed: _init, child: Text(pdTr('重试'))),
        ],
      ),
    );
  }

  /** _buildScrollBar：单独一排滚动方向键，和已有的左右窗口箭头分开 */
  Widget _buildScrollBar(PdColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(bottom: BorderSide(color: c.divider)),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.arrowUpDown300, size: 14, color: c.text3),
          const SizedBox(width: 6),
          Text(pdTr('滚动页面'), style: TextStyle(fontSize: 12, color: c.text3)),
          const Spacer(),
          _ScrollKey(
            icon: LucideIcons.arrowUp300,
            tooltip: pdTr('向上滚动'),
            enabled: _connected,
            onStep: () => _sendPageKey('pageup'),
          ),
          _ScrollKey(
            icon: LucideIcons.arrowDown300,
            tooltip: pdTr('向下滚动'),
            enabled: _connected,
            onStep: () => _sendPageKey('pagedown'),
          ),
          _ScrollKey(
            icon: LucideIcons.arrowLeft300,
            tooltip: pdTr('向左滚动'),
            enabled: _connected,
            onStep: () => _scrollStep(-120, 0),
          ),
          _ScrollKey(
            icon: LucideIcons.arrowRight300,
            tooltip: pdTr('向右滚动'),
            enabled: _connected,
            onStep: () => _scrollStep(120, 0),
          ),
          IconButton(
            tooltip: pdTr('手势'),
            visualDensity: VisualDensity.compact,
            onPressed: _connected ? _openGestureSheet : null,
            icon: const Icon(LucideIcons.hand300, size: 17),
          ),
        ],
      ),
    );
  }

  void _scrollStep(int dx, int dy) {
    if (!_connected) return;
    _send({'type': 'scroll', 'dx': dx, 'dy': dy});
  }

  /** _sendPageKey：上下方向键发送 PageUp/PageDown，按页滚动更可靠 */
  void _sendPageKey(String key) {
    if (!_connected) return;
    _send({'type': 'key_tap', 'key': key});
  }

  /** _openGestureSheet：手机系统占用三指手势时，用按钮代替 */
  Future<void> _openGestureSheet() async {
    final c = context.pd;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      pdTr('手势操作'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    pdTr('三指/双指'),
                    style: TextStyle(fontSize: 12, color: c.text3),
                  ),
                ],
              ),
            ),
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.arrowLeft300, size: 18),
              title: Text(pdTr('三指左滑 · 切到右侧桌面')),
              onTap: () {
                Navigator.of(ctx).pop();
                _sendThreeFingerGesture(const Offset(-40, 0));
              },
            ),
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.arrowRight300, size: 18),
              title: Text(pdTr('三指右滑 · 切到左侧桌面')),
              onTap: () {
                Navigator.of(ctx).pop();
                _sendThreeFingerGesture(const Offset(40, 0));
              },
            ),
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.arrowUp300, size: 18),
              title: Text(pdTr('三指上滑 · 调度中心 / 任务视图')),
              onTap: () {
                Navigator.of(ctx).pop();
                _sendThreeFingerGesture(const Offset(0, -40));
              },
            ),
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.arrowDown300, size: 18),
              title: Text(pdTr('三指下滑 · 应用窗口 / 显示桌面')),
              onTap: () {
                Navigator.of(ctx).pop();
                _sendThreeFingerGesture(const Offset(0, 40));
              },
            ),
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.zoomIn300, size: 18),
              title: Text(pdTr('双指放大')),
              onTap: () {
                Navigator.of(ctx).pop();
                _sendPinchZoom(true);
              },
            ),
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.zoomOut300, size: 18),
              title: Text(pdTr('双指缩小')),
              onTap: () {
                Navigator.of(ctx).pop();
                _sendPinchZoom(false);
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Text(
                pdTr('手机系统占用了三指手势时，用这里代替'),
                style: TextStyle(fontSize: 12, color: c.text3),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTouchpad(PdColors c) {
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerUp,
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: c.divider),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      LucideIcons.mousePointerClick300,
                      size: 32,
                      color: c.text4,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      pdTr('单指移动 · 双指滚动/捏合缩放\n双指轻点右键 · 三指滑动切换桌面/任务'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: c.text3),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _connected
                      ? () => _send({'type': 'click', 'button': 'left'})
                      : null,
                  child: Text(pdTr('左键')),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  backgroundColor: _dragLocked ? c.accentSoft : null,
                  side: _dragLocked ? BorderSide(color: c.accent) : null,
                ),
                onPressed: _connected
                    ? () {
                        setState(() => _dragLocked = !_dragLocked);
                        _send({
                          'type': _dragLocked ? 'mouse_down' : 'mouse_up',
                          'button': 'left',
                        });
                      }
                    : null,
                child: Text(_dragLocked ? pdTr('松开拖拽') : pdTr('拖拽')),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton(
                  onPressed: _connected
                      ? () => _send({'type': 'click', 'button': 'right'})
                      : null,
                  child: Text(pdTr('右键')),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Text(pdTr('灵敏度'), style: TextStyle(fontSize: 12, color: c.text3)),
              Expanded(
                child: Slider(
                  value: _sensitivity,
                  min: 0.6,
                  max: 2.8,
                  divisions: 11,
                  onChanged: (v) => setState(() => _sensitivity = v),
                ),
              ),
              Text(
                '${_sensitivity.toStringAsFixed(1)}x',
                style: TextStyle(fontSize: 12, color: c.text3),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /**
   * _buildScreenView：电脑画面视图
   *
   * 处理流程：
   * 1、竖屏时按钮排在画面顶部
   * 2、横屏时只把画面旋转 90 度，按钮改到画面左侧或右侧，不影响整个 App 的方向
   */
  Widget _buildScreenView(PdColors c) {
    final f = _frame;
    Widget panel = LayoutBuilder(
      builder: (_, box) => _buildScreenCanvas(c, f, box),
    );
    if (_screenLandscape) panel = RotatedBox(quarterTurns: 1, child: panel);
    final screen = Expanded(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: panel,
      ),
    );
    if (_screenLandscape) {
      return Row(
        children: [
          if (!_buttonsOnRight) _buildScreenSideBar(c),
          screen,
          if (_buttonsOnRight) _buildScreenSideBar(c),
        ],
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: Row(
            children: [
              ChoiceChip(
                label: Text(_zoomScreen ? pdTr('双指缩放浏览') : pdTr('点击即操控')),
                selected: !_zoomScreen,
                onSelected: (_) => setState(() => _zoomScreen = !_zoomScreen),
              ),
              const Spacer(),
              IconButton(
                tooltip: pdTr('刷新画面'),
                onPressed: _fetchScreenFrame,
                icon: const Icon(LucideIcons.refreshCw300, size: 18),
              ),
              IconButton(
                tooltip: pdTr('横屏显示电脑画面'),
                onPressed: () => setState(() => _screenLandscape = true),
                icon: const Icon(LucideIcons.rotateCw300, size: 18),
              ),
            ],
          ),
        ),
        screen,
      ],
    );
  }

  /** _buildScreenSideBar：横屏时按钮排在画面左侧或右侧，可一键换边 */
  Widget _buildScreenSideBar(PdColors c) {
    return Container(
      width: 48,
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(
          left: BorderSide(
            color: _buttonsOnRight ? c.divider : Colors.transparent,
          ),
          right: BorderSide(
            color: _buttonsOnRight ? Colors.transparent : c.divider,
          ),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: pdTr('竖屏显示电脑画面'),
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _screenLandscape = false),
            icon: const Icon(LucideIcons.rotateCcw300, size: 18),
          ),
          IconButton(
            tooltip: pdTr('刷新画面'),
            visualDensity: VisualDensity.compact,
            onPressed: _fetchScreenFrame,
            icon: const Icon(LucideIcons.refreshCw300, size: 18),
          ),
          IconButton(
            tooltip: _zoomScreen ? pdTr('双指缩放浏览') : pdTr('点击即操控'),
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _zoomScreen = !_zoomScreen),
            icon: Icon(
              _zoomScreen
                  ? LucideIcons.zoomIn300
                  : LucideIcons.mousePointerClick300,
              size: 18,
            ),
          ),
          IconButton(
            tooltip: _buttonsOnRight ? pdTr('按钮移到左侧') : pdTr('按钮移到右侧'),
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _buttonsOnRight = !_buttonsOnRight),
            icon: const Icon(LucideIcons.arrowLeftRight300, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildScreenCanvas(
    PdColors c,
    ControlScreenFrame? f,
    BoxConstraints box,
  ) {
    if (f == null) {
      return Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.divider),
        ),
        child: Text(pdTr('正在获取电脑画面…'), style: TextStyle(color: c.text3)),
      );
    }
    Widget canvas = Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            child: KeyedSubtree(
              key: ValueKey(_switchTick),
              child: Image.memory(
                f.bytes,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                filterQuality: FilterQuality.low,
              ),
            ),
          ),
        ),
        if (_lastImgTap != null)
          Positioned(
            left: _lastImgTap!.dx - 8,
            top: _lastImgTap!.dy - 8,
            child: IgnorePointer(
              child: Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: c.accent, width: 2),
                ),
              ),
            ),
          ),
      ],
    );
    if (_zoomScreen) {
      canvas = InteractiveViewer(minScale: 1, maxScale: 4, child: canvas);
    } else {
      canvas = GestureDetector(
        onTapUp: (d) => _onScreenTap(d, box),
        onLongPressStart: (d) => _onScreenTap(
          TapUpDetails(
            kind: PointerDeviceKind.touch,
            globalPosition: d.globalPosition,
            localPosition: d.localPosition,
          ),
          box,
          right: true,
        ),
        child: canvas,
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black,
          border: Border.all(color: c.divider),
        ),
        child: canvas,
      ),
    );
  }

  Widget _buildKeyboardDeck(
    PdColors c,
    String primaryMod,
    String primaryLabel,
    bool isMac,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(top: BorderSide(color: c.divider)),
      ),
      child: _customKeys
          ? _buildCustomKeyboard(c, isMac)
          : _buildSystemKeyboard(c, primaryMod, primaryLabel, isMac),
    );
  }

  /**
   * _buildSystemKeyboard：系统输入法 + 常用快捷键
   *
   * 处理流程：
   * 1、顶部只留回车、退格、Esc、Tab、复制、粘贴、上一个/下一个窗口和快捷键键盘入口
   * 2、输入框下面一排文字按钮：退格、发送、换行、空格、中/英
   */
  Widget _buildSystemKeyboard(
    PdColors c,
    String primaryMod,
    String primaryLabel,
    bool isMac,
  ) {
    Widget actionChip(String label, VoidCallback onTap) {
      return ActionChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        onPressed: _connected ? onTap : null,
      );
    }

    Widget textKey(String label, VoidCallback onTap, {IconData? icon}) {
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: OutlinedButton(
            onPressed: onTap,
            style: OutlinedButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 34),
              textStyle: const TextStyle(fontSize: 12),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (icon != null) ...[
                  const SizedBox(width: 2),
                  Icon(icon, size: 13),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_pendingUploads.isNotEmpty || _uploadStatus.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_pendingUploads.isNotEmpty)
                  SizedBox(
                    height: 62,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _pendingUploads.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (_, i) {
                        final item = _pendingUploads[i];
                        final lower = item.name.toLowerCase();
                        final isSvg = lower.endsWith('.svg');
                        final isImage =
                            isSvg ||
                            RegExp(r'\.(png|jpe?g|gif|webp|bmp|heic|heif)$')
                                .hasMatch(lower);
                        return Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Container(
                              width: 58,
                              height: 58,
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: c.card,
                                border: Border.all(color: c.divider),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: isImage
                                  ? ClipRRect(
                                      borderRadius: BorderRadius.circular(5),
                                      child: isSvg
                                          ? SvgPicture.file(
                                              File(item.path),
                                              fit: BoxFit.cover,
                                            )
                                          : Image.file(
                                              File(item.path),
                                              fit: BoxFit.cover,
                                            ),
                                    )
                                  : Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          LucideIcons.file300,
                                          size: 22,
                                          color: c.text3,
                                        ),
                                        Text(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 9,
                                            color: c.text3,
                                          ),
                                        ),
                                      ],
                                    ),
                            ),
                            Positioned(
                              right: -6,
                              top: -6,
                              child: InkWell(
                                onTap: _uploading
                                    ? null
                                    : () => setState(
                                        () => _pendingUploads.removeAt(i),
                                      ),
                                child: Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: c.danger,
                                  ),
                                  child: const Icon(
                                    LucideIcons.x300,
                                    size: 13,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                if (_pendingUploads.isNotEmpty)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _uploading || !_connected
                          ? null
                          : _uploadControlFiles,
                      icon: _uploading
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(LucideIcons.upload300, size: 16),
                      label: Text(
                        pdTr('上传并粘贴 ZX0XZ 个', [_pendingUploads.length]),
                      ),
                    ),
                  ),
                if (_uploadStatus.isNotEmpty)
                  Text(
                    _uploadStatus,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: _uploadStatus.startsWith('上传失败')
                          ? c.danger
                          : c.accent,
                    ),
                  ),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  actionChip(pdTr('中/英'), () => _toggleIme(isMac)),
                  actionChip(
                    pdTr('复制'),
                    () => _sendShortcut([primaryMod], 'c'),
                  ),
                  actionChip(
                    pdTr('粘贴'),
                    () => _sendShortcut([primaryMod], 'v'),
                  ),
                  actionChip(pdTr('搜索软件'), _openAppSearch),
                  actionChip(
                    pdTr('上传图片'),
                    () => _pickControlUploads(images: true),
                  ),
                  actionChip(
                    pdTr('上传文件'),
                    () => _pickControlUploads(images: false),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: pdTr('上一个窗口'),
              visualDensity: VisualDensity.compact,
              onPressed: _connected ? () => _cycleWindow(-1) : null,
              icon: const Icon(LucideIcons.chevronLeft300, size: 20),
            ),
            IconButton(
              tooltip: pdTr('下一个窗口'),
              visualDensity: VisualDensity.compact,
              onPressed: _connected ? () => _cycleWindow(1) : null,
              icon: const Icon(LucideIcons.chevronRight300, size: 20),
            ),
            IconButton(
              tooltip: pdTr('快捷键键盘'),
              visualDensity: VisualDensity.compact,
              onPressed: _connected ? () => _setCustomKeys(true) : null,
              icon: const Icon(LucideIcons.keyboard300, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _textCtrl,
          focusNode: _textFocus,
          minLines: 1,
          maxLines: 3,
          decoration: InputDecoration(
            isDense: true,
            hintText: pdTr('输入中文或文字发送到电脑焦点…'),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 9,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.divider),
            ),
          ),
          onSubmitted: (_) => _sendText(),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            textKey(pdTr('空格'), _sendSpace),
            textKey(pdTr('退格'), _sendBackspace),
            textKey(pdTr('换行'), _insertNewline),
            textKey(
              pdTr('电脑'),
              _sendEnterKey,
              icon: LucideIcons.cornerDownLeft300,
            ),
            textKey(
              pdTr('手机'),
              _sendTypedText,
              icon: LucideIcons.cornerDownLeft300,
            ),
          ],
        ),
      ],
    );
  }

  /**
   * _buildCustomKeyboard：自定义快捷键键盘
   *
   * 处理流程：
   * 1、修饰键可多选，普通键可多选，任意组合后点「发送」一次性触发
   * 2、用的是页面里的按键面板，不弹系统语言键盘，也不会被输入法顶掉
   */
  Widget _buildCustomKeyboard(PdColors c, bool isMac) {
    Widget key(String label, String id, {bool mod = false, int flex = 1}) {
      final on = mod ? _comboMods.contains(id) : _comboKeys.contains(id);
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.all(1.5),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _tapComboKey(id, mod: mod),
            child: Container(
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: on ? c.accentSoft : c.chip,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: on ? c.accent : c.divider),
              ),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.clip,
                style: TextStyle(
                  fontSize: 10.5,
                  color: on ? c.accent : c.text2,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final preview = [
      if (_comboMods.isNotEmpty) _comboMods.map(_comboLabel).join('+'),
      if (_comboKeys.isNotEmpty) _comboKeys.map(_comboLabel).join('+'),
    ].join('+');

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                preview.isEmpty ? pdTr('点按键组合快捷键，再点发送') : preview,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: preview.isEmpty ? c.text3 : c.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton(
              onPressed: _comboKeys.isEmpty ? null : _sendCombo,
              child: Text(pdTr('发送')),
            ),
            TextButton(
              onPressed: () => _setCustomKeys(false),
              child: Text(pdTr('系统键盘')),
            ),
          ],
        ),
        Row(
          children: [
            key('Esc', 'esc', flex: 2),
            key('F1', 'f1'),
            key('F2', 'f2'),
            key('F3', 'f3'),
            key('F4', 'f4'),
            key('F5', 'f5'),
            key('F6', 'f6'),
          ],
        ),
        Row(
          children: [
            key('F7', 'f7'),
            key('F8', 'f8'),
            key('F9', 'f9'),
            key('F10', 'f10'),
            key('F11', 'f11'),
            key('F12', 'f12'),
            key('Del', 'delete', flex: 2),
          ],
        ),
        Row(
          children: [
            key('`', '`'),
            key('1', '1'),
            key('2', '2'),
            key('3', '3'),
            key('4', '4'),
            key('5', '5'),
            key('6', '6'),
            key('7', '7'),
            key('8', '8'),
            key('9', '9'),
            key('0', '0'),
            key('-', '-'),
            key('=', '='),
            key('⌫', 'backspace', flex: 2),
          ],
        ),
        Row(
          children: [
            key('Tab', 'tab', flex: 2),
            key('Q', 'q'),
            key('W', 'w'),
            key('E', 'e'),
            key('R', 'r'),
            key('T', 't'),
            key('Y', 'y'),
            key('U', 'u'),
            key('I', 'i'),
            key('O', 'o'),
            key('P', 'p'),
            key('[', '['),
            key(']', ']'),
          ],
        ),
        Row(
          children: [
            key('A', 'a', flex: 1),
            key('S', 's'),
            key('D', 'd'),
            key('F', 'f'),
            key('G', 'g'),
            key('H', 'h'),
            key('J', 'j'),
            key('K', 'k'),
            key('L', 'l'),
            key(';', ';'),
            key("'", "'"),
            key('\\', '\\'),
            key('↵', 'enter', flex: 2),
          ],
        ),
        Row(
          children: [
            key('Shift', 'shift', mod: true, flex: 2),
            key('Z', 'z'),
            key('X', 'x'),
            key('C', 'c'),
            key('V', 'v'),
            key('B', 'b'),
            key('N', 'n'),
            key('M', 'm'),
            key(',', ','),
            key('.', '.'),
            key('/', '/'),
            key('Shift', 'shift', mod: true, flex: 2),
          ],
        ),
        Row(
          children: [
            if (isMac) key('Fn', 'fn', mod: true, flex: 2),
            key('Ctrl', 'ctrl', mod: true, flex: 2),
            key('Opt', 'alt', mod: true, flex: 2),
            key('Cmd', 'cmd', mod: true, flex: 2),
            key('←', 'left'),
            key('↑', 'up'),
            key('↓', 'down'),
            key('→', 'right'),
            key(pdTr('空格'), 'space', flex: 3),
          ],
        ),
      ],
    );
  }

  /** _comboLabel：组合预览里按键的显示名 */
  String _comboLabel(String id) {
    switch (id) {
      case 'cmd':
        return 'Cmd';
      case 'ctrl':
        return 'Ctrl';
      case 'alt':
        return 'Opt';
      case 'shift':
        return 'Shift';
      case 'fn':
        return 'Fn';
      case 'backspace':
        return '⌫';
      case 'enter':
        return '↵';
      case 'space':
        return '空格';
      default:
        return id.toUpperCase();
    }
  }

  void _tapComboKey(String id, {required bool mod}) {
    setState(() {
      if (mod) {
        if (!_comboMods.remove(id)) _comboMods.add(id);
      } else {
        if (!_comboKeys.remove(id)) _comboKeys.add(id);
      }
    });
  }

  /** _sendCombo：把当前组合一次性发给电脑 */
  void _sendCombo() {
    if (_comboKeys.isEmpty) return;
    final mods = _comboMods.toList();
    for (final k in _comboKeys) {
      if (mods.isEmpty) {
        _send({'type': 'key_tap', 'key': k});
      } else {
        _send({'type': 'shortcut', 'mods': mods, 'key': k});
      }
    }
    setState(() {
      _comboMods.clear();
      _comboKeys.clear();
    });
  }

  void _setCustomKeys(bool on) {
    setState(() => _customKeys = on);
    if (on) FocusManager.instance.primaryFocus?.unfocus();
  }

  void _insertNewline() {
    final t = _textCtrl.text;
    _textCtrl.value = TextEditingValue(
      text: '$t\n',
      selection: TextSelection.collapsed(offset: t.length + 1),
    );
  }

  /** _sendBackspace：输入框有字先删本地文字，没字时把退格发给电脑 */
  void _sendBackspace() {
    final t = _textCtrl.text;
    if (t.isNotEmpty) {
      _textCtrl.value = TextEditingValue(
        text: t.substring(0, t.length - 1),
        selection: TextSelection.collapsed(offset: t.length - 1),
      );
      return;
    }
    if (_connected) _sendKeyTap('backspace');
  }

  /** _sendTypedText：把输入框里的文字发到电脑 */
  void _sendTypedText() {
    if (_textCtrl.text.isEmpty) return;
    _sendText();
  }

  /** _sendEnterKey：给电脑按回车 */
  void _sendEnterKey() {
    if (_connected) _sendKeyTap('enter');
  }

  /** _sendSpace：给电脑发空格 */
  void _sendSpace() {
    if (_connected) _sendKeyTap('space');
  }

  /** _toggleIme：切换电脑的输入法，Mac 用 Ctrl+空格，Windows 用 Win+空格 */
  void _toggleIme(bool isMac) {
    if (!_connected) return;
    _send({
      'type': 'shortcut',
      'mods': [isMac ? 'ctrl' : 'cmd'],
      'key': 'space',
    });
  }
}

/** _ScrollKey：按住连续滚动的方向键 */
class _ScrollKey extends StatefulWidget {
  const _ScrollKey({
    required this.icon,
    required this.tooltip,
    required this.onStep,
    required this.enabled,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onStep;
  final bool enabled;

  @override
  State<_ScrollKey> createState() => _ScrollKeyState();
}

class _ScrollKeyState extends State<_ScrollKey> {
  Timer? _timer;
  bool _down = false;

  void _start() {
    if (!widget.enabled) return;
    setState(() => _down = true);
    widget.onStep();
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(milliseconds: 110),
      (_) => widget.onStep(),
    );
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (mounted) setState(() => _down = false);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Tooltip(
      message: widget.tooltip,
      child: Listener(
        onPointerDown: (_) => _start(),
        onPointerUp: (_) => _stop(),
        onPointerCancel: (_) => _stop(),
        child: Container(
          width: 34,
          height: 30,
          margin: const EdgeInsets.only(left: 4),
          decoration: BoxDecoration(
            color: _down ? c.accentSoft : c.chip,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _down ? c.accent : c.divider, width: 0.7),
          ),
          child: Icon(
            widget.icon,
            size: 17,
            color: widget.enabled ? (_down ? c.accent : c.text2) : c.text4,
          ),
        ),
      ),
    );
  }
}

/** _AppSearchSheet：搜索电脑软件的面板 */
class _AppSearchSheet extends StatefulWidget {
  const _AppSearchSheet({required this.api});

  final PdApi api;

  @override
  State<_AppSearchSheet> createState() => _AppSearchSheetState();
}

class _AppSearchSheetState extends State<_AppSearchSheet> {
  final TextEditingController _ctrl = TextEditingController();
  Timer? _debounce;
  List<PcApp> _apps = const [];
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    unawaited(_search(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await widget.api.searchApps(q);
      if (!mounted) return;
      setState(() {
        _apps = list;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _search(v));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final h = MediaQuery.of(context).size.height;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SizedBox(
        height: h * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _ctrl,
                autofocus: true,
                onChanged: _onChanged,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: pdTr('搜索电脑上的软件'),
                  prefixIcon: const Icon(LucideIcons.search300, size: 18),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: c.divider),
                  ),
                ),
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error.isNotEmpty
                  ? Center(
                      child: Text(_error, style: TextStyle(color: c.text3)),
                    )
                  : _apps.isEmpty
                  ? Center(
                      child: Text(
                        pdTr('没有找到匹配的软件'),
                        style: TextStyle(color: c.text3),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _apps.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.divider),
                      itemBuilder: (_, i) {
                        final app = _apps[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            LucideIcons.appWindow300,
                            size: 18,
                            color: c.accent,
                          ),
                          title: Text(
                            app.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            app.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: c.text3),
                          ),
                          onTap: () => Navigator.of(context).pop(app),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
