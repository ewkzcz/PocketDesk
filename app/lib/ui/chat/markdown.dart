/**
 * Markdown 渲染：Agent 回复按当前主题渲染标题、列表、表格、行内代码与代码块，代码使用等宽字体；代码块可选择部分文字，右上角一键复制。
 */
library;

import '../../l10n/app_locale.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown/markdown.dart' as m;
import 'package:markdown_widget/markdown_widget.dart';

import '../../data/models.dart';
import '../styles.dart';
import '../tokens.dart';
import '../viewers/html_preview.dart';
import 'code_image.dart';
import 'md_image.dart';
import 'mermaid.dart';
import '../widgets.dart';

/**
 * MdText：渲染一段 Markdown
 */
class MdText extends StatelessWidget {
  const MdText(
    this.data, {
    super.key,
    this.fontSize = 15,
    this.color,
    this.ws,
    this.docPath = 'msg',
    this.dir = '',
  });

  final String data;
  final double fontSize;
  final Color? color;
  final Workspace? ws;
  final String docPath;
  final String dir;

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
    Workspace? ws,
    String docPath = 'msg',
    String dir = '',
  }) {
    final occ = <String, int>{};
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
    final inlineCodeBg = color != null
        ? color.withValues(alpha: 0.14)
        : (dark
            ? Colors.white.withValues(alpha: 0.10)
            : Colors.black.withValues(alpha: 0.06));
    final base = dark
        ? MarkdownConfig.darkConfig
        : MarkdownConfig.defaultConfig;
    final basePre = dark ? PreConfig.darkConfig : const PreConfig();
    final codeStyle = mono.copyWith(fontSize: fontSize - 2.5, color: c.text);
    final pre = PreConfig(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      margin: EdgeInsets.zero,
      textStyle: codeStyle,
      decoration: const BoxDecoration(color: Colors.transparent),
      theme: basePre.theme,
      builder: (code, language) =>
          language.trim().toLowerCase() == 'mermaid'
          ? MermaidView(code: code)
          : _CodeBlock(
              code: code,
              language: language.trim(),
              radius: st.smallRadius,
              textStyle: codeStyle,
              theme: basePre.theme,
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
            color: color ?? c.info,
            decoration: TextDecoration.underline,
            decorationColor: (color ?? c.info).withValues(alpha: 0.55),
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
          sideColor: (color ?? c.accent).withValues(alpha: 0.65),
          sideWith: 3.0,
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          textColor: color != null ? color.withValues(alpha: 0.88) : c.text2,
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
        ImgConfig(
          builder: (url, attrs) {
            final idx = occ[url] ?? 0;
            occ[url] = idx + 1;
            return PdMdImage(
              ws: ws,
              docPath: docPath,
              dir: dir,
              url: url,
              alt: attrs['alt'] ?? '',
              defaultAlign: attrs['align'] ?? 'left',
              occIndex: idx,
            );
          },
        ),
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
    final codeBg = color != null
        ? color.withValues(alpha: 0.14)
        : (dark
            ? Colors.white.withValues(alpha: 0.10)
            : Colors.black.withValues(alpha: 0.06));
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

  /** _built：按正文与样式缓存排版结果，列表滚动或父级重绘时不用重新解析 Markdown */
  static final Map<Object, List<Widget>> _built = {};

  /** _builtLimit：最多缓存多少段，超出后丢弃最早的一段 */
  static const _builtLimit = 32;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final key = (
      data,
      fontSize,
      color,
      brightness,
      PdMarkdownFont.selected,
      ws?.id ?? '',
      docPath,
      dir,
      identityHashCode(context.pd),
    );
    final cached = _built.remove(key);
    if (cached != null) {
      _built[key] = cached;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: cached,
      );
    }
    final cfg = config(
      context,
      fontSize: fontSize,
      color: color,
      ws: ws,
      docPath: docPath,
      dir: dir,
    );
    final normalized = prepareMarkdownMath(data);
    final widgets = MarkdownGenerator(
      linesMargin: const EdgeInsets.symmetric(vertical: 3),
      blockSyntaxList: [HtmlImgBlockSyntax()],
      inlineSyntaxList: [LatexSyntax(), HtmlImgSyntax()],
      generators: [latexGenerator, ...generators(context, fontSize: fontSize, color: color)],
    ).buildWidgets(normalized, config: cfg);
    _built[key] = widgets;
    if (_built.length > _builtLimit) _built.remove(_built.keys.first);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: widgets,
    );
  }
}

