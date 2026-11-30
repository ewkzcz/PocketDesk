/**
 * Markdown 渲染：Agent 回复按当前主题渲染标题、列表、表格、行内代码与代码块，代码使用等宽字体；代码块可选择部分文字，右上角一键复制。
 */
library;

import '../../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../styles.dart';
import '../tokens.dart';
import 'code_image.dart';
import 'mermaid.dart';
import '../widgets.dart';

/**
 * MdText：渲染一段 Markdown
 */
class MdText extends StatelessWidget {
  const MdText(this.data, {super.key, this.fontSize = 15, this.color});

  final String data;
  final double fontSize;
  final Color? color;

  /** config：按主题生成配置 */
  static MarkdownConfig config(
    BuildContext context, {
    double fontSize = 15,
    Color? color,
  }) {
    final c = context.pd;
    final st = context.style;
    final fontFamily = PdMarkdownFont.family(PdMarkdownFont.selected);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = TextStyle(
      fontSize: fontSize,
      height: 1.55,
      color: color ?? c.text,
      fontFamily: fontFamily,
    );
    final mono = TextStyle(
      fontSize: fontSize - 2.5,
      height: 1.5,
      fontFamily: PdMarkdownFont.mono,
      fontFamilyFallback: [fontFamily],
    );
    final base = dark
        ? MarkdownConfig.darkConfig
        : MarkdownConfig.defaultConfig;
    final pre = (dark ? PreConfig.darkConfig : const PreConfig()).copy(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      margin: EdgeInsets.zero,
      textStyle: mono,
      decoration: const BoxDecoration(color: Colors.transparent),
      wrapper: (child, code, language) =>
          language.trim().toLowerCase() == 'mermaid'
          ? MermaidView(code: code)
          : _CodeBlock(code: code, language: language.trim(), radius: st.smallRadius, child: child),
    );
    return base.copy(
      configs: [
        PConfig(textStyle: text),
        pre,
        CodeConfig(
          style: mono.copyWith(backgroundColor: c.chip, color: c.text),
        ),
        LinkConfig(
          style: TextStyle(color: c.info, decoration: TextDecoration.none),
        ),
        H1Config(
          style: text.copyWith(
            fontSize: fontSize + 5,
            fontWeight: FontWeight.w600,
          ),
        ),
        H2Config(
          style: text.copyWith(
            fontSize: fontSize + 3,
            fontWeight: FontWeight.w600,
          ),
        ),
        H3Config(
          style: text.copyWith(
            fontSize: fontSize + 1,
            fontWeight: FontWeight.w600,
          ),
        ),
        H4Config(style: text.copyWith(fontWeight: FontWeight.w600)),
        H5Config(style: text.copyWith(fontWeight: FontWeight.w600)),
        H6Config(style: text.copyWith(fontWeight: FontWeight.w600)),
        BlockquoteConfig(sideColor: c.divider, textColor: c.text2),
        TableConfig(
          headerStyle: text.copyWith(
            fontWeight: FontWeight.w600,
            fontSize: fontSize - 1,
          ),
          bodyStyle: text.copyWith(fontSize: fontSize - 1),
          border: TableBorder.all(color: c.divider, width: 0.5),
          // 表格比屏幕宽时可以左右滑动查看
          wrapper: (table) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: table,
          ),
        ),
        HrConfig(color: c.divider, height: 0.5),
      ],
    );
  }

  static SpanNodeGeneratorWithTag strong(BuildContext context) {
    final c = context.pd;
    return SpanNodeGeneratorWithTag(
      tag: 'strong',
      generator: (_, _, _) => _StrongNode(c.text),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cfg = config(context, fontSize: fontSize, color: color);
    final widgets = MarkdownGenerator(
      linesMargin: const EdgeInsets.symmetric(vertical: 3),
      generators: [strong(context)],
    ).buildWidgets(data, config: cfg);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: widgets,
    );
  }
}

class _StrongNode extends ElementNode {
  _StrongNode(this.color);
  final Color color;

  @override
  InlineSpan build() => TextSpan(style: style, children: childrenSpan.children);

  @override
  TextStyle get style => (parentStyle ?? const TextStyle()).copyWith(
    color: color,
    fontWeight: FontWeight.w700,
  );
}

/** _CodeBlock：代码块带顶栏标签与操作按钮，不遮挡代码正文 */
class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.code, required this.language, required this.radius, required this.child});

  final String code;
  final String language;
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: c.tool,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: c.divider, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: 30,
            padding: const EdgeInsets.only(left: 12, right: 4),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.divider, width: 0.5)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    language.isEmpty ? 'code' : language,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: c.text3,
                      fontFamily: PdMarkdownFont.mono,
                    ),
                  ),
                ),
                _CodeAction(
                  icon: LucideIcons.image300,
                  tooltip: pdTr('保存为图片'),
                  color: c.text3,
                  onTap: () async {
                    final dark = Theme.of(context).brightness == Brightness.dark;
                    await sharePng(await codeToPng(code, dark: dark), pdTr('代码'));
                  },
                ),
                _CodeAction(
                  icon: LucideIcons.copy300,
                  tooltip: pdTr('复制代码'),
                  color: c.text3,
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (context.mounted) toast(context, pdTr('已复制'));
                  },
                ),
              ],
            ),
          ),
          SelectionArea(child: child),
        ],
      ),
    );
  }
}

class _CodeAction extends StatelessWidget {
  const _CodeAction({required this.icon, required this.tooltip, required this.color, required this.onTap});

  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        label: tooltip,
        button: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(width: 28, height: 26, child: Icon(icon, size: 14, color: color)),
        ),
      );
}
