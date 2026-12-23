/**
 * 打开工作区文件：按类型选择查看方式；音视频与其他格式下载到缓存后交给手机上的其他 App，回来时如果文件被改过，询问是否传回电脑。
 */
library;

import '../../l10n/app_locale.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../file_kinds.dart';
import '../share.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'fetch.dart';
import 'book/book_reader.dart';
import 'html_preview.dart';
import 'image_viewer.dart';
import 'md_viewer.dart';
import 'office/office_viewer.dart';
import 'pdf_viewer.dart';
import 'save.dart';
import 'text_viewer.dart';

/** 在 App 内以文本打开的大小上限 */
const textViewLimit = 2 * 1024 * 1024;

/** 在 App 内渲染 HTML 的大小上限（走浏览器/本地文件直加载，支持更大单文件网页） */
const htmlViewLimit = 64 * 1024 * 1024;

bool _isHtmlDoc(String name) {
  final low = name.trim().toLowerCase();
  return low.endsWith('.html') ||
      low.endsWith('.htm') ||
      low.endsWith('.xhtml') ||
      low.endsWith('.shtml');
}

/** 小说阅读器能打开的 txt 大小上限 */
const bookViewLimit = 64 * 1024 * 1024;

/** 在 App 内查看的 Office 文档大小上限 */
const officeViewLimit = 60 * 1024 * 1024;

/**
 * openWorkspaceFile：按类型打开
 *
 * 处理流程：
 * 1、Markdown 与 PDF 用 App 内阅读器（Markdown 在手机上直接排版）；txt 用小说阅读器；Word、Excel、PPT 在 App 内查看
 * 2、图片用看图（可左右切换同目录图片）
 * 3、不超过 2MB 的文本用文本查看器
 * 4、其他交给手机上的其他 App
 */
Future<void> openWorkspaceFile(
  BuildContext context, {
  required Workspace ws,
  required FileEntry entry,
  required List<FileEntry> siblings,
  bool readOnly = false,
}) async {
  final nav = Navigator.of(context);
  readOnly = readOnly || isPhoneWs(ws.id);
  switch (viewKindOf(entry.name)) {
    // 1、阅读器
    case ViewKind.markdown || ViewKind.pdf:
      final docs = siblings
          .where(
            (e) => const {
              ViewKind.markdown,
              ViewKind.pdf,
            }.contains(viewKindOf(e.name)),
          )
          .toList();
      await openDocument(
        context,
        ws: ws,
        entry: entry,
        siblings: docs,
        readOnly: readOnly,
      );
    // 2、图片
    case ViewKind.image:
      final images = siblings
          .where((e) => viewKindOf(e.name) == ViewKind.image)
          .toList();
      final i = images.indexWhere((e) => e.path == entry.path);
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) => ImageViewerPage(
            ws: ws,
            images: i < 0 ? [entry] : images,
            index: i < 0 ? 0 : i,
          ),
        ),
      );
    case ViewKind.svg:
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) => WebBrowserPage(
            workspaceId: ws.id,
            initialWsId: ws.id,
            initialRelPath: entry.path,
            initialTitle: entry.name,
            ws: ws,
          ),
        ),
      );
    // 3、txt 用小说阅读器，其他文本用文本查看器
    case ViewKind.book when entry.size <= bookViewLimit:
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              BookReaderPage(ws: ws, entry: entry, readOnly: readOnly),
        ),
      );
    case ViewKind.word || ViewKind.excel || ViewKind.slides
        when entry.size <= officeViewLimit:
      final kind = switch (viewKindOf(entry.name)) {
        ViewKind.word => OfficeKind.word,
        ViewKind.excel => OfficeKind.excel,
        _ => OfficeKind.slides,
      };
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) => OfficeViewerPage(
            ws: ws,
            entry: entry,
            kind: kind,
            readOnly: readOnly,
          ),
        ),
      );
    case ViewKind.text
        when entry.size <= htmlViewLimit &&
            _isHtmlDoc(entry.name) &&
            !isPhoneWs(ws.id):
      // HTML 默认进入原来的多标签浏览器实时渲染（右上角可切换源码、问文档 AI）；源码可在预览页右上角切换
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) => WebBrowserPage(
            workspaceId: ws.id,
            initialWsId: ws.id,
            initialRelPath: entry.path,
            initialTitle: entry.name,
            ws: ws,
          ),
        ),
      );
    case ViewKind.text when entry.size <= htmlViewLimit && _isHtmlDoc(entry.name):
      // 手机本地 HTML：小文件读文本，大文件直接传本地路径给 WebView 加载
      var html = '';
      var localPath = '';
      try {
        final f = cacheFileFor(context.read<AppState>(), ws.id, entry.path);
        if (await f.exists()) {
          if (entry.size <= textViewLimit) {
            html = utf8.decode(await f.readAsBytes(), allowMalformed: true);
          } else {
            localPath = f.path;
          }
        }
      } catch (_) {}
      if (!context.mounted) return;
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) => HtmlPreviewPage(
            title: entry.name,
            html: html,
            filePath: localPath,
            ws: ws,
            path: entry.path,
          ),
        ),
      );
    case ViewKind.text when entry.size <= textViewLimit:
      await nav.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              TextViewerPage(ws: ws, path: entry.path, readOnly: readOnly),
        ),
      );
    // 4、其他
    default:
      if (isPhoneWs(ws.id)) {
        await openWithOtherApp(
          context,
          cacheFileFor(context.read<AppState>(), ws.id, entry.path).path,
        );
      } else {
        await openExternally(context, ws: ws, entry: entry, readOnly: readOnly);
      }
  }
}

