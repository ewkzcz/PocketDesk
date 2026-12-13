/**
 * Markdown 阅读：在手机上直接排版显示，支持表格、任务列表、代码高亮、数学公式与工作区内的图片；
 * 大纲目录快速跳转、按屏翻页、显示阅读进度；跟随深浅色主题，记住阅读位置；在日期文件夹内可切换上一篇、下一篇；
 * 菜单支持刷新、查看或编辑源文件、分享、发给会话。
 */
library;

import '../../l10n/app_locale.dart';
import 'document_tools.dart';
import 'document_notes.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown_widget/markdown_widget.dart';
import 'package:provider/provider.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

import '../../core/app_state.dart';
import '../../core/settings.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../chat/markdown.dart';
import '../chat/md_image.dart';
import '../pages/chat_page.dart';
import '../pages/session_actions.dart';
import '../share.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'fetch.dart';
import 'open_file.dart';
import 'pdf_viewer.dart';
import 'text_viewer.dart';

/**
 * MarkdownReaderPage：Markdown 阅读
 */
class MarkdownReaderPage extends StatefulWidget {
  const MarkdownReaderPage({
    super.key,
    required this.ws,
    required this.entry,
    this.siblings = const [],
    this.readOnly = false,
  });

  final Workspace ws;
  final FileEntry entry;

  /** 同一日期文件夹中的文档（按时间升序），用于上一篇、下一篇 */
  final List<FileEntry> siblings;
  final bool readOnly;

  @override
  State<MarkdownReaderPage> createState() => _MarkdownReaderPageState();
}

class _MarkdownReaderPageState extends State<MarkdownReaderPage> {
  final _scroll = AutoScrollController();
  String? _text;
  String _error = '';
  Timer? _saveTimer;

  /** 排版结果按正文与深浅色缓存，避免每次重绘都重新解析 */
  List<Widget> _widgets = const [];
  List<Toc> _toc = const [];
  Object? _builtFor;
  bool _restoringOffset = false;
  HostScope? _scope;
  double _lastKnownOffset = 0;

