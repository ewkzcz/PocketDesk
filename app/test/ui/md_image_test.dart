import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk/ui/chat/markdown.dart';
import 'package:pocketdesk/ui/chat/md_image.dart';
import 'package:pocketdesk/ui/viewers/image_viewer.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 1x1 透明 PNG
final _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);
final _tinyDataUri = 'data:image/png;base64,${base64Encode(_tinyPng)}';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MdImagePrefsStore.resetForTest();
  });

  testWidgets('Markdown 渲染图片默认左对齐、可调对齐和尺寸并缓存记住，支持点击放大', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: MdText('![示例图片]($_tinyDataUri)'),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    // 1、渲染为 Image 而非纯链接文本，默认左对齐
    expect(find.byType(Image), findsOneWidget);
    final align = tester.widget<Align>(find.byType(Align).first);
    expect(align.alignment, Alignment.centerLeft);

    // 2、打开显示设置调整为居中 + 50% 尺寸
    await tester.tap(find.byType(InkWell).last);
    await tester.pumpAndSettle();

    expect(find.text('图片显示设置'), findsOneWidget);
    await tester.tap(find.text('居中'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('50%'));
    await tester.pumpAndSettle();

    // 关闭底部面板
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(tester.widget<Align>(find.byType(Align).first).alignment, Alignment.center);
    expect(find.text('50%'), findsOneWidget);

    // 3、重新挂载组件，验证对齐和尺寸从缓存恢复
    MdImagePrefsStore.resetForTest();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: MdText('![示例图片]($_tinyDataUri)'),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(tester.widget<Align>(find.byType(Align).first).alignment, Alignment.center);
    expect(find.text('50%'), findsOneWidget);

    // 4、点击图片放大展示（进入 ImageGalleryPage）
    await tester.tap(find.byType(Image), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ImageGalleryPage), findsOneWidget);
  });

  testWidgets('Markdown 支持 <img src="..."> 标签渲染', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: MdText('<img src="$_tinyDataUri" alt="内联标签" align="center" />'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Image), findsOneWidget);
    expect(tester.widget<Align>(find.byType(Align).first).alignment, Alignment.center);
  });
}