/// HtmlImgBlockSyntax：匹配独立成行的 `<img ...>`，避免被 HtmlBlockSyntax 吞掉
class HtmlImgBlockSyntax extends m.BlockSyntax {
  @override
  RegExp get pattern => RegExp(r'^\s*<img\b[^>]*>\s*$', caseSensitive: false);

  @override
  m.Node? parse(m.BlockParser parser) {
    final line = parser.current.content.trim();
    parser.advance();
    return m.Element('p', [m.UnparsedContent(line)]);
  }
}

/// HtmlImgSyntax：支持 Markdown 中嵌入的 `<img src="...">` 标签
class HtmlImgSyntax extends m.InlineSyntax {
  HtmlImgSyntax() : super(r'<img\b([^>]*?)/?>', caseSensitive: false);

  static final _attrRe = RegExp(
    r'''\b(src|alt|align)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))''',
    caseSensitive: false,
  );

  @override
  bool onMatch(m.InlineParser parser, Match match) {
    final attrsRaw = match.group(1) ?? '';
    final attrs = <String, String>{};
    for (final a in _attrRe.allMatches(attrsRaw)) {
      final k = a.group(1)!.toLowerCase();
      final v = a.group(2) ?? a.group(3) ?? a.group(4) ?? '';
      attrs[k] = v;
    }
    final src = attrs['src'] ?? '';
    if (src.isEmpty) return false;
    final el = m.Element.empty('img');
    el.attributes['src'] = src;
    if ((attrs['alt'] ?? '').isNotEmpty) el.attributes['alt'] = attrs['alt']!;
    if ((attrs['align'] ?? '').isNotEmpty) {
      el.attributes['align'] = attrs['align']!.toLowerCase();
    }
    parser.addNode(el);
    return true;
  }
}

/* ---------- 数学公式：$…$ / \(…\) 行内，$$…$$ / \[…\] 块级，兼容无定界符裸 LaTeX 公式 ---------- */

const _latexTag = 'latex';

/** latexGenerator：把公式节点交给 [_LatexNode] 绘制 */
final latexGenerator = SpanNodeGeneratorWithTag(
  tag: _latexTag,
  generator: (e, config, visitor) => _LatexNode(e.attributes, e.textContent, config),
);

/** LatexSyntax：识别 $$…$$ 与 $…$（避免误伤纯货币数字如 $50 与 $100） */
class LatexSyntax extends m.InlineSyntax {
  LatexSyntax() : super(r'(\$\$[\s\S]+?\$\$)|(\$(?!\s)[^\$\n]*?[^\s\\]\$(?!\d))');

  @override
  bool onMatch(m.InlineParser parser, Match match) {
    final v = match[0]!;
    final block = v.startsWith(r'$$');
    final el = m.Element.text(_latexTag, v);
    el.attributes['content'] = block ? v.substring(2, v.length - 2).trim() : v.substring(1, v.length - 1);
    el.attributes['block'] = '$block';
    parser.addNode(el);
    return true;
  }
}

class _LatexNode extends SpanNode {
  _LatexNode(this.attributes, this.textContent, this.config);

  final Map<String, String> attributes;
  final String textContent;
  final MarkdownConfig config;

  @override
  InlineSpan build() {
    final content = attributes['content'] ?? '';
    final block = attributes['block'] == 'true';
    final style = parentStyle ?? config.p.textStyle;
    if (content.isEmpty) return TextSpan(style: style, text: textContent);
    final tex = Math.tex(
      content,
      mathStyle: block ? MathStyle.display : MathStyle.text,
      textStyle: style,
      onErrorFallback: (_) => Text(textContent, style: style),
    );
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: block
          ? Container(
              width: double.infinity,
              alignment: Alignment.center,
              margin: const EdgeInsets.symmetric(vertical: 8),
              child: FittedBox(fit: BoxFit.scaleDown, child: tex),
            )
          : FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: tex),
    );
  }
}

