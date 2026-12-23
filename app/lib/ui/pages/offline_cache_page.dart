/**
 * 离线缓存文件夹：从电脑缓存到手机的文件与文件夹都集中在这里，断网也能浏览、查看、单选/多选删除或分享。
 */
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/offline_cache.dart';
import '../../l10n/app_locale.dart';
import '../file_kinds.dart';
import '../format.dart';
import '../share.dart';
import '../tokens.dart';
import '../viewers/fetch.dart';
import '../viewers/open_file.dart';
import '../widgets.dart';

const _offlineSorts = [('', '名称'), ('time', '时间'), ('size', '大小')];

/**
 * OfflineCachePage：App 专属离线缓存文件夹管理页
 */
class OfflineCachePage extends StatefulWidget {
  const OfflineCachePage({super.key});

  @override
  State<OfflineCachePage> createState() => _OfflineCachePageState();
}

class _OfflineCachePageState extends State<OfflineCachePage> {
  String _path = '';
  final List<({String relPath, String label})> _crumbs = [];
  List<OfflineEntry> _entries = const [];
  bool _loading = false;
  String _sort = '';
  bool _desc = false;
  final _filter = TextEditingController();
  bool _selecting = false;
  final Set<String> _selected = {};
  int _req = 0;
  late OfflineCache _cache;

  @override
  void initState() {
    super.initState();
    _cache = OfflineCache(context.read<AppState>().paths.offlineDir);
    OfflineCache.changes.addListener(_onChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    OfflineCache.changes.removeListener(_onChanged);
    _filter.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) unawaited(_load());
  }

  Future<void> _load() async {
    final req = ++_req;
    setState(() => _loading = true);
    try {
      final list = await _cache.list(_path, sort: _sort, desc: _desc);
      if (!mounted || req != _req) return;
      setState(() {
        _entries = list;
        _selected.removeWhere((p) => !list.any((e) => e.relPath == p));
      });
    } finally {
      if (mounted && req == _req) setState(() => _loading = false);
    }
  }

  void _enter(OfflineEntry e) {
    if (_selecting) {
      _toggleItem(e.relPath);
      return;
    }
    if (e.isDir) {
      setState(() {
        _path = e.relPath;
        _crumbs.add((relPath: e.relPath, label: e.name));
        _filter.clear();
      });
      unawaited(_load());
      return;
    }
    final filesOnly = [
      for (final x in _entries)
        if (!x.isDir) x.toFileEntry(),
    ];
    unawaited(
      openWorkspaceFile(
        context,
        ws: phoneWorkspace(_cache.root.path, readOnly: true),
        entry: e.toFileEntry(),
        siblings: filesOnly,
        readOnly: true,
      ),
    );
  }

  void _goRoot() {
    setState(() {
      _path = '';
      _crumbs.clear();
      _filter.clear();
      _selecting = false;
      _selected.clear();
    });
    unawaited(_load());
  }

  void _goCrumb(int index) {
    setState(() {
      _path = _crumbs[index].relPath;
      _crumbs.removeRange(index + 1, _crumbs.length);
      _filter.clear();
      _selecting = false;
      _selected.clear();
    });
    unawaited(_load());
  }

  void _up() {
    if (_crumbs.length <= 1) {
      _goRoot();
    } else {
      _goCrumb(_crumbs.length - 2);
    }
  }

  void _toggleItem(String relPath) {
    setState(() {
      if (!_selected.remove(relPath)) _selected.add(relPath);
    });
  }

  void _toggleSelectAll(List<OfflineEntry> shown) {
    final allSelected =
        shown.isNotEmpty && shown.every((e) => _selected.contains(e.relPath));
    setState(() {
      if (allSelected) {
        _selected.clear();
      } else {
        for (final e in shown) {
          _selected.add(e.relPath);
        }
      }
    });
  }

  Future<void> _deleteSingle(OfflineEntry e) async {
    final ok = await confirm(
      context,
      title: pdTr('删除「ZX0XZ」', [e.name]),
      message: e.isDir
          ? pdTr('会从手机离线缓存中移除此文件夹及其全部内容，不影响电脑上的原文件。')
          : pdTr('会从手机离线缓存中移除此文件，不影响电脑上的原文件。'),
      ok: pdTr('删除'),
      danger: true,
    );
    if (!ok || !mounted) return;
    await _cache.deletePaths([e.relPath]);
    if (!mounted) return;
    await _load();
    if (mounted) toast(context, pdTr('已删除'));
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    final n = _selected.length;
    final ok = await confirm(
      context,
      title: pdTr('删除选中的 ZX0XZ 项？', [n]),
      message: pdTr('仅删除手机端的离线缓存，不影响电脑上的原文件。'),
      ok: pdTr('删除'),
      danger: true,
    );
    if (!ok || !mounted) return;
    final targets = _selected.toList();
    await _cache.deletePaths(targets);
    if (mounted) {
      setState(() {
        _selected.clear();
        _selecting = false;
      });
      await _load();
      if (mounted) toast(context, pdTr('已删除 ZX0XZ 项', [targets.length]));
    }
  }

