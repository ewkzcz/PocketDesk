/**
 * PDF 阅读：上下连续滚动、双指缩放、夜间模式、记住阅读位置；
 * 在日期文件夹内可切换上一篇、下一篇；菜单支持刷新、分享 PDF、发给会话。
 */
library;

import '../../l10n/app_locale.dart';
import 'document_assist.dart';
import 'document_chat.dart';
import 'document_tools.dart';
import 'document_notes.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:pdfx/pdfx.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/settings.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
import '../file_kinds.dart';
import '../pages/chat_page.dart';
import '../pages/annotation_settings_page.dart';
import '../pages/session_actions.dart';
import '../share.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'fetch.dart';
import 'open_file.dart';

/** 反色矩阵（夜间模式） */
const _invert = ColorFilter.matrix([
  -1,
  0,
  0,
  0,
  255,
  0,
  -1,
  0,
  0,
  255,
  0,
  0,
  -1,
  0,
  255,
  0,
  0,
  0,
  1,
  0,
]);

/** projectPdfAnnoPoint：将 PDF 页内归一化比例坐标（左上角原点 [0,1]）经当前平移缩放矩阵投影到视口屏幕坐标 */
@visibleForTesting
Offset? projectPdfAnnoPoint(Matrix4 transform, Rect? pageRect, DocAnnoPos pos) {
  if (pageRect == null || pageRect.width <= 0 || pageRect.height <= 0) return null;
  final docPt = Offset(
    pageRect.left + pos.nx.clamp(0.0, 1.0) * pageRect.width,
    pageRect.top + pos.ny.clamp(0.0, 1.0) * pageRect.height,
  );
  return MatrixUtils.transformPoint(transform, docPt);
}

/**
 * PdfReaderPage：PDF 阅读
 */
class PdfReaderPage extends StatefulWidget {
  const PdfReaderPage({
    super.key,
    required this.ws,
    required this.entry,
    this.siblings = const [],
    this.readOnly = false,
  });

  final Workspace ws;
  final FileEntry entry;