const _bareLatexCmds = <String>{
  'sqrt', 'frac', 'dfrac', 'tfrac', 'cfrac', 'binom',
  'times', 'div', 'cdot', 'pm', 'mp', 'ge', 'geq', 'le', 'leq', 'ne', 'neq', 'approx', 'sim', 'simeq', 'equiv', 'propto',
  'infty', 'partial', 'nabla', 'sum', 'prod', 'int', 'oint', 'lim', 'log', 'ln', 'lg',
  'sin', 'cos', 'tan', 'cot', 'sec', 'csc', 'arcsin', 'arccos', 'arctan', 'exp', 'max', 'min', 'sup', 'inf', 'arg', 'det', 'dim', 'gcd',
  'lfloor', 'rfloor', 'lceil', 'rceil', 'langle', 'rangle', 'left', 'right',
  'vec', 'hat', 'bar', 'tilde', 'dot', 'ddot', 'overline', 'underline', 'boxed', 'text', 'mathrm', 'mathbf', 'mathit', 'mathcal', 'mathbb',
  'alpha', 'beta', 'gamma', 'delta', 'epsilon', 'varepsilon', 'zeta', 'eta', 'theta', 'vartheta', 'iota', 'kappa', 'lambda', 'mu', 'nu', 'xi', 'pi', 'rho', 'sigma', 'tau', 'upsilon', 'phi', 'varphi', 'chi', 'psi', 'omega',
  'Gamma', 'Delta', 'Theta', 'Lambda', 'Xi', 'Pi', 'Sigma', 'Upsilon', 'Phi', 'Psi', 'Omega',
  'in', 'notin', 'subset', 'subseteq', 'supset', 'supseteq', 'cup', 'cap', 'setminus', 'emptyset', 'varnothing',
  'forall', 'exists', 'neg', 'land', 'lor', 'to', 'gets', 'rightarrow', 'leftarrow', 'leftrightarrow', 'Rightarrow', 'Leftarrow', 'Leftrightarrow', 'implies', 'iff', 'therefore', 'because',
  'cdots', 'ldots', 'vdots', 'ddots', 'angle', 'triangle', 'perp', 'parallel', 'circ', 'degree',
};

final _protectedMathOrCode = RegExp(
  r'(```[\s\S]*?```|~~~[\s\S]*?~~~|`[^`\n]+`|\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([^\n]+?\\\)|\$(?!\s)[^\$\n]*?[^\s\\]\$(?!\d))',
);

final _cmdMatch = RegExp(r'\\([A-Za-z]+)');

/** prepareMarkdownMath：统一规范 \(…\) / \[…\] 与无定界符裸 LaTeX 公式（如 \sqrt{2}、1 \times 1、N \ge 6），跳过代码块 */
String prepareMarkdownMath(String src) {
  if (!src.contains(r'\')) return src;
  final out = StringBuffer();
  var last = 0;
  for (final m in _protectedMathOrCode.allMatches(src)) {
    if (m.start > last) {
      out.write(_wrapBareLatex(src.substring(last, m.start)));
    }
    final tok = m[0]!;
    if (tok.startsWith(r'\[')) {
      final inner = tok.substring(2, tok.length - 2).trim();
      out.write(inner.contains('\n') ? '\n\$\$\n$inner\n\$\$\n' : '\$\$$inner\$\$');
    } else if (tok.startsWith(r'\(')) {
      final inner = tok.substring(2, tok.length - 2).trim();
      out.write('\$$inner\$');
    } else {
      out.write(tok);
    }
    last = m.end;
  }
  if (last < src.length) {
    out.write(_wrapBareLatex(src.substring(last)));
  }
  return out.toString();
}

bool _isAsciiLetter(int ch) => (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122);
bool _isDigit(int ch) => ch >= 48 && ch <= 57;
bool _isSpace(int ch) => ch == 32 || ch == 9;
bool _isMathPunct(int ch) => const {
      0x2B, // +
      0x2D, // -
      0x2A, // *
      0x2F, // /
      0x3D, // =
      0x5E, // ^
      0x5F, // _
      0x3C, // <
      0x3E, // >
      0x28, // (
      0x29, // )
      0x5B, // [
      0x5D, // ]
      0x7C, // |
      0x2E, // .
      0x2C, // ,
      0x3A, // :
      0x27, // '
      0x25, // %
      0x21, // !
    }.contains(ch);

int _skipBraceForward(String s, int i) {
  if (i >= s.length || s.codeUnitAt(i) != 0x7B) return i;
  var depth = 0;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == 0x5C && i + 1 < s.length) {
      i += 2;
      continue;
    }
    if (c == 0x7B) {
      depth++;
    } else if (c == 0x7D) {
      depth--;
      if (depth == 0) return i + 1;
    }
    i++;
  }
  return s.length;
}