/**
 * openWithOtherApp：交给手机上的其他应用打开，成功打开返回 true
 *
 * 处理流程：
 * 1、apk 还没有安装权限时，让用户选择去系统设置允许，或用其他应用（文件管理器、安装器）打开
 * 2、其他无法直接打开的情况，弹出系统的应用选择器；仍然没有应用时提示
 */
Future<bool> openWithOtherApp(BuildContext context, String path) async {
  final device = context.read<AppState>().phone.device;
  // 1、apk 的安装权限
  if (path.toLowerCase().endsWith('.apk') && !await device.canInstall()) {
    if (!context.mounted) return false;
    final i = await actionSheet(context, [
      SheetAction(
        pdTr('去设置里允许安装'),
        icon: LucideIcons.shieldCheck300,
        subtitle: pdTr('允许 PocketDesk 安装应用后，再点一次文件'),
      ),
      SheetAction(
        pdTr('用其他应用打开'),
        icon: LucideIcons.externalLink300,
        subtitle: pdTr('选择文件管理器、系统安装器等'),
      ),
    ], title: pdTr('需要允许安装应用'));
    if (i == 0) await device.openInstallSettings();
    if (i != 1 || !context.mounted) return false;
    await shareFile(path, title: path.split(Platform.pathSeparator).last);
    return false;
  }
  // 2、打开
  final r = await OpenFilex.open(path);
  if (r.type == ResultType.done) return true;
  if (!context.mounted) return false;
  if (r.type == ResultType.noAppToOpen) {
    toast(context, pdTr('手机上没有能打开这个文件的应用'));
  } else {
    await shareFile(path, title: path.split(Platform.pathSeparator).last);
  }
  return false;
}

/**
 * openDocument：打开文档阅读器，Markdown 在手机上直接排版，PDF 用 PDF 阅读器；replace 为真时替换当前页（上一篇、下一篇）
 */
Future<void> openDocument(
  BuildContext context, {
  required Workspace ws,
  required FileEntry entry,
  required List<FileEntry> siblings,
  bool readOnly = false,
  bool replace = false,
}) async {
  final Widget page = viewKindOf(entry.name) == ViewKind.markdown
      ? MarkdownReaderPage(
          ws: ws,
          entry: entry,
          siblings: siblings,
          readOnly: readOnly,
        )
      : PdfReaderPage(
          ws: ws,
          entry: entry,
          siblings: siblings,
          readOnly: readOnly,
        );
  final nav = Navigator.of(context);
  if (!replace) {
    await nav.push(MaterialPageRoute<void>(builder: (_) => page));
    return;
  }
  await nav.pushReplacement(
    PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => page,
      transitionDuration: PdMotion.normal,
      transitionsBuilder: (_, a, _, child) =>
          FadeTransition(opacity: a, child: child),
    ),
  );
}

