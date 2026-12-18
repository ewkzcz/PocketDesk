library;

import '../../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../widgets.dart';
import 'document_chat.dart';
import 'fetch.dart';

class DocumentTools extends StatelessWidget {
  const DocumentTools({
    super.key,
    required this.ws,
    required this.path,
    this.chat = false,
  });

  final Workspace ws;
  final String path;
  final bool chat;

  @override
  Widget build(BuildContext context) {
    if (isPhoneWs(ws.id)) {
      // 手机本地文件也能用手机直连模型做 AI 文档问答（只读，不走电脑端工作区接口）
      if (!chat) return const SizedBox.shrink();
      return PdIconButton(
        icon: LucideIcons.messagesSquare300,
        tooltip: pdTr('问文档'),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PhoneDocumentChatPage(ws: ws, path: path),
          ),
        ),
      );
    }
    final scope = context.watch<AppState>().scope;
    if (scope == null) return const SizedBox.shrink();
    if (chat) {
      return PdIconButton(
        icon: LucideIcons.messagesSquare300,
        tooltip: pdTr('问文档'),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                DocumentChatPage(ws: ws, path: path, api: scope.conn.api),
          ),
        ),
      );
    }
    return ListenableBuilder(
      listenable: scope.sessions,
      builder: (context, _) {
        final pinned = scope.sessions.isDocumentPinned(ws.id, path);
        return PdIconButton(
          icon: pinned ? LucideIcons.pinOff300 : LucideIcons.pin300,
          tooltip: pinned ? pdTr('取消置顶文件') : pdTr('置顶文件'),
          onTap: () async {
            try {
              await scope.sessions.setDocumentPin(ws.id, path, !pinned);
            } catch (e) {
              if (context.mounted) toast(context, pdError('$e'));
            }
          },
        );
      },
    );
  }
}
