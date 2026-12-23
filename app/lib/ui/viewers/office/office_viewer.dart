/**
 * Office 文档查看：Word 按纸张排版显示，Excel 按工作表显示表格（列号与行号、底部切换工作表），
 * PPT 按原稿比例逐页还原；菜单可用其他应用打开、分享、发给会话。
 */
library;

import '../../../l10n/app_locale.dart';
import '../document_assist.dart';
import '../document_tools.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../core/app_state.dart';
import '../../../data/models.dart';
import '../../../net/api.dart';
import '../../pages/chat_page.dart';
import '../../pages/session_actions.dart';
import '../../share.dart';
import '../../tokens.dart';
import '../../widgets.dart';
import '../fetch.dart';
import '../open_file.dart';
import 'office.dart';
import 'pptx.dart';
import 'slide_view.dart';

/** OfficeKind：文档类型 */
enum OfficeKind { word, excel, slides }

/** _parse：在后台线程解析 */
Object _parse((OfficeKind, Uint8List) a) => switch (a.$1) {
  OfficeKind.word => parseDocx(a.$2),
  OfficeKind.excel => parseXlsx(a.$2),
  OfficeKind.slides => parsePptx(a.$2),
};

/**
 * OfficeViewerPage：Office 文档查看
 */
class OfficeViewerPage extends StatefulWidget {
  const OfficeViewerPage({super.key, required this.ws, required this.entry, required this.kind, this.readOnly = false, this.load});

  final Workspace ws;
  final FileEntry entry;
  final OfficeKind kind;
  final bool readOnly;

  /** load：读取文件内容，默认从电脑下载（测试时替换） */
  final Future<Uint8List> Function()? load;

  @override
  State<OfficeViewerPage> createState() => _OfficeViewerPageState();
}

class _OfficeViewerPageState extends State<OfficeViewerPage> {
  Object? _doc;
  String _error = '';
  double _progress = 0;
  int _sheet = 0;

