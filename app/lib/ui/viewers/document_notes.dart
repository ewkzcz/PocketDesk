library;

import '../../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../tokens.dart';
import '../widgets.dart';

class DocumentNotesButton extends StatelessWidget {
  const DocumentNotesButton({
    super.key,
    required this.ws,
    required this.path,
    required this.currentLocation,
    required this.onSelect,
  });

  final Workspace ws;
  final String path;
  final double Function() currentLocation;
  final ValueChanged<double> onSelect;

  @override
  Widget build(BuildContext context) => PdIconButton(
    icon: LucideIcons.bookmark300,
    tooltip: pdTr('书签与评论'),
    onTap: () => _show(context),
  );

  Future<void> _show(BuildContext context) async {
    final scope = context.read<AppState>().scope;
    if (scope == null) return;
    final db = scope.sessions.db;
    var entries = await db.documentNotes(scope.host.id, ws.id, path);
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          Future<void> reload() async {
            entries = await db.documentNotes(scope.host.id, ws.id, path);
            if (context.mounted) setSheetState(() {});
          }

          Future<void> add(String kind) async {
            final location = currentLocation();
            final title = kind == 'bookmark'
                ? await inputDialog(
                    context,
                    title: pdTr('书签名称'),
                    initial: pdTr('书签'),
                  )
                : '';
            if (kind == 'bookmark' && title == null) return;
            if (!context.mounted) return;
            final body = kind == 'comment'
                ? await inputDialog(context, title: pdTr('写下评论'), maxLines: 5)
                : '';
            if (kind == 'comment' && body == null) return;
            if (!context.mounted) return;
            if (kind == 'comment' && body!.trim().isEmpty) return;
            final now = DateTime.now().millisecondsSinceEpoch;
            final id =
                '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${now.toRadixString(36)}';
            await db.saveDocumentNote({
              'id': id,
              'host_id': scope.host.id,
              'ws_id': ws.id,
              'rel_path': path,
              'kind': kind,
              'location': location,
              'title': kind == 'bookmark'
                  ? title!.trim().isEmpty
                        ? pdTr('书签')
                        : title.trim()
                  : '',
              'body': kind == 'comment' ? body!.trim() : '',
              'created_at': now,
              'updated_at': now,
            });
            await reload();
          }

          Future<void> edit(Map<String, Object?> row) async {
            final isBookmark = row['kind'] == 'bookmark';
            final value = await inputDialog(
              context,
              title: isBookmark ? pdTr('书签名称') : pdTr('编辑评论'),
              initial:
                  (isBookmark ? row['title'] : row['body']) as String? ?? '',
              maxLines: isBookmark ? 1 : 5,
            );
            if (value == null || !context.mounted) return;
            await db.saveDocumentNote({
              ...row,
              if (isBookmark) 'title': value.trim() else 'body': value.trim(),
              'updated_at': DateTime.now().millisecondsSinceEpoch,
            });
            await reload();
          }

          Future<void> remove(Map<String, Object?> row) async {
            final ok = await confirm(
              context,
              title: pdTr('删除这条记录？'),
              message: pdTr('此操作无法撤销。'),
              ok: pdTr('删除'),
              danger: true,
            );
            if (!ok || !context.mounted) return;
            await db.deleteDocumentNote(row['id']! as String);
            await reload();
          }

          final c = context.pd;
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          pdTr('书签与评论'),
                          style: TextStyle(
                            color: c.text,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: pdTr('添加书签'),
                        onPressed: () => add('bookmark'),
                        icon: const Icon(LucideIcons.bookmark300),
                      ),
                      IconButton(
                        tooltip: pdTr('添加评论'),
                        onPressed: () => add('comment'),
                        icon: const Icon(LucideIcons.messageSquarePlus300),
                      ),
                    ],
                  ),
                ),
                if (entries.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(28),
                    child: Text(
                      pdTr('这份文档还没有书签或评论'),
                      style: TextStyle(color: c.text3),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final row = entries[index];
                        final bookmark = row['kind'] == 'bookmark';
                        final title = bookmark
                            ? row['title']! as String
                            : pdTr('评论');
                        final body = bookmark
                            ? pdTr('阅读位置')
                            : row['body']! as String;
                        return ListTile(
                          leading: Icon(
                            bookmark
                                ? LucideIcons.bookmark300
                                : LucideIcons.messageSquareText300,
                            color: c.accent,
                          ),
                          title: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            body,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () {
                            Navigator.pop(sheetContext);
                            onSelect((row['location']! as num).toDouble());
                          },
                          trailing: PopupMenuButton<String>(
                            onSelected: (action) =>
                                action == 'edit' ? edit(row) : remove(row),
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 'edit',
                                child: Text(pdTr('编辑')),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text(pdTr('删除')),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