  /** 阅读进度（0–1） */
  final _progress = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _scope = context.read<AppState>().scope;
    _scroll.addListener(_onScroll);
    _open();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    final scope = _scope;
    if (scope != null && _text != null) {
      unawaited(
        scope.sessions.db.saveOffset(
          scope.host.id,
          widget.ws.id,
          widget.entry.path,
          _lastKnownOffset,
        ),
      );
    }
    _scroll.dispose();
    _progress.dispose();
    super.dispose();
  }

  /**
   * _open：读取源文件并回到上次阅读的位置
   */
  Future<void> _open() async {
    final scope = context.read<AppState>().scope!;
    setState(() => _error = '');
    try {
      final r = await readWsFile(scope, widget.ws.id, widget.entry.path);
      final offset = await scope.sessions.db.offset(
        scope.host.id,
        widget.ws.id,
        widget.entry.path,
      );
      if (!mounted) return;
      _lastKnownOffset = offset;
      setState(() => _text = utf8.decode(r.bytes, allowMalformed: true));
      if (offset > 0) {
        _restoringOffset = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _restoreOffset(offset);
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _restoreOffset(double offset) async {
    var previousExtent = -1.0;
    var stableFrames = 0;
    for (var attempt = 0; attempt < 30; attempt++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) break;
      final position = _scroll.position;
      final target = offset.clamp(0.0, position.maxScrollExtent);
      if ((position.pixels - target).abs() > 1) _scroll.jumpTo(target);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) break;
      final extent = _scroll.position.maxScrollExtent;
      stableFrames = extent <= previousExtent + 1 ? stableFrames + 1 : 0;
      previousExtent = extent;
      if (_scroll.offset >= offset - 1 || stableFrames >= 3) break;
    }
    if (!mounted) return;
    _restoringOffset = false;
    if (_scroll.hasClients) _onScroll();
  }

  /** _onScroll：更新进度，滚动停下后保存阅读位置 */
  void _onScroll() {
    if (_restoringOffset) return;
    if (_scroll.hasClients) _lastKnownOffset = _scroll.offset;
    if (_scroll.hasClients && _scroll.position.maxScrollExtent > 0) {
      _progress.value = (_scroll.offset / _scroll.position.maxScrollExtent)
          .clamp(0, 1);
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      final scope = _scope;
      if (scope != null)
        scope.sessions.db.saveOffset(
          scope.host.id,
          widget.ws.id,
          widget.entry.path,
          _lastKnownOffset,
        );
    });
  }

  /** _page：按屏翻页，保留一行左右的重叠，避免漏读 */
  void _page(int dir) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final target = (pos.pixels + dir * (pos.viewportDimension - 48)).clamp(
      0.0,
      pos.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  /** _currentHeading：屏幕顶部所在的章节（最后一个已经滚过顶部的标题） */
  int _currentHeading() {
    var cur = -1;
    for (var i = 0; i < _toc.length; i++) {
      final tag = _scroll.tagMap[_toc[i].widgetIndex];
      final box = tag?.context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) {
        // 没有构建的标题：在已知标题之前的都算已读过
        if (cur >= 0 && _toc[i].widgetIndex < _toc[cur].widgetIndex) cur = i;
        continue;
      }
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= kToolbarHeight + MediaQuery.paddingOf(context).top + 40)
        cur = i;
    }
    return cur;
  }

  /** _outline：大纲目录，点标题跳过去 */
  Future<void> _outline() async {
    if (_toc.isEmpty) {
      toast(context, pdTr('这篇文档没有标题'));
      return;
    }
    final cur = _currentHeading();
    final c = context.pd;
    final minLevel = _toc.map(_level).reduce((a, b) => a < b ? a : b);
    final i = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: [
                    Text(
                      pdTr('目录'),
                      style: TextStyle(
                        fontSize: PdFont.listTitle,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      pdTr('ZX0XZ 节', [_toc.length]),
                      style: TextStyle(fontSize: PdFont.time, color: c.text3),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _toc.length,
                  itemBuilder: (_, k) {
                    final on = k == cur;
                    final lv = _level(_toc[k]) - minLevel;
                    return InkWell(
                      onTap: () => Navigator.pop(ctx, k),
                      child: Container(
                        padding: EdgeInsets.fromLTRB(
                          20.0 + lv * 16,
                          11,
                          20,
                          11,
                        ),
                        color: on ? c.accentSoft : null,
                        child: Text(
                          _tocTitle(_toc[k]),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: lv == 0 ? PdFont.item : PdFont.summary,
                            fontWeight: lv == 0
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: on ? c.accent : (lv == 0 ? c.text : c.text2),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (i != null)
      await _scroll.scrollToIndex(
        _toc[i].widgetIndex,
        preferPosition: AutoScrollPosition.begin,
        duration: const Duration(milliseconds: 320),
      );
  }

  /** _level：标题层级 1–6 */
  static int _level(Toc t) =>
      int.tryParse(t.node.headingConfig.tag.substring(1)) ?? 1;

  /** _tocTitle：标题文字 */
  static String _tocTitle(Toc t) => t.node.childrenSpan.toPlainText().trim();

  /** _build：排版，正文或深浅色变化时重新生成 */
  void _build(BuildContext context, String text) {
    final key = (
      text,
      Theme.of(context).brightness,
      context.read<AppSettings>().markdownFont,
    );
    if (key == _builtFor) return;
    _builtFor = key;
    final occ = <String, int>{};
    final config = MdText.config(context, fontSize: 16).copy(
      configs: [
        ImgConfig(
          builder: (url, attrs) {
            final idx = occ[url] ?? 0;
            occ[url] = idx + 1;
            return PdMdImage(
              ws: widget.ws,
              docPath: widget.entry.path,
              dir: _dir,
              url: url,
              alt: attrs['alt'] ?? '',
              defaultAlign: attrs['align'] ?? 'left',
              occIndex: idx,
            );
          },
        ),
      ],
    );
    var toc = <Toc>[];
    final normalized = prepareMarkdownMath(text);
    final widgets = MarkdownGenerator(
      linesMargin: const EdgeInsets.symmetric(vertical: 4),
      blockSyntaxList: [HtmlImgBlockSyntax()],
      inlineSyntaxList: [LatexSyntax(), HtmlImgSyntax()],
      generators: [latexGenerator, ...MdText.generators(context, fontSize: 16)],
    ).buildWidgets(normalized, config: config, onTocList: (l) => toc = l);
    _widgets = [
      for (var i = 0; i < widgets.length; i++)
        AutoScrollTag(
          key: ValueKey(i),
          controller: _scroll,
          index: i,
          child: widgets[i],
        ),
    ];
    _toc = toc;
  }

  /** _dir：文档所在目录（相对工作区根） */
  String get _dir => widget.entry.path.contains('/')
      ? widget.entry.path.substring(0, widget.entry.path.lastIndexOf('/'))
      : '';

  /** _menu：右上角菜单 */
  Future<void> _menu() async {
    final items = <(SheetAction, Future<void> Function())>[
      (SheetAction(pdTr('刷新'), icon: LucideIcons.refreshCw300), _open),
      (
        SheetAction(
          widget.readOnly ? pdTr('以纯文本查看源文件') : pdTr('查看或编辑源文件'),
          icon: LucideIcons.fileCode300,
        ),
        () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => TextViewerPage(
                ws: widget.ws,
                path: widget.entry.path,
                readOnly: widget.readOnly,
              ),
            ),
          );
          if (mounted) await _open();
        },
      ),
      (SheetAction(pdTr('分享'), icon: LucideIcons.share2300), _share),
      if (!isPhoneWs(widget.ws.id))
        (SheetAction(pdTr('发给会话'), icon: LucideIcons.send300), _sendToSession),
    ];
    final i = await actionSheet(context, [for (final x in items) x.$1]);
    if (i != null && mounted) await items[i].$2();
  }

  /** _share：下载到缓存后交给系统分享 */
  Future<void> _share() async {
    final app = context.read<AppState>();
    final scope = app.scope!;
    try {
      final f = await fetchWsFile(
        scope,
        widget.ws.id,
        widget.entry.path,
        cacheFileFor(app, widget.ws.id, widget.entry.path),
      );
      await shareFile(f.file.path, title: widget.entry.name);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    }
  }

  /** _sendToSession：把文件路径带到同一工作区的 Agent 会话 */
  Future<void> _sendToSession() async {
    final scope = context.read<AppState>().scope!;
    final sessions = scope.sessions.sessions
        .where((s) => s.isAgent && s.workspaceId == widget.ws.id)
        .toList();
    if (sessions.isEmpty) {
      toast(context, pdTr('这个工作区还没有 Agent 会话'));
      return;
    }
    final k = await actionSheet(context, [
      for (final s in sessions) SheetAction(sessionTitle(s)),
    ], title: pdTr('发给哪个会话'));
    if (k != null && mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ChatPage(
            sessionId: sessions[k].id,
            draft: pdTr('请查看工作区文件 `ZX0XZ` ', [widget.entry.path]),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppSettings>().markdownFont;
    final c = context.pd;
    final nav = ReaderNav.of(widget.entry, widget.siblings);
    final text = _text;
    Widget body;
    if (_error.isNotEmpty) {
      body = EmptyHint(
        icon: LucideIcons.fileX300,
        text: _error,
        action: pdTr('重试'),
        onAction: _open,
      );
    } else if (text == null) {
      body = Center(
        child: SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(strokeWidth: 2.5, color: c.accent),
        ),
      );
    } else {
      _build(context, text);
      body = Stack(
        children: [
          Container(
            color: c.card,
            child: SelectionArea(
              child: ListView.builder(
                key: const ValueKey('md-reader'),
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 96),
                itemCount: _widgets.length,
                itemBuilder: (_, i) => _widgets[i],
              ),
            ),
          ),
          // 阅读进度
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: ValueListenableBuilder<double>(
              valueListenable: _progress,
              builder: (_, v, _) => Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: v,
                  child: Container(height: 2, color: c.accent),
                ),
              ),
            ),
          ),
          // 翻页
          Positioned(
            right: 14,
            bottom: 16,
            child: Column(
              children: [
                ValueListenableBuilder<double>(
                  valueListenable: _progress,
                  builder: (_, v, _) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      '${(v * 100).round()}%',
                      style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                    ),
                  ),
                ),
                _PageButton(
                  icon: LucideIcons.chevronUp300,
                  tooltip: pdTr('上一页'),
                  onTap: () => _page(-1),
                ),
                const SizedBox(height: 10),
                _PageButton(
                  icon: LucideIcons.chevronDown300,
                  tooltip: pdTr('下一页'),
                  onTap: () => _page(1),
                ),
              ],
            ),
          ),
        ],
      );
    }
    return Scaffold(
      appBar: PdBar(
        title: widget.entry.name,
        actions: [
          DocumentTools(ws: widget.ws, path: widget.entry.path),
          DocumentTools(ws: widget.ws, path: widget.entry.path, chat: true),
          DocumentNotesButton(
            ws: widget.ws,
            path: widget.entry.path,
            currentLocation: () =>
                _scroll.hasClients ? _scroll.offset : _lastKnownOffset,
            onSelect: (offset) {
              if (_scroll.hasClients) {
                _scroll.jumpTo(
                  offset.clamp(0.0, _scroll.position.maxScrollExtent),
                );
              }
            },
          ),
          if (text != null)
            PdIconButton(
              icon: LucideIcons.listTree300,
              tooltip: pdTr('目录'),
              onTap: _outline,
            ),
          PdIconButton(
            icon: LucideIcons.ellipsis300,
            tooltip: pdTr('更多'),
            onTap: text == null ? null : _menu,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(child: body),
          if (nav.prev != null || nav.next != null)
            ReaderNavBar(
              nav: nav,
              onGo: (e) => openDocument(
                context,
                ws: widget.ws,
                entry: e,
                siblings: widget.siblings,
                readOnly: widget.readOnly,
                replace: true,
              ),
            ),
        ],
      ),
    );
  }
}

/** _PageButton：悬浮的翻页按钮，半透明磨砂底 */
class _PageButton extends StatelessWidget {
  const _PageButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Semantics(
      button: true,
      label: tooltip,
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Material(
            color: c.bar.withValues(alpha: 0.72),
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Icon(icon, size: 22, color: c.text2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
