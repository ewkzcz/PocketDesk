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
    if (isPhoneWs(ws.id)) return const SizedBox.shrink();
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
