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
import '../viewers/html_preview.dart';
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

  static Color _proseColor(BuildContext context, Color? color) {
    if (color != null) return color;
    final c = context.pd;
    return Color.lerp(c.text, c.card, 0.14) ?? c.text;
  }

  static Color _strongColor(BuildContext context, Color? color) {
    if (color != null) return color;
    final c = context.pd;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Color.lerp(c.text, dark ? Colors.white : Colors.black, 0.72) ??
        c.text;
  }

  static List<Shadow> _boldShadows(Color color) {
    final (alpha, dx) = switch (PdMarkdownFont.selected) {
      'wenkai' => (0.45, 0.36),
      'serif' => (0.28, 0.24),
      _ => (0.18, 0.16),
    };
    return [
      Shadow(color: color.withValues(alpha: alpha), offset: Offset(dx, 0)),
    ];
  }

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
    final prose = _proseColor(context, color);
    final strongColor = _strongColor(context, color);
    final boldShadows = _boldShadows(strongColor);
    final text = TextStyle(
      fontSize: fontSize,
      height: 1.58,
      color: prose,
      fontFamily: fontFamily,
      fontFamilyFallback: const ['Roboto'],
    );
    final headingBase = text.copyWith(
      color: strongColor,
      fontWeight: FontWeight.w700,
      shadows: boldShadows,
    );
    final mono = TextStyle(
      fontSize: fontSize * 0.875,
      height: 1.5,
      color: strongColor,
      fontFamily: PdMarkdownFont.mono,
      fontFamilyFallback: [fontFamily],
    );
    final inlineCodeBg = dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.black.withValues(alpha: 0.06);
    final base = dark
        ? MarkdownConfig.darkConfig
        : MarkdownConfig.defaultConfig;
    final pre = (dark ? PreConfig.darkConfig : const PreConfig()).copy(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      margin: EdgeInsets.zero,
      textStyle: mono.copyWith(fontSize: fontSize - 2.5, color: c.text),
      decoration: const BoxDecoration(color: Colors.transparent),
      wrapper: (child, code, language) =>
          language.trim().toLowerCase() == 'mermaid'
          ? MermaidView(code: code)
          : _CodeBlock(
              code: code,
              language: language.trim(),
              radius: st.smallRadius,
              child: child,
            ),
    );
    return base.copy(
      configs: [
        PConfig(textStyle: text),
        pre,
        CodeConfig(
          style: mono.copyWith(backgroundColor: inlineCodeBg),
        ),
        LinkConfig(
          style: TextStyle(
            color: c.info,
            decoration: TextDecoration.underline,
            decorationColor: c.info.withValues(alpha: 0.45),
          ),
        ),
        H1Config(
          style: headingBase.copyWith(
            fontSize: fontSize + 6,
            height: 1.32,
          ),
        ),
        H2Config(
          style: headingBase.copyWith(
            fontSize: fontSize + 4,
            height: 1.35,
          ),
        ),
        H3Config(
          style: headingBase.copyWith(
            fontSize: fontSize + 2,
            height: 1.38,
          ),
        ),
        H4Config(style: headingBase.copyWith(fontSize: fontSize + 0.5)),
        H5Config(style: headingBase),
        H6Config(style: headingBase),
        BlockquoteConfig(
          sideColor: c.accent.withValues(alpha: 0.65),
          sideWith: 3.0,
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          textColor: c.text2,
        ),
        TableConfig(
          headerStyle: headingBase.copyWith(fontSize: fontSize - 1),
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

  static SpanNodeGeneratorWithTag strong(
    BuildContext context, {
    Color? color,
  }) {
    final c = context.pd;
    final family = PdMarkdownFont.family(PdMarkdownFont.selected);
    final strongColor = _strongColor(context, color);
    return SpanNodeGeneratorWithTag(
      tag: 'strong',
      generator: (_, _, _) => _StrongNode(
        strongColor,
        linkColor: c.info,
        fontFamily: family,
        shadows: _boldShadows(strongColor),
      ),
    );
  }

  static List<SpanNodeGeneratorWithTag> generators(
    BuildContext context, {
    double fontSize = 15,
    Color? color,
  }) {
    final c = context.pd;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final family = PdMarkdownFont.family(PdMarkdownFont.selected);
    final prose = _proseColor(context, color);
    final strongColor = _strongColor(context, color);
    final emColor = color ?? Color.lerp(prose, c.accent, 0.18) ?? c.text2;
    final codeBg = dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.black.withValues(alpha: 0.06);
    final inlineCodeStyle = TextStyle(
      fontSize: fontSize * 0.875,
      height: 1.5,
      color: strongColor,
      backgroundColor: codeBg,
      fontFamily: PdMarkdownFont.mono,
      fontFamilyFallback: [family],
    );
    return [
      strong(context, color: color),
      SpanNodeGeneratorWithTag(
        tag: 'em',
        generator: (_, _, _) => _EmNode(emColor, linkColor: c.info),
      ),
      SpanNodeGeneratorWithTag(
        tag: 'code',
        generator: (e, _, _) => _InlineCodeNode(e.textContent, inlineCodeStyle),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final cfg = config(context, fontSize: fontSize, color: color);
    final widgets = MarkdownGenerator(
      linesMargin: const EdgeInsets.symmetric(vertical: 3),
      generators: generators(context, fontSize: fontSize, color: color),
    ).buildWidgets(data, config: cfg);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: widgets,
    );
  }
}

class _StrongNode extends ElementNode {
  _StrongNode(
    this.color, {
    required this.linkColor,
    required this.fontFamily,
    required this.shadows,
  });
  final Color color;
  final Color linkColor;
  final String fontFamily;
  final List<Shadow> shadows;

  @override
  InlineSpan build() => TextSpan(style: style, children: childrenSpan.children);

  @override
  TextStyle get style {
    final parent = parentStyle ?? TextStyle(fontFamily: fontFamily);
    final resolved = parent.color == linkColor ? linkColor : color;
    return parent.copyWith(
      color: resolved,
      fontFamily: parent.fontFamily ?? fontFamily,
      fontFamilyFallback: parent.fontFamilyFallback ?? const ['Roboto'],
      fontWeight: FontWeight.w700,
      shadows: resolved == color ? shadows : MdText._boldShadows(resolved),
    );
  }
}

class _EmNode extends ElementNode {
  _EmNode(this.color, {required this.linkColor});
  final Color color;
  final Color linkColor;

  @override
  InlineSpan build() => TextSpan(style: style, children: childrenSpan.children);

  @override
  TextStyle get style {
    final parent = parentStyle ?? const TextStyle();
    final resolved = parent.color == linkColor ? linkColor : color;
    return parent.copyWith(color: resolved, fontStyle: FontStyle.italic);
  }
}

class _InlineCodeNode extends ElementNode {
  _InlineCodeNode(this.text, this.baseStyle);
  final String text;
  final TextStyle baseStyle;

  @override
  InlineSpan build() => TextSpan(style: style, text: text);

  @override
  TextStyle get style {
    final parent = parentStyle;
    final parentSize = parent?.fontSize;
    return baseStyle.copyWith(
      fontSize: parentSize != null ? parentSize * 0.875 : baseStyle.fontSize,
      fontWeight: parent?.fontWeight,
      shadows: parent?.shadows,
    );
  }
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
                if (isHtmlCode(code, language: language))
                  _CodeAction(
                    icon: LucideIcons.eye300,
                    tooltip: pdTr('实时渲染预览'),
                    color: c.accent,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => HtmlPreviewPage(title: pdTr('HTML 实时渲染'), html: code),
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
