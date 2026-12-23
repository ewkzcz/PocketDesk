/**
 * Markdown 阅读：在手机上直接排版显示，支持表格、任务列表、代码高亮、数学公式与工作区内的图片；
 * 大纲目录快速跳转、按屏翻页、显示阅读进度；跟随深浅色主题，记住阅读位置；在日期文件夹内可切换上一篇、下一篇；
 * 菜单支持刷新、查看或编辑源文件、分享、发给会话。
 */
library;

import '../../l10n/app_locale.dart';
import 'document_assist.dart';
import 'document_chat.dart';
import 'document_tools.dart';
import 'document_notes.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown_widget/markdown_widget.dart';
import 'package:provider/provider.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

import '../../core/app_state.dart';
import '../../core/settings.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
import '../chat/markdown.dart';
import '../chat/md_image.dart';
import '../file_kinds.dart';
import '../pages/chat_page.dart';
import '../pages/annotation_settings_page.dart';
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
  final GlobalKey<SelectionAreaState> _selectionKey = GlobalKey<SelectionAreaState>();
  String? _text;
  String _error = '';
  Timer? _saveTimer;

  /** 排版结果按正文与深浅色缓存，避免每次重绘都重新解析 */
  List<Widget> _widgets = const [];
  List<String> _blockTexts = const [];
  List<Toc> _toc = const [];
  Object? _builtFor;
  bool _restoringOffset = false;
  HostScope? _scope;
  double _lastKnownOffset = 0;
  List<FileEntry> _siblings = const [];
  DocumentAnnotationController? _anno;
  Timer? _dwellTimer;
  String _lastDwellScope = '';
  bool _floatOutlineOpen = false;
  bool _topLevelOpen = false;
  bool _quickAiOpen = false;
  String _quickAiQuote = '';
  bool _annoOpen = false;
  String _annoActive = '';
  String _annoItemsSig = '';
  Set<String> _matchedAnchorKeys = const {};
  StreamSubscription<PdEvent>? _annoSub;
  String _selectedText = '';

  /** 阅读进度（0–1） */
  final _progress = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _scope = context.read<AppState>().scope;
    _siblings = widget.siblings;
    if (_scope != null && !isPhoneWs(widget.ws.id)) {
      _anno = DocumentAnnotationController(
        api: _scope!.conn.api,
        ws: widget.ws,
        path: widget.entry.path,
      )..config = context.read<AppSettings>().annotationConfig;
      _anno!.addListener(_onAnnoChanged);
      _annoSub = _scope!.conn.events.listen((e) {
        if (e.type == 'doc.annotations') {
          final d = Json.map(e.data);
          if (Json.str(d['workspaceId']) == widget.ws.id && Json.str(d['path']) == widget.entry.path) {
            unawaited(_anno?.refreshFromServer());
          }
        }
      });
    }
    _scroll.addListener(_onScroll);
    _open();
    if (_siblings.isEmpty && !isPhoneWs(widget.ws.id)) {
      unawaited(_loadSiblings());
    }
  }

  Future<void> _loadSiblings() async {
    final scope = _scope;
    if (scope == null) return;
    try {
      final res = await scope.conn.api.list(widget.ws.id, _dir);
      if (!mounted) return;
      final docs = res.entries
          .where(
            (e) =>
                !e.isDir &&
                const {
                  ViewKind.markdown,
                  ViewKind.pdf,
                }.contains(viewKindOf(e.name)),
          )
          .toList();
      if (docs.length > 1) {
        setState(() => _siblings = docs);
      }
    } catch (_) {}
  }

  void _onAnnoChanged() {
    if (!mounted) return;
    final anno = _anno;
    if (anno == null) return;
    final sig = '${anno.showDots}|${anno.items.map((e) => '${e.id}@${e.anchorText}@${e.answer.isNotEmpty}').join('|')}';
    if (sig != _annoItemsSig) {
      _annoItemsSig = sig;
      setState(() {});
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _dwellTimer?.cancel();
    _annoSub?.cancel();
    _anno?.dispose();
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
    final scope = context.read<AppState>().scope;
    setState(() => _error = '');
    try {
      final r = await readWsFile(scope, widget.ws.id, widget.entry.path);
      final offset = scope == null
          ? 0.0
          : await scope.sessions.db.offset(
              scope.host.id,
              widget.ws.id,
              widget.entry.path,
            );
      if (!mounted) return;
      _lastKnownOffset = offset;
      setState(() => _text = utf8.decode(r.bytes, allowMalformed: true));
      await _syncAnnotationConfig();
      if (!mounted) return;
      final autoOn = context.read<AppSettings>().autoAnnotation;
      unawaited(
        _anno?.sync(
          extractIfNeeded: autoOn,
          sourceText: _text,
          isLong: (_text?.length ?? 0) > DocumentAnnotationController.longDocThresholdChars,
          visibleWindowsBuilder: _visibleWindows,
        ),
      );
      _resetDwellTimer();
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

  /// _syncAnnotationConfig：从电脑端读取 AI 增强阅读设置并缓存到本地；电脑不可达时使用本地缓存
  Future<void> _syncAnnotationConfig() async {
    final anno = _anno;
    if (anno == null) return;
    final scope = _scope;
    final settings = context.read<AppSettings>();
    anno.config = settings.annotationConfig;
    if (scope == null || isPhoneWs(widget.ws.id)) return;
    try {
      final remote = await loadDocumentAnnotationConfig(scope.conn.api);
      if (mounted) {
        context.read<AppSettings>().annotationConfig = remote;
      }
      anno.config = remote;
    } catch (_) {}
  }

  /// _openAnnotationSettings：打开独立的 AI 增强阅读设置页面
  Future<void> _openAnnotationSettings() async {
    final scope = _scope;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AnnotationSettingsPage(api: scope?.conn.api)),
    );
    if (!mounted) return;
    await _syncAnnotationConfig();
    if (!mounted) return;
    final autoOn = context.read<AppSettings>().autoAnnotation;
    unawaited(
      _anno?.sync(
        extractIfNeeded: autoOn,
        allowStaleRegenerate: true,
        sourceText: _text,
        isLong: (_text?.length ?? 0) > DocumentAnnotationController.longDocThresholdChars,
        visibleWindowsBuilder: _visibleWindows,
      ),
    );
    if (autoOn) {
      _anno?.scheduleAutoVisible(
        context,
        delay: const Duration(milliseconds: 300),
        visibleWindows: _visibleWindows,
        sourceText: () => _text,
      );
    }
  }

  /// _openAnnotationList：打开 AI 增强阅读完整列表页
  Future<void> _openAnnotationList() async {
    final anno = _anno;
    if (anno == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DocAnnotationListPage(
          controller: anno,
          sourceText: _text,
          onExtractVisible: () => unawaited(_extractVisible()),
        ),
      ),
    );
  }

  /// _visibleWindows：提取当前视口内可见段落，拆分为最多 5 个并发增强窗口
  List<String> _visibleWindows() {
    if (_blockTexts.isEmpty) {
      final raw = _text ?? '';
      if (raw.trim().isEmpty) return const [];
      final slice = raw.length > 10000 ? raw.substring(0, 10000) : raw;
      return DocumentAnnotationController.buildVisibleWindows(slice);
    }
    final topEdge = kToolbarHeight + MediaQuery.paddingOf(context).top;
    final bottomEdge = MediaQuery.sizeOf(context).height;
    final visibleIdx = <int>[];
    for (final entry in _scroll.tagMap.entries) {
      final box = entry.value.context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final dy = box.localToGlobal(Offset.zero).dy;
      if (dy + box.size.height >= topEdge && dy <= bottomEdge) {
        visibleIdx.add(entry.key);
      }
    }
    visibleIdx.sort();
    List<String> segments;
    if (visibleIdx.isNotEmpty) {
      final start = math.max(0, visibleIdx.first - 1);
      final end = math.min(_blockTexts.length, visibleIdx.last + 2);
      segments = [
        for (var i = start; i < end; i++)
          if (_blockTexts[i].trim().isNotEmpty) _blockTexts[i].trim(),
      ];
    } else {
      final first = _firstVisibleBlockIndex();
      final start = first >= 0 ? math.max(0, first - 1) : 0;
      final end = math.min(_blockTexts.length, start + 18);
      segments = [
        for (var i = start; i < end; i++)
          if (_blockTexts[i].trim().isNotEmpty) _blockTexts[i].trim(),
      ];
    }
    return DocumentAnnotationController.buildVisibleWindows('', segments: segments);
  }

  Future<void> _extractVisible() async {
    final anno = _anno;
    if (anno == null) return;
    final wins = _visibleWindows();
    await anno.extractVisible(context, windows: wins, sourceText: _text);
    if (mounted && anno.items.isNotEmpty) {
      setState(() => _annoActive = anno.items.last.id);
    }
  }

  /// _onAnnoDotTap：点光点打开 AI 增强阅读悬浮窗口；第一次显示问题，再点生成解答
  void _onAnnoDotTap(String id) {
    final anno = _anno;
    if (anno == null) return;
    final item = anno.items.where((x) => x.id == id).firstOrNull;
    if (item == null) return;
    setState(() {
      _annoOpen = true;
      _annoActive = id;
    });
    unawaited(anno.tapDot(context, item, sourceText: _text));
  }

  void _selectAnno(String id) {
    final anno = _anno;
    if (anno == null) return;
    final item = anno.items.where((x) => x.id == id).firstOrNull;
    if (item == null) return;
    setState(() => _annoActive = id);
    anno.openItem(id);
    final idx = _blockIndexForAnchor(item.anchorText);
    if (_scroll.hasClients) {
      unawaited(_scroll.scrollToIndex(idx, preferPosition: AutoScrollPosition.begin, duration: const Duration(milliseconds: 1)));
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
      if (scope != null) {
        scope.sessions.db.saveOffset(
          scope.host.id,
          widget.ws.id,
          widget.entry.path,
          _lastKnownOffset,
        );
      }
    });
    _resetDwellTimer();
    _anno?.scheduleAutoVisible(
      context,
      visibleWindows: _visibleWindows,
      sourceText: () => _text,
    );
  }

  void _resetDwellTimer() {
    _dwellTimer?.cancel();
    if (_anno == null || _text == null) return;
    _dwellTimer = Timer(const Duration(seconds: 60), () {
      if (!mounted || !context.read<AppSettings>().autoAnnotation) return;
      final idx = _firstVisibleBlockIndex();
      if (idx < 0 || idx >= _blockTexts.length) return;
      final ctxText = _contextAround(idx);
      if (ctxText.anchor.isEmpty || ctxText.anchor == _lastDwellScope) return;
      _lastDwellScope = ctxText.anchor;
      unawaited(
        _anno!.triggerContext(
          context,
          anchorText: ctxText.anchor,
          before: ctxText.before,
          after: ctxText.after,
          sourceText: _text,
        ),
      );
    });
  }

  int _firstVisibleBlockIndex() {
    final topEdge = kToolbarHeight + MediaQuery.paddingOf(context).top;
    int best = -1;
    double bestTop = double.infinity;
    for (final entry in _scroll.tagMap.entries) {
      final box = entry.value.context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final dy = box.localToGlobal(Offset.zero).dy;
      if (dy + box.size.height >= topEdge + 12 && dy < bestTop) {
        bestTop = dy;
        best = entry.key;
      }
    }
    return best;
  }

  ({String anchor, String before, String after}) _contextAround(int idx) {
    if (idx < 0 || idx >= _blockTexts.length) {
      return (anchor: '', before: '', after: '');
    }
    final anchor = _blockTexts[idx].trim();
    final before = _blockTexts
        .sublist(math.max(0, idx - 3), idx)
        .where((s) => s.trim().isNotEmpty)
        .join('\n');
    final after = _blockTexts
        .sublist(idx + 1, math.min(_blockTexts.length, idx + 4))
        .where((s) => s.trim().isNotEmpty)
        .join('\n');
    return (anchor: anchor, before: before, after: after);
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
      if (top <= kToolbarHeight + MediaQuery.paddingOf(context).top + 40) {
        cur = i;
      }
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
    if (i != null) {
      await _scroll.scrollToIndex(
        _toc[i].widgetIndex,
        preferPosition: AutoScrollPosition.begin,
        duration: const Duration(milliseconds: 1),
      );
      if (mounted) _onScroll();
    }
  }

  /** _level：标题层级 1–6 */
  static int _level(Toc t) =>
      int.tryParse(t.node.headingConfig.tag.substring(1)) ?? 1;

  /** _tocTitle：标题文字 */
  static String _tocTitle(Toc t) => t.node.childrenSpan.toPlainText().trim();

  /** _build：排版，正文或深浅色变化（或 AI 增强阅读词条/显隐状态变化）时重新生成 */
  void _build(BuildContext context, String text) {
    final anno = _anno;
    final showDots = anno?.showDots ?? true;
    final anchorsSig = anno == null
        ? ''
        : '$showDots|${anno.items.map((e) => '${e.id}@${e.anchorText}@${e.answer.isNotEmpty}').join('|')}';
    final key = (
      text,
      Theme.of(context).brightness,
      context.read<AppSettings>().markdownFont,
      anchorsSig,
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
    final blockTexts = <String>[];
    final normalized = prepareMarkdownMath(text);
    final anchorMap = <String, String>{};
    if (anno != null) {
      for (final item in anno.items) {
        final k = _norm(item.anchorText);
        if (k.isNotEmpty) anchorMap.putIfAbsent(k, () => item.id);
      }
    }
    final matchedKeys = <String>{};
    final hasAnchors = anchorMap.isNotEmpty && showDots;
    final widgets = MarkdownGenerator(
      linesMargin: const EdgeInsets.symmetric(vertical: 4),
      blockSyntaxList: [HtmlImgBlockSyntax()],
      inlineSyntaxList: [
        LatexSyntax(),
        HtmlImgSyntax(),
        if (hasAnchors) AnnoAnchorSyntax(Map<String, String>.from(anchorMap), (_, k) => matchedKeys.add(k)),
      ],
      generators: [
        latexGenerator,
        ...MdText.generators(context, fontSize: 16),
        if (hasAnchors) annoAnchorGenerator(onTap: _onAnnoDotTap),
      ],
      onNodeAccepted: (node, index) {
        while (blockTexts.length <= index) {
          blockTexts.add('');
        }
        blockTexts[index] = node.build().toPlainText().trim();
      },
    ).buildWidgets(normalized, config: config, onTocList: (l) => toc = l);
    _matchedAnchorKeys = matchedKeys;
    _blockTexts = blockTexts;
    _widgets = [
      for (var i = 0; i < widgets.length; i++)
        AutoScrollTag(
          key: ValueKey(i),
          controller: _scroll,
          index: i,
          child: _buildBlockWidget(i, widgets[i]),
        ),
    ];
    _toc = toc;
  }

  static String _norm(String s) =>
      s.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

  int _blockIndexForAnchor(String anchorText) {
    final target = _norm(anchorText);
    if (target.isEmpty || _blockTexts.isEmpty) return 0;
    final short = target.substring(0, math.min(24, target.length));
    for (var i = 0; i < _blockTexts.length; i++) {
      final bt = _norm(_blockTexts[i]);
      if (bt.isNotEmpty && (bt.contains(target) || target.contains(bt))) {
        return i;
      }
    }
    if (short.length >= 4) {
      for (var i = 0; i < _blockTexts.length; i++) {
        if (_norm(_blockTexts[i]).contains(short)) return i;
      }
    }
    return 0;
  }

  Future<void> _showBlockMenu(int idx, String blockText) async {
    final aiEnabled = context.read<AppSettings>().doubleTapAnnotation;
    final items = <(SheetAction, Future<void> Function())>[
      if (aiEnabled && blockText.isNotEmpty)
        (
          SheetAction(pdTr('AI 解读'), icon: LucideIcons.sparkles300),
          () => _triggerContextAt(_contextAround(idx)),
        ),
      if (blockText.isNotEmpty)
        (
          SheetAction(pdTr('问 AI'), icon: LucideIcons.messagesSquare300),
          () async => setState(() {
            _quickAiQuote = blockText;
            _quickAiOpen = true;
          }),
        ),
      if (blockText.isNotEmpty)
        (
          SheetAction(pdTr('复制'), icon: LucideIcons.copy300),
          () async {
            await Clipboard.setData(ClipboardData(text: blockText));
            if (mounted) toast(context, pdTr('已复制'));
          },
        ),
      (
        SheetAction(pdTr('全选'), icon: LucideIcons.textSelect300),
        () async => _selectionKey.currentState?.selectableRegion.selectAll(),
      ),
    ];
    final i = await actionSheet(context, [for (final x in items) x.$1]);
    if (!mounted || i == null) return;
    await items[i].$2();
  }

  Widget _buildBlockWidget(int idx, Widget child) {
    final anno = _anno;
    if (anno == null) return child;
    final blockText = idx < _blockTexts.length ? _blockTexts[idx] : '';
    final normBlock = _norm(blockText);
    final fallback = <DocAnnotationItem>[];
    if (anno.showDots) {
      // 跳过已被较长行内光点覆盖的子串词条，防止同一处出现左右两个光点
      final inlineCovered = [
        for (final mk in _matchedAnchorKeys)
          if (normBlock.contains(mk)) mk,
      ];
      for (final item in anno.items) {
        final normItem = _norm(item.anchorText);
        if (normItem.isEmpty || _matchedAnchorKeys.contains(normItem)) continue;
        if (inlineCovered.any((mk) => mk.contains(normItem) || normItem.contains(mk))) continue;
        if (_anchorBlockIndex(item.anchorText) != idx) continue;
        if (fallback.any((f) {
          final nf = _norm(f.anchorText);
          return nf.contains(normItem) || normItem.contains(nf);
        })) {
          continue;
        }
        fallback.add(item);
      }
    }

    final Widget content = GestureDetector(
      behavior: HitTestBehavior.translucent,
      // 仅保留电脑端鼠标右键菜单；手机端长按留给原生文本划选与复制/粘贴栏，避免遮挡自由选区操作
      onSecondaryTapUp: blockText.isNotEmpty ? (_) => unawaited(_showBlockMenu(idx, blockText)) : null,
      child: child,
    );

    if (fallback.isEmpty) return content;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        content,
        for (var i = 0; i < fallback.length; i++)
          Positioned(
            right: 0,
            top: -2.0 - i * 22,
            child: GlowingAnnoDot(
              answered: fallback[i].answer.isNotEmpty,
              open: (anno.stages[fallback[i].id] ?? 0) > 0,
              busy: anno.busyKeys.contains(fallback[i].id),
              onTap: () => _onAnnoDotTap(fallback[i].id),
            ),
          ),
      ],
    );
  }

  /// _anchorBlockIndex：词条在排版里的段落下标（找不到时返回 -1，避免全部落到第一段）
  int _anchorBlockIndex(String anchorText) {
    final target = _norm(anchorText);
    if (target.isEmpty || _blockTexts.isEmpty) return -1;
    final short = target.substring(0, math.min(24, target.length));
    for (var i = 0; i < _blockTexts.length; i++) {
      final bt = _norm(_blockTexts[i]);
      if (bt.isNotEmpty && (bt.contains(target) || target.contains(bt))) return i;
    }
    if (short.length >= 4) {
      for (var i = 0; i < _blockTexts.length; i++) {
        if (_norm(_blockTexts[i]).contains(short)) return i;
      }
    }
    return -1;
  }

  /// _triggerContextAt：长按或右键选择解读后生成定点解读，并在悬浮窗口中展示
  Future<void> _triggerContextAt(({String anchor, String before, String after}) ctxData) async {
    final anno = _anno;
    if (anno == null || !mounted) return;
    setState(() => _annoOpen = true);
    await anno.triggerContext(
      context,
      anchorText: ctxData.anchor,
      before: ctxData.before,
      after: ctxData.after,
      sourceText: _text,
    );
    if (!mounted) return;
    final hit = anno.items.where((x) => _norm(x.anchorText) == _norm(ctxData.anchor)).firstOrNull;
    if (hit != null && mounted) {
      setState(() {
        _annoOpen = true;
        _annoActive = hit.id;
      });
    }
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
    final scope = app.scope;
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
    final c = context.pd;
    final nav = ReaderNav.of(widget.entry, _siblings);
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
      final minLv = _toc.isEmpty
          ? 1
          : _toc.map(_level).reduce((a, b) => a < b ? a : b);
      final curHeading = _floatOutlineOpen ? _currentHeading() : -1;
      body = Stack(
        children: [
          Container(
            color: c.card,
            child: SelectionArea(
              key: _selectionKey,
              onSelectionChanged: (sel) => _selectedText = sel?.plainText ?? '',
              contextMenuBuilder: (ctx, selectableRegionState) {
                final items = List<ContextMenuButtonItem>.from(selectableRegionState.contextMenuButtonItems);
                final q = _selectedText.trim();
                if (_anno != null && q.isNotEmpty && context.read<AppSettings>().doubleTapAnnotation) {
                  items.insert(
                    0,
                    ContextMenuButtonItem(
                      label: pdTr('AI 解读'),
                      onPressed: () {
                        ContextMenuController.removeAny();
                        selectableRegionState.hideToolbar();
                        unawaited(_triggerContextAt((anchor: q.length > 360 ? q.substring(0, 360) : q, before: '', after: '')));
                      },
                    ),
                  );
                }
                return AdaptiveTextSelectionToolbar.buttonItems(
                  anchors: selectableRegionState.contextMenuAnchors,
                  buttonItems: items,
                );
              },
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
          // 右侧悬浮大纲按钮（可拖拽 + 靠边自动隐藏）
          if (_toc.isNotEmpty)
            FloatingEdgeFab(
              icon: LucideIcons.listTree300,
              tooltip: pdTr('大纲目录'),
              defaultRight: true,
              defaultTopFraction: 0.56,
              active: _floatOutlineOpen,
              onTap: () => setState(() {
                final next = !_floatOutlineOpen;
                _floatOutlineOpen = next;
                if (next) {
                  _topLevelOpen = false;
                  _quickAiOpen = false;
                  _annoOpen = false;
                }
              }),
            ),
          if (_floatOutlineOpen && _toc.isNotEmpty)
            FloatingDismissBarrier(onTap: () => setState(() => _floatOutlineOpen = false)),
          if (_floatOutlineOpen && _toc.isNotEmpty)
            FloatingOutlineOverlay(
              onClose: () => setState(() => _floatOutlineOpen = false),
              entries: [
                for (var k = 0; k < _toc.length; k++)
                  FloatingOutlineEntry(
                    title: _tocTitle(_toc[k]),
                    level: _level(_toc[k]) - minLv,
                    active: k == curHeading,
                    onTap: () {
                      setState(() => _floatOutlineOpen = false);
                      unawaited(
                        _scroll.scrollToIndex(
                          _toc[k].widgetIndex,
                          preferPosition: AutoScrollPosition.begin,
                          duration: const Duration(milliseconds: 1),
                        ),
                      );
                    },
                  ),
              ],
            ),
          // 左侧悬浮最高层级标题导航按钮与浮层
          if (_toc.any((h) => _level(h) == minLv))
            FloatingEdgeFab(
              icon: LucideIcons.textAlignStart300,
              tooltip: pdTr('顶级标题'),
              defaultRight: false,
              defaultTopFraction: 0.44,
              active: _topLevelOpen,
              onTap: () => setState(() {
                final next = !_topLevelOpen;
                _topLevelOpen = next;
                if (next) {
                  _floatOutlineOpen = false;
                  _quickAiOpen = false;
                  _annoOpen = false;
                }
              }),
            ),
          if (_topLevelOpen && _toc.any((h) => _level(h) == minLv))
            FloatingDismissBarrier(onTap: () => setState(() => _topLevelOpen = false)),
          if (_topLevelOpen && _toc.any((h) => _level(h) == minLv))
            FloatingOutlineOverlay(
              alignLeft: true,
              headingText: pdTr('顶级标题'),
              headingIcon: LucideIcons.textAlignStart300,
              onClose: () => setState(() => _topLevelOpen = false),
              entries: [
                for (var k = 0; k < _toc.length; k++)
                  if (_level(_toc[k]) == minLv)
                    FloatingOutlineEntry(
                      title: _tocTitle(_toc[k]),
                      level: 0,
                      active: k == _currentHeading(),
                      onTap: () {
                        setState(() => _topLevelOpen = false);
                        unawaited(
                          _scroll.scrollToIndex(
                            _toc[k].widgetIndex,
                            preferPosition: AutoScrollPosition.begin,
                            duration: const Duration(milliseconds: 1),
                          ),
                        );
                      },
                    ),
              ],
            ),
          // 右侧悬浮 AI 增强阅读菜单按钮（点击弹窗选择显示/隐藏光点或 AI 增强阅读），点光点只弹出当前这一条
          if (_anno != null) ...[
            ListenableBuilder(
              listenable: _anno!,
              builder: (_, _) => FloatingEdgeFab(
                icon: LucideIcons.bookMarked300,
                tooltip: pdTr('AI 增强阅读'),
                defaultRight: true,
                defaultTopFraction: 0.34,
                active: _annoOpen,
                busy: _anno!.isAnyGenerating,
                onTap: () => unawaited(
                  showAnnotationQuickMenu(
                    context,
                    showDots: _anno!.showDots,
                    onToggleDots: _anno!.toggleDots,
                    onExtractVisible: () => unawaited(_extractVisible()),
                    onOpenEnhance: () => setState(() => _annoOpen = !_annoOpen),
                  ),
                ),
              ),
            ),
            if (_annoOpen)
              FloatingDismissBarrier(onTap: () => setState(() => _annoOpen = false)),
            if (_annoOpen)
              ListenableBuilder(
                listenable: _anno!,
                builder: (context, _) => FloatingAnnotationPanel(
                  items: _anno!.items,
                  activeId: _annoActive,
                  stages: _anno!.stages,
                  busyKeys: _anno!.busyKeys,
                  generatingAnchor: _anno!.generatingAnchor,
                  config: _anno!.config,
                  onClose: () => setState(() => _annoOpen = false),
                  onSelect: _selectAnno,
                  onTapQuestion: (item) => unawaited(_anno!.tapDot(context, item, sourceText: _text)),
                  onFollowUp: (item, i) => unawaited(_anno!.triggerFollowUp(context, item, i, sourceText: _text)),
                  onExtractVisible: () => unawaited(_extractVisible()),
                  onRegenerate: () => unawaited(_anno!.regenerate(context: context, sourceText: _text)),
                  onOpenSettings: () => unawaited(_openAnnotationSettings()),
                  onOpenAll: () => unawaited(_openAnnotationList()),
                  onAsk: (it, q) => unawaited(_anno!.askCustom(context, it, q, sourceText: _text)),
                ),
              ),
          ],
          // 左侧悬浮问 AI 按钮与浮窗
          if (_scope != null && !isPhoneWs(widget.ws.id))
            FloatingEdgeFab(
              icon: LucideIcons.messagesSquare300,
              tooltip: pdTr('问 AI'),
              defaultRight: false,
              defaultTopFraction: 0.68,
              active: _quickAiOpen,
              onTap: () => setState(() {
                final next = !_quickAiOpen;
                _quickAiOpen = next;
                if (next) {
                  _floatOutlineOpen = false;
                  _topLevelOpen = false;
                  _annoOpen = false;
                }
              }),
            ),
          if (_quickAiOpen && _scope != null && !isPhoneWs(widget.ws.id))
            FloatingDismissBarrier(
              onTap: () => setState(() {
                _quickAiOpen = false;
                _quickAiQuote = '';
              }),
            ),
          if (_quickAiOpen && _scope != null && !isPhoneWs(widget.ws.id))
            FloatingQuickAiWindow(
              api: _scope!.conn.api,
              ws: widget.ws,
              path: widget.entry.path,
              initialQuote: _quickAiQuote,
              onClose: () => setState(() {
                _quickAiOpen = false;
                _quickAiQuote = '';
              }),
              onOpenFull: () {
                setState(() => _quickAiOpen = false);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DocumentChatPage(
                      ws: widget.ws,
                      path: widget.entry.path,
                      api: _scope!.conn.api,
                    ),
                  ),
                );
              },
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
          if (_anno != null)
            ListenableBuilder(
              listenable: _anno!,
              builder: (_, _) => PdIconButton(
                icon: _anno!.isAnyGenerating ? LucideIcons.loader300 : LucideIcons.bookMarked300,
                tooltip: pdTr('AI 增强阅读'),
                onTap: () => unawaited(_openAnnotationList()),
              ),
            ),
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
                siblings: _siblings,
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
