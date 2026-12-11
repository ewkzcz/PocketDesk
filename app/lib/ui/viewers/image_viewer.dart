/**
 * 看图：右上角放分享、下载与关闭按钮，双指捏合、双击或按钮都能缩放，放大时拖动平移，未放大时左右滑动切换同一目录的图片。
 */
library;

import '../../l10n/app_locale.dart';

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../share.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'document_chat.dart';
import 'fetch.dart';
import 'zoom_view.dart';

/** GalleryAction：看图页右上角的一个操作按钮 */
class GalleryAction {
  const GalleryAction(this.icon, this.tooltip, this.onTap);

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
}

/**
 * ImageGalleryPage：通用看图页，图片内容与右上角按钮由调用方提供
 */
class ImageGalleryPage extends StatefulWidget {
  const ImageGalleryPage({
    super.key,
    required this.count,
    required this.index,
    required this.titleOf,
    required this.loader,
    this.actionsOf,
  });

  final int count;
  final int index;

  /** 第 i 张的名称 */
  final String Function(int i) titleOf;

  /** 取得第 i 张的图片内容，失败时抛出错误 */
  final Future<ImageProvider> Function(int i) loader;

  /** 第 i 张右上角的操作按钮（关闭按钮始终在最右） */
  final List<GalleryAction> Function(int i)? actionsOf;

  @override
  State<ImageGalleryPage> createState() => _ImageGalleryPageState();
}

class _ImageGalleryPageState extends State<ImageGalleryPage> {
  late final PageController _pages = PageController(initialPage: widget.index);
  late int _i = widget.index;
  final Map<int, ZoomController> _zooms = {};
  final Map<int, Future<ImageProvider>> _loads = {};
  bool _chrome = true;

  ZoomController _zoom(int i) =>
      _zooms.putIfAbsent(i, () => ZoomController()..addListener(_onZoom));