  /** 同一日期文件夹中的同类文件（按时间升序），用于上一篇、下一篇 */
  final List<FileEntry> siblings;
  final bool readOnly;

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> {
  PdfControllerPinch? _ctrl;
  File? _file;
  String _etag = '';
  String _step = '';
  String _error = '';
  double _progress = 0;
  int _page = 1;
  int _pages = 0;
  bool _night = false;
  Timer? _saveTimer;
  Timer? _dwellTimer;
  int _lastDwellPage = -1;
  HostScope? _scope;
  List<FileEntry> _siblings = const [];
  DocumentAnnotationController? _anno;
  bool _floatOutlineOpen = false;
  bool _quickAiOpen = false;
  bool _annoOpen = false;
  String _annoActive = '';
  StreamSubscription<PdEvent>? _annoSub;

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
      _annoSub = _scope!.conn.events.listen((e) {
        if (e.type == 'doc.annotations') {
          final d = Json.map(e.data);
          if (Json.str(d['workspaceId']) == widget.ws.id && Json.str(d['path']) == widget.entry.path) {
            unawaited(_anno?.refreshFromServer());
          }
        }
      });
    }
    _night =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.dark;
    _open();
    if (_siblings.isEmpty && !isPhoneWs(widget.ws.id)) {
      unawaited(_loadSiblings());
    }
  }

  Future<void> _loadSiblings() async {
    final scope = _scope;
    if (scope == null) return;
    final dir = widget.entry.path.contains('/')
        ? widget.entry.path.substring(0, widget.entry.path.lastIndexOf('/'))
        : '';
    try {
      final res = await scope.conn.api.list(widget.ws.id, dir);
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

  @override
  void dispose() {
    _saveTimer?.cancel();
    _dwellTimer?.cancel();
    _annoSub?.cancel();
    _anno?.dispose();
    final scope = _scope;
    if (scope != null) {
      unawaited(
        scope.sessions.db.savePosition(
          scope.host.id,
          widget.ws.id,
          widget.entry.path,
          _etag,
          _page,
        ),
      );
    }
    _ctrl?.dispose();
    super.dispose();
  }

  /**
   * _open：下载 PDF 并打开，跳到上次阅读的页码
   */
  Future<void> _open({bool force = false}) async {
    final app = context.read<AppState>();
    final scope = app.scope;
    setState(() {
      _error = '';
      _progress = 0;
      _step = pdTr('正在打开…');
    });
    try {
      final f = await fetchWsFile(
        scope,
        widget.ws.id,
        widget.entry.path,
        cacheFileFor(app, widget.ws.id, widget.entry.path, sub: 'pdf'),
        force: force,
        onProgress: (got, total) {
          if (mounted && total > 0) setState(() => _progress = got / total);
        },
      );
      final file = f.file;
      final etag = f.etag;
      final page = scope == null
          ? 1
          : await scope.sessions.db.position(
              scope.host.id,
              widget.ws.id,
              widget.entry.path,
            );
      if (!mounted) return;
      _ctrl?.dispose();
      setState(() {
        _file = file;
        _etag = etag;
        _page = page;
        _ctrl = PdfControllerPinch(
          document: PdfDocument.openFile(file.path),
          initialPage: page,
        );
        _step = '';
      });
      await _syncAnnotationConfig();
      if (!mounted) return;
      unawaited(
        _anno?.sync(
          extractIfNeeded: context.read<AppSettings>().autoAnnotation,
          isLong: file.lengthSync() > 160 * 1024,
          visiblePageBuilder: () => _page,
        ),
      );
      _resetDwellTimer();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _step = '';
        });
      }
    }
  }

  /** _onPage：翻页时延迟保存阅读位置 */
  void _onPage(int p) {
    setState(() => _page = p);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      final scope = _scope;
      if (scope != null) {
        scope.sessions.db.savePosition(
          scope.host.id,
          widget.ws.id,
          widget.entry.path,
          _etag,
          p,
        );
      }
    });
    _resetDwellTimer();
    _anno?.scheduleAutoVisible(
      context,
      visiblePage: () => _page,
      totalPages: () => _pages,
    );
  }

  void _resetDwellTimer() {
    _dwellTimer?.cancel();
    if (_anno == null || _file == null) return;
    _dwellTimer = Timer(const Duration(seconds: 60), () {
      if (!mounted || !context.read<AppSettings>().autoAnnotation) return;
      if (_page == _lastDwellPage) return;
      _lastDwellPage = _page;
      unawaited(
        _anno!.triggerContext(
          context,
          anchorText: '第 $_page 页（共 ${_pages > 0 ? _pages : '?'} 页）',
          before: _page > 1 ? '上一页：第 ${_page - 1} 页' : '',
          after: _pages > _page ? '下一页：第 ${_page + 1} 页' : '',
        ),
      );
    });
  }

  /** _menu：右上角菜单 */
  Future<void> _menu() async {
    final items = <(SheetAction, Future<void> Function())>[
      (SheetAction(pdTr('刷新'), icon: LucideIcons.refreshCw300), () => _open(force: true)),
      (
        SheetAction(
          _night ? pdTr('关闭夜间模式') : pdTr('夜间模式'),
          icon: LucideIcons.moon300,
        ),
        () async => setState(() => _night = !_night),
      ),
      (
        SheetAction(pdTr('分享 PDF'), icon: LucideIcons.share2300),
        () async {
          final f = _file;
          if (f != null) await shareFile(f.path, title: widget.entry.name);
        },
      ),
      if (!isPhoneWs(widget.ws.id))
        (SheetAction(pdTr('发给会话'), icon: LucideIcons.send300), _sendToSession),
    ];
    final i = await actionSheet(context, [for (final x in items) x.$1]);
    if (i != null && mounted) await items[i].$2();
  }

  /// _syncAnnotationConfig：读取电脑端的 AI 增强阅读设置，离线时用本地缓存
  Future<void> _syncAnnotationConfig() async {
    final anno = _anno;
    if (anno == null) return;
    final scope = _scope;
    final settings = context.read<AppSettings>();
    anno.config = settings.annotationConfig;
    if (scope == null || isPhoneWs(widget.ws.id)) return;
    try {
      final remote = await loadDocumentAnnotationConfig(scope.conn.api);
      if (mounted) context.read<AppSettings>().annotationConfig = remote;
      anno.config = remote;
    } catch (_) {}
  }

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
        isLong: (_file?.lengthSync() ?? 0) > 160 * 1024,
        visiblePageBuilder: () => _page,
      ),
    );
    if (autoOn) {
      _anno?.scheduleAutoVisible(
        context,
        delay: const Duration(milliseconds: 300),
        visiblePage: () => _page,
        totalPages: () => _pages,
      );
    }
  }

  Future<void> _extractVisiblePdf() async {
    final anno = _anno;
    if (anno == null) return;
    await anno.extractVisible(context, page: _page, totalPages: _pages);
    if (mounted && anno.items.isNotEmpty) {
      setState(() => _annoActive = anno.items.last.id);
    }
  }

  Future<void> _openAnnotationList() async {
    final anno = _anno;
    if (anno == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DocAnnotationListPage(
          controller: anno,
          onExtractVisible: () => unawaited(_extractVisiblePdf()),
        ),
      ),
    );
  }

  void _onAnnoDotTap(String id) {
    final anno = _anno;
    if (anno == null) return;
    final item = anno.items.where((x) => x.id == id).firstOrNull;
    if (item == null) return;
    setState(() {
      _annoOpen = true;
      _annoActive = id;
    });
    unawaited(anno.tapDot(context, item));
  }

  void _selectAnno(String id) {
    final anno = _anno;
    if (anno == null) return;
    final item = anno.items.where((x) => x.id == id).firstOrNull;
    if (item == null) return;
    setState(() => _annoActive = id);
    anno.openItem(id);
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
    final ctrl = _ctrl;
    Widget body;
    if (_error.isNotEmpty) {
      body = EmptyHint(
        icon: LucideIcons.fileX300,
        text: _error,
        action: pdTr('重试'),
        onAction: () => _open(),
      );
    } else if (ctrl == null || _step.isNotEmpty) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: c.accent,
                value: _progress > 0 && _progress < 1 ? _progress : null,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _step,
              style: TextStyle(fontSize: PdFont.summary, color: c.text3),
            ),
          ],
        ),
      );
    } else {
      final view = PdfViewPinch(
        controller: ctrl,
        padding: 8,
        onPageChanged: _onPage,
        onDocumentLoaded: (d) {
          setState(() => _pages = d.pagesCount);
          // PdfViewPinch 在首帧后才异步填充每页布局 Rect，分两帧触发重绘确保光点立即落位
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() {});
          });
          Future<void>.delayed(const Duration(milliseconds: 120), () {
            if (mounted) setState(() {});
          });
        },
        onDocumentError: (_) => setState(() => _error = pdTr('PDF 打开失败')),
        backgroundDecoration: BoxDecoration(
          color: _night ? Colors.white : c.page,
        ),
      );
      final pdfLayer = _night
          ? ColorFiltered(colorFilter: _invert, child: view)
          : view;
      final anno = _anno;
      body = Stack(
        children: [
          pdfLayer,
          if (anno != null)
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, box) => ListenableBuilder(
                  listenable: Listenable.merge([ctrl, ctrl.loadingState, ctrl.pageListenable, anno]),
                  builder: (context, _) {
                    if (!anno.showDots || anno.items.isEmpty) return const SizedBox.shrink();
                    final m = ctrl.value;
                    final vw = box.maxWidth;
                    final vh = box.maxHeight;
                    final totalPages = ctrl.pagesCount ?? _pages;
                    final docPlaced = <Offset>[];
                    final dots = <Widget>[];

                    for (final item in anno.items) {
                      if (item.positions.isEmpty) continue;
                      for (var pi = 0; pi < item.positions.length; pi++) {
                        final pos = item.positions[pi];
                        if (pos.page < 1 || (totalPages > 0 && pos.page > totalPages)) continue;
                        Rect? pageRect;
                        try {
                          pageRect = ctrl.getPageRect(pos.page);
                        } catch (_) {
                          pageRect = null;
                        }
                        if (pageRect == null || pageRect.width <= 0 || pageRect.height <= 0) continue;
                        var docX = pageRect.left + pos.nx.clamp(0.0, 1.0) * pageRect.width;
                        var docY = pageRect.top + pos.ny.clamp(0.0, 1.0) * pageRect.height;
                        // 在固定文档坐标系内先做确定性防重叠错开，不随滚动/视口裁剪动态跳变
                        for (var k = 0; k < 5; k++) {
                          final clash = docPlaced.any((p) => (p.dx - docX).abs() < 12 && (p.dy - docY).abs() < 12);
                          if (!clash) break;
                          if (docX + 12 <= pageRect.right - 6) {
                            docX += 12;
                          } else {
                            docY = (docY + 12).clamp(pageRect.top + 6, pageRect.bottom - 6).toDouble();
                          }
                        }
                        docPlaced.add(Offset(docX, docY));
                        final sp = MatrixUtils.transformPoint(m, Offset(docX, docY));
                        if (sp.dx < -20 || sp.dx > vw + 20 || sp.dy < -20 || sp.dy > vh + 20) {
                          continue;
                        }
                        dots.add(
                          Positioned(
                            key: ValueKey('pdf-dot:${item.id}:$pi'),
                            left: sp.dx - 12,
                            top: sp.dy - 12,
                            child: GlowingAnnoDot(
                              answered: item.answer.isNotEmpty,
                              open: (anno.stages[item.id] ?? 0) > 0,
                              busy: anno.busyKeys.contains(item.id),
                              onTap: () => _onAnnoDotTap(item.id),
                            ),
                          ),
                        );
                      }
                    }

                    return Stack(clipBehavior: Clip.none, children: dots);
                  },
                ),
              ),
            ),
          if (anno != null) ...[
            ListenableBuilder(
              listenable: anno,
              builder: (_, _) => FloatingEdgeFab(
                icon: LucideIcons.bookMarked300,
                tooltip: pdTr('AI 增强阅读'),
                defaultRight: true,
                defaultTopFraction: 0.34,
                active: _annoOpen,
                busy: anno.isAnyGenerating,
                onTap: () => unawaited(
                  showAnnotationQuickMenu(
                    context,
                    showDots: anno.showDots,
                    onToggleDots: anno.toggleDots,
                    onExtractVisible: () => unawaited(_extractVisiblePdf()),
                    onOpenEnhance: () => setState(() => _annoOpen = !_annoOpen),
                  ),
                ),
              ),
            ),
            if (_annoOpen)
              FloatingDismissBarrier(onTap: () => setState(() => _annoOpen = false)),
            if (_annoOpen)
              ListenableBuilder(
                listenable: anno,
                builder: (context, _) => FloatingAnnotationPanel(
                  items: anno.items,
                  activeId: _annoActive,
                  stages: anno.stages,
                  busyKeys: anno.busyKeys,
                  generatingAnchor: anno.generatingAnchor,
                  config: anno.config,
                  onClose: () => setState(() => _annoOpen = false),
                  onSelect: _selectAnno,
                  onTapQuestion: (item) => unawaited(anno.tapDot(context, item)),
                  onFollowUp: (item, i) => unawaited(anno.triggerFollowUp(context, item, i)),
                  onExtractVisible: () => unawaited(_extractVisiblePdf()),
                  onRegenerate: () => unawaited(anno.regenerate(context: context)),
                  onOpenSettings: () => unawaited(_openAnnotationSettings()),
                  onOpenAll: () => unawaited(_openAnnotationList()),
                  onAsk: (it, q) => unawaited(anno.askCustom(context, it, q)),
                ),
              ),
          ],
          if (_pages > 1)
            FloatingEdgeFab(
              icon: LucideIcons.listTree300,
              tooltip: pdTr('页面导航'),
              defaultRight: true,
              defaultTopFraction: 0.62,
              active: _floatOutlineOpen,
              onTap: () =>
                  setState(() => _floatOutlineOpen = !_floatOutlineOpen),
            ),
          if (_floatOutlineOpen && _pages > 1)
            FloatingDismissBarrier(onTap: () => setState(() => _floatOutlineOpen = false)),
          if (_floatOutlineOpen && _pages > 1)
            FloatingOutlineOverlay(
              onClose: () => setState(() => _floatOutlineOpen = false),
              entries: [
                for (var p = 1; p <= _pages; p++)
                  FloatingOutlineEntry(
                    title: '第 $p 页',
                    level: 0,
                    active: p == _page,
                    onTap: () {
                      setState(() => _floatOutlineOpen = false);
                      _ctrl?.jumpToPage(p);
                    },
                  ),
              ],
            ),
          if (_scope != null && !isPhoneWs(widget.ws.id))
            FloatingEdgeFab(
              icon: LucideIcons.messagesSquare300,
              tooltip: pdTr('问 AI'),
              defaultRight: false,
              defaultTopFraction: 0.68,
              active: _quickAiOpen,
              onTap: () => setState(() => _quickAiOpen = !_quickAiOpen),
            ),
          if (_quickAiOpen && _scope != null && !isPhoneWs(widget.ws.id))
            FloatingDismissBarrier(onTap: () => setState(() => _quickAiOpen = false)),
          if (_quickAiOpen && _scope != null && !isPhoneWs(widget.ws.id))
            FloatingQuickAiWindow(
              api: _scope!.conn.api,
              ws: widget.ws,
              path: widget.entry.path,
              onClose: () => setState(() => _quickAiOpen = false),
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
        subtitle: _pages > 0 ? '$_page / $_pages' : '',
        actions: [
          DocumentTools(ws: widget.ws, path: widget.entry.path),
          DocumentTools(ws: widget.ws, path: widget.entry.path, chat: true),
          if (_anno != null)
            PdIconButton(
              icon: LucideIcons.bookMarked300,
              tooltip: pdTr('AI 增强阅读'),
              onTap: () => unawaited(_openAnnotationList()),
            ),
          DocumentNotesButton(
            ws: widget.ws,
            path: widget.entry.path,
            currentLocation: () => _page.toDouble(),
            onSelect: (page) {
              final target = page.round().clamp(1, _pages > 0 ? _pages : 1);
              _ctrl?.jumpToPage(target);
            },
          ),
          PdIconButton(
            icon: LucideIcons.ellipsis300,
            tooltip: pdTr('更多'),
            onTap: _file == null ? null : _menu,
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

/** ReaderNav：同目录中的上一篇、下一篇 */
class ReaderNav {
  const ReaderNav(this.prev, this.next);

  final FileEntry? prev;
  final FileEntry? next;

  static ReaderNav of(FileEntry entry, List<FileEntry> siblings) {
    final i = siblings.indexWhere((e) => e.path == entry.path);
    if (i < 0) return const ReaderNav(null, null);
    return ReaderNav(
      i > 0 ? siblings[i - 1] : null,
      i + 1 < siblings.length ? siblings[i + 1] : null,
    );
  }
}

/** ReaderNavBar：阅读器底部的上一篇、下一篇，也可左右滑动切换 */
class ReaderNavBar extends StatelessWidget {
  const ReaderNavBar({super.key, required this.nav, required this.onGo});

  final ReaderNav nav;
  final void Function(FileEntry e) onGo;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final prev = nav.prev;
    final next = nav.next;
    return GestureDetector(
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v > 300 && prev != null) onGo(prev);
        if (v < -300 && next != null) onGo(next);
      },
      child: Container(
        decoration: BoxDecoration(
          color: c.bar,
          border: Border(
            top: BorderSide(color: c.divider, width: PdSize.divider),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Row(
            children: [
              Expanded(
                child: _NavButton(
                  label: prev == null ? '' : pdTr('上一篇：ZX0XZ', [prev.name]),
                  icon: LucideIcons.chevronLeft300,
                  onTap: prev == null ? null : () => onGo(prev),
                ),
              ),
              Container(width: PdSize.divider, height: 28, color: c.divider),
              Expanded(
                child: _NavButton(
                  label: next == null ? '' : pdTr('下一篇：ZX0XZ', [next.name]),
                  icon: LucideIcons.chevronRight300,
                  trailing: true,
                  onTap: next == null ? null : () => onGo(next),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/** _NavButton：上一篇、下一篇 */
class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.label,
    required this.icon,
    required this.onTap,
    this.trailing = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final color = onTap == null ? c.text4 : c.text2;
    final text = Flexible(
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: PdFont.time, color: color),
      ),
    );
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 44,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: trailing
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            children: [
              if (!trailing && label.isNotEmpty)
                Icon(icon, size: 16, color: color),
              text,
              if (trailing && label.isNotEmpty)
                Icon(icon, size: 16, color: color),
            ],
          ),
        ),
      ),
    );
  }
}
