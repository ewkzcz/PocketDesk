/**
 * SVG 文件类型与缩略图渲染测试。
 */
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk/ui/chat/items.dart';
import 'package:pocketdesk/ui/file_kinds.dart';

void main() {
  test('SVG 使用专用查看方式', () {
    expect(viewKindOf('chart.svg'), ViewKind.svg);
    expect(viewKindOf('photo.png'), ViewKind.image);
  });

  testWidgets('文件传输助手直接渲染 SVG 缩略图', (tester) async {
    final dir = Directory.systemTemp.createTempSync('pd-svg');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/chart.svg')
      ..writeAsStringSync(
        '<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="120" height="80" fill="#07c160"/></svg>',
      );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SvgBubble(
            image: Future.value(file),
            fallback: const Text('fallback'),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SvgPicture), findsOneWidget);
    expect(find.text('fallback'), findsNothing);
  });

  testWidgets('损坏的 SVG 显示明确失败状态', (tester) async {
    final dir = Directory.systemTemp.createTempSync('pd-svg-bad');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/bad.svg')
      ..writeAsStringSync('<svg><filer></svg>');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SvgBubble(
            image: Future.value(file),
            fallback: const Text('SVG格式有误'),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.text('SVG格式有误'), findsOneWidget);
  });
}