  /** _onZoom：放大后改变翻页方式，刷新倍数显示 */
  void _onZoom() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _pages.dispose();
    for (final z in _zooms.values) {
      z.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final z = _zoom(_i);
    final actions = widget.actionsOf?.call(_i) ?? const <GalleryAction>[];
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          PageView.builder(
            controller: _pages,
            physics: z.zoomed
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            itemCount: widget.count,
            onPageChanged: (i) => setState(() => _i = i),
            itemBuilder: (_, i) => FutureBuilder<ImageProvider>(
              future: _loads[i] ??= widget.loader(i),
              builder: (context, snap) {
                if (snap.hasError) {
                  final e = snap.error;
                  return Center(
                    child: Text(
                      e is ApiException ? e.message : pdTr('图片加载失败'),
                      style: const TextStyle(color: PdDarkUi.overlayText),
                    ),
                  );
                }
                if (!snap.hasData)
                  return const Center(
                    child: CircularProgressIndicator(
                      color: PdDarkUi.overlaySpinner,
                      strokeWidth: 2,
                    ),
                  );
                return ZoomView(
                  controller: _zoom(i),
                  onTap: () => setState(() => _chrome = !_chrome),
                  child: Image(
                    image: snap.data!,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => Text(
                      pdTr('无法显示这张图片'),
                      style: TextStyle(color: PdDarkUi.overlayText),
                    ),
                  ),
                );
              },
            ),
          ),
          // 顶部：名称与张数在左，操作按钮与关闭在右上角
          AnimatedPositioned(
            duration: PdMotion.fast,
            top: _chrome ? 0 : -120,
            left: 0,
            right: 0,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xCC000000), Color(0x00000000)],
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: SizedBox(
                  height: 56,
                  child: Row(
                    children: [
                      const SizedBox(width: PdSize.gutter),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.titleOf(_i),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: PdFont.listTitle,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (widget.count > 1)
                              Text(
                                '${_i + 1} / ${widget.count}',
                                style: const TextStyle(
                                  color: PdDarkUi.muted,
                                  fontSize: PdFont.tiny,
                                ),
                              ),
                          ],
                        ),
                      ),
                      for (final a in actions)
                        PdIconButton(
                          icon: a.icon,
                          tooltip: a.tooltip,
                          color: Colors.white,
                          onTap: a.onTap,
                        ),
                      PdIconButton(
                        icon: LucideIcons.x300,
                        tooltip: pdTr('关闭'),
                        color: Colors.white,
                        onTap: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // 底部：缩放按钮
          AnimatedPositioned(
            duration: PdMotion.fast,
            bottom: _chrome ? 0 : -120,
            left: 0,
            right: 0,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Center(child: ZoomBar(controller: z)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/**
 * ImageViewerPage：看工作区里的图片
 */
class ImageViewerPage extends StatelessWidget {
  const ImageViewerPage({
    super.key,
    required this.ws,
    required this.images,
    required this.index,
  });

  final Workspace ws;
  final List<FileEntry> images;
  final int index;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final files = <int, Future<File>>{};
    /** 下载第 i 张到缓存（同一张只下载一次） */
    Future<File> file(int i) => files[i] ??= () async {
      final e = images[i];
      final dest = cacheFileFor(app, ws.id, e.path);
      if (await dest.exists() && await dest.length() == e.size) return dest;
      return (await fetchWsFile(app.scope!, ws.id, e.path, dest)).file;
    }();
    return ImageGalleryPage(
      count: images.length,
      index: index,
      titleOf: (i) => images[i].name,
      loader: (i) async => FileImage(await file(i)),
      actionsOf: (i) => [
        if (!isPhoneWs(ws.id))
          GalleryAction(
            app.scope?.sessions.isDocumentPinned(ws.id, images[i].path) == true
                ? LucideIcons.pinOff300
                : LucideIcons.pin300,
            app.scope?.sessions.isDocumentPinned(ws.id, images[i].path) == true
                ? pdTr('取消置顶文件')
                : pdTr('置顶文件'),
            () async {
              final sessions = app.scope?.sessions;
              if (sessions == null) return;
              final path = images[i].path;
              final pinned = sessions.isDocumentPinned(ws.id, path);
              try {
                await sessions.setDocumentPin(ws.id, path, !pinned);
                if (context.mounted)
                  toast(context, pinned ? pdTr('已取消置顶') : pdTr('已置顶'));
              } on ApiException catch (err) {
                if (context.mounted) toast(context, err.message);
              }
            },
          ),
        if (!isPhoneWs(ws.id))
          GalleryAction(LucideIcons.messagesSquare300, pdTr('问文档'), () {
            final api = app.scope?.conn.api;
            if (api == null) return;
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    DocumentChatPage(ws: ws, path: images[i].path, api: api),
              ),
            );
          }),
        GalleryAction(LucideIcons.share2300, pdTr('分享'), () async {
          try {
            await shareFile((await file(i)).path);
          } on ApiException catch (err) {
            if (context.mounted) toast(context, err.message);
          }
        }),
        GalleryAction(LucideIcons.download300, pdTr('下载到手机'), () async {
          final e = images[i];
          await app.scope!.transfers.download(
            'ws:${ws.id}:${e.path}',
            e.name,
            e.size,
          );
          if (context.mounted) toast(context, pdTr('已加入传输队列'));
        }),
      ],
    );
  }
}

/** SvgViewerPage：直接渲染 SVG，支持缩放、分享和下载 */
class SvgViewerPage extends StatefulWidget {
  const SvgViewerPage({super.key, required this.ws, required this.entry});

  final Workspace ws;
  final FileEntry entry;

  @override
  State<SvgViewerPage> createState() => _SvgViewerPageState();
}

/** SvgBytesViewerPage：查看内存中的 SVG，例如 Markdown 内嵌矢量图 */
class SvgBytesViewerPage extends StatefulWidget {
  const SvgBytesViewerPage({
    super.key,
    required this.bytes,
    required this.title,
  });