/**
 * openExternally：下载到缓存后用其他 App 打开
 */
Future<void> openExternally(
  BuildContext context, {
  required Workspace ws,
  required FileEntry entry,
  bool readOnly = false,
}) async {
  final app = context.read<AppState>();
  final scope = app.scope;
  if (scope == null) return;
  final dest = cacheFileFor(app, ws.id, entry.path, sub: 'open');
  final progress = ValueNotifier<double>(0);
  final c = context.pd;
  var canceled = false;
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(
                value: v > 0 ? v : null,
                color: c.accent,
                backgroundColor: c.page,
              ),
              const SizedBox(height: 8),
              Text(
                v > 0
                    ? pdTr('正在下载 ZX0XZ%', [(v * 100).round()])
                    : pdTr('正在下载…'),
                style: TextStyle(fontSize: PdFont.summary, color: c.text3),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              canceled = true;
              Navigator.pop(ctx);
            },
            child: Text(pdTr('取消')),
          ),
        ],
      ),
    ),
  );
  final Fetched f;
  try {
    f = await fetchWsFile(
      scope,
      ws.id,
      entry.path,
      dest,
      onProgress: (got, total) {
        if (total > 0) progress.value = got / total;
      },
    );
  } on ApiException catch (e) {
    if (!canceled && context.mounted) {
      Navigator.of(context).pop();
      toast(context, e.message);
    }
    return;
  }
  if (canceled || !context.mounted) return;
  Navigator.of(context).pop();
  final before = await f.file.lastModified();
  if (!context.mounted) return;
  if (!await openWithOtherApp(context, f.file.path) || !context.mounted) return;
  final canEdit =
      !readOnly &&
      !ws.readOnly &&
      (scope.conn.status?.features.fileEdit ?? true);
  if (canEdit)
    _EditWatcher(
      context,
      ws: ws,
      path: entry.path,
      file: f.file,
      etag: f.etag,
      before: before,
    ).start();
}

/**
 * _EditWatcher：回到 App 时检查缓存文件是否被其他 App 修改，询问是否传回电脑
 */
class _EditWatcher {
  _EditWatcher(
    this.context, {
    required this.ws,
    required this.path,
    required this.file,
    required this.etag,
    required this.before,
  });

  final BuildContext context;
  final Workspace ws;
  final String path;
  final File file;
  final String etag;
  final DateTime before;
  AppLifecycleListener? _listener;
  Timer? _expire;

  /** start：开始监听，30 分钟后自动停止 */
  void start() {
    _listener = AppLifecycleListener(onResume: _check);
    _expire = Timer(const Duration(minutes: 30), _stop);
  }

  void _stop() {
    _listener?.dispose();
    _listener = null;
    _expire?.cancel();
  }

  /** _check：文件变化后询问并保存 */
  Future<void> _check() async {
    if (!context.mounted) {
      _stop();
      return;
    }
    if (!await file.exists() || !(await file.lastModified()).isAfter(before))
      return;
    _stop();
    if (!context.mounted) return;
    final ok = await confirm(
      context,
      title: pdTr('文件已修改'),
      message: pdTr('「ZX0XZ」在其他应用中被修改了，要传回电脑吗？', [path.split('/').last]),
      ok: pdTr('传回电脑'),
    );
    if (!ok || !context.mounted) return;
    try {
      final bytes = await file.readAsBytes();
      if (!context.mounted) return;
      final r = await saveWithConflict(
        context,
        ws: ws,
        path: path,
        bytes: bytes,
        etag: etag,
      );
      if (r.saved && context.mounted)
        toast(
          context,
          r.path == path
              ? pdTr('已传回电脑')
              : pdTr('已另存为 ZX0XZ', [r.path.split('/').last]),
        );
    } on ApiException catch (e) {
      if (context.mounted) toast(context, e.message);
    }
  }
}