int _skipBraceBackward(String s, int end) {
  if (end <= 0 || s.codeUnitAt(end - 1) != 0x7D) return end;
  var depth = 0;
  var i = end - 1;
  while (i >= 0) {
    final c = s.codeUnitAt(i);
    final escaped = i > 0 && s.codeUnitAt(i - 1) == 0x5C;
    if (!escaped) {
      if (c == 0x7D) {
        depth++;
      } else if (c == 0x7B) {
        depth--;
        if (depth == 0) {
          // 连带回溯前面的 \cmd
          var k = i;
          while (k > 0 && _isAsciiLetter(s.codeUnitAt(k - 1))) {
            k--;
          }
          if (k > 0 && s.codeUnitAt(k - 1) == 0x5C) return k - 1;
          return i;
        }
      }
    }
    i--;
  }
  return end;
}

String _wrapBareLatex(String seg) {
  if (!seg.contains(r'\')) return seg;
  final buf = StringBuffer();
  var cursor = 0;
  while (cursor < seg.length) {
    final m = _cmdMatch.firstMatch(seg.substring(cursor));
    if (m == null) {
      buf.write(seg.substring(cursor));
      break;
    }
    final cmdStart = cursor + m.start;
    final cmdName = m.group(1)!;
    if (!_bareLatexCmds.contains(cmdName)) {
      buf.write(seg.substring(cursor, cmdStart + m[0]!.length));
      cursor = cmdStart + m[0]!.length;
      continue;
    }
    // 1、向前回溯同一行内连续的数学 token（跳过多字母英文词和中文标点）
    var start = cmdStart;
    while (start > cursor) {
      var probe = start;
      while (probe > cursor && _isSpace(seg.codeUnitAt(probe - 1))) {
        probe--;
      }
      if (probe <= cursor) break;
      final prev = seg.codeUnitAt(probe - 1);
      if (prev == 0x7D) {
        final bStart = _skipBraceBackward(seg, probe);
        if (bStart < probe) {
          start = bStart;
          continue;
        }
        break;
      }
      if (_isDigit(prev)) {
        var d = probe - 1;
        while (d > cursor && (_isDigit(seg.codeUnitAt(d - 1)) || seg.codeUnitAt(d - 1) == 0x2E)) {
          d--;
        }
        start = d;
        continue;
      }
      if (_isAsciiLetter(prev)) {
        var w = probe - 1;
        while (w > cursor && _isAsciiLetter(seg.codeUnitAt(w - 1))) {
          w--;
        }
        if (w > cursor && seg.codeUnitAt(w - 1) == 0x5C && _bareLatexCmds.contains(seg.substring(w, probe))) {
          start = w - 1;
          continue;
        }
        if (probe - w == 1 && (w == cursor || !_isAsciiLetter(seg.codeUnitAt(w - 1)))) {
          start = w;
          continue;
        }
        break;
      }
      if (_isMathPunct(prev)) {
        start = probe - 1;
        continue;
      }
      break;
    }

    // 2、向后延伸同一行内连续的数学 token 与 LaTeX 命令
    var end = cmdStart + m[0]!.length;
    while (end < seg.length && seg.codeUnitAt(end) == 0x7B) {
      end = _skipBraceForward(seg, end);
    }
    while (end < seg.length) {
      var probe = end;
      while (probe < seg.length && _isSpace(seg.codeUnitAt(probe))) {
        probe++;
      }
      if (probe >= seg.length) break;
      final ch = seg.codeUnitAt(probe);
      if (ch == 0x5C) {
        final cm = _cmdMatch.matchAsPrefix(seg, probe);
        if (cm != null && _bareLatexCmds.contains(cm.group(1))) {
          end = probe + cm[0]!.length;
          while (end < seg.length && seg.codeUnitAt(end) == 0x7B) {
            end = _skipBraceForward(seg, end);
          }
          continue;
        }
        if (probe + 1 < seg.length && const {0x7B, 0x7D, 0x7C, 0x2C, 0x3B, 0x21, 0x20}.contains(seg.codeUnitAt(probe + 1))) {
          end = probe + 2;
          continue;
        }
        break;
      }
      if (ch == 0x7B) {
        end = _skipBraceForward(seg, probe);
        continue;
      }
      if (_isDigit(ch)) {
        var d = probe + 1;
        while (d < seg.length && (_isDigit(seg.codeUnitAt(d)) || seg.codeUnitAt(d) == 0x2E)) {
          d++;
        }
        end = d;
        continue;
      }
      if (_isAsciiLetter(ch)) {
        var w = probe + 1;
        while (w < seg.length && _isAsciiLetter(seg.codeUnitAt(w))) {
          w++;
        }
        if (w - probe == 1) {
          end = w;
          continue;
        }
        break;
      }
      if (_isMathPunct(ch)) {
        end = probe + 1;
        continue;
      }
      break;
    }

    // 3、清理首尾未成对括号与句末标点
    while (start < cmdStart && (_isSpace(seg.codeUnitAt(start)) || const {0x2C, 0x2E, 0x3A, 0x3B, 0x29, 0x5D}.contains(seg.codeUnitAt(start)))) {
      start++;
    }
    while (end > cmdStart && (_isSpace(seg.codeUnitAt(end - 1)) || const {0x2C, 0x2E, 0x3A, 0x3B, 0x28, 0x5B}.contains(seg.codeUnitAt(end - 1)))) {
      end--;
    }
    // 平衡括号：如果末尾有未匹配的 ) 或 ]（如 `(长度 \sqrt{2})` 的外层右括号），裁掉
    var parenBal = 0;
    var bracketBal = 0;
    for (var k = start; k < end; k++) {
      final c = seg.codeUnitAt(k);
      if (c == 0x28) parenBal++;
      if (c == 0x29) parenBal--;
      if (c == 0x5B) bracketBal++;
      if (c == 0x5D) bracketBal--;
    }
    while (parenBal < 0 && end > cmdStart && seg.codeUnitAt(end - 1) == 0x29) {
      end--;
      parenBal++;
    }
    while (bracketBal < 0 && end > cmdStart && seg.codeUnitAt(end - 1) == 0x5D) {
      end--;
      bracketBal++;
    }
    while (parenBal > 0 && start < cmdStart && seg.codeUnitAt(start) == 0x28) {
      start++;
      parenBal--;
    }
    while (bracketBal > 0 && start < cmdStart && seg.codeUnitAt(start) == 0x5B) {
      start++;
      bracketBal--;
    }

    buf.write(seg.substring(cursor, start));
    buf.write('\$${seg.substring(start, end).trim()}\$');
    cursor = end;
  }
  return buf.toString();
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
class _CodeBlock extends StatefulWidget {
  const _CodeBlock({
    required this.code,
    required this.language,
    required this.radius,
    required this.textStyle,
    required this.theme,
  });

  final String code;
  final String language;
  final double radius;
  final TextStyle textStyle;
  final Map<String, TextStyle> theme;

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  bool _wrap = false;

  static List<String> _lines(String code) =>
      code.replaceFirst(RegExp(r'\r?\n$'), '').split(RegExp(r'\r\n|\r|\n'));

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final lines = _lines(widget.code);
    final lang = widget.language.isEmpty ? 'plaintext' : widget.language;
    final body = Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: _wrap ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final line in lines)
            Text.rich(
              TextSpan(
                style: widget.textStyle,
                text: line.isEmpty ? '' : null,
                children: line.isEmpty
                    ? null
                    : highLightSpans(
                        line,
                        language: lang,
                        theme: widget.theme,
                        textStyle: widget.textStyle,
                      ),
              ),
              softWrap: _wrap,
            ),
        ],
      ),
    );
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: c.tool,
        borderRadius: BorderRadius.circular(widget.radius),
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
                    widget.language.isEmpty ? 'code' : widget.language,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: c.text3,
                      fontFamily: PdMarkdownFont.mono,
                    ),
                  ),
                ),
                if (isHtmlCode(widget.code, language: widget.language))
                  _CodeAction(
                    icon: LucideIcons.eye300,
                    tooltip: pdTr('实时渲染预览'),
                    color: c.accent,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => HtmlPreviewPage(title: pdTr('HTML 实时渲染'), html: widget.code),
                      ),
                    ),
                  ),
                _CodeAction(
                  icon: _wrap ? LucideIcons.wrapText300 : LucideIcons.textAlignStart300,
                  tooltip: _wrap ? pdTr('不换行') : pdTr('自动换行'),
                  color: _wrap ? c.accent : c.text3,
                  onTap: () => setState(() => _wrap = !_wrap),
                ),
                _CodeAction(
                  icon: LucideIcons.image300,
                  tooltip: pdTr('保存为图片'),
                  color: c.text3,
                  onTap: () async {
                    final dark = Theme.of(context).brightness == Brightness.dark;
                    await sharePng(await codeToPng(widget.code, dark: dark), pdTr('代码'));
                  },
                ),
                _CodeAction(
                  icon: LucideIcons.copy300,
                  tooltip: pdTr('复制代码'),
                  color: c.text3,
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: widget.code));
                    if (context.mounted) toast(context, pdTr('已复制'));
                  },
                ),
              ],
            ),
          ),
          SelectionArea(
            child: _wrap
                ? body
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: body,
                  ),
          ),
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