  final Uint8List bytes;
  final String title;

  @override
  State<SvgBytesViewerPage> createState() => _SvgBytesViewerPageState();
}

class _SvgBytesViewerPageState extends State<SvgBytesViewerPage> {
  final ZoomController _zoom = ZoomController();

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: ZoomView(
              controller: _zoom,
              child: ColoredBox(
                color: Colors.white,
                child: SvgPicture.memory(
                  widget.bytes,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => Center(
                    child: Text(
                      pdTr('SVG 格式有误，无法预览'),
                      style: const TextStyle(color: PdDarkUi.overlayText),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Container(
                height: 56,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xCC000000), Color(0x00000000)],
                  ),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: PdSize.gutter),
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: PdFont.listTitle,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    PdIconButton(
                      icon: LucideIcons.x300,
                      tooltip: pdTr('关闭'),
                      color: Colors.white,
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 16,
            child: SafeArea(
              top: false,
              child: Center(child: ZoomBar(controller: _zoom)),
            ),
          ),
        ],
      ),
    );
  }
}

class _SvgViewerPageState extends State<SvgViewerPage> {
  late final ZoomController _zoom = ZoomController();
  Future<File>? _load;

  Future<File> _file() => _load ??= () async {
    final app = context.read<AppState>();
    final dest = cacheFileFor(app, widget.ws.id, widget.entry.path);
    if (await dest.exists() && await dest.length() == widget.entry.size)
      return dest;
    return (await fetchWsFile(
      app.scope!,
      widget.ws.id,
      widget.entry.path,
      dest,
    )).file;
  }();

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: FutureBuilder<File>(
              future: _file(),
              builder: (context, snap) {
                if (snap.hasError)
                  return Center(
                    child: Text(
                      pdTr('SVG 加载失败'),
                      style: const TextStyle(color: PdDarkUi.overlayText),
                    ),
                  );
                if (!snap.hasData)
                  return const Center(
                    child: CircularProgressIndicator(
                      color: PdDarkUi.overlaySpinner,
                      strokeWidth: 2,
                    ),
                  );
                return ZoomView(
                  controller: _zoom,
                  child: ColoredBox(
                    color: Colors.white,
                    child: SvgPicture.file(
                      snap.data!,
                      fit: BoxFit.contain,
                      semanticsLabel: widget.entry.name,
                      errorBuilder: (_, _, _) => Center(
                        child: Text(
                          pdTr('SVG 格式有误，无法预览'),
                          style: const TextStyle(color: PdDarkUi.overlayText),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Container(
                height: 56,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xCC000000), Color(0x00000000)],
                  ),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: PdSize.gutter),
                    Expanded(
                      child: Text(
                        widget.entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: PdFont.listTitle,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    PdIconButton(
                      icon: LucideIcons.share2300,
                      tooltip: pdTr('分享'),
                      color: Colors.white,
                      onTap: () async {
                        await shareFile(
                          (await _file()).path,
                          title: widget.entry.name,
                        );
                      },
                    ),
                    if (!isPhoneWs(widget.ws.id))
                      PdIconButton(
                        icon: LucideIcons.download300,
                        tooltip: pdTr('下载到手机'),
                        color: Colors.white,
                        onTap: () async {
                          await context
                              .read<AppState>()
                              .scope!
                              .transfers
                              .download(
                                'ws:${widget.ws.id}:${widget.entry.path}',
                                widget.entry.name,
                                widget.entry.size,
                              );
                          if (context.mounted) toast(context, pdTr('已加入传输队列'));
                        },
                      ),
                    PdIconButton(
                      icon: LucideIcons.x300,
                      tooltip: pdTr('关闭'),
                      color: Colors.white,
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 16,
            child: SafeArea(
              top: false,
              child: Center(child: ZoomBar(controller: _zoom)),
            ),
          ),
        ],
      ),
    );
  }
}
