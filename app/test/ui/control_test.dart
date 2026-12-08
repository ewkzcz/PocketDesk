/**
 * 电脑遥控界面测试：权限状态、防熄屏提示、触控板与快捷键、中文直输、窗口切换与屏幕点选模式。
 */
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:pocketdesk/ui/pages/control_page.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'harness.dart';

class FakeControlSocket with StreamChannelMixin<dynamic> implements WebSocketChannel {
  FakeControlSocket() {
    _in.stream.listen((raw) {
      sent.add((jsonDecode(raw as String) as Map).cast<String, dynamic>());
    });
  }

  final List<Map<String, dynamic>> sent = [];
  final _in = StreamController<dynamic>();
  final _out = StreamController<dynamic>();

  @override
  Stream<dynamic> get stream => _out.stream;
  @override
  WebSocketSink get sink => _FakeCtlSink(_in, _out);
  @override
  Future<void> get ready => Future.value();
  @override
  int? get closeCode => null;
  @override
  String? get closeReason => null;
  @override
  String? get protocol => null;
}

class _FakeCtlSink implements WebSocketSink {
  _FakeCtlSink(this._c, this._out);

  final StreamController<dynamic> _c;
  final StreamController<dynamic> _out;

  @override
  void add(dynamic data) {
    if (!_c.isClosed) _c.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) => stream.forEach(add);

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    await _c.close();
    await _out.close();
  }

  @override
  Future<void> get done => _c.done;
}

void main() {
  setUpAll(loadFonts);

  testWidgets('电脑遥控：防熄屏连接、快捷键、中文直输、窗口切换与屏幕点选', (tester) async {
    setSize(tester, const Size(390, 844));
    final env = (await tester.runAsync(UiEnv.create))!;
    FakeControlSocket? sock;

    await tester.pumpWidget(
      pageHost(
        env,
        ControlPage(
          socketFactory: (_, _) {
            sock = FakeControlSocket();
            return sock!;
          },
        ),
      ),
    );
    await settle(tester);

    expect(find.text('已连接 · 保持不熄屏'), findsOneWidget);
    expect(find.text('主显示器'), findsOneWidget);

    // 1、发送中文直输
    await tester.enterText(find.byType(TextField), '你好PocketDesk');
    await tester.tap(find.widgetWithText(OutlinedButton, '手机'));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'text' && m['text'] == '你好PocketDesk'), isTrue);

    // 2、发送快捷键
    await tester.tap(find.text('复制'));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'shortcut' && m['key'] == 'c'), isTrue);

    // 2.1、输入框为空时，退格与回车直接作用到电脑
    await tester.tap(find.widgetWithText(OutlinedButton, '退格'));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'key_tap' && m['key'] == 'backspace'), isTrue);
    await tester.tap(find.widgetWithText(OutlinedButton, '电脑'));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'key_tap' && m['key'] == 'enter'), isTrue);

    // 2.2、上/下一个窗口：由电脑端按窗口顺序切换
    await tester.tap(find.byIcon(LucideIcons.chevronRight300));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'next_window'), isTrue);
    await tester.tap(find.byIcon(LucideIcons.chevronLeft300));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'prev_window'), isTrue);

    // 2.3、自定义快捷键键盘：多选修饰键与按键后一次发送
    await tester.tap(find.byIcon(LucideIcons.keyboard300));
    await settle(tester);
    expect(find.text('系统键盘'), findsOneWidget);
    await tester.tap(find.text('Cmd'));
    await tester.tap(find.text('Shift').first);
    await tester.tap(find.text('F5'));
    await settle(tester);
    await tester.tap(find.text('发送'));
    await settle(tester);
    expect(
      sock!.sent.any((m) => m['type'] == 'shortcut' && m['key'] == 'f5' && (m['mods'] as List).contains('cmd') && (m['mods'] as List).contains('shift')),
      isTrue,
    );
    await tester.tap(find.text('系统键盘'));
    await settle(tester);

    // 3、窗口切换列表与激活
    await tester.tap(find.byIcon(LucideIcons.layers300));
    await settle(tester);
    expect(find.text('main.go — PocketDesk'), findsOneWidget);
    expect(find.text('技术文档'), findsOneWidget);
    await tester.tap(find.text('技术文档'));
    await settle(tester);
    expect(env.server.focusedWindows, ['200:2']);

    // 4、默认进入屏幕点选模式，切去触控板再切回来并点按画面
    expect(find.text('点击即操控'), findsOneWidget);
    await tester.tap(find.byIcon(LucideIcons.mousePointerClick300));
    await settle(tester);
    expect(find.textContaining('单指移动'), findsOneWidget);
    // 4.1、独立的滚动方向键
    await tester.tap(find.byIcon(LucideIcons.arrowUp300));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'key_tap' && m['key'] == 'pageup'), isTrue);
    await tester.tap(find.byIcon(LucideIcons.arrowDown300));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'key_tap' && m['key'] == 'pagedown'), isTrue);
    await tester.tap(find.byIcon(LucideIcons.arrowLeft300));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'scroll' && m['dx'] == -120), isTrue);
    await tester.tap(find.byIcon(LucideIcons.arrowRight300));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'scroll' && m['dx'] == 120), isTrue);
    // 4.2、手势面板：手机系统占用三指手势时用按钮代替
    await tester.tap(find.byIcon(LucideIcons.hand300));
    await settle(tester);
    expect(find.text('手势操作'), findsOneWidget);
    await tester.tap(find.text('三指左滑 · 切到右侧桌面'));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'shortcut' && m['key'] == 'right' && (m['mods'] as List).contains('ctrl')), isTrue);
    await tester.tap(find.byIcon(LucideIcons.monitor300));
    await settle(tester);
    expect(find.text('点击即操控'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.byType(Image)));
    await settle(tester);
    expect(sock!.sent.any((m) => m['type'] == 'move_abs'), isTrue);

    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(env.dispose);
  });

  testWidgets('电脑遥控：三指右滑切换桌面', (tester) async {
    setSize(tester, const Size(390, 844));
    final env = (await tester.runAsync(UiEnv.create))!;
    FakeControlSocket? sock;

    await tester.pumpWidget(
      pageHost(
        env,
        ControlPage(
          socketFactory: (_, _) {
            sock = FakeControlSocket();
            return sock!;
          },
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.byIcon(LucideIcons.mousePointerClick300));
    await settle(tester);

    final center = tester.getCenter(find.textContaining('单指移动'));
    final g1 = await tester.startGesture(center + const Offset(-24, 0));
    final g2 = await tester.startGesture(center);
    final g3 = await tester.startGesture(center + const Offset(24, 0));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await g1.moveBy(const Offset(8, 0));
      await g2.moveBy(const Offset(8, 0));
      await g3.moveBy(const Offset(8, 0));
      await tester.pump();
    }
    await g1.up();
    await g2.up();
    await g3.up();
    await settle(tester);

    expect(
      sock!.sent.any((m) => m['type'] == 'shortcut' && m['key'] == 'left' && (m['mods'] as List).contains('ctrl')),
      isTrue,
    );

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(env.dispose);
  });

  testWidgets('电脑遥控：未开启电脑端开关时显示明确引导', (tester) async {
    setSize(tester, const Size(390, 844));
    final env = (await tester.runAsync(() => UiEnv.create(setup: (s) => s.controlEnabled = false)))!;

    await tester.pumpWidget(pageHost(env, const ControlPage()));
    await settle(tester);

    expect(find.textContaining('电脑端未开启远程控制'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(env.dispose);
  });
}