  /** 幻灯片以文字大纲显示 */
  bool _outline = false;
  final _anno = DocAnnotationSession();
  final _wordScroll = ScrollController();
  final _sheetScroll = ScrollController();
  final _deckScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _wordScroll.addListener(_onScroll);
    _sheetScroll.addListener(_onScroll);
    _deckScroll.addListener(_onScroll);
    _open();
  }

  void _onScroll() {
    if (_doc == null || _error.isNotEmpty) return;
    _anno.scheduleAutoVisible(
      context,
      visibleWindows: _visibleWindows,
      sourceText: _docPlainText,
    );
  }

  @override
  void dispose() {
    _anno.dispose();
    _wordScroll.dispose();
    _sheetScroll.dispose();
    _deckScroll.dispose();
    super.dispose();
  }

  String _docPlainText() {
    final d = _doc;
    if (d is List<DocBlock>) {
      final buf = StringBuffer();
      for (final b in d) {
        switch (b) {
          case DocPara(:final para):
            final t = para.text.trim();
            if (t.isNotEmpty) buf.writeln(t);
          case DocTable(:final rows):
            for (final row in rows) {
              final line = [for (final cell in row) cell.map((p) => p.text.trim()).where((s) => s.isNotEmpty).join(' ')].where((s) => s.isNotEmpty).join(' | ');
              if (line.isNotEmpty) buf.writeln(line);
            }
          case DocImage():
            break;
        }
      }
      return buf.toString();
    }
    if (d is List<Sheet> && d.isNotEmpty) {
      final s = d[_sheet.clamp(0, d.length - 1)];
      final buf = StringBuffer();
      for (var i = 0; i < s.rows; i++) {
        final row = s.cells[i];
        if (row == null) continue;
        final vals = [for (var j = 0; j < s.cols; j++) (row[j] ?? '').trim()].where((v) => v.isNotEmpty).toList();
        if (vals.isNotEmpty) buf.writeln(vals.join(' | '));
      }
      return buf.toString();
    }
    if (d is Deck) {
      return [
        for (var i = 0; i < d.slides.length; i++) d.slides[i].texts.join('\n'),
      ].where((s) => s.trim().isNotEmpty).join('\n\n');
    }
    return '';
  }

  List<String> _visibleWindows() {
    final d = _doc;
    if (d is List<DocBlock>) {
      final texts = <String>[];
      for (final b in d) {
        switch (b) {
          case DocPara(:final para):
            final t = para.text.trim();
            if (t.isNotEmpty) texts.add(t);
          case DocTable(:final rows):
            for (final row in rows) {
              final line = [for (final cell in row) cell.map((p) => p.text.trim()).where((s) => s.isNotEmpty).join(' ')].where((s) => s.isNotEmpty).join(' | ');
              if (line.isNotEmpty) texts.add(line);
            }
          case DocImage():
            break;
        }
      }
      if (texts.isEmpty) return const [];
      var ratio = 0.0;
      if (_wordScroll.hasClients && _wordScroll.position.maxScrollExtent > 0) {
        ratio = (_wordScroll.offset / _wordScroll.position.maxScrollExtent).clamp(0.0, 1.0);
      }
      final center = (ratio * texts.length).round();
      final maxStart = math.max(0, texts.length - 1);
      final start = math.min(maxStart, math.max(0, center - 6));
      final end = math.min(texts.length, start + 36);
      return DocumentAnnotationController.buildVisibleWindows('', segments: texts.sublist(start, end));
    }
    if (d is List<Sheet> && d.isNotEmpty) {
      final s = d[_sheet.clamp(0, d.length - 1)];
      var startRow = 0;
      if (_sheetScroll.hasClients) {
        startRow = math.max(0, (_sheetScroll.offset / _SheetView._rowH).floor() - 3);
      }
      final endRow = math.min(s.rows, startRow + 45);
      final rows = <String>[];
      for (var i = startRow; i < endRow; i++) {
        final row = s.cells[i];
        if (row == null) continue;
        final vals = [for (var j = 0; j < s.cols; j++) (row[j] ?? '').trim()].where((v) => v.isNotEmpty).toList();
        if (vals.isNotEmpty) rows.add(vals.join(' | '));
      }
      return DocumentAnnotationController.buildVisibleWindows('', segments: rows);
    }
    if (d is Deck && d.slides.isNotEmpty) {
      var ratio = 0.0;
      if (_deckScroll.hasClients && _deckScroll.position.maxScrollExtent > 0) {
        ratio = (_deckScroll.offset / _deckScroll.position.maxScrollExtent).clamp(0.0, 1.0);
      }
      final center = (ratio * (d.slides.length - 1)).round().clamp(0, d.slides.length - 1);
      var start = center - 2;
      var end = center + 2;
      if (start < 0) {
        end = math.min(d.slides.length - 1, end - start);
        start = 0;
      }
      if (end >= d.slides.length) {
        start = math.max(0, start - (end - d.slides.length + 1));
        end = d.slides.length - 1;
      }
      final wins = <String>[
        for (var i = start; i <= end; i++)
          if (d.slides[i].texts.join('\n').trim().isNotEmpty) d.slides[i].texts.join('\n').trim(),
      ];
      return DocumentAnnotationController.buildVisibleWindows('', segments: wins);
    }
    return const [];
  }

  /** _open：下载并解析 */
  Future<void> _open() async {
    final app = context.read<AppState>();
    final scope = app.scope;
    setState(() {
      _error = '';
      _progress = 0;
    });
    try {
      final bytes = widget.load != null
          ? await widget.load!()
          : await (await fetchWsFile(
              scope,
              widget.ws.id,
              widget.entry.path,
              cacheFileFor(app, widget.ws.id, widget.entry.path, sub: 'office'),
              onProgress: (got, total) {
                if (mounted && total > 0) setState(() => _progress = got / total);
              },
            )).file.readAsBytes();
      final doc = await compute(_parse, (widget.kind, bytes));
      if (mounted) {
        setState(() => _doc = doc);
        final fullTxt = _docPlainText();
        _anno.bind(context, ws: widget.ws, path: widget.entry.path);
        unawaited(
          _anno.sync(
            context,
            sourceText: fullTxt,
            isLong: fullTxt.length > DocumentAnnotationController.longDocThresholdChars,
            visibleWindows: _visibleWindows,
          ),
        );
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = pdTr('无法解析这个文件，可以用其他应用打开'));
    }
  }

  /** _menu：用其他应用打开、分享、发给会话 */
  Future<void> _menu() async {
    final items = <(SheetAction, Future<void> Function())>[
      (SheetAction(pdTr('用其他应用打开'), icon: LucideIcons.externalLink300), () => openExternally(context, ws: widget.ws, entry: widget.entry, readOnly: widget.readOnly)),
      (
        SheetAction(pdTr('分享'), icon: LucideIcons.share2300),
        () async {
          final app = context.read<AppState>();
          try {
            final f = await fetchWsFile(app.scope, widget.ws.id, widget.entry.path, cacheFileFor(app, widget.ws.id, widget.entry.path, sub: 'office'));
            await shareFile(f.file.path, title: widget.entry.name);
          } on ApiException catch (e) {
            if (mounted) toast(context, e.message);
          }
        },
      ),
      if (!isPhoneWs(widget.ws.id)) (
        SheetAction(pdTr('发给会话'), icon: LucideIcons.send300),
        () async {
          final scope = context.read<AppState>().scope!;
          final sessions = scope.sessions.sessions.where((s) => s.isAgent && s.workspaceId == widget.ws.id).toList();
          if (sessions.isEmpty) {
            toast(context, pdTr('这个工作区还没有 Agent 会话'));
            return;
          }
          final k = await actionSheet(context, [for (final s in sessions) SheetAction(sessionTitle(s))], title: pdTr('发给哪个会话'));
          if (k != null && mounted) {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ChatPage(sessionId: sessions[k].id, draft: pdTr('请查看工作区文件 `ZX0XZ` ', [widget.entry.path])),
              ),
            );
          }
        },
      ),
    ];
    final i = await actionSheet(context, [for (final x in items) x.$1]);
    if (i != null && mounted) await items[i].$2();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final doc = _doc;
    Widget body;
    if (_error.isNotEmpty) {
      body = EmptyHint(
        icon: LucideIcons.fileX300,
        text: _error,
        action: pdTr('用其他应用打开'),
        onAction: () => openExternally(context, ws: widget.ws, entry: widget.entry, readOnly: widget.readOnly),
      );
    } else if (doc == null) {
      body = Center(
        child: SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(strokeWidth: 2.5, color: c.accent, value: _progress > 0 && _progress < 1 ? _progress : null),
        ),
      );
    } else {
      body = switch (doc) {
        final List<DocBlock> b => _WordView(blocks: b, scrollController: _wordScroll),
        final List<Sheet> s => s.isEmpty
            ? EmptyHint(icon: LucideIcons.sheet300, text: pdTr('这个工作簿没有工作表'))
            : _SheetView(sheets: s, index: _sheet, onSheet: (i) { setState(() => _sheet = i); _onScroll(); }, scrollController: _sheetScroll),
        final Deck d => DeckView(deck: d, outline: _outline, controller: _deckScroll),
        _ => const SizedBox.shrink(),
      };
    }
    return Scaffold(
      backgroundColor: c.page,
      appBar: PdBar(
        title: widget.entry.name,
        actions: [
          DocAnnotationBarButton(session: _anno),
          DocumentTools(ws: widget.ws, path: widget.entry.path),
          DocumentTools(ws: widget.ws, path: widget.entry.path, chat: true),
          if (doc is Deck && doc.slides.isNotEmpty)
            PdIconButton(
              icon: _outline ? LucideIcons.presentation300 : LucideIcons.alignLeft300,
              tooltip: _outline ? pdTr('幻灯片') : pdTr('文字大纲'),
              onTap: () => setState(() => _outline = !_outline),
            ),
          PdIconButton(icon: LucideIcons.ellipsis300, tooltip: pdTr('更多'), onTap: _menu),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(child: body),
          if (doc != null && _error.isEmpty)
            DocAnnotationOverlay(
              session: _anno,
              sourceTextBuilder: _docPlainText,
              onExtractVisible: () => unawaited(
                _anno.triggerVisible(
                  context,
                  visibleWindows: _visibleWindows,
                  sourceText: _docPlainText(),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/* ---------- Word ---------- */

/** _span：一段文字的样式 */
TextSpan _span(Run r, TextStyle base, {double scale = 1}) => TextSpan(
  text: r.text,
  style: base.copyWith(
    fontWeight: r.bold ? FontWeight.w600 : null,
    fontStyle: r.italic ? FontStyle.italic : null,
    decoration: TextDecoration.combine([if (r.underline) TextDecoration.underline, if (r.strike) TextDecoration.lineThrough]),
    // scale 为 0 时忽略原稿字号（标题统一用标题字号）
    fontSize: r.size == null || r.size == 0 || scale == 0 ? null : r.size! * scale,
    color: r.color == null ? null : Color(r.color!),
  ),
);

/** _align：段落对齐 */
TextAlign _align(String a) => switch (a) {
  'center' => TextAlign.center,
  'right' || 'end' => TextAlign.right,
  'both' || 'distribute' => TextAlign.justify,
  _ => TextAlign.left,
};

/** _WordView：白色纸张上按段落排版 */
class _WordView extends StatelessWidget {
  const _WordView({required this.blocks, this.scrollController});

  final List<DocBlock> blocks;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final paper = dark ? const Color(0xFF1E1E20) : Colors.white;
    final ink = dark ? const Color(0xFFE5E5E7) : const Color(0xFF1D1D1F);
    final base = TextStyle(fontSize: 15, height: 1.65, color: ink);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - 24;
        // Word 字号以磅为单位，按 A4 版心（约 450 磅）缩放到屏幕宽度
        final scale = (width - 40) / 450 * 1.25;
        Widget paragraph(Para p) {
          const hs = [0.0, 24.0, 20.0, 18.0, 16.5, 15.5, 15.0];
          final style = p.heading > 0 ? base.copyWith(fontSize: hs[p.heading], fontWeight: FontWeight.w700, height: 1.35, letterSpacing: -0.2) : base;
          final text = Text.rich(
            TextSpan(children: [for (final r in p.runs) _span(r, style, scale: p.heading > 0 ? 0 : scale)]),
            textAlign: _align(p.align),
          );
          final child = p.list
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 18.0 + p.level * 18,
                      child: Text(p.level.isEven ? '•' : '◦', textAlign: TextAlign.right, style: base),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: text),
                  ],
                )
              : text;
          return Padding(
            padding: EdgeInsets.only(top: p.heading > 0 ? 14 : 3, bottom: p.heading > 0 ? 6 : 3),
            child: p.runs.isEmpty ? const SizedBox(height: 10) : child,
          );
        }

        return ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 28),
              decoration: BoxDecoration(
                color: paper,
                borderRadius: BorderRadius.circular(6),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: dark ? 0.4 : 0.08),
                    blurRadius: 18,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final b in blocks)
                    switch (b) {
                      DocPara(:final para) => paragraph(para),
                      DocImage(:final bytes, width: final w) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Center(
                          child: SizedBox(
                            width: w == null ? null : math.min(w * scale, width - 40),
                            child: Image.memory(bytes, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                          ),
                        ),
                      ),
                      DocTable(:final rows) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minWidth: width - 40),
                            child: Table(
                              defaultColumnWidth: const IntrinsicColumnWidth(),
                              border: TableBorder.all(color: ink.withValues(alpha: 0.18), width: 0.6),
                              children: [
                                for (var i = 0; i < rows.length; i++)
                                  TableRow(
                                    decoration: i == 0 ? BoxDecoration(color: ink.withValues(alpha: 0.05)) : null,
                                    children: [
                                      for (var j = 0; j < rows.map((r) => r.length).reduce(math.max); j++)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(maxWidth: 220),
                                            child: j < rows[i].length
                                                ? Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      for (final p in rows[i][j]) Text(p.text, style: base.copyWith(fontSize: 13.5, height: 1.45, fontWeight: i == 0 ? FontWeight.w600 : null)),
                                                    ],
                                                  )
                                                : const SizedBox.shrink(),
                                          ),
                                        ),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    },
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/* ---------- Excel ---------- */

/** _SheetView：表格，顶部列号、左侧行号，底部切换工作表 */
class _SheetView extends StatelessWidget {
  const _SheetView({required this.sheets, required this.index, required this.onSheet, this.scrollController});

  final List<Sheet> sheets;
  final int index;
  final ValueChanged<int> onSheet;
  final ScrollController? scrollController;

  static const _rowH = 34.0;
  static const _numW = 44.0;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final s = sheets[index.clamp(0, sheets.length - 1)];
    final rows = math.max(s.rows, 1);
    final cols = math.max(s.cols, 1);
    // 列宽按内容估算
    final widths = List<double>.generate(cols, (j) {
      var n = columnName(j).length;
      for (final r in s.cells.values) {
        final t = r[j];
        if (t != null) n = math.max(n, t.runes.fold<int>(0, (a, ch) => a + (ch > 0x2E80 ? 2 : 1)));
      }
      return (n * 7.5 + 20).clamp(56, 260).toDouble();
    });
    final total = widths.fold<double>(_numW, (a, b) => a + b);
    final line = BorderSide(color: c.divider, width: 0.5);
    Widget cell(String t, double w, {bool head = false}) => Container(
      width: w,
      height: _rowH,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: head ? Alignment.center : (double.tryParse(t) != null ? Alignment.centerRight : Alignment.centerLeft),
      decoration: BoxDecoration(
        color: head ? c.bar : null,
        border: Border(right: line, bottom: line),
      ),
      child: Text(
        t,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: head ? 12 : 13.5, color: head ? c.text3 : c.text, fontWeight: head ? FontWeight.w500 : null),
      ),
    );
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(
                // 表格窄于屏幕时靠左并铺满，右侧留白而不是露出底色
                width: math.max(total, box.maxWidth),
                color: c.card,
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: total,
                  child: Column(
                    children: [
                      Row(children: [cell('', _numW, head: true), for (var j = 0; j < cols; j++) cell(columnName(j), widths[j], head: true)]),
                      Expanded(
                        child: ListView.builder(
                          key: ValueKey('sheet-$index'),
                          controller: scrollController,
                          itemCount: rows,
                          itemExtent: _rowH,
                          itemBuilder: (_, i) => Row(children: [cell('${i + 1}', _numW, head: true), for (var j = 0; j < cols; j++) cell(s.cells[i]?[j] ?? '', widths[j])]),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (sheets.length > 1)
          Container(
            color: c.bar,
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                  children: [
                    for (var i = 0; i < sheets.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: GestureDetector(
                          onTap: () => onSheet(i),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: i == index ? c.accent : c.card, borderRadius: BorderRadius.circular(15)),
                            child: Text(sheets[i].name, style: TextStyle(fontSize: 13, color: i == index ? Colors.white : c.text2)),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/* ---------- PPT ---------- */
