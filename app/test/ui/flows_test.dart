/**
 * 交互流程测试：打开 App 的身份验证、左滑操作、新建菜单、文件长按菜单、设置页、手动配对、终端快捷键与输入、文本编辑保存、改动查看。
 */
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:pocketdesk/net/events.dart' show LinkState;
import 'package:pocketdesk/core/discovery.dart';
import 'package:pocketdesk/data/models.dart';
import 'package:pocketdesk/transfer/task.dart';
import 'package:pocketdesk/ui/chat/input_bar.dart';
import 'package:pocketdesk/ui/chat/select_text_page.dart';
import 'package:pocketdesk/ui/theme.dart';
import 'package:pocketdesk/ui/widgets.dart';
import 'package:pocketdesk/ui/pages/chat_page.dart';
import 'package:pocketdesk/ui/pages/diff_page.dart';
import 'package:pocketdesk/ui/pages/files_page.dart';
import 'package:pocketdesk/ui/pages/pair_page.dart';
import 'package:pocketdesk/ui/pages/terminal_page.dart';
import 'package:pocketdesk/ui/pages/transfer_page.dart' show openLocal;
import 'package:pocketdesk/ui/viewers/book/book_reader.dart';
import 'package:pocketdesk/ui/viewers/fetch.dart' show isPhoneWs;
import 'package:pocketdesk/ui/viewers/image_viewer.dart';
import 'package:pocketdesk/ui/viewers/office/office_viewer.dart';
import 'package:pocketdesk/ui/viewers/text_viewer.dart';

import '../core/services_test.dart' show FakeDiscovery;
import '../support/office_fixtures.dart';
import 'harness.dart';

const _ws = Workspace(
  id: 'w1',
  name: 'payments',
  rootPath: '/p',
  readOnly: false,
);