/* ---------- AI 增强阅读：在正文任意名词右上角挂小光点（行内文本） ---------- */

const _annoAnchorTag = 'annoAnchor';

/// AnnoAnchorSyntax：把正文里精确出现的专有名词包成带光点的行内节点；同一个词只标第一处
class AnnoAnchorSyntax extends m.InlineSyntax {
  AnnoAnchorSyntax(this.anchorMap, this.onMatched) : super(_patternFor(anchorMap.keys), caseSensitive: false);

  final Map<String, String> anchorMap;
  final void Function(String id, String key) onMatched;

  static String _patternFor(Iterable<String> keys) {
    final sorted = keys.where((k) => k.trim().isNotEmpty).toList()..sort((a, b) => b.length.compareTo(a.length));
    if (sorted.isEmpty) return '(?!)';
    return sorted.map((k) => k.trim().split(RegExp(r'\s+')).map(RegExp.escape).join(r'\s+')).join('|');
  }

  @override
  bool onMatch(m.InlineParser parser, Match match) {
    final raw = match[0] ?? '';
    final key = raw.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    final id = anchorMap[key];
    if (id == null || id.isEmpty) {
      // 已匹配过的词条再次出现时按普通文本输出；必须返回 true 并消耗匹配文本，否则解析器会停在原位置死循环
      if (raw.isNotEmpty) parser.addNode(m.Text(raw));
      return true;
    }
    anchorMap.remove(key);
    final el = m.Element.text(_annoAnchorTag, raw);
    el.attributes['id'] = id;
    parser.addNode(el);
    onMatched(id, key);
    return true;
  }
}