  Future<void> _clearAll() async {
    final ok = await confirm(
      context,
      title: pdTr('清空全部离线缓存？'),
      message: pdTr('会删除手机内保存的所有离线文件与文件夹，不影响电脑上的原文件。'),
      ok: pdTr('清空'),
      danger: true,
    );
    if (!ok || !mounted) return;
    await _cache.clearAll();
    if (mounted) {
      setState(() {
        _path = '';
        _crumbs.clear();
        _selecting = false;
        _selected.clear();
      });
      await _load();
      if (mounted) toast(context, pdTr('已清空离线缓存'));
    }
  }

  Future<void> _longPress(OfflineEntry e) async {
    if (_selecting) {
      _toggleItem(e.relPath);
      return;
    }
    final i = await actionSheet(
      context,
      [
        SheetAction(e.isDir ? pdTr('打开文件夹') : pdTr('打开'), icon: LucideIcons.folderOpen300),
        SheetAction(pdTr('多选删除'), icon: LucideIcons.listChecks300),
        if (!e.isDir) SheetAction(pdTr('分享'), icon: LucideIcons.share2300),
        SheetAction(pdTr('删除'), icon: LucideIcons.trash2300, danger: true),
      ],
      title: e.name,
    );
    if (!mounted || i == null) return;
    if (i == 0) {
      _enter(e);
    } else if (i == 1) {
      setState(() {
        _selecting = true;
        _selected.add(e.relPath);
      });
    } else if (!e.isDir && i == 2) {
      await shareFile(e.absPath, title: e.name);
    } else {
      await _deleteSingle(e);
    }
  }

  Future<void> _pickSort() async {
    final i = await actionSheet(
      context,
      [
        for (final s in _offlineSorts)
          SheetAction(pdTr(s.$2), icon: _sort == s.$1 ? LucideIcons.check300 : null),
        SheetAction(
          _desc ? pdTr('改为升序') : pdTr('改为降序'),
          icon: LucideIcons.arrowUpDown300,
        ),
      ],
      title: pdTr('排序方式'),
    );
    if (i == null) return;
    setState(() {
      if (i < _offlineSorts.length) {
        _sort = _offlineSorts[i].$1;
      } else {
        _desc = !_desc;
      }
    });
    unawaited(_load());
  }

