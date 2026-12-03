/**
 * HTML / SVG 实时渲染视图：用 WebView 渲染完整 HTML 页面或嵌入式 SVG；组件测试下 WebView 平台为空时自动降级展示安全占位提示。
 */
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../l10n/app_locale.dart';
import '../tokens.dart';
import '../widgets.dart';

/** isHtmlPath：判断文件扩展名是否为可实时渲染的 HTML / SVG */
bool isHtmlPath(String path) {
  final low = path.toLowerCase();
  return low.endsWith('.html') || low.endsWith('.htm') || low.endsWith('.svg');
}

/** isHtmlCode：判断代码块是否为可实时渲染的 HTML / SVG 内容 */
bool isHtmlCode(String code, {String language = ''}) {
  final lang = language.trim().toLowerCase();
  if (lang == 'html' || lang == 'htm' || lang == 'svg') return true;
  if (lang.isNotEmpty) return false;
  final trimmed = code.trimLeft().toLowerCase();
  return trimmed.startsWith('<!doctype html') || trimmed.startsWith('<html') || trimmed.startsWith('<svg');
}

/** wrapHtmlPreviewDoc：把独立 SVG 包成自适应居中的 HTML 文档；完整 HTML 保持原样 */
String wrapHtmlPreviewDoc(String raw) {
  final trimmed = raw.trimLeft().toLowerCase();
  if (trimmed.startsWith('<svg') && !trimmed.contains('<html')) {
    return '''<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>
  html, body { margin: 0; width: 100%; height: 100%; display: flex; align-items: center; justify-content: center; background: #ffffff; overflow: auto; }
  svg { max-width: 100%; max-height: 100%; height: auto; }
</style>
</head>
<body>$raw</body>
</html>''';
  }
  return raw;
}

/** HtmlPreviewView：嵌入式 WebView 实时渲染组件 */
class HtmlPreviewView extends StatefulWidget {
  const HtmlPreviewView({super.key, required this.html});

  final String html;

  @override
  State<HtmlPreviewView> createState() => _HtmlPreviewViewState();
}

class _HtmlPreviewViewState extends State<HtmlPreviewView> {
  WebViewController? _web;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  void _initController() {
    if (WebViewPlatform.instance == null) return;
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..loadHtmlString(wrapHtmlPreviewDoc(widget.html));
  }

  @override
  void didUpdateWidget(HtmlPreviewView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.html != widget.html && _web != null) {
      _web!.loadHtmlString(wrapHtmlPreviewDoc(widget.html));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final web = _web;
    if (web == null) {
      return EmptyHint(
        icon: LucideIcons.eye300,
        text: pdTr('HTML 实时渲染仅在真机页面环境中启用'),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: c.divider, width: 0.5),
      ),
      child: WebViewWidget(controller: web),
    );
  }
}

/** HtmlPreviewPage：全屏 HTML / SVG 实时渲染与源码切换页 */
class HtmlPreviewPage extends StatefulWidget {
  const HtmlPreviewPage({super.key, required this.title, required this.html});

  final String title;
  final String html;

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  bool _source = false;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Scaffold(
      appBar: PdBar(
        title: widget.title,
        actions: [
          PdIconButton(
            icon: _source ? LucideIcons.eye300 : LucideIcons.code300,
            tooltip: _source ? pdTr('HTML 渲染') : pdTr('查看源码'),
            onTap: () => setState(() => _source = !_source),
          ),
          PdIconButton(
            icon: LucideIcons.copy300,
            tooltip: pdTr('复制代码'),
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: widget.html));
              if (context.mounted) toast(context, pdTr('已复制'));
            },
          ),
        ],
      ),
      backgroundColor: _source ? c.card : Colors.white,
      body: _source
          ? SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                widget.html,
                style: TextStyle(fontSize: 12.5, height: 1.5, color: c.text, fontFamily: PdFont.mono, fontFamilyFallback: PdFont.monoFallback),
              ),
            )
          : HtmlPreviewView(html: widget.html),
    );
  }
}