/// annoAnchorGenerator：把带光点的名词节点绘制成行内组件
SpanNodeGeneratorWithTag annoAnchorGenerator({required void Function(String id) onTap}) => SpanNodeGeneratorWithTag(
      tag: _annoAnchorTag,
      generator: (e, config, visitor) => _AnnoAnchorNode(e.attributes['id'] ?? '', e.textContent, config, onTap),
    );

class _AnnoAnchorNode extends SpanNode {
  _AnnoAnchorNode(this.id, this.textContent, this.config, this.onTap);

  final String id;
  final String textContent;
  final MarkdownConfig config;
  final void Function(String id) onTap;

  @override
  InlineSpan build() {
    final style = parentStyle ?? config.p.textStyle;
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Padding(padding: const EdgeInsets.only(right: 3), child: Text(textContent, style: style)),
          Positioned(right: -5, top: -5, child: _InlineAnnoDot(onTap: () => onTap(id))),
        ],
      ),
    );
  }
}

class _InlineAnnoDot extends StatefulWidget {
  const _InlineAnnoDot({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_InlineAnnoDot> createState() => _InlineAnnoDotState();
}

class _InlineAnnoDotState extends State<_InlineAnnoDot> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 18,
        height: 18,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, _) {
            final t = _ctrl.value;
            // 用正弦包络让外圈透明度和扩散首尾均为 0，消除循环跳帧感
            final wave = math.sin(math.pi * t);
            final ringScale = 0.72 + 0.58 * Curves.easeOut.transform(t);
            return Stack(
              alignment: Alignment.center,
              children: [
                Transform.scale(
                  scale: ringScale,
                  child: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: c.accent.withValues(alpha: wave * 0.45), width: 1.2),
                    ),
                  ),
                ),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: c.accent,
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: c.accent.withValues(alpha: 0.45), blurRadius: 4)],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