void main() {
  setUpAll(loadFonts);

  Future<UiEnv> start(
    WidgetTester tester, {
    bool biometric = false,
    ThemeMode theme = ThemeMode.light,
    Widget? page,
    void Function(UiServer s)? setup,
  }) async {
    setSize(tester, const Size(390, 844));
    final env = (await tester.runAsync(
      () => UiEnv.create(biometric: biometric, theme: theme, setup: setup),
    ))!;
    await tester.pumpWidget(page == null ? env.widget() : pageHost(env, page));
    await settle(tester);
    return env;
  }

  Future<void> finish(WidgetTester tester, UiEnv env) async {
    // 先让界面触发的本地写入完成
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(env.dispose);
  }

  testWidgets('开启身份验证时先验证再显示内容', (tester) async {
    final env = await start(tester, biometric: true);
    expect(env.auth.calls, 1);
    expect(find.text('Claude Code · 重构支付模块'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('验证失败停留在锁定页，点击重新验证', (tester) async {
    setSize(tester, const Size(390, 844));
    final env = (await tester.runAsync(() => UiEnv.create(biometric: true)))!;
    env.auth.pass = false;
    await tester.pumpWidget(env.widget());
    await settle(tester);
    expect(find.text('点击验证身份'), findsOneWidget);
    await shot(tester, 'flow-lock');
    env.auth.pass = true;
    await tester.tap(find.text('点击验证身份'));
    await settle(tester);
    expect(find.text('文件传输助手'), findsNWidgets(2));
    await finish(tester, env);
  });

  testWidgets('左滑露出置顶、标为已读、删除', (tester) async {
    final env = await start(tester);
    await tester.drag(find.text('Codex · 修复登录页 bug'), const Offset(-300, 0));
    await settle(tester);
    expect(find.text('置顶'), findsOneWidget);
    expect(find.text('标为未读'), findsOneWidget);
    await shot(tester, 'flow-swipe');
    await tester.tap(find.text('置顶'));
    await settle(tester);
    expect(env.server.calls, contains('PATCH /api/sessions/cx'));
    expect(env.app.scope!.sessions.byId('cx')!.pinned, isTrue);
    // 删除会同步隐藏到电脑
    await tester.drag(find.text('Pi · 数据清洗脚本'), const Offset(-300, 0));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    await tester.tap(find.text('删除').last);
    await settle(tester);
    expect(find.text('Pi · 数据清洗脚本'), findsNothing);
    expect(env.server.hiddenSessions, contains('pi'));
    await finish(tester, env);
  });

  testWidgets('消息页支持多选批量删除会话', (tester) async {
    final env = await start(tester);
    // 长按会话直接进入多选并选中它
    await tester.longPress(find.text('Claude Code · 重构支付模块'));
    await settle(tester);
    expect(find.text('已选 1 项'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '全选'));
    await settle(tester);
    expect(find.text('已选 6 项'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消全选'));
    await settle(tester);
    expect(find.text('已选 0 项'), findsOneWidget);
    await tester.tap(find.text('Claude Code · 重构支付模块'));
    await tester.tap(find.text('Codex · 修复登录页 bug'));
    await settle(tester);
    expect(find.text('已选 2 项'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await settle(tester);
    await tester.tap(find.text('删除').last);
    await settle(tester);
    expect(find.text('Claude Code · 重构支付模块'), findsNothing);
    expect(find.text('Codex · 修复登录页 bug'), findsNothing);
    expect(env.server.hiddenSessions, containsAll(['cc', 'cx']));
    expect(env.server.calls, contains('POST /api/sessions/cc/hide'));
    expect(env.server.calls, contains('POST /api/sessions/cx/hide'));
    await finish(tester, env);
  });

  testWidgets('右上角菜单收敛为各 Agent 独立新建入口，默认完全权限', (tester) async {
    final env = await start(tester);
    await tester.tap(find.bySemanticsLabel('新建'));
    await settle(tester);
    expect(find.text('新建 Claude Code 会话'), findsOneWidget);
    expect(find.text('新建 DSH 会话'), findsOneWidget);
    expect(find.text('新建终端'), findsOneWidget);
    expect(find.text('扫一扫'), findsOneWidget);
    expect(find.text('Claude Code 免审批'), findsNothing);
    expect(find.text('Codex 免审批'), findsNothing);
    expect(find.text('Pi 免审批'), findsNothing);
    await shot(tester, 'flow-plus');
    // 直接新建会话：默认带上完全权限（autoApprove: true）
    await tester.tap(find.text('新建 Claude Code 会话'));
    await settle(tester);
    await tester.tap(find.text('payments').last);
    await settle(tester);
    expect(
      (env.server.bodies['POST /api/sessions'] as Map)['autoApprove'],
      isTrue,
    );
    expect(find.textContaining('免审批'), findsWidgets);
    await finish(tester, env);
  });

  testWidgets('新建会话可选电脑上任意文件夹作为工作目录', (tester) async {
    final env = await start(tester);
    await tester.tap(find.bySemanticsLabel('新建'));
    await settle(tester);
    await tester.tap(find.text('新建 Codex 会话'));
    await settle(tester);
    // 默认工作目录排第一，最后是选择其他文件夹
    expect(find.textContaining('默认工作目录'), findsOneWidget);
    await tester.tap(find.text('选择其他文件夹…'));
    await settle(tester);
    // 从个人文件夹开始，路径可点回上一级
    expect(find.text('/ me'), findsOneWidget);
    await tester.tap(find.text('在这里打开'));
    await settle(tester);
    final body = env.server.bodies['POST /api/sessions'] as Map;
    expect(body['workspaceId'], 'computer');
    expect(body['cwd'], 'Users/me');
    await finish(tester, env);
  });

  testWidgets('工作空间用文件夹选择器添加，传输设置显示收发目录', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('我').last);
    await settle(tester);
    await tester.tap(find.text('工作空间'));
    await settle(tester);
    expect(find.text('payments（默认）'), findsOneWidget);
    await tester.tap(find.text('添加工作空间').last);
    await settle(tester);
    await tester.tap(find.text('添加这个文件夹'));
    await settle(tester);
    expect((env.server.bodies['POST /api/ws'] as Map)['path'], '/Users/me');
    expect(find.text('me'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    await tester.tap(find.text('传输设置'));
    await settle(tester);
    await tester.dragUntilVisible(
      find.text('手机工作空间'),
      find.byType(ListView).last,
      const Offset(0, -200),
    );
    expect(find.text('/Users/me/PocketDesk/Inbox'), findsOneWidget);
    expect(find.text('电脑发件目录'), findsNothing);
    await finish(tester, env);
  });

  testWidgets('传输页：任务左滑露出重试和删除按钮，也能一键清空', (tester) async {
    final env = await start(tester);
    final m = env.app.scope!.transfers;
    TransferTask task(String name, String st) => TransferTask(
      id: name,
      hostId: 'h1',
      direction: Direction.up,
      source: '/x/$name',
      name: name,
      size: 1000,
      createdAt: 1,
      dateFolder: '20261001',
      status: st,
      doneBytes: 400,
      error: st == TaskStatus.failed ? '文件已被修改' : '',
    );
    m.tasks.addAll([
      task('失败的.docx', TaskStatus.failed),
      task('排队的.pdf', TaskStatus.queued),
    ]);
    m.clearNotice();
    await openDiscover(tester, '传输');
    expect(find.text('失败的.docx'), findsOneWidget);
    await tester.drag(find.text('失败的.docx'), const Offset(-300, 0));
    await settle(tester);
    expect(find.text('重试'), findsOneWidget);
    await shot(tester, 'flow-transfer-swipe');
    await tester.tap(find.text('删除'));
    await settle(tester);
    expect(find.text('删除任务？'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await settle(tester);
    expect(find.text('失败的.docx'), findsNothing);
    await tester.ensureVisible(find.text('删除全部任务'));
    await tester.tap(find.text('删除全部任务'));
    await settle(tester);
    await tester.tap(find.text('删除').last);
    await settle(tester);
    expect(find.text('没有进行中的传输'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('长按图片消息：有打开、复制图片、分享、复制文件名、删除', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    await tester.longPress(find.textContaining('已存到电脑').first);
    await settle(tester);
    for (final t in ['打开', '复制图片', '分享', '复制文件名', '删除']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    await tester.tap(find.text('删除'));
    await settle(tester);
    expect(find.text('删除消息？'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await settle(tester);
    expect(find.textContaining('已存到电脑'), findsNWidgets(1));
    await finish(tester, env);
  });

  testWidgets('文件传输助手：显示文件存到了电脑哪里，点开在 App 内预览', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    expect(find.textContaining('已存到电脑 Inbox/20261001'), findsOneWidget);
    await tester.tap(find.text('截图.png'));
    await settle(tester);
    // 通过「此电脑」打开收件目录中的这张图
    final viewer = tester.widget<ImageViewerPage>(find.byType(ImageViewerPage));
    expect(viewer.ws.id, 'computer');
    expect(
      viewer.images.single.path,
      'Users/me/PocketDesk/Inbox/20261001/截图.png',
    );
    await finish(tester, env);
  });

  testWidgets('消息可选择文字复制，删除后重新打开也不再出现', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    await tester.longPress(find.text('这是今天的会议纪要链接'));
    await settle(tester);
    await tester.tap(find.text('选择文字'));
    await settle(tester);
    expect(find.byType(SelectTextPage), findsOneWidget);
    expect(find.byType(SelectionArea), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    await tester.longPress(find.text('这是今天的会议纪要链接'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    expect(find.text('删除消息？'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await settle(tester);
    expect(find.text('这是今天的会议纪要链接'), findsNothing);
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(tester);
    expect(find.text('截图.png'), findsOneWidget);
    expect(find.text('这是今天的会议纪要链接'), findsNothing);
    await finish(tester, env);
  });

  testWidgets('异地连接页显示电脑与本机的 Tailscale 状态并可去下载', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('我').last);
    await settle(tester);
    await tester.tap(find.text('异地连接'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(tester);
    expect(find.textContaining('还没安装'), findsWidgets);
    expect(find.text('下载 Tailscale'), findsOneWidget);
    await shot(tester, 'flow-remote');
    await finish(tester, env);
  });

  testWidgets('从会话返回后首页标题栏不出现返回按钮', (tester) async {
    final env = await start(tester);
    expect(find.bySemanticsLabel('返回'), findsNothing);
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    expect(find.bySemanticsLabel('返回'), findsNothing);
    await finish(tester, env);
  });

  testWidgets('发现页子页面都有返回按钮并能回到发现', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('发现').last);
    await settle(tester);
    for (final entry in ['文件', '传输', '剪切板', '收藏夹', '提示词']) {
      await tester.tap(find.text(entry));
      await settle(tester);
      expect(find.bySemanticsLabel('返回'), findsOneWidget, reason: entry);
      await tester.tap(find.bySemanticsLabel('返回'));
      await settle(tester);
      expect(find.text('发现'), findsWidgets, reason: entry);
    }
    await finish(tester, env);
  });

  testWidgets('传输页与文件传输助手可直接进入收发目录设置', (tester) async {
    final env = await start(tester);
    await openDiscover(tester, '传输');
    await tester.tap(find.bySemanticsLabel('收发目录'));
    await settle(tester);
    expect(find.text('电脑收件目录'), findsOneWidget);
    await backToHome(tester);
    await tester.tap(find.text('消息').last);
    await settle(tester);
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('收发目录'));
    await settle(tester);
    expect(find.text('手机工作空间'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('文件传输助手：较早的消息没有完整路径时按收件目录找到文件', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    expect(find.text('2 KB · 已存到电脑 20260901'), findsOneWidget);
    await tester.tap(find.text('旧图.png'));
    await settle(tester);
    final viewer = tester.widget<ImageViewerPage>(find.byType(ImageViewerPage));
    expect(viewer.ws.id, 'computer');
    expect(
      viewer.images.single.path,
      'Users/me/PocketDesk/Inbox/20260901/旧图.png',
    );
    await finish(tester, env);
  });

  testWidgets('手机上收到的文件在 App 内查看', (tester) async {
    final dir = Directory.systemTemp.createTempSync('pd-local');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/照片.png').writeAsBytesSync(UiServer.pngBytes);
    final env = await start(
      tester,
      page: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => openLocal(context, '${dir.path}/照片.png'),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(tester);
    final viewer = tester.widget<ImageViewerPage>(find.byType(ImageViewerPage));
    expect(isPhoneWs(viewer.ws.id), isTrue);
    expect(viewer.ws.rootPath, dir.path);
    expect(viewer.images.single.path, '照片.png');
    await finish(tester, env);
  });

  testWidgets('txt 用小说阅读器：分页翻页、目录跳章、字号与底色、记住位置', (tester) async {
    final book = [
      for (var c = 1; c <= 5; c++)
        '第${'一二三四五'[c - 1]}章 山雨\n${List.generate(60, (i) => '第 $c 章第 $i 段：少年站在山巅，看着远方翻涌的云海。').join('\n')}',
    ].join('\n');
    const ws = Workspace(
      id: 'w1',
      name: 'payments',
      rootPath: '/Users/me/payments',
      readOnly: false,
    );
    const entry = FileEntry(
      name: '小说.txt',
      path: '小说.txt',
      isDir: false,
      size: 1000,
      modTime: 0,
    );
    final env = await start(
      tester,
      page: BookReaderPage(
        ws: ws,
        entry: entry,
        load: () async => Uint8List.fromList(gbk.encode(book)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await settle(tester);
    // GBK 编码正确解码，第一页显示章节名与页码
    expect(find.text('第一章 山雨'), findsOneWidget);
    expect(find.textContaining('1 / '), findsOneWidget);
    await shot(tester, 'flow-book');
    // 点右侧翻到第 2 页，点左侧回到第 1 页
    final size = tester.getSize(find.byType(BookReaderPage));
    await tester.tapAt(Offset(size.width - 20, size.height / 2));
    await settle(tester);
    expect(find.textContaining('2 / '), findsOneWidget);
    await tester.tapAt(Offset(20, size.height / 2));
    await settle(tester);
    expect(find.textContaining('1 / '), findsOneWidget);
    // 点中间呼出控制栏，打开目录跳到第四章
    await tester.tapAt(Offset(size.width / 2, size.height / 2));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('目录'));
    await settle(tester);
    expect(find.text('共 5 章'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('第四章 山雨'),
      ),
    );
    await settle(tester);
    expect(find.text('第四章 山雨'), findsOneWidget);
    // 翻几页后放大字号，仍在第四章
    for (var i = 0; i < 3; i++) {
      await tester.tapAt(Offset(size.width - 20, size.height / 2));
      await settle(tester);
    }
    await tester.tapAt(Offset(size.width / 2, size.height / 2));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('字号增大'));
    await settle(tester);
    expect(find.text('第四章 山雨'), findsOneWidget);
    expect(env.settings.readerFontSize, 20);
    // 夜间底色
    await tester.tap(find.bySemanticsLabel('夜间'));
    await settle(tester);
    expect(env.settings.readerTheme, 'night');
    await tester.pump(const Duration(seconds: 1));
    final pos = (await tester.runAsync(
      () => env.app.scope!.sessions.db.bookPos(
        env.app.scope!.host.id,
        'w1',
        '小说.txt',
      ),
    ))!;
    expect(pos.chapter, 3);
    expect(pos.offset, greaterThan(0));
    await finish(tester, env);
  });

  for (final (kind, name, bytes, expectText) in [
    (OfficeKind.word, '周报.docx', docxBytes, '项目周报'),
    (OfficeKind.excel, '账单.xlsx', xlsxBytes, '2025-10-01'),
    (OfficeKind.slides, '汇报.pptx', pptxBytes, '第一页标题'),
  ]) {
    testWidgets('Office 在 App 内查看：$name', (tester) async {
      const ws = Workspace(
        id: 'w1',
        name: 'payments',
        rootPath: '/Users/me/payments',
        readOnly: false,
      );
      final entry = FileEntry(
        name: name,
        path: name,
        isDir: false,
        size: 1000,
        modTime: 0,
      );
      final env = await start(
        tester,
        page: OfficeViewerPage(
          ws: ws,
          entry: entry,
          kind: kind,
          load: () async => bytes(),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await settle(tester);
      expect(find.textContaining(expectText, findRichText: true), findsWidgets);
      await shot(tester, 'flow-office-${kind.name}');
      if (kind == OfficeKind.excel) {
        // 列号、行号与工作表切换
        expect(find.text('A'), findsOneWidget);
        expect(find.text('1'), findsWidgets);
        await tester.tap(find.text('明细'));
        await settle(tester);
        // AB30：从屏幕内的一点向上滑到第 30 行，AB 列在右侧（表格比屏幕宽）
        await tester.dragFrom(const Offset(150, 400), const Offset(0, -700));
        await settle(tester);
        expect(find.text('30'), findsOneWidget);
        expect(find.text('AB', skipOffstage: false), findsOneWidget);
        expect(find.text('TRUE', skipOffstage: false), findsOneWidget);
        await tester.dragFrom(const Offset(300, 400), const Offset(-2000, 0));
        await settle(tester);
        expect(find.text('TRUE'), findsOneWidget);
      }
      if (kind == OfficeKind.slides) {
        // 文字大纲与单页放大
        await tester.tap(find.bySemanticsLabel('文字大纲'));
        await settle(tester);
        expect(find.text('第 1 页'), findsOneWidget);
        expect(find.text('第一页标题'), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('幻灯片'));
        await settle(tester);
        await tester.tap(
          find.textContaining('第一页标题', findRichText: true).first,
        );
        await settle(tester);
        expect(find.text('1 / 2'), findsWidgets);
        await tester.tap(find.bySemanticsLabel('返回').last);
        await settle(tester);
      }
      await tester.tap(find.bySemanticsLabel('更多').last);
      await settle(tester);
      expect(find.text('用其他应用打开'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      await finish(tester, env);
    });
  }

  testWidgets('搜索过滤会话', (tester) async {
    final env = await start(tester);
    await tester.enterText(find.byType(TextField).first, '周报');
    await settle(tester);
    expect(find.text('DSH · 周报生成'), findsOneWidget);
    expect(find.text('Claude Code · 重构支付模块'), findsNothing);
    await finish(tester, env);
  });

  testWidgets('文件页「+」新建文件夹与新建文件', (tester) async {
    final env = await start(tester);
    await openDiscover(tester, '文件');
    await tester.tap(find.bySemanticsLabel('上传或新建').last);
    await settle(tester);
    expect(find.text('上传文件'), findsOneWidget);
    await tester.tap(find.text('新建文件夹'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, '资料');
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect((env.server.bodies['POST /api/ws/w1/ops'] as Map)['op'], 'mkdir');
    await tester.tap(find.bySemanticsLabel('上传或新建').last);
    await settle(tester);
    await tester.tap(find.text('新建文件'));
    await settle(tester);
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(env.server.calls, contains('PUT /api/ws/w1/file'));
    await finish(tester, env);
  });

  testWidgets('Markdown 在手机上直接排版：表格、任务列表、公式、图片，记住阅读位置', (tester) async {
    final env = await start(tester);
    await openDiscover(tester, '文件');
    await tester.tap(find.text('README.md'));
    await settle(tester);
    expect(find.text('周报'), findsOneWidget);
    expect(find.text('扫码配对'), findsOneWidget);
    expect(find.byType(Math), findsNWidgets(2));
    expect(
      find.byType(Checkbox).evaluate().isNotEmpty ||
          find.byIcon(Icons.check_box).evaluate().isNotEmpty,
      isTrue,
    );
    // 在手机上排版，不请求电脑转换；图片按 md 所在目录从工作区读取
    expect(env.server.calls.where((c) => c.contains('/render')), isEmpty);
    final reader = find.byKey(const ValueKey('md-reader'));
    await tester.dragUntilVisible(
      find.byType(Image),
      reader,
      const Offset(0, -200),
    );
    expect(find.byType(Image), findsWidgets);
    await shot(tester, 'flow-md-reader');
    // 菜单
    await tester.tap(find.bySemanticsLabel('更多').last);
    await settle(tester);
    for (final t in ['刷新', '查看或编辑源文件', '分享', '发给会话']) {
      expect(find.text(t), findsOneWidget);
    }
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    // 大纲：列出标题，点击跳到对应位置
    ScrollController ctl() => tester.widget<ListView>(reader).controller!;
    ctl().jumpTo(0);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('目录'));
    await settle(tester);
    expect(find.text('2 节'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('下周计划'),
      ),
    );
    await settle(tester);
    expect(ctl().offset, greaterThan(100));
    // 翻页：下一页前进约一屏，上一页回退
    ctl().jumpTo(0);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('下一页'));
    await settle(tester);
    final paged = ctl().offset;
    expect(paged, greaterThan(200));
    await tester.tap(find.bySemanticsLabel('上一页'));
    await settle(tester);
    expect(ctl().offset, lessThan(paged));
    // 滚动后退出，再次打开回到原位置
    await tester.drag(
      find.byKey(const ValueKey('md-reader')),
      const Offset(0, -150),
    );
    await settle(tester);
    final before = tester
        .widget<ListView>(find.byKey(const ValueKey('md-reader')))
        .controller!
        .offset;
    expect(before, greaterThan(0));
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    final savedOffset = await tester.runAsync(
      () => env.app.scope!.sessions.db.offset(
        env.app.scope!.host.id,
        _ws.id,
        'README.md',
      ),
    );
    expect(savedOffset, closeTo(before, 1));
    await tester.tap(find.text('README.md'));
    await settle(tester);
    expect(
      tester
          .widget<ListView>(find.byKey(const ValueKey('md-reader')))
          .controller!
          .offset,
      closeTo(before, 1),
    );
    await tester.tap(find.bySemanticsLabel('书签与评论'));
    await settle(tester);
    await tester.tap(find.byTooltip('添加书签'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, '第二章');
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(find.text('第二章'), findsOneWidget);
    final bookmark = (await tester.runAsync(
      () => env.app.scope!.sessions.db.documentNotes(
        env.app.scope!.host.id,
        _ws.id,
        'README.md',
      ),
    ))!.single;
    expect((bookmark['location']! as num).toDouble(), closeTo(before, 1));
    await tester.tap(find.byTooltip('添加评论'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, '重要段落');
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(find.text('重要段落'), findsOneWidget);
    await tester.tap(find.text('第二章'));
    await settle(tester);
    await finish(tester, env);
  });

  testWidgets('文件页加载失败后，电脑重新在线时自动刷新', (tester) async {
    // App 启动时电脑还没连上，文件页加载失败
    final env = await start(tester, setup: (s) => s.workspacesDown = true);
    final conn = env.app.scope!.conn;
    conn.link = LinkState.offline;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    conn.notifyListeners();
    await openDiscover(tester, '文件');
    expect(find.text('README.md'), findsNothing);
    // 电脑恢复在线，不用点重试
    env.server.workspacesDown = false;
    conn.debugOnline('192.168.1.5', env.server.status);
    await settle(tester);
    expect(find.text('README.md'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('文件长按菜单与排序', (tester) async {
    final env = await start(tester);
    await openDiscover(tester, '文件');
    await tester.longPress(find.text('README.md'));
    await settle(tester);
    for (final t in ['下载到手机', '重命名', '移动', '复制路径', '发给会话', '删除']) {
      expect(find.text(t), findsOneWidget);
    }
    await shot(tester, 'flow-file-menu');
    await tester.tap(find.text('下载到手机'));
    await settle(tester);
    expect(env.app.scope!.transfers.tasks.single.source, 'ws:w1:README.md');
    await tester.tap(find.text('默认'));
    await settle(tester);
    await tester.tap(find.text('大小'));
    await settle(tester);
    expect(
      env.server.calls.where((c) => c.endsWith('/list')).length,
      greaterThanOrEqualTo(2),
    );
    // 只读工作区不显示修改操作
    await tester.tap(find.text('notes'));
    await settle(tester);
    await tester.longPress(find.text('README.md'));
    await settle(tester);
    expect(find.text('重命名'), findsNothing);
    expect(find.text('复制路径'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('手机文件页长按文件夹可用 Agent 提问并进入新会话', (tester) async {
    final env = await start(tester);
    await openDiscover(tester, '文件');
    expect(find.bySemanticsLabel('用 Agent 提问此文件夹'), findsWidgets);
    await tester.longPress(find.text('20261001').first);
    await settle(tester);
    expect(find.text('用 Agent 提问此文件夹'), findsOneWidget);
    await tester.tap(find.text('用 Agent 提问此文件夹'));
    await settle(tester);
    expect(find.text('codex'), findsOneWidget);
    await tester.tap(find.text('codex'));
    await settle(tester, 20);
    expect(find.byType(ChatPage), findsOneWidget);
    final body = env.server.bodies['POST /api/sessions'] as Map;
    expect(body['kind'], 'codex');
    expect(body['workspaceId'], 'w1');
    expect(body['cwd'], '20261001');
    expect(body['title'], contains('20261001'));
    await finish(tester, env);
  });

  testWidgets('设置页：传输、安全、已配对电脑、关于', (tester) async {
    final env = await start(tester, theme: ThemeMode.dark);
    await tester.tap(find.text('我').last);
    await settle(tester);
    await tester.tap(find.text('传输设置'));
    await settle(tester);
    await shot(tester, 'flow-transfer-settings');
    await tester.tap(find.byType(Switch).first);
    await settle(tester);
    expect(env.settings.wifiOnly, isTrue);
    await tester.tap(find.bySemanticsLabel('增加'));
    await settle(tester);
    expect(env.settings.concurrency, 4);
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    await tester.tap(find.text('安全设置'));
    await settle(tester);
    await shot(tester, 'flow-security');
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    await tester.tap(find.text('MacBook Pro'));
    await settle(tester);
    expect(find.text('解除配对'), findsOneWidget);
    expect(find.text('192.168.1.5'), findsOneWidget);
    await shot(tester, 'flow-computers');
    await tester.tap(find.text('添加连接地址'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, '100.100.7.8');
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(find.text('100.100.7.8'), findsOneWidget);
    expect(env.settings.allowProxy, isFalse);
    await tester.scrollUntilVisible(find.text('允许走代理'), 200);
    await tester.ensureVisible(find.text('允许走代理'));
    await settle(tester);
    await tester.tap(find.descendant(of: find.ancestor(of: find.text('允许走代理'), matching: find.byType(Row)), matching: find.byType(Switch)));
    await settle(tester);
    expect(env.settings.allowProxy, isTrue);
    await tester.tap(find.bySemanticsLabel('返回').last);
    await settle(tester);
    await tester.tap(find.text('外观'));
    await settle(tester);
    await tester.scrollUntilVisible(find.text('浅色'), 300);
    await tester.ensureVisible(find.text('浅色'));
    await settle(tester);
    await tester.tap(find.text('浅色'));
    await settle(tester);
    expect(env.settings.themeMode, ThemeMode.light);
    await finish(tester, env);
  });

  testWidgets('手动配对：发现电脑并输入配对码后可提交', (tester) async {
    final disc = FakeDiscovery();
    final env = await start(tester, page: ManualPairPage(discovery: disc));
    expect(find.widgetWithText(FilledButton, '配对'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '配对'))
          .onPressed,
      isNull,
    );
    disc.ctrl.add(
      const Found(
        name: '书房电脑',
        ip: '192.168.1.8',
        port: 8443,
        fpPrefix: 'abababababababab',
      ),
    );
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'k7m2-9qxa');
    await settle(tester);
    expect(find.text('书房电脑'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '配对'))
          .onPressed,
      isNotNull,
    );
    await shot(tester, 'flow-manual-pair');
    await finish(tester, env);
  });

  testWidgets('终端：输出显示、快捷键、粘滞 Ctrl、命令行', (tester) async {
    final sock = FakeTermSocket();
    final env = await start(
      tester,
      page: TerminalPage(sessionId: 't1', socketFactory: (_, _) => sock),
    );
    await settle(tester);
    await shot(tester, 'flow-terminal');
    await tester.tap(find.text('Esc'));
    await tester.tap(find.text('Tab'));
    await tester.tap(find.text('↑'));
    // Ctrl 为粘滞键，对下一个按键生效
    await tester.tap(find.text('Ctrl'));
    // 快捷键栏按需构建，先滚到 / 出现，再让它完整露出，避免点到边缘
    await tester.dragUntilVisible(
      find.text('/'),
      find.byType(ListView).first,
      const Offset(-120, 0),
    );
    await tester.ensureVisible(find.text('/'));
    await settle(tester);
    await tester.tap(find.text('/'));
    await tester.tap(find.text('|'));
    await settle(tester);
    expect(sock.input, ['\x1b', '\t', '\x1b[A', '\x1f', '|']);
    await tester.enterText(find.byType(TextField).last, 'git status');
    await tester.tap(find.bySemanticsLabel('执行'));
    await settle(tester);
    expect(sock.input.last, 'git status\r');
    expect(sock.control.any((m) => m['type'] == 'resize'), isTrue);
    await finish(tester, env);
  });

  test('Ctrl 组合键的控制码', () {
    expect(ctrlChar('c'), '\x03');
    expect(ctrlChar('['), '\x1b');
    expect(ctrlChar(' '), '\x00');
    expect(ctrlChar('/'), '\x1f');
    expect(ctrlChar('?'), '\x7f');
    expect(ctrlChar('1'), '1');
  });

  testWidgets('发送失败后重发沿用同一消息编号', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('DSH · 周报生成'));
    await settle(tester, 20);
    env.server.failSends = 1;
    await tester.enterText(find.byType(TextField).last, '整理一下');
    await settle(tester);
    await tester.tap(find.text('发送'));
    await settle(tester);
    // 失败后文字回到输入框；等提示消失后重发
    expect(find.text('整理一下'), findsOneWidget);
    await settle(tester, 70);
    await tester.tap(find.text('发送'));
    await settle(tester);
    expect(env.server.sent.length, 2);
    expect(env.server.sent[0]['clientId'], isNotEmpty);
    expect(env.server.sent[1]['clientId'], env.server.sent[0]['clientId']);
    // 发送成功后，新消息使用新编号
    await tester.enterText(find.byType(TextField).last, '再来一条');
    await settle(tester);
    await tester.tap(find.text('发送'));
    await settle(tester);
    expect(
      env.server.sent[2]['clientId'],
      isNot(env.server.sent[0]['clientId']),
    );
    await finish(tester, env);
  });

  testWidgets('文本查看与编辑保存', (tester) async {
    final env = await start(
      tester,
      page: const TextViewerPage(ws: _ws, path: 'main.go'),
    );
    await settle(tester);
    expect(
      find.textContaining('package main', findRichText: true),
      findsOneWidget,
    );
    await shot(tester, 'flow-text');
    await tester.tap(find.bySemanticsLabel('编辑'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'package main\n');
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('保存'));
    await settle(tester);
    expect(env.server.calls, contains('PUT /api/ws/w1/file'));
    expect(find.text('已保存'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('改动清单与单个文件差异', (tester) async {
    final env = await start(
      tester,
      page: const DiffPage(sessionId: 'cc', ws: _ws),
    );
    await settle(tester);
    expect(find.text('shared/validators.js'), findsOneWidget);
    await tester.tap(find.text('payments/checkout.js'));
    await settle(tester);
    expect(find.text('+const a = 2;'), findsOneWidget);
    await shot(tester, 'flow-diff');
    await finish(tester, env);
  });

  testWidgets('接着电脑上的会话：列出电脑上的会话，目录不是工作区时确认添加后进入聊天', (tester) async {
    final env = await start(tester);
    await tester.tap(find.bySemanticsLabel('新建'));
    await settle(tester);
    await tester.tap(find.text('接着电脑上的会话'));
    await settle(tester);
    expect(find.text('电脑上没聊完的重构'), findsOneWidget);
    expect(find.text('/Users/me/site'), findsOneWidget);
    await shot(tester, 'flow-external');
    await tester.tap(find.text('电脑上没聊完的重构'));
    await settle(tester);
    expect(find.text('添加工作区'), findsOneWidget);
    await tester.tap(find.text('添加并继续'));
    await settle(tester, 20);
    expect(
      (env.server.bodies['POST /api/ws'] as Map)['path'],
      '/Users/me/site',
    );
    expect(
      (env.server.bodies['POST /api/sessions/import'] as Map)['agentSessionId'],
      'ext-1',
    );
    expect(find.byType(ChatPage), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('Skills：查看列表、勾选后随下一条消息发送；模型供应商只改这个会话', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('Claude Code · 重构支付模块'));
    await settle(tester, 20);
    expect(find.text('/skills 选用 skill'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '/skills');
    await settle(tester);
    await tester.tap(find.text('发送'));
    await settle(tester, 20);
    expect(find.text('archify'), findsOneWidget);
    expect(find.text('pdf'), findsOneWidget);
    await shot(tester, 'flow-skills');
    await tester.tap(find.byType(Checkbox).first);
    await settle(tester);
    expect(find.text('Skills（已选 1）'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('完成'));
    await settle(tester);
    expect(find.text('archify'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '画一张架构图');
    await settle(tester);
    await tester.tap(find.text('发送'));
    await settle(tester);
    expect((env.server.sent.last['skills'] as List).first['name'], 'archify');
    // 供应商
    await tester.tap(find.bySemanticsLabel('会话设置'));
    await settle(tester);
    await shot(tester, 'flow-session-settings');
    await tester.tap(find.text('模型供应商'));
    await settle(tester);
    expect(find.text('跟随电脑当前设置'), findsOneWidget);
    expect(find.text('当前：DeepSeek'), findsOneWidget);
    await shot(tester, 'flow-provider');
    await tester.tap(find.text('中转站'));
    await settle(tester);
    expect(
      (env.server.bodies['PATCH /api/sessions/cc'] as Map)['provider'],
      'relay',
    );
    await finish(tester, env);
  });

  testWidgets('本轮改动按编号查看差异', (tester) async {
    final env = await start(
      tester,
      page: const DiffPage(
        sessionId: 'cc',
        ws: _ws,
        initial: FileChange(
          path: 'notes.md',
          added: 1,
          removed: 0,
          status: 'modified',
          ref: 'r1',
        ),
      ),
    );
    await settle(tester);
    expect(find.text('+本轮新增的一行'), findsOneWidget);
    expect(env.server.calls, contains('GET /api/sessions/cc/diff'));
    await finish(tester, env);
  });

  testWidgets('等待动画、tool.update 与 HTML 实时渲染标签展示', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('Claude Code · 重构支付模块'));
    await settle(tester);
    // 处于 running 且尾部尚未开始新输出时显示等待动画气泡
    expect(find.text('正在等待响应…'), findsOneWidget);

    // 推送工具流式更新与包含 html 代码块的回复
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 11,
        type: 'tool.start',
        data: {
          'id': 't-live',
          'name': 'Bash',
          'kind': 'command',
          'summary': '运行构建',
        },
      ),
    );
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 12,
        type: 'tool.update',
        data: {'id': 't-live', 'output': 'step 1...\nstep 2 ok'},
      ),
    );
    await settle(tester);
    await tester.tap(find.text('运行构建'));
    await settle(tester);
    expect(find.text('step 1...\nstep 2 ok'), findsOneWidget);

    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 13,
        type: 'msg.done',
        data: {
          'id': 'm-html',
          'text': '这是渲染示例：\n```html\n<!doctype html><html><body><svg></svg></body></html>\n```',
        },
      ),
    );
    await settle(tester);
    expect(find.bySemanticsLabel('实时渲染预览'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('实时渲染预览'));
    await settle(tester);
    expect(find.text('HTML 实时渲染'), findsWidgets);
    await tester.tap(find.bySemanticsLabel('返回'));
    await settle(tester);

    // 打开代码审查页（验证按会话打开代码审查页面可用且不崩溃）
    await tester.tap(find.bySemanticsLabel('代码审查'));
    await settle(tester);
    expect(find.text('代码审查'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回'));
    await settle(tester);

    // 追加两个连续已完成的步骤（思考 + 工具），验证归并时间线摘要卡片展示
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 14,
        type: 'thinking',
        data: {'id': 'th-wg', 'text': '准备分析', 'done': true},
      ),
    );
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 15,
        type: 'tool.start',
        data: {
          'id': 'tl-wg',
          'name': 'Read',
          'kind': 'read',
          'summary': '读取 main.dart',
        },
      ),
    );
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 16,
        type: 'tool.end',
        data: {'id': 'tl-wg', 'output': 'void main() {}'},
      ),
    );
    await settle(tester);
    expect(find.textContaining('已完成 2 个步骤'), findsOneWidget);

    // 打开 Claude 桌面端风格会话检查器（环境 · 上下文分布 · MCP/记忆 · 压缩会话 · 改动）
    await tester.tap(find.bySemanticsLabel('会话检查器'));
    await settle(tester);
    expect(find.text('fix/streaming-ui'), findsOneWidget);
    expect(find.text('28% 已用'), findsOneWidget);
    expect(find.text('压缩会话（Compact）'), findsOneWidget);
    await tester.ensureVisible(find.text('记忆文件').last);
    await tester.tap(find.text('记忆文件').last);
    await settle(tester);
    expect(find.text('CLAUDE.md'), findsOneWidget);

    await finish(tester, env);
  });

  testWidgets('文件传输助手支持用户消息 MD 渲染、原文切换与快捷复制', (tester) async {
    final env = await start(tester);
    env.server.events['assistant'] = [
      {
        'seq': 1,
        'type': 'msg.user',
        'data': {'text': '**重要** `code` 测试文本'},
      },
      {
        'seq': 2,
        'type': 'msg.done',
        'data': {'id': 'm2', 'text': '已收到 **Markdown** 回复'},
      },
    ];
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);
    expect(find.bySemanticsLabel('显示原文'), findsNWidgets(2));
    expect(find.bySemanticsLabel('复制'), findsNWidgets(2));
    // 切换用户发出的消息为原文展示（ListView reverse: true，用户消息在后）
    await tester.tap(find.bySemanticsLabel('显示原文').last);
    await settle(tester);
    expect(find.bySemanticsLabel('Markdown 渲染'), findsOneWidget);
    expect(find.text('**重要** `code` 测试文本'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('AI 身份设置管理默认完全权限开关', (tester) async {
    final env = await start(tester);
    await tester.tap(find.text('通讯录'));
    await settle(tester);
    await tester.tap(find.text('Claude Code'));
    await settle(tester);
    expect(find.text('默认完全权限（免审批）'), findsOneWidget);
    expect(find.text('免审批会话'), findsNothing);
    await tester.tap(find.byType(Switch));
    await settle(tester);
    expect(env.server.autoApprove['claude'], isFalse);
    await finish(tester, env);
  });

  testWidgets('聊天页右上角网页浏览器支持多标签、项目发现与双尺寸切换', (tester) async {
    final env = await start(tester);
    await tester.tap(find.textContaining('重构支付模块'));
    await settle(tester);
    expect(find.bySemanticsLabel('会话检查器'), findsOneWidget);
    expect(find.bySemanticsLabel('代码审查'), findsOneWidget);
    expect(find.bySemanticsLabel('网页渲染浏览器'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('网页渲染浏览器'));
    await settle(tester);
    expect(find.text('百度搜索'), findsNothing);
    expect(find.text('Vite :5173'), findsNothing);
    expect(find.text('React :3000'), findsNothing);
    expect(find.text('demo-vue'), findsWidgets);
    // 切换安卓/电脑浏览器尺寸
    expect(find.text('安卓尺寸'), findsOneWidget);
    await tester.tap(find.text('安卓尺寸'));
    await settle(tester);
    expect(find.text('电脑尺寸'), findsOneWidget);
    // 新建标签页后在起始页搜索网页
    await tester.tap(find.bySemanticsLabel('新建标签页'));
    await settle(tester);
    await tester.enterText(
      find.widgetWithText(TextField, '搜索网页或输入网址…').last,
      'Flutter 组件',
    );
    await tester.tap(find.text('搜索').first);
    await settle(tester);
    expect(find.text('www.baidu.com'), findsWidgets);
    await finish(tester, env);
  });

  testWidgets('打断二次确认、排队优先提交/编辑/撤销、附加图片后可继续添加', (tester) async {
    final env = await start(tester);
    final ccSess = env.server.sessions.firstWhere((s) => s['id'] == 'cc');
    ccSess['state'] = 'running';
    env.server.events['cc'] = [
      {
        'seq': 1,
        'type': 'msg.user',
        'data': {'text': '正在执行长任务', 'clientId': 'c0'},
      },
      {
        'seq': 2,
        'type': 'msg.user',
        'data': {'text': '排队消息甲', 'queued': true, 'clientId': 'c1'},
      },
    ];
    await tester.tap(find.textContaining('重构支付模块'));
    await settle(tester);

    // 1. 放大后的打断按钮 + 二次确认弹窗
    expect(find.widgetWithText(OutlinedButton, '打断'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, '打断'));
    await settle(tester);
    expect(find.text('确认打断当前执行？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(env.server.calls.any((c) => c.endsWith('/interrupt')), isFalse);

    // 2. 排队中的请求展示 排队中 + 强制提交 / 编辑 / 撤销
    expect(find.text('排队中'), findsOneWidget);
    expect(find.text('强制提交'), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);

    await tester.tap(find.text('编辑'));
    await settle(tester);
    expect(find.text('编辑排队消息'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '排队消息甲-改');
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(
      env.server.calls.any((c) => c == 'PATCH /api/sessions/cc/queue/c1'),
      isTrue,
    );

    await tester.tap(find.text('强制提交'));
    await settle(tester);
    expect(find.text('确认强制提交？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '强制提交'));
    await settle(tester);
    expect(
      env.server.calls.any((c) => c == 'POST /api/sessions/cc/queue/c1/force'),
      isTrue,
    );

    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(
      env.server.calls.any((c) => c == 'DELETE /api/sessions/cc/queue/c1'),
      isTrue,
    );

    await finish(tester, env);

    // 3. 添加图片到待发送区后，+ 面板按钮与 + 继续添加 入口仍保留
    final c = TextEditingController();
    final f = FocusNode();
    addTearDown(() {
      c.dispose();
      f.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ChatInputBar(
              controller: c,
              focus: f,
              onSend: () {},
              panel: const [
                PanelItem('album', '相册', LucideIcons.image300),
                PanelItem('file', '文件', LucideIcons.file300),
              ],
              onPanel: (_) {},
              attachments: [
                (name: 'img1.png', status: '', remove: () {}),
                (name: 'img2.png', status: '', remove: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('发送'), findsOneWidget);
    expect(find.bySemanticsLabel('更多'), findsOneWidget);
    expect(find.text('继续添加'), findsOneWidget);
  });

  testWidgets('上滑查看历史时新 SSE 消息不引起 Y 轴偏移抖动，且提示气泡显示在屏幕顶部', (tester) async {
    final env = await start(tester);
    final ccSess = env.server.sessions.firstWhere((s) => s['id'] == 'cc');
    ccSess['state'] = 'running';
    env.server.events['cc'] = [
      for (var i = 1; i <= 24; i++)
        {
          'seq': i,
          'type': i.isOdd ? 'msg.user' : 'msg.done',
          if (i.isOdd)
            'data': {'text': '历史提问 $i'}
          else
            'data': {'id': 'm$i', 'text': '历史回答 $i'},
        },
      {
        'seq': 25,
        'type': 'msg.delta',
        'data': {'id': 'live1', 'text': '正在流式回复中'},
      },
    ];

    await tester.tap(find.textContaining('重构支付模块'));
    await settle(tester);

    // 1. 触发全局 toast，验证提示气泡在屏幕顶部而不是底部遮挡输入框
    toast(tester.element(find.byType(ChatPage)), '顶部提示气泡测试');
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('顶部提示气泡测试'), findsOneWidget);
    final toastTop = tester.getTopLeft(find.text('顶部提示气泡测试')).dy;
    final inputTop = tester.getTopLeft(find.byType(ChatInputBar)).dy;
    expect(toastTop, lessThan(120));
    expect(toastTop, lessThan(inputTop));
    await tester.pump(const Duration(seconds: 3));

    // 2. 上滑离开底部，查看较早消息
    final chatList = find.byWidgetPredicate((w) => w is ListView && w.reverse);
    final ctl = tester.widget<ListView>(chatList).controller!;
    ctl.jumpTo(280);
    await settle(tester);
    final targetFinder = find.textContaining('历史回答 18');
    expect(targetFinder, findsOneWidget);
    final dyBefore = tester.getTopLeft(targetFinder).dy;

    // 3. 持续推入新的 SSE 流式片段、工具调用与完成事件（含 BusyStrip 状态切换）
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 26,
        type: 'msg.delta',
        data: {'id': 'live1', 'text': '\n新增第一段\n新增第二段\n新增第三段\n新增第四段'},
      ),
    );
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 27,
        type: 'tool.start',
        data: {
          'id': 'tl-sse',
          'name': 'Bash',
          'kind': 'command',
          'summary': '运行测试',
        },
      ),
    );
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 28,
        type: 'tool.end',
        data: {'id': 'tl-sse', 'output': 'ok'},
      ),
    );
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 29,
        type: 'msg.done',
        data: {'id': 'live2', 'text': '新增完成消息'},
      ),
    );
    env.app.scope!.sessions.onEvent(
      const PdEvent(
        session: 'cc',
        seq: 30,
        type: 'state',
        data: {'state': 'idle'},
      ),
    );
    await settle(tester);

    // 可见历史消息的 Y 坐标应纹丝不动（0px 偏移）
    expect(tester.getTopLeft(targetFinder).dy, dyBefore);
    expect(find.textContaining('条新消息'), findsOneWidget);

    // 4. 点按「新消息」浮标回到最新后展示新增的 SSE 消息
    await tester.tap(find.textContaining('条新消息'));
    await settle(tester);
    expect(find.textContaining('新增完成消息'), findsOneWidget);

    await finish(tester, env);
  });

  testWidgets('置顶含短横线和中文的文件夹时，即使工作区缓存未就绪也能打开对应目录', (tester) async {
    final env = await start(tester);
    final sessions = env.app.scope!.sessions;
    sessions.workspaces = {};
    sessions.documentPins = const [
      DocumentPin(
        workspaceId: 'w1',
        path: '2026-09/中文目录',
        size: 0,
        updatedAt: 1,
        isDir: true,
      ),
    ];
    await tester.pumpWidget(env.widget());
    await settle(tester);

    expect(find.text('中文目录'), findsOneWidget);
    await tester.tap(find.text('中文目录'));
    await settle(tester);

    expect(find.text('找不到这个工作区'), findsNothing);
    expect(find.byType(FilesPage), findsOneWidget);
    expect(find.text('2026-09'), findsOneWidget);
    expect(find.text('中文目录'), findsOneWidget);
    await finish(tester, env);
  });

  testWidgets('多电脑切换：消息页顶栏与电脑管理页可在多台设备间切换', (tester) async {
    final env = await start(tester);
    await tester.runAsync(() async {
      const winHost = PairedHost(
        id: 'h2',
        name: 'WIN-PC',
        addresses: ['192.168.197.192'],
        port: 8443,
        fingerprint:
            'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd',
      );
      await env.db.saveHost(winHost);
      await env.app.vault.saveToken('h2', 'tk2');
      await env.app.addHost(winHost);
      for (var i = 0; i < 40 && !(env.app.scope?.conn.online ?? false); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await settle(tester);

    expect(find.textContaining('WIN-PC'), findsOneWidget);
    await tester.tap(find.textContaining('WIN-PC'));
    await settle(tester);
    expect(find.text('切换电脑'), findsOneWidget);
    await tester.tap(find.text('MacBook Pro'));
    await tester.runAsync(() async {
      for (var i = 0; i < 40 && !(env.app.scope?.conn.online ?? false); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await settle(tester);
    expect(env.app.host?.id, 'h1');
    expect(find.textContaining('MacBook Pro'), findsWidgets);

    await tester.tap(find.text('我').last);
    await settle(tester);
    await tester.tap(find.text('MacBook Pro').first);
    await settle(tester);
    await tester.tap(find.text('WIN-PC'));
    await settle(tester);
    expect(env.app.host?.id, 'h2');

    await finish(tester, env);
  });

  testWidgets('文件传输助手对跨电脑文件展示统一卡片并自动去重同内容文件', (tester) async {
    final env = await start(
      tester,
      setup: (s) {
        s.events['assistant']!.addAll([
          {
            'seq': 10,
            'type': 'file',
            'data': {
              'direction': 'down',
              'name': 'PocketDesk-1.0.39-arm64.apk',
              'size': 52428800,
              'outboxId': 'o-local-apk',
              'sha256': 'sameapksha256',
            },
          },
          {
            'seq': 11,
            'type': 'relay.file',
            'data': {
              'relayId': 'r-dup-apk',
              'name': 'PocketDesk-1.0.39-arm64.apk',
              'size': 52428800,
              'from': 'WIN-PC',
              'sha256': 'sameapksha256',
            },
          },
          {
            'seq': 12,
            'type': 'file',
            'data': {
              'direction': 'down',
              'relayId': 'r-peer-only',
              'relayed': true,
              'name': '对端文档.pdf',
              'size': 4096,
              'from': 'WIN-PC',
              'sha256': 'peerdocsha256',
            },
          },
        ]);
      },
    );
    await tester.tap(find.text('文件传输助手').last);
    await settle(tester);

    // 同内容文件只出现一次，且不出现独立的「来自 ... 接收/忽略」异形卡片
    expect(find.text('PocketDesk-1.0.39-arm64.apk'), findsOneWidget);
    expect(find.text('对端文档.pdf'), findsOneWidget);
    expect(find.text('忽略'), findsNothing);
    expect(find.textContaining('来自 WIN-PC'), findsNothing);

    await finish(tester, env);
  });

  testWidgets('配对流程：runPairing 成功后关闭等待框并退出配对页回到首页', (tester) async {
    final env = await start(tester);
    final nav = Navigator.of(tester.element(find.text('文件传输助手').last));

    // 1、模拟从首页进入配对子页面，并触发 runPairing 完成配对
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: Center(
            child: Builder(
              builder: (ctx) => FilledButton(
                onPressed: () async {
                  const host = PairedHost(
                    id: 'h2',
                    name: 'WIN-PC',
                    addresses: ['192.168.197.192'],
                    port: 8443,
                    fingerprint:
                        'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd',
                  );
                  await env.db.saveHost(host);
                  await env.app.vault.saveToken('h2', 'tk2');
                  final ok = await runPairing(ctx, () async => host);
                  expect(ok, isTrue);
                },
                child: const Text('模拟配对'),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('模拟配对'), findsOneWidget);

    await tester.tap(find.text('模拟配对'));
    await settle(tester);

    // 2、等待弹窗与配对子页面都已退出，页面回到首页并展示新电脑提示
    expect(find.text('模拟配对'), findsNothing);
    expect(find.text('正在配对…'), findsNothing);
    expect(find.text('已连接 WIN-PC'), findsOneWidget);
    expect(env.app.host?.id, 'h2');

    await finish(tester, env);
  });
}
