import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk/ui/pages/ai_assistant_dialog.dart';

void main() {
  testWidgets('AI 助手对话框返回名称和角色预设提示词', (tester) async {
    AiAssistantDraft? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  saved = await showAiAssistantDialog(context);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('AI 助手设置'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, '如：翻译助手、代码审查'),
      '翻译助手',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '你是一名……'),
      '你是一名翻译，只输出译文。',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(saved?.name, '翻译助手');
    expect(saved?.prompt, '你是一名翻译，只输出译文。');
  });
}
