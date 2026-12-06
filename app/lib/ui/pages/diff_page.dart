/**
 * 改动查看：支持按“全部改动 / 按轮次”切换会话文件改动；单文件支持差异（带行号、上下文展开、自动换行、全宽不截断）、完整源码与 HTML/SVG 实时渲染预览。
 */
library;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../../l10n/app_locale.dart';
import '../../net/api.dart';
import '../tokens.dart';
import '../viewers/fetch.dart';
import '../viewers/html_preview.dart';
import '../viewers/open_file.dart';
import '../widgets.dart';
import 'files_page.dart';

/**
 * DiffPage：改动清单；指定 initial 时直接显示该文件的差异
 */
class DiffPage extends StatefulWidget {
  const DiffPage({super.key, required this.sessionId, this.initial, this.files = const [], this.ws});

  final String sessionId;
  final FileChange? initial;
  final List<FileChange> files;
  final Workspace? ws;

  @override
  State<DiffPage> createState() => _DiffPageState();
}

class _DiffPageState extends State<DiffPage> {
  List<FileChange> _files = [];
  List<({int seq, int index, String label, List<FileChange> files})> _rounds = [];
  int? _roundSeq;
  bool _git = true;
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    // 从改动卡片进入时直接显示这一轮的文件；否则读取本会话累计改动与各轮清单
    if (widget.initial == null && widget.files.isEmpty) {
      _load();
    } else {
      _loading = false;
    }
  }

  /** _load：读取本会话累计改动与按轮次清单 */
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final r = await context.read<AppState>().scope!.conn.api.reviewData(widget.sessionId);
      if (!mounted) return;
      setState(() {
        _files = r.files;
        _git = r.git;
        _rounds = r.rounds;
        if (_files.isEmpty && _rounds.isNotEmpty && _roundSeq == null) {
          _roundSeq = _rounds.last.seq;
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<FileChange> get _visibleFiles {
    if (widget.files.isNotEmpty) return widget.files;
    if (_roundSeq != null && _rounds.isNotEmpty) {
      for (final r in _rounds) {
        if (r.seq == _roundSeq) return r.files;
      }
    }
    return _files;
  }

  @override
  Widget build(BuildContext context) {
    final init = widget.initial;
    if (init != null) return DiffFileView(sessionId: widget.sessionId, file: init, ws: widget.ws);
    final c = context.pd;
    final turn = widget.files.isNotEmpty;
    final files = _visibleFiles;
    return Scaffold(
      appBar: PdBar(
        title: turn ? pdTr('本轮改动') : pdTr('代码审查'),
        subtitle: _loading ? '' : pdTr('ZX0XZ 个文件ZX1XZ', [files.length, turn || _git ? '' : ' · 根据各轮改动记录统计']),
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: c.accent))
          : Column(
              children: [
                if (!turn && _rounds.isNotEmpty)
                  Container(
                    height: 46,
                    color: c.bar,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 8, top: 7, bottom: 7),
                          child: ChoiceChip(
                            label: Text('${pdTr('全部改动')} (${_files.length})'),
                            selected: _roundSeq == null,
                            onSelected: (_) => setState(() => _roundSeq = null),
                          ),
                        ),
                        for (final r in _rounds.reversed)
                          Padding(
                            padding: const EdgeInsets.only(right: 8, top: 7, bottom: 7),
                            child: ChoiceChip(
                              label: Text(r.label),
                              selected: _roundSeq == r.seq,
                              onSelected: (_) => setState(() => _roundSeq = r.seq),
                            ),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  child: files.isEmpty
                      ? EmptyHint(icon: LucideIcons.gitCompare300, text: _error.isNotEmpty ? _error : pdTr('本会话还没有改动文件'), action: _error.isNotEmpty ? pdTr('重试') : '', onAction: _load)
                      : ListView.separated(
                          padding: const EdgeInsets.only(top: 12),
                          itemCount: files.length,
                          separatorBuilder: (_, _) => const InsetDivider(),
                          itemBuilder: (_, i) {
                            final f = files[i];
                            final sub = f.binary ? pdTr('二进制文件') : '+${f.added}  -${f.removed}';
                            return PdCell(
                              title: f.path,
                              subtitle: sub,
                              trailing: isHtmlPath(f.path)
                                  ? Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(LucideIcons.eye300, size: 15, color: c.accent),
                                        const SizedBox(width: 6),
                                        Icon(LucideIcons.chevronRight300, size: 16, color: c.text4),
                                      ],
                                    )
                                  : null,
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => DiffFileView(
                                    sessionId: widget.sessionId,
                                    file: f,
                                    ws: widget.ws,
                                    useRoundRef: turn || _roundSeq != null,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

enum _DiffViewTab { diff, source, preview }

/**
 * DiffFileView：单个文件的差异、完整源码与 HTML 实时渲染
 */
class DiffFileView extends StatefulWidget {
  const DiffFileView({super.key, required this.sessionId, required this.file, this.ws, this.useRoundRef = true});

  final String sessionId;
  final FileChange file;
  final Workspace? ws;
  final bool useRoundRef;

  @override
  State<DiffFileView> createState() => _DiffFileViewState();
}

class _DiffFileViewState extends State<DiffFileView> {
  ({String path, String status, bool binary, bool isHtml, bool truncated, String diff, String before, String after})? _detail;
  String _error = '';
  bool _wrap = false;
  bool _showAll = false;
  _DiffViewTab _tab = _DiffViewTab.diff;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ref = widget.useRoundRef ? widget.file.ref : '';
    if (widget.file.binary && ref.isEmpty) {
      setState(() {
        _detail = (
          path: widget.file.path,
          status: widget.file.status,
          binary: true,
          isHtml: false,
          truncated: false,
          diff: '',
          before: '',
          after: '',
        );
      });
      return;
    }
    try {
      final d = await context.read<AppState>().scope!.conn.api.diffDetail(widget.sessionId, widget.file.path, ref: ref);
      if (mounted) {
        setState(() {
          _detail = d;
          if (d.isHtml && !d.binary && (d.after.isNotEmpty || d.before.isNotEmpty)) _tab = _DiffViewTab.preview;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /** _previewRel：HTML 渲染按会话工作目录拼出工作区相对路径，保留同目录依赖 */
  String get _sessionCwd => context.read<AppState>().scope?.sessions.byId(widget.sessionId)?.cwd ?? '';

  bool get _previewOnPhone => widget.ws != null && isPhoneWs(widget.ws!.id);

  String get _previewWsId => (widget.ws?.id.isNotEmpty ?? false) ? widget.ws!.id : 'computer';

  /** _where：文件在电脑上的位置，优先用完整路径，较早的记录按会话工作目录推算 */
  Future<({Workspace ws, String rel, String abs})?> _where() async {
    final app = context.read<AppState>();
    final api = app.scope?.conn.api;
    if (api == null) {
      toast(context, pdTr('电脑不在线'));
      return null;
    }
    try {
      final pc = (await api.workspaces()).where((w) => w.system).firstOrNull;
      if (pc == null) return null;
      var abs = widget.file.abs;
      if (abs.isEmpty) {
        final ws = widget.ws;
        final s = app.scope?.sessions.byId(widget.sessionId);
        if (ws == null || s == null) return null;
        final rel = s.cwd == '.' || s.cwd.isEmpty ? widget.file.path : '${s.cwd}/${widget.file.path}';
        abs = ws.absPath(rel);
      }
      final rel = pc.relOf(abs);
      return rel.isEmpty ? null : (ws: pc, rel: rel, abs: abs);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
      return null;
    }
  }

  /** _read：在手机上预览文件，位置不受会话工作目录限制 */
  Future<void> _read() async {
    final w = await _where();
    if (!mounted) return;
    if (w == null) {
      toast(context, pdTr('找不到这个文件'));
      return;
    }
    await openWorkspaceFile(context, ws: w.ws, entry: FileEntry(name: w.rel.split('/').last, path: w.rel, isDir: false, size: 0, modTime: 0), siblings: const [], readOnly: w.ws.readOnly);
  }

  /** _folder：打开文件所在的文件夹 */
  Future<void> _folder() async {
    final w = await _where();
    if (!mounted) return;
    if (w == null) {
      toast(context, pdTr('找不到这个文件'));
      return;
    }
    final i = w.abs.lastIndexOf(w.abs.contains('\\') ? '\\' : '/');
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FilesPage(openDir: i <= 0 ? w.abs : w.abs.substring(0, i))));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final detail = _detail;
    final gone = widget.file.status == 'D' || widget.file.status == 'deleted' || (detail?.status == 'deleted');
    final hasSource = detail != null && !detail.binary && (detail.after.isNotEmpty || detail.before.isNotEmpty);
    final isHtml = detail != null && detail.isHtml && (detail.after.isNotEmpty || detail.before.isNotEmpty);
    final showTextCtrls = detail != null && !detail.binary && _tab != _DiffViewTab.preview;

    return Scaffold(
      appBar: PdBar(
        title: widget.file.path.split('/').last,
        subtitle: widget.file.path,
        actions: [
          if (showTextCtrls)
            PdIconButton(
              icon: _wrap ? LucideIcons.wrapText300 : LucideIcons.textAlignStart300,
              tooltip: _wrap ? pdTr('不换行') : pdTr('自动换行'),
              onTap: () => setState(() => _wrap = !_wrap),
            ),
          if (detail != null && _tab == _DiffViewTab.diff && detail.after.isNotEmpty)
            PdIconButton(
              icon: LucideIcons.unfoldVertical300,
              tooltip: _showAll ? pdTr('折叠上下文') : pdTr('展开全文'),
              color: _showAll ? c.accent : null,
              onTap: () => setState(() => _showAll = !_showAll),
            ),
          if (!gone) PdIconButton(icon: LucideIcons.eye300, tooltip: pdTr('预览文件'), onTap: _read),
          PdIconButton(icon: LucideIcons.folderOpen300, tooltip: pdTr('打开所在文件夹'), onTap: _folder),
        ],
      ),
      backgroundColor: _tab == _DiffViewTab.preview ? Colors.white : c.card,
      body: detail == null
          ? (_error.isNotEmpty ? EmptyHint(icon: LucideIcons.fileX300, text: _error) : Center(child: CircularProgressIndicator(color: c.accent)))
          : Column(
              children: [
                if (hasSource || isHtml)
                  Container(
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: c.bar,
                      border: Border(bottom: BorderSide(color: c.divider, width: 0.6)),
                    ),
                    child: Row(
                      children: [
                        _TabPill(label: pdTr('差异'), active: _tab == _DiffViewTab.diff, onTap: () => setState(() => _tab = _DiffViewTab.diff)),
                        if (hasSource) ...[
                          const SizedBox(width: 8),
                          _TabPill(label: pdTr('完整源码'), active: _tab == _DiffViewTab.source, onTap: () => setState(() => _tab = _DiffViewTab.source)),
                        ],
                        if (isHtml) ...[
                          const SizedBox(width: 8),
                          _TabPill(label: pdTr('HTML 渲染'), active: _tab == _DiffViewTab.preview, accent: true, onTap: () => setState(() => _tab = _DiffViewTab.preview)),
                        ],
                      ],
                    ),
                  ),
                Expanded(
                  child: switch (_tab) {
                    _DiffViewTab.preview when isHtml && !gone && !_previewOnPhone => WorkspaceHtmlPreviewView(
                        wsId: _previewWsId,
                        relPath: widget.file.path,
                        base: _sessionCwd,
                        fallbackHtml: detail.after.isNotEmpty ? detail.after : detail.before,
                      ),
                    _DiffViewTab.preview when isHtml => HtmlPreviewView(html: detail.after.isNotEmpty ? detail.after : detail.before),
                    _DiffViewTab.source when hasSource => _SourceLinesView(text: detail.after.isNotEmpty ? detail.after : detail.before, wrap: _wrap),
                    _ => (detail.diff.trim().isEmpty && detail.after.isEmpty)
                        ? ((detail.binary || widget.file.binary) && !gone
                            ? EmptyHint(icon: LucideIcons.fileImage300, text: pdTr('二进制文件没有文字差异\n可以直接预览这个文件'), action: pdTr('预览文件'), onAction: _read)
                            : EmptyHint(icon: LucideIcons.fileCheck300, text: pdTr('没有文本差异')))
                        : DiffText(detail.diff, after: detail.after, wrap: _wrap, showAll: _showAll),
                  },
                ),
              ],
            ),
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({required this.label, required this.active, required this.onTap, this.accent = false});

  final String label;
  final bool active;
  final bool accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final fg = active ? (accent ? c.accent : c.text) : c.text3;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active ? c.accent.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: active ? FontWeight.w600 : FontWeight.w500, color: fg)),
      ),
    );
  }
}

class _SourceLinesView extends StatelessWidget {
  const _SourceLinesView({required this.text, required this.wrap});

  final String text;
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final raw = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final trimmed = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    final lines = trimmed.isEmpty ? const <String>[] : trimmed.split('\n');
    final mono = TextStyle(fontSize: 12, height: 1.5, fontFamily: PdFont.mono, fontFamilyFallback: PdFont.monoFallback, color: c.text);
    final rows = [
      for (var i = 0; i < lines.length; i++)
        _DiffRow(oldLine: null, newLine: i + 1, kind: 'S', text: lines[i]),
    ];
    return _DiffRowsViewport(rows: rows, wrap: wrap, mono: mono);
  }
}

sealed class _DiffDisplayEntry {
  const _DiffDisplayEntry();
}

class _DiffRow extends _DiffDisplayEntry {
  const _DiffRow({required this.oldLine, required this.newLine, required this.kind, required this.text});

  final int? oldLine;
  final int? newLine;
  final String kind;
  final String text;
}

class _DiffGap extends _DiffDisplayEntry {
  const _DiffGap({required this.id, required this.count});

  final String id;
  final int count;
}

/**
 * DiffText：逐行着色的差异文本（带行号、可展开上下文、支持自动换行及全宽横向滚动）
 */
class DiffText extends StatefulWidget {
  const DiffText(this.diff, {super.key, this.after = '', this.wrap = false, this.showAll = false});

  final String diff;
  final String after;
  final bool wrap;
  final bool showAll;

  @override
  State<DiffText> createState() => _DiffTextState();
}

class _DiffTextState extends State<DiffText> {
  final Set<String> _expanded = {};

  List<_DiffDisplayEntry> _buildEntries() {
    final normalizedAfter = widget.after.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final trimmedAfter = normalizedAfter.endsWith('\n') ? normalizedAfter.substring(0, normalizedAfter.length - 1) : normalizedAfter;
    final afterLines = trimmedAfter.isEmpty ? const <String>[] : trimmedAfter.split('\n');
    final diffLines = widget.diff.isEmpty ? const <String>[] : widget.diff.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');

    final hunks = <({int aStart, int aCount, int bStart, int bCount, List<String> lines})>[];
    var curLines = <String>[];
    int aS = 0, aC = 0, bS = 0, bC = 0;
    var inHunk = false;
    final hunkRe = RegExp(r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@');

    for (final l in diffLines) {
      final m = hunkRe.firstMatch(l);
      if (m != null) {
        if (inHunk) hunks.add((aStart: aS, aCount: aC, bStart: bS, bCount: bC, lines: curLines));
        aS = int.parse(m.group(1)!);
        aC = m.group(2) != null ? int.parse(m.group(2)!) : 1;
        bS = int.parse(m.group(3)!);
        bC = m.group(4) != null ? int.parse(m.group(4)!) : 1;
        curLines = [];
        inHunk = true;
      } else if (inHunk && (l.startsWith('+') || l.startsWith('-') || l.startsWith(' ') || l.startsWith('\\'))) {
        curLines.add(l);
      }
    }
    if (inHunk) hunks.add((aStart: aS, aCount: aC, bStart: bS, bCount: bC, lines: curLines));

    final out = <_DiffDisplayEntry>[];
    void addGap(String id, int startNew, int count, int oldStart) {
      if (count <= 0 || afterLines.isEmpty) return;
      if (!widget.showAll && !_expanded.contains(id)) {
        out.add(_DiffGap(id: id, count: count));
        return;
      }
      for (var i = 0; i < count; i++) {
        final nl = startNew + i;
        final ol = oldStart + i;
        if (nl - 1 >= afterLines.length) break;
        out.add(_DiffRow(oldLine: ol > 0 ? ol : null, newLine: nl, kind: ' ', text: afterLines[nl - 1]));
      }
    }

    if (hunks.isEmpty) {
      if (afterLines.isNotEmpty) {
        for (var i = 0; i < afterLines.length; i++) {
          out.add(_DiffRow(oldLine: null, newLine: i + 1, kind: '+', text: afterLines[i]));
        }
      } else {
        for (final l in diffLines) {
          if (l.startsWith('diff ') || l.startsWith('index ') || l.startsWith('+++') || l.startsWith('---')) {
            out.add(_DiffRow(oldLine: null, newLine: null, kind: 'M', text: l));
          } else if (l.startsWith('+')) {
            out.add(_DiffRow(oldLine: null, newLine: null, kind: '+', text: l.substring(1)));
          } else if (l.startsWith('-')) {
            out.add(_DiffRow(oldLine: null, newLine: null, kind: '-', text: l.substring(1)));
          } else {
            out.add(_DiffRow(oldLine: null, newLine: null, kind: ' ', text: l.startsWith(' ') ? l.substring(1) : l));
          }
        }
      }
      return out;
    }

    var cursorNew = 1, cursorOld = 1;
    for (var hi = 0; hi < hunks.length; hi++) {
      final h = hunks[hi];
      final gap = h.bStart - cursorNew;
      if (gap > 0) addGap('g$hi', cursorNew, gap, cursorOld);
      var oLine = h.aStart;
      var nLine = h.bStart;
      for (final l in h.lines) {
        if (l.startsWith('\\')) continue;
        if (l.startsWith('+')) {
          out.add(_DiffRow(oldLine: null, newLine: nLine, kind: '+', text: l.substring(1)));
          nLine++;
        } else if (l.startsWith('-')) {
          out.add(_DiffRow(oldLine: oLine, newLine: null, kind: '-', text: l.substring(1)));
          oLine++;
        } else {
          out.add(_DiffRow(oldLine: oLine, newLine: nLine, kind: ' ', text: l.isEmpty ? '' : l.substring(1)));
          oLine++;
          nLine++;
        }
      }
      cursorOld = oLine;
      cursorNew = nLine;
    }
    if (afterLines.isNotEmpty && cursorNew <= afterLines.length) {
      addGap('tail', cursorNew, afterLines.length - cursorNew + 1, cursorOld);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final mono = TextStyle(fontSize: 12, height: 1.5, fontFamily: PdFont.mono, fontFamilyFallback: PdFont.monoFallback, color: c.text);
    final entries = _buildEntries();
    return _DiffRowsViewport(
      rows: entries,
      wrap: widget.wrap,
      mono: mono,
      onExpandGap: (id) => setState(() => _expanded.add(id)),
    );
  }
}

class _DiffRowsViewport extends StatelessWidget {
  const _DiffRowsViewport({required this.rows, required this.wrap, required this.mono, this.onExpandGap});

  final List<_DiffDisplayEntry> rows;
  final bool wrap;
  final TextStyle mono;
  final void Function(String id)? onExpandGap;

  /** 按字符实际列宽（中文/全角按 2 列、英文按 1 列）估算像素宽度，不截断超长行 */
  static double _estimateWidth(List<_DiffDisplayEntry> rows, double minWidth) {
    var maxCols = 0.0;
    for (final e in rows) {
      if (e is! _DiffRow) continue;
      var cols = 0.0;
      for (final r in e.text.runes) {
        cols += r > 0x2E80 ? 2.0 : 1.05;
      }
      if (cols > maxCols) maxCols = cols;
    }
    final w = maxCols * 9.0 + 108;
    return w < minWidth ? minWidth : w;
  }

  Widget _buildItem(BuildContext context, int i) {
    final c = context.pd;
    final e = rows[i];
    if (e is _DiffGap) {
      return InkWell(
        onTap: onExpandGap == null ? null : () => onExpandGap!(e.id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: c.bar.withValues(alpha: 0.65),
            border: Border.symmetric(horizontal: BorderSide(color: c.divider, width: 0.5)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(LucideIcons.unfoldVertical300, size: 13, color: c.text3),
              const SizedBox(width: 6),
              Text(pdTr('展开 ZX0XZ 行未改动上下文', [e.count]), style: TextStyle(fontSize: 11.5, color: c.text3)),
            ],
          ),
        ),
      );
    }
    final r = e as _DiffRow;
    Color? bg;
    var fg = c.text;
    if (r.kind == '+') {
      bg = c.accent.withValues(alpha: 0.12);
    } else if (r.kind == '-') {
      bg = c.danger.withValues(alpha: 0.12);
    } else if (r.kind == 'M') {
      fg = c.text3;
    }
    final lnStyle = mono.copyWith(fontSize: 11, color: c.text4);
    final display = (r.kind == 'M' || r.kind == 'S') ? r.text : '${r.kind}${r.text}';
    final codeWidget = Text(display.isEmpty ? ' ' : display, softWrap: wrap, overflow: wrap ? null : TextOverflow.visible, style: mono.copyWith(color: fg));
    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 34, child: Text(r.oldLine?.toString() ?? '', textAlign: TextAlign.right, style: lnStyle)),
          const SizedBox(width: 4),
          SizedBox(width: 34, child: Text(r.newLine?.toString() ?? '', textAlign: TextAlign.right, style: lnStyle)),
          const SizedBox(width: 8),
          Expanded(child: codeWidget),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (wrap) {
      return ListView.builder(
        itemCount: rows.length,
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemBuilder: _buildItem,
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: _estimateWidth(rows, box.maxWidth),
            child: ListView.builder(
              itemCount: rows.length,
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemBuilder: _buildItem,
            ),
          ),
        );
      },
    );
  }
}
