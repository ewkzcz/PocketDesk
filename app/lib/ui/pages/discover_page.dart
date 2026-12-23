/**
 * 发现：文件、传输、剪切板、收藏夹、提示词、截取电脑屏幕的入口。
 */
library;

import '../../l10n/app_locale.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/auth_gate.dart';
import '../../core/offline_cache.dart';
import '../../net/api.dart';
import '../../transfer/task.dart';
import '../format.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'control_page.dart';
import 'files_page.dart';
import 'library_pages.dart';
import 'offline_cache_page.dart';
import 'transfer_page.dart';

/**
 * DiscoverPage：发现
 */
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  OfflineSummary _offline = const OfflineSummary(fileCount: 0, totalBytes: 0);

  @override
  void initState() {
    super.initState();
    OfflineCache.changes.addListener(_refreshOffline);
    _refreshOffline();
  }

  @override
  void dispose() {
    OfflineCache.changes.removeListener(_refreshOffline);
    super.dispose();
  }

  void _refreshOffline() {
    final app = context.read<AppState>();
    OfflineCache(app.paths.offlineDir).summary().then((s) {
      if (mounted) setState(() => _offline = s);
    });
  }

  void _open(BuildContext context, Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  /** _screenshot：验证身份后让电脑截屏，截图稍后在文件传输助手里收到 */
  Future<void> _screenshot(BuildContext context) async {
    final scope = context.read<AppState>().scope;
    if (scope == null) {
      toast(context, pdTr('请先配对电脑'));
      return;
    }
    if (!await context.read<AuthGate>().ensure(pdTr('验证身份以截取电脑屏幕')) || !context.mounted) return;
    try {
      await scope.conn.api.screenshot();
      if (context.mounted) toast(context, pdTr('已截屏，截图会发到文件传输助手'));
    } on ApiException catch (e) {
      if (context.mounted) toast(context, e.offline ? pdTr('电脑不在线，稍后再试') : e.message);
    }
  }

  Future<void> _openControl(BuildContext context) async {
    final scope = context.read<AppState>().scope;
    if (scope == null) {
      toast(context, pdTr('请先配对电脑'));
      return;
    }
    if (!await context.read<AuthGate>().ensure(pdTr('验证身份以控制电脑')) || !context.mounted) return;
    _open(context, const ControlPage());
  }

  @override
  Widget build(BuildContext context) {
    final scope = context.watch<AppState>().scope;
    return Scaffold(
      appBar: PdBar(title: pdTr('发现')),
      body: ListView(padding: const EdgeInsets.only(top: 12), children: [
        PdGroup(children: [
          PdCell(icon: LucideIcons.folderOpen300, tint: PdTint.files, title: pdTr('文件'), subtitle: pdTr('浏览电脑上的工作区'), onTap: () => _open(context, const FilesPage())),
          PdCell(
            icon: LucideIcons.fileDown300,
            tint: PdTint.transfer,
            title: pdTr('离线缓存'),
            subtitle: _offline.fileCount > 0
                ? pdTr('已缓存 ZX0XZ 个文件 · ZX1XZ', [_offline.fileCount, formatSize(_offline.totalBytes)])
                : pdTr('手机本地离线文件夹，离线也能查看'),
            onTap: () => _open(context, const OfflineCachePage()),
          ),
          if (scope == null)
            PdCell(icon: LucideIcons.arrowUpDown300, tint: PdTint.transfer, title: pdTr('传输'), subtitle: pdTr('手机与电脑互传文件'), onTap: () => _open(context, const TransferPage()))
          else
            ListenableBuilder(
              listenable: scope.transfers,
              builder: (context, _) {
                final running = scope.transfers.tasks.where((t) => t.status == TaskStatus.running || t.status == TaskStatus.queued).length;
                return PdCell(
                  icon: LucideIcons.arrowUpDown300,
                  tint: PdTint.transfer,
                  title: pdTr('传输'),
                  subtitle: running > 0 ? pdTr('ZX0XZ 个任务进行中', [running]) : pdTr('手机与电脑互传文件'),
                  trailing: running > 0 ? const DotBadge() : null,
                  onTap: () => _open(context, const TransferPage()),
                );
              },
            ),
        ]),
        PdGroup(children: [
          PdCell(icon: LucideIcons.clipboardPaste300, tint: PdTint.clipboard, title: pdTr('剪切板'), subtitle: pdTr('文字、图片、文件在手机和电脑之间中转'), onTap: () => _open(context, const ClipboardPage())),
          PdCell(icon: LucideIcons.star300, tint: PdTint.favorites, title: pdTr('收藏夹'), subtitle: pdTr('聊天里存下来的内容'), onTap: () => _open(context, const FavoritesPage())),
          PdCell(icon: LucideIcons.messageSquareText300, tint: PdTint.prompts, title: pdTr('提示词'), subtitle: pdTr('常用提示词，聊天时一点即用'), onTap: () => _open(context, const PromptsPage())),
        ]),
        PdGroup(children: [
          PdCell(icon: LucideIcons.mousePointerClick300, tint: PdTint.remote, title: pdTr('电脑遥控'), subtitle: pdTr('控制鼠标、键盘、窗口并保持不熄屏'), onTap: () => _openControl(context)),
          PdCell(icon: LucideIcons.monitor300, tint: PdTint.screen, title: pdTr('截取电脑屏幕'), subtitle: pdTr('截图发到文件传输助手'), onTap: () => _screenshot(context)),
        ]),
      ]),
    );
  }
}
