import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketdesk/core/settings.dart';
import 'package:pocketdesk/ui/chat/markdown.dart';
import 'package:pocketdesk/ui/theme.dart';
import 'package:pocketdesk/ui/tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (id, family) in [
    ('sans', PdMarkdownFont.sans),
    ('serif', PdMarkdownFont.serif),
    ('wenkai', PdMarkdownFont.wenkai),
  ]) {
    testWidgets(
      'Markdown bold uses the bundled $id font without a background',
      (tester) async {
        SharedPreferences.setMockInitialValues({'markdownFont': id});
        final settings = AppSettings(await SharedPreferences.getInstance());
        PdMarkdownFont.selected = id;
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: settings,
            child: MaterialApp(
              theme: buildTheme(Brightness.light),
              home: const Scaffold(body: MdText('**中文** Bold')),
            ),
          ),
        );
        final spans = tester
            .widgetList<RichText>(find.byType(RichText))
            .map((rich) => rich.text)
            .expand(_spans)
            .whereType<TextSpan>()
            .toList();
        final bold = spans.firstWhere(
          (span) =>
              span.toPlainText() == '中文' &&
              span.style?.fontWeight == FontWeight.w700,
        );
        expect(bold.style?.fontFamily, family);
        expect(bold.style?.fontWeight, FontWeight.w700);
        expect(bold.style?.backgroundColor, isNull);
      },
    );
  }

  testWidgets('MdText renders delimited and bare LaTeX formulas', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: MdText(
                r'''递推至 N \ge 6 时，规律为 99 - \lfloor N/2 \rfloor，故 N=100 时为 99 - 50 = 49 枚。

蚂蚁在 1 \times 1 \times 1 实心正方体表面爬行：公式 \sqrt{1^2 + (1+1)^2} = \sqrt{5} \approx 2.236，答案：1 + \sqrt{2}（长度 \sqrt{2}）。

行内 \(\frac{a}{b}\) 与 $x_1 + x_2$ 价格 $50 和 $100，代码 `\sqrt{2}` 保持原样。''',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Math), findsNWidgets(8));
    expect(find.textContaining('价格 \$50 和 \$100'), findsOneWidget);
    expect(find.textContaining(r'\sqrt{2}'), findsOneWidget);
  });

  testWidgets('MdText code block toggles soft wrap via top-right button', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final longLine =
        'const veryLongIdentifierName = "${'segment-' * 20}end";';
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: MdText('```js\n$longLine\n```'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final hScrollFinder = find.byWidgetPredicate(
      (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
    );
    expect(hScrollFinder, findsOneWidget);
    expect(find.byIcon(LucideIcons.textAlignStart300), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('自动换行'));
    await tester.pumpAndSettle();

    expect(hScrollFinder, findsNothing);
    expect(find.byIcon(LucideIcons.wrapText300), findsOneWidget);
    final rich = tester.widget<RichText>(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains('veryLongIdentifierName'),
      ),
    );
    expect(rich.softWrap, isTrue);

    await tester.tap(find.bySemanticsLabel('不换行'));
    await tester.pumpAndSettle();
    expect(hScrollFinder, findsOneWidget);
  });
}

Iterable<InlineSpan> _spans(InlineSpan span) sync* {
  yield span;
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* _spans(child);
    }
  }
}