  Future<void> _more() async {
    final i = await actionSheet(context, [
      SheetAction(pdTr('刷新'), icon: LucideIcons.refreshCw300),
      SheetAction(pdTr('多选管理'), icon: LucideIcons.listChecks300),
      if (_entries.isNotEmpty)
        SheetAction(pdTr('清空全部缓存'), icon: LucideIcons.trash2300, danger: true),
    ]);
    if (!mounted || i == null) return;
    if (i == 0) {
      await _load();
    } else if (i == 1) {
      setState(() => _selecting = true);
    } else if (i == 2) {
      await _clearAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final q = _filter.text.trim().toLowerCase();
    final shown = q.isEmpty
        ? _entries
        : _entries.where((e) => e.name.toLowerCase().contains(q)).toList();
    final sortLabel = pdTr(_offlineSorts.firstWhere((s) => s.$1 == _sort).$2);
    final allSelected =
        shown.isNotEmpty && shown.every((e) => _selected.contains(e.relPath));

    return PopScope(
      canPop: !_selecting && _path.isEmpty,
      onPopInvokedWithResult: (did, _) {
        if (did) return;
        if (_selecting) {
          setState(() {
            _selecting = false;
            _selected.clear();
          });
        } else if (_path.isNotEmpty) {
          _up();
        }
      },
      child: Scaffold(
        appBar: PdBar(
          title: _selecting
              ? pdTr('已选 ZX0XZ 项', [_selected.length])
              : (_crumbs.isEmpty ? pdTr('离线缓存') : _crumbs.last.label),
          leading: _selecting
              ? PdIconButton(
                  icon: LucideIcons.x300,
                  tooltip: pdTr('取消'),
                  onTap: () => setState(() {
                    _selecting = false;
                    _selected.clear();
                  }),
                )
              : _path.isNotEmpty
                  ? PdIconButton(
                      icon: LucideIcons.chevronLeft300,
                      tooltip: pdTr('上一级'),
                      onTap: _up,
                    )
                  : null,
          actions: _selecting
              ? [
                  PdIconButton(
                    icon: LucideIcons.checkCheck300,
                    tooltip: pdTr(allSelected ? '取消全选' : '全选'),
                    color: allSelected ? c.accent : null,
                    onTap: shown.isEmpty ? null : () => _toggleSelectAll(shown),
                  ),
                ]
              : [
                  PdIconButton(
                    icon: LucideIcons.listChecks300,
                    tooltip: pdTr('多选'),
                    onTap: _entries.isEmpty
                        ? null
                        : () => setState(() => _selecting = true),
                  ),
                  PdIconButton(
                    icon: LucideIcons.ellipsis300,
                    tooltip: pdTr('更多'),
                    onTap: _more,
                  ),
                ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: SearchField(
                controller: _filter,
                hint: pdTr('在当前离线目录中查找'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(PdSize.gutter, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          GestureDetector(
                            onTap: _crumbs.isEmpty ? null : _goRoot,
                            child: Text(
                              pdTr('离线缓存'),
                              style: TextStyle(
                                fontSize: PdFont.summary,
                                color: _crumbs.isEmpty ? c.text : c.text3,
                              ),
                            ),
                          ),
                          for (var i = 0; i < _crumbs.length; i++) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: Text('/', style: TextStyle(fontSize: PdFont.summary, color: c.text4)),
                            ),
                            GestureDetector(
                              onTap: i == _crumbs.length - 1 ? null : () => _goCrumb(i),
                              child: Text(
                                _crumbs[i].label,
                                style: TextStyle(
                                  fontSize: PdFont.summary,
                                  color: i == _crumbs.length - 1 ? c.text : c.text3,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _pickSort,
                    style: TextButton.styleFrom(
                      foregroundColor: c.text2,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: Icon(
                      _desc ? LucideIcons.arrowDownWideNarrow300 : LucideIcons.arrowUpNarrowWide300,
                      size: 16,
                    ),
                    label: Text(sortLabel, style: const TextStyle(fontSize: PdFont.summary)),
                  ),
                ],
              ),
            ),
            if (_loading)
              LinearProgressIndicator(minHeight: 2, color: c.accent, backgroundColor: Colors.transparent),
            Expanded(
              child: shown.isEmpty && !_loading
                  ? EmptyHint(
                      icon: LucideIcons.folderOpen300,
                      text: q.isNotEmpty
                          ? pdTr('没有找到匹配的文件')
                          : pdTr('还没有缓存的文件\n请在「文件」里点下载或长按文件/文件夹缓存到手机'),
                    )
                  : RefreshIndicator(
                      color: c.accent,
                      onRefresh: _load,
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final e = shown[i];
                          final picked = _selected.contains(e.relPath);
                          final sub = e.isDir
                              ? [
                                  if (e.childCount >= 0) pdTr('ZX0XZ 项', [e.childCount]),
                                  if (e.size > 0) formatSize(e.size),
                                  formatAgo(e.modTime),
                                ].where((s) => s.isNotEmpty).join(' · ')
                              : '${formatSize(e.size)} · ${formatAgo(e.modTime)}';
                          return Material(
                            color: c.card,
                            child: InkWell(
                              onTap: () => _enter(e),
                              onLongPress: () => _longPress(e),
                              child: Column(
                                children: [
                                  SizedBox(
                                    height: PdSize.fileItem,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: PdSize.gutter),
                                      child: Row(
                                        children: [
                                          if (_selecting) ...[
                                            Icon(
                                              picked ? LucideIcons.circleCheck300 : LucideIcons.circle300,
                                              size: 20,
                                              color: picked ? c.accent : c.text4,
                                            ),
                                            const SizedBox(width: 10),
                                          ],
                                          FileIcon(name: e.name, isDir: e.isDir),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  e.name,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(fontSize: PdFont.item, color: c.text),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  sub,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(fontSize: PdFont.time, color: c.text3),
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (!_selecting)
                                            IconButton(
                                              onPressed: () => _deleteSingle(e),
                                              tooltip: pdTr('删除'),
                                              visualDensity: VisualDensity.compact,
                                              icon: Icon(LucideIcons.trash2300, size: 18, color: c.text3),
                                            ),
                                          if (e.isDir && !_selecting)
                                            Icon(LucideIcons.chevronRight300, size: 18, color: c.text4),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (i < shown.length - 1)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 68),
                                      child: Container(height: PdSize.divider, color: c.divider),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
            if (_selecting)
              Container(
                color: c.bar,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Row(
                      children: [
                        TextButton(
                          onPressed: shown.isEmpty ? null : () => _toggleSelectAll(shown),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: Text(pdTr(allSelected ? '取消全选' : '全选')),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            pdTr('已选 ZX0XZ 项', [_selected.length]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: PdFont.summary, color: c.text2),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: _selected.isEmpty ? null : _deleteSelected,
                          style: FilledButton.styleFrom(backgroundColor: c.danger),
                          icon: const Icon(LucideIcons.trash2300, size: 16),
                          label: Text(pdTr('删除')),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
