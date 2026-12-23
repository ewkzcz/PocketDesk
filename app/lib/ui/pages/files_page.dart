/**
 * 文件页：切换工作区、面包屑路径、排序、当前目录过滤与全工作区搜索；右上角「+」上传文件、新建文件夹与文件；点击按类型查看，长按下载、重命名、移动、删除、复制路径、发给会话。
 */
library;

import '../../l10n/app_locale.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/offline_cache.dart';
import '../../core/phone_space.dart';
import '../../data/models.dart';
import '../../net/api.dart';
import '../file_kinds.dart';
import '../format.dart';
import '../pick.dart';
import '../tokens.dart';
import '../viewers/document_chat.dart';
import '../viewers/fetch.dart';
import '../viewers/open_file.dart';
import '../widgets.dart';
import 'chat_page.dart';
import 'dir_picker.dart';
import 'offline_cache_page.dart';
import 'session_actions.dart';

/** 排序方式 */
const _sorts = [('', '默认'), ('name', '名称'), ('time', '时间'), ('size', '大小')];

/**
 * FilesPage：工作区浏览；指定 openDir 时作为独立页面打开，直接定位到「此电脑」中的这个文件夹
 */
class FilesPage extends StatefulWidget {
  const FilesPage({super.key, this.openDir = '', this.workspaceId = ''});

  final String openDir;
  final String workspaceId;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  List<Workspace> _workspaces = [];
  Workspace? _ws;
  String _path = '';
  String _startPath = '';
  List<FileEntry> _entries = [];
  bool _readOnly = false;
  bool _loading = false;
  String _error = '';
  String _sort = '';
  bool _desc = false;
  bool _hidden = false;
  final _filter = TextEditingController();
  bool _global = false;
  List<FileEntry>? _results;
  HostScope? _scope;
  int _req = 0;
  bool _wasOnline = false;
  bool _opened = false;
  bool _selecting = false;
  final Set<String> _selected = {};
  Set<String> _cachedNames = const {};
  bool _caching = false;
  bool _cancelCache = false;
  int _cacheDone = 0;
  int _cacheTotal = 0;
  String _cacheName = '';

  @override
  void initState() {
    super.initState();
    OfflineCache.changes.addListener(_onCacheChanged);
  }

  void _onCacheChanged() {
    if (mounted) unawaited(_refreshCached());
  }

  Future<void> _refreshCached() async {
    final ws = _ws;
    if (ws == null || isPhoneWs(ws.id)) {
      if (mounted && _cachedNames.isNotEmpty) setState(() => _cachedNames = const {});
      return;
    }
    final app = context.read<AppState>();
    final names = await OfflineCache(app.paths.offlineDir).cachedChildNames(ws.id, _path);
    if (mounted) setState(() => _cachedNames = names);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = context.watch<AppState>().scope;
    if (scope != _scope) {
      _scope?.conn.removeListener(_onLink);
      scope?.conn.addListener(_onLink);
      _wasOnline = scope?.conn.online ?? false;
      _scope = scope;
      _ws = null;
      _path = '';
      _entries = [];
      _workspaces = [];
      if (scope != null) unawaited(_loadWorkspaces());
    }
  }

  @override
  void dispose() {
    OfflineCache.changes.removeListener(_onCacheChanged);
    _scope?.conn.removeListener(_onLink);
    _filter.dispose();
    super.dispose();
  }

  /** _onLink：连接恢复在线时，之前加载失败或还没有数据就自动重新加载 */
  void _onLink() {
    final online = _scope?.conn.online ?? false;
    if (online &&
        !_wasOnline &&
        !_loading &&
        (_error.isNotEmpty || _workspaces.isEmpty)) {
      unawaited(_loadWorkspaces());
    }
    _wasOnline = online;
  }

  /** _loadWorkspaces：读取工作区列表 */
  Future<void> _loadWorkspaces() async {
    final scope = _scope;
    if (scope == null) return;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await scope.conn.api.workspaces();
      if (!mounted || scope != _scope) return;
      scope.sessions.syncWorkspaces(list);
      // 默认工作目录在最前，「此电脑」放最后；初次打开默认工作目录
      // 手机自己的工作空间放在最后，两边都能在这里管理
      final sorted = [
        ...list.where((w) => w.isDefault),
        ...list.where((w) => !w.isDefault && !w.system),
        ...list.where((w) => w.system),
        _phoneWs(),
      ];
      final targetWs = widget.workspaceId.isNotEmpty
          ? list.where((w) => w.id == widget.workspaceId).firstOrNull
          : (widget.openDir.isNotEmpty
                ? list.where((w) => w.system).firstOrNull
                : null);
      if (widget.workspaceId.isNotEmpty && targetWs == null && !_opened) {
        setState(() {
          _workspaces = sorted;
          _ws = null;
          _error = pdTr('找不到这个工作区');
          _loading = false;
        });
        return;
      }
      final target = widget.workspaceId.isEmpty
          ? (targetWs == null ? '' : targetWs.relOf(widget.openDir))
          : widget.openDir;
      setState(() {
        _workspaces = sorted;
        _ws = targetWs != null && !_opened
            ? targetWs
            : sorted.where((w) => w.id == _ws?.id).firstOrNull ??
                  sorted.firstOrNull;
      });
      if (_ws != null) {
        if ((widget.workspaceId.isNotEmpty || widget.openDir.isNotEmpty) &&
            !_opened) {
          _path = target;
          _startPath = target;
          _opened = true;
        } else if (_ws!.system && _path.isEmpty) {
          _path = _ws!.home;
        }
        await _load();
      } else {
        setState(() => _loading = false);
      }
    } on ApiException catch (e) {
      // 电脑不在线时仍可管理手机上的文件
      if (mounted) {
        setState(() {
          _workspaces = [_phoneWs()];
          _ws = null;
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  /** _phoneWs：手机自己的工作空间 */
  Workspace _phoneWs() =>
      phoneWorkspace(context.read<AppState>().phone.root, readOnly: false);

  /** _onPhone：当前是否在管理手机的工作空间 */
  bool get _onPhone => _ws != null && isPhoneWs(_ws!.id);

  /** _canGoUp：当前目录还能回到上一级；置顶打开时的起始目录由页面返回处理 */
  bool get _canGoUp =>
      _path.isNotEmpty && (_path != _startPath || widget.openDir.isEmpty);

  /**
   * _loadPhone：读取手机工作空间里的当前目录
   */
  Future<void> _loadPhone() async {
    final phone = context.read<AppState>().phone;
    final req = ++_req;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final r = await phone.handle('list', {
        'path': _path,
      }, _scope!.conn) as Map<String, Object?>;
      if (!mounted || req != _req) return;
      final list = [
        for (final m in (r['entries'] as List).cast<Map<String, Object>>())
          if (_hidden || !(m['name'] as String).startsWith('.'))
            FileEntry(
              name: m['name'] as String,
              path: _path.isEmpty ? m['name'] as String : '$_path/${m['name']}',
              isDir: m['isDir'] as bool,
              size: m['size'] as int,
              modTime: m['modTime'] as int,
            ),
      ];
      list.sort((a, b) {
        if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
        final c = switch (_sort) {
          'time' => a.modTime.compareTo(b.modTime),
          'size' => a.size.compareTo(b.size),
          _ => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        };
        return _desc ? -c : c;
      });
      setState(() {
        _entries = list;
        _readOnly = false;
      });
    } on PhoneFsError catch (e) {
      if (mounted && req == _req) setState(() => _error = e.message);
    } on FileSystemException {
      if (mounted && req == _req) {
        setState(() => _error = pdTr('手机没有授权访问这个文件夹'));
      }
    } finally {
      if (mounted && req == _req) setState(() => _loading = false);
    }
  }

  /**
   * _load：读取当前目录
   *
   * 处理流程：
   * 1、记录请求序号，丢弃过期的响应
   * 2、按排序与隐藏文件设置请求电脑
   */
  Future<void> _load() async {
    final ws = _ws;
    final scope = _scope;
    if (ws == null || scope == null) return;
    if (isPhoneWs(ws.id)) return _loadPhone();
    // 1、序号
    final req = ++_req;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      // 2、请求
      final r = await scope.conn.api.list(
        ws.id,
        _path.isEmpty ? '.' : _path,
        sort: _sort,
        desc: _desc,
        hidden: _hidden,
      );
      if (!mounted || req != _req) return;
      setState(() {
        _entries = r.entries;
        _readOnly = r.readOnly || ws.readOnly;
        _selected.removeWhere((p) => !r.entries.any((e) => e.path == p));
      });
      unawaited(_refreshCached());
    } on ApiException catch (e) {
      if (mounted && req == _req) setState(() => _error = e.message);
    } finally {
      if (mounted && req == _req) setState(() => _loading = false);
    }
  }

  /** _cd：进入目录 */
  void _cd(String p) {
    _path = p == '.' ? '' : p;
    _filter.clear();
    _results = null;
    _global = false;
    _selecting = false;
    _selected.clear();
    _load();
  }

  /** _up：返回上一级 */
  void _up() {
    final parts = _path.split('/')..removeLast();
    _cd(parts.join('/'));
  }

  /** _search：全工作区搜索 */
  Future<void> _search(String q) async {
    final ws = _ws;
    if (ws == null || q.trim().isEmpty) return;
    setState(() => _loading = true);
    try {
      if (isPhoneWs(ws.id)) {
        final root = context.read<AppState>().phone.root;
        final key = q.trim().toLowerCase();
        final found = <FileEntry>[];
        await for (final e in Directory(
          root,
        ).list(recursive: true, followLinks: false)) {
          final name = e.path.substring(e.path.lastIndexOf('/') + 1);
          if (!name.toLowerCase().contains(key)) continue;
          final st = await e.stat();
          found.add(
            FileEntry(
              name: name,
              path: e.path.substring(root.length + 1),
              isDir: st.type == FileSystemEntityType.directory,
              size: st.size,
              modTime: st.modified.millisecondsSinceEpoch,
            ),
          );
          if (found.length >= 200) break;
        }
        if (mounted) setState(() => _results = found);
        return;
      }
      final r = await _scope!.conn.api.search(ws.id, q.trim());
      if (mounted) setState(() => _results = r);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    } on FileSystemException {
      if (mounted) toast(context, pdTr('手机没有授权访问这个文件夹'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /** _pickSort：选择排序方式 */
  Future<void> _pickSort() async {
    final i = await actionSheet(context, [
      for (final s in _sorts)
        SheetAction(
          pdTr(s.$2),
          icon: _sort == s.$1 ? LucideIcons.check300 : null,
        ),
      SheetAction(
        _desc ? pdTr('改为升序') : pdTr('改为降序'),
        icon: LucideIcons.arrowUpDown300,
      ),
    ], title: pdTr('排序方式'));
    if (i == null) return;
    setState(() {
      if (i < _sorts.length) {
        _sort = _sorts[i].$1;
      } else {
        _desc = !_desc;
      }
    });
    await _load();
  }

  /** _more：右上角菜单 */
  Future<void> _more() async {
    final i = await actionSheet(context, [
      SheetAction(
        _hidden ? pdTr('不显示隐藏文件') : pdTr('显示隐藏文件'),
        icon: _hidden ? LucideIcons.eyeOff300 : LucideIcons.eye300,
      ),
      SheetAction(pdTr('刷新'), icon: LucideIcons.refreshCw300),
      if (!_onPhone) SheetAction(pdTr('多选缓存到手机'), icon: LucideIcons.listChecks300),
      SheetAction(pdTr('查看离线缓存'), icon: LucideIcons.fileDown300),
    ]);
    if (i == null || !mounted) return;
    if (i == 0) {
      setState(() => _hidden = !_hidden);
      await _load();
    } else if (i == 1) {
      await _load();
    } else if (!_onPhone && i == 2) {
      setState(() => _selecting = true);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const OfflineCachePage()),
      );
    }
  }

  /** _cacheToPhone：把选中的文件或文件夹递归下载并缓存到手机离线目录 */
  Future<void> _cacheToPhone(List<FileEntry> targets) async {
    final ws = _ws;
    final scope = _scope;
    if (ws == null || scope == null || isPhoneWs(ws.id) || targets.isEmpty) return;
    if (_caching) {
      toast(context, pdTr('正在缓存其他任务，请稍候'));
      return;
    }
    final app = context.read<AppState>();
    setState(() {
      _caching = true;
      _cancelCache = false;
      _cacheDone = 0;
      _cacheTotal = targets.length;
      _cacheName = targets.first.name;
    });
    try {
      final res = await OfflineCache(app.paths.offlineDir).downloadBatch(
        scope: scope,
        ws: ws,
        entries: targets,
        hidden: _hidden,
        isCanceled: () => _cancelCache || !mounted,
        onProgress: (done, total, name) {
          if (!mounted) return;
          setState(() {
            _cacheDone = done;
            _cacheTotal = total;
            _cacheName = name;
          });
        },
      );
      if (!mounted) return;
      if (_cancelCache) {
        toast(context, pdTr('已取消缓存，已保留已完成的 ZX0XZ 个文件', [res.done]));
      } else if (res.total == 0) {
        toast(context, pdTr('所选文件夹为空，已创建离线目录'));
      } else if (res.failed > 0) {
        toast(context, pdTr('已缓存 ZX0XZ 个文件，ZX1XZ 个失败', [res.done, res.failed]));
      } else {
        toast(context, pdTr('已缓存 ZX0XZ 个文件到离线目录', [res.done]));
      }
      await _refreshCached();
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
    } finally {
      if (mounted) {
        setState(() {
          _caching = false;
          _cancelCache = false;
        });
      }
    }
  }

  /**
   * _add：上传文件到当前目录、新建文件夹或文件
   *
   * 处理流程：
   * 1、上传：选中的文件直接存到电脑上的当前目录，全部完成后刷新
   * 2、新建文件：创建空文件后打开编辑
   */
  Future<void> _add() async {
    final ws = _ws!;
    final scope = _scope!;
    final i = await actionSheet(
      context,
      [
        SheetAction(pdTr('上传文件'), icon: LucideIcons.upload300),
        SheetAction(pdTr('上传图片或视频'), icon: LucideIcons.image300),
        SheetAction(pdTr('新建文件夹'), icon: LucideIcons.folderPlus300),
        SheetAction(pdTr('新建文件'), icon: LucideIcons.filePlus300),
      ],
      title: pdTr('当前目录：ZX0XZ', [
        _path.isEmpty ? ws.name : _path.split('/').last,
      ]),
    );
    if (i == null || !mounted) return;
    final dir = _path.isEmpty ? '.' : _path;
    switch (i) {
      // 1、上传
      case 0 || 1:
        final files = i == 0
            ? await pickFiles(context.read<AppState>().paths.temp)
            : await pickImages();
        if (files.isEmpty || !mounted) return;
        if (!await confirmSend(context, [
              for (final f in files) f.name,
            ], to: _onPhone ? pdTr('手机') : pdTr('电脑')) ||
            !mounted) {
          return;
        }
        if (_onPhone) {
          await _copyToPhone(files);
          return;
        }
        final tasks = [
          for (final f in files)
            await scope.transfers.upload(
              f.path,
              name: f.name,
              mime: f.mime,
              target: 'ws:${ws.id}:$_path',
            ),
        ];
        if (mounted) {
          toast(context, pdTr('正在上传 ZX0XZ 个文件，完成后自动刷新', [tasks.length]));
        }
        unawaited(
          Future.wait(tasks.map(scope.transfers.wait)).then((_) {
            if (mounted) _load();
          }),
        );
      case 2:
        final name = await inputDialog(
          context,
          title: pdTr('新建文件夹'),
          hint: pdTr('文件夹名称'),
        );
        if (name == null || name.trim().isEmpty) return;
        await _op(
          () => _onPhone
              ? context.read<AppState>().phone.handle('mkdir', {
                  'path': _path,
                  'name': name.trim(),
                }, scope.conn)
              : scope.conn.api.op(ws.id, 'mkdir', dir, name: name.trim()),
        );
      // 2、新建文件
      case 3:
        final name = (await inputDialog(
          context,
          title: pdTr('新建文件'),
          initial: pdTr('新建文本.txt'),
          hint: pdTr('文件名，例如 笔记.md'),
        ))?.trim();
        if (name == null || name.isEmpty || name.contains('/')) return;
        final path = _path.isEmpty ? name : '$_path/$name';
        if (!mounted) return;
        if (_onPhone) {
          final f = File('${context.read<AppState>().phone.root}/$path');
          if (await f.exists()) {
            if (mounted) toast(context, pdTr('已有同名文件'));
            return;
          }
          try {
            await f.create(recursive: true);
          } on FileSystemException {
            if (mounted) toast(context, pdTr('手机没有授权访问这个文件夹'));
          }
          await _load();
          return;
        }
        try {
          await scope.conn.api.saveFile(ws.id, path, const [], create: true);
        } on ApiException catch (e) {
          if (mounted) toast(context, e.message);
          return;
        }
        await _load();
        if (!mounted) return;
        await openWorkspaceFile(
          context,
          ws: ws,
          entry: FileEntry(
            name: name,
            path: path,
            isDir: false,
            size: 0,
            modTime: 0,
          ),
          siblings: const [],
        );
    }
  }

  /** _copyToPhone：把选中的文件存到手机工作空间的当前目录，重名加序号 */
  Future<void> _copyToPhone(List<Picked> files) async {
    final phone = context.read<AppState>().phone;
    await phone.refresh();
    if (!phone.permitted) {
      if (mounted) toast(context, pdTr('手机还没授权访问存储，请在「我 → 手机工作空间」授权'));
      return;
    }
    final dir = Directory(_path.isEmpty ? phone.root : '${phone.root}/$_path');
    try {
      await dir.create(recursive: true);
      for (final f in files) {
        final name = f.name.isEmpty ? f.path.split('/').last : f.name;
        var target = '${dir.path}/$name';
        final dot = name.lastIndexOf('.');
        for (
          var n = 1;
          await FileSystemEntity.type(target, followLinks: false) !=
              FileSystemEntityType.notFound;
          n++
        ) {
          target =
              '${dir.path}/${dot > 0 ? name.substring(0, dot) : name} ($n)${dot > 0 ? name.substring(dot) : ''}';
        }
        await File(f.path).copy(target);
      }
      if (mounted) toast(context, pdTr('已存到手机'));
    } on FileSystemException {
      if (mounted) toast(context, pdTr('手机没有授权访问这个文件夹'));
    }
    await _load();
  }

  /** _op：执行文件操作并刷新 */
  Future<void> _op(Future<Object?> Function() f, {String done = ''}) async {
    try {
      await f();
      if (mounted && done.isNotEmpty) toast(context, done);
    } on ApiException catch (e) {
      if (mounted) toast(context, e.message);
    } on PhoneFsError catch (e) {
      if (mounted) toast(context, e.message);
    } on FileSystemException {
      if (mounted) toast(context, pdTr('手机没有授权访问这个文件夹'));
    }
    await _load();
  }

  /** _askFolderAgent：选择电脑上的 Agent，在这个文件夹直接新建会话 */
  Future<void> _askFolderAgent(String rel, String name) async {
    final ws = _ws;
    final scope = _scope;
    if (ws == null || scope == null || _onPhone) return;
    if (scope.conn.status?.features.agents == false) {
      toast(context, pdTr('Agent 功能未开启，请在电脑端设置中开启'));
      return;
    }
    final agents =
        scope.conn.status?.agents.where((a) => a.installed).toList() ??
        const <AgentInfo>[];
    if (agents.isEmpty) {
      toast(context, pdTr('电脑上没有已安装的 Agent'));
      return;
    }
    final i = await actionSheet(context, [
      for (final agent in agents)
        SheetAction(agent.label, icon: LucideIcons.bot300),
    ], title: pdTr('用 Agent 提问此文件夹'));
    if (i == null || !mounted) return;
    final agent = agents[i];
    await newAgentSessionAt(
      context,
      kind: agent.kind,
      workspaceId: ws.id,
      cwd: rel.isEmpty ? '.' : rel,
      title: '$name · ${agent.label}',
      instruction: '用户正在查看文件夹「$name」。请结合这个目录中的文件回答用户问题，必要时先读取相关文件。',
    );
  }

  /**
   * _longPress：长按菜单
   */
  Future<void> _longPress(FileEntry e) async {
    final ws = _ws!;
    final scope = _scope!;
    final onPhone = _onPhone;
    final phone = context.read<AppState>().phone;
    final canEdit =
        onPhone ||
        (!_readOnly && (scope.conn.status?.features.fileEdit ?? true));
    final items = <(SheetAction, Future<void> Function())>[
      if (e.isDir && !onPhone)
        (
          SheetAction(
            pdTr('用 Agent 提问此文件夹'),
            icon: LucideIcons.messageSquarePlus300,
          ),
          () => _askFolderAgent(e.path, e.name),
        ),
      if (!onPhone)
        (
          SheetAction(
            e.isDir ? pdTr('缓存文件夹到手机') : pdTr('缓存到手机'),
            icon: LucideIcons.fileDown300,
          ),
          () => _cacheToPhone([e]),
        ),
      if (!onPhone)
        (
          SheetAction(pdTr('多选缓存到手机'), icon: LucideIcons.listChecks300),
          () async {
            setState(() {
              _selecting = true;
              _selected.add(e.path);
            });
          },
        ),
      if (!e.isDir && !onPhone)
        (
          SheetAction(pdTr('下载到手机'), icon: LucideIcons.download300),
          () async {
            await scope.transfers.download(
              'ws:${ws.id}:${e.path}',
              e.name,
              e.size,
            );
            if (mounted) toast(context, pdTr('已加入传输队列'));
          },
        ),
      if (!e.isDir && !onPhone && isDocumentFile(e.name))
        (
          SheetAction(pdTr('问文档'), icon: LucideIcons.messagesSquare300),
          () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    DocumentChatPage(ws: ws, path: e.path, api: scope.conn.api),
              ),
            );
          },
        ),
      if (canEdit)
        (
          SheetAction(pdTr('重命名'), icon: LucideIcons.pencil300),
          () async {
            final n = await inputDialog(
              context,
              title: pdTr('重命名'),
              initial: e.name,
            );
            if (n == null || n.trim().isEmpty || n.trim() == e.name) return;
            await _op(
              () => onPhone
                  ? phone.handle('rename', {
                      'path': e.path,
                      'name': n.trim(),
                    }, scope.conn)
                  : scope.conn.api.op(ws.id, 'rename', e.path, name: n.trim()),
            );
          },
        ),
      if (canEdit && !onPhone)
        (
          SheetAction(pdTr('移动'), icon: LucideIcons.folderInput300),
          () async {
            final dest = await pickDir(
              context,
              ws: ws,
              title: pdTr('移动到'),
              action: pdTr('移动到这里'),
            );
            if (dest == null) return;
            await _op(
              () => scope.conn.api.op(ws.id, 'move', e.path, dest: dest),
              done: pdTr('已移动'),
            );
          },
        ),
      if (e.isDir && !onPhone)
        (
          SheetAction(
            context.read<AppState>().scope!.sessions.isDocumentPinned(
                  ws.id,
                  e.path,
                )
                ? pdTr('取消置顶文件夹')
                : pdTr('置顶文件夹'),
            icon: LucideIcons.pin300,
          ),
          () async {
            final pinned = context
                .read<AppState>()
                .scope!
                .sessions
                .isDocumentPinned(ws.id, e.path);
            await context.read<AppState>().scope!.sessions.setDocumentPin(
              ws.id,
              e.path,
              !pinned,
              isDir: e.isDir,
            );
          },
        ),
      (
        SheetAction(pdTr('复制路径'), icon: LucideIcons.copy300),
        () async {
          await Clipboard.setData(
            ClipboardData(text: onPhone ? '${phone.root}/${e.path}' : e.path),
          );
          if (mounted) toast(context, pdTr('已复制'));
        },
      ),
      if (!e.isDir && !onPhone)
        (
          SheetAction(pdTr('发给会话'), icon: LucideIcons.send300),
          () => _sendToSession(e),
        ),
      if (canEdit)
        (
          SheetAction(pdTr('删除'), icon: LucideIcons.trash2300, danger: true),
          () async {
            final ok = await confirm(
              context,
              title: pdTr('删除「ZX0XZ」', [e.name]),
              message: onPhone
                  ? pdTr('会从手机上永久删除，无法恢复。')
                  : pdTr('文件会移到电脑的回收站，可以在电脑上恢复。'),
              ok: pdTr('删除'),
              danger: true,
            );
            if (ok) {
              await _op(
                () => onPhone
                    ? phone.handle('delete', {
                        'paths': [e.path],
                      }, scope.conn)
                    : scope.conn.api.op(ws.id, 'delete', e.path),
                done: onPhone ? pdTr('已删除') : pdTr('已移到回收站'),
              );
            }
          },
        ),
    ];
    final i = await actionSheet(context, [
      for (final x in items) x.$1,
    ], title: e.name);
    if (i != null) await items[i].$2();
  }

  /** _sendToSession：把文件路径发到同一工作区的 Agent 会话输入框 */
  Future<void> _sendToSession(FileEntry e) async {
    final sessions = _scope!.sessions.sessions
        .where((s) => s.isAgent && s.workspaceId == _ws!.id)
        .toList();
    if (sessions.isEmpty) {
      toast(context, pdTr('这个工作区还没有 Agent 会话'));
      return;
    }
    final i = await actionSheet(context, [
      for (final s in sessions) SheetAction(sessionTitle(s)),
    ], title: pdTr('发给哪个会话'));
    if (i == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatPage(
          sessionId: sessions[i].id,
          draft: pdTr('请查看工作区文件 `ZX0XZ` ', [e.path]),
        ),
      ),
    );
  }

  /** _open：点击文件或文件夹 */
  void _open(FileEntry e, List<FileEntry> siblings) {
    if (_selecting) {
      setState(() {
        if (!_selected.remove(e.path)) _selected.add(e.path);
      });
      return;
    }
    if (e.isDir) {
      _cd(e.path);
      return;
    }
    openWorkspaceFile(
      context,
      ws: _ws!,
      entry: e,
      siblings: siblings.where((x) => !x.isDir).toList(),
      readOnly: _readOnly,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final scope = _scope;
    if (scope == null) {
      return Scaffold(
        appBar: PdBar(
          title: pdTr('文件'),
          actions: [
            PdIconButton(
              icon: LucideIcons.fileDown300,
              tooltip: pdTr('离线缓存'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const OfflineCachePage()),
              ),
            ),
          ],
        ),
        body: EmptyHint(
          icon: LucideIcons.folder300,
          text: pdTr('配对电脑后可以浏览电脑上的工作区'),
          action: pdTr('查看离线缓存'),
          onAction: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const OfflineCachePage()),
          ),
        ),
      );
    }
    final q = _filter.text.trim().toLowerCase();
    final shown =
        _results ??
        (q.isEmpty || _global
            ? _entries
            : _entries.where((e) => e.name.toLowerCase().contains(q)).toList());
    final parts = _path.isEmpty ? <String>[] : _path.split('/');
    final sortLabel = pdTr(_sorts.firstWhere((s) => s.$1 == _sort).$2);
    final allSelected =
        shown.isNotEmpty && shown.every((e) => _selected.contains(e.path));
    return PopScope(
      canPop: !_selecting && _results == null && !_canGoUp,
      onPopInvokedWithResult: (did, _) {
        if (did) return;
        if (_selecting) {
          setState(() {
            _selecting = false;
            _selected.clear();
          });
        } else if (_results != null) {
          setState(() {
            _results = null;
            _filter.clear();
          });
        } else {
          _up();
        }
      },
      child: Scaffold(
        appBar: PdBar(
          title: _selecting
              ? pdTr('已选 ZX0XZ 项', [_selected.length])
              : pdTr('文件'),
          leading: _selecting
              ? PdIconButton(
                  icon: LucideIcons.x300,
                  tooltip: pdTr('取消'),
                  onTap: () => setState(() {
                    _selecting = false;
                    _selected.clear();
                  }),
                )
              : _canGoUp
                  ? PdIconButton(
                      icon: LucideIcons.chevronLeft300,
                      tooltip: pdTr('上一级'),
                      onTap: _up,
                    )
                  : (widget.openDir.isNotEmpty
                        ? PdIconButton(
                            icon: LucideIcons.chevronLeft300,
                            tooltip: pdTr('返回'),
                            onTap: () => Navigator.of(context).maybePop(),
                          )
                        : null),
          actions: _selecting
              ? [
                  PdIconButton(
                    icon: LucideIcons.checkCheck300,
                    tooltip: pdTr(allSelected ? '取消全选' : '全选'),
                    color: allSelected ? c.accent : null,
                    onTap: shown.isEmpty
                        ? null
                        : () => setState(() {
                              if (allSelected) {
                                _selected.clear();
                              } else {
                                for (final e in shown) {
                                  _selected.add(e.path);
                                }
                              }
                            }),
                  ),
                ]
              : [
                  if (_ws != null && !_readOnly)
                    PdIconButton(
                      icon: LucideIcons.circlePlus300,
                      tooltip: pdTr('上传或新建'),
                      onTap: _add,
                    ),
                  if (_ws != null && !_onPhone)
                    PdIconButton(
                      icon: LucideIcons.listChecks300,
                      tooltip: pdTr('多选缓存到手机'),
                      onTap: () => setState(() => _selecting = true),
                    ),
                  if (_ws != null && !_onPhone)
                    PdIconButton(
                      icon: LucideIcons.messageSquarePlus300,
                      tooltip: pdTr('用 Agent 提问此文件夹'),
                      onTap: () => _askFolderAgent(
                        _path,
                        _path.isEmpty ? _ws!.name : _path.split('/').last,
                      ),
                    ),
                  PdIconButton(
                    icon: LucideIcons.ellipsis300,
                    tooltip: pdTr('更多'),
                    onTap: _ws == null ? null : _more,
                  ),
                ],
        ),
        body: Column(
          children: [
            // 工作区切换
            if (_workspaces.length > 1 ||
                (_error.isNotEmpty && _workspaces.isNotEmpty))
              SizedBox(
                height: 46,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  itemCount: _workspaces.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final w = _workspaces[i];
                    final on = w.id == _ws?.id;
                    return GestureDetector(
                      onTap: () {
                        if (on) return;
                        setState(() {
                          _ws = w;
                          _error = '';
                          _startPath = w.system ? w.home : '';
                        });
                        // 此电脑从个人文件夹开始，可以一级级返回到根目录
                        _cd(w.system ? w.home : '');
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: on ? c.accent : c.card,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Text(
                          w.name,
                          style: TextStyle(
                            fontSize: PdFont.summary,
                            color: on ? Colors.white : c.text2,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            // 搜索
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: SearchField(
                controller: _filter,
                hint: _global ? pdTr('搜索整个工作区') : pdTr('查找当前目录（长按搜全部）'),
                onChanged: (_) => setState(() {
                  if (_filter.text.isEmpty) _results = null;
                }),
                onSubmitted: (v) {
                  if (_global) _search(v);
                },
                onLongPress: () {
                  setState(() {
                    _global = !_global;
                    _results = null;
                  });
                  toast(
                    context,
                    _global ? pdTr('已切换为全工作区搜索') : pdTr('已切换为当前目录查找'),
                  );
                },
              ),
            ),
            if (_global) _GlobalSubmit(onSubmit: () => _search(_filter.text)),
            // 面包屑与排序
            Padding(
              padding: const EdgeInsets.fromLTRB(PdSize.gutter, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    // 路径较长时滚到末尾显示当前目录，较短时靠左
                    child: LayoutBuilder(
                      builder: (context, box) => SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        reverse: true,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minWidth: box.maxWidth),
                          child: Row(
                            children: [
                              _Crumb(
                                text: _ws?.name ?? '',
                                active: parts.isEmpty,
                                onTap: () => _cd(''),
                              ),
                              for (var i = 0; i < parts.length; i++) ...[
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  child: Text(
                                    '/',
                                    style: TextStyle(
                                      fontSize: PdFont.summary,
                                      color: c.text4,
                                    ),
                                  ),
                                ),
                                _Crumb(
                                  text: parts[i],
                                  active: i == parts.length - 1,
                                  onTap: () =>
                                      _cd(parts.sublist(0, i + 1).join('/')),
                                ),
                              ],
                            ],
                          ),
                        ),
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
                      _desc
                          ? LucideIcons.arrowDownWideNarrow300
                          : LucideIcons.arrowUpNarrowWide300,
                      size: 16,
                    ),
                    label: Text(
                      sortLabel,
                      style: const TextStyle(fontSize: PdFont.summary),
                    ),
                  ),
                ],
              ),
            ),
            if (_caching)
              Container(
                color: c.accentSoft,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        pdTr('正在缓存：ZX0XZ/ZX1XZ · ZX2XZ', [_cacheDone, _cacheTotal, _cacheName]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: PdFont.tiny, color: c.accent),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _cancelCache = true),
                      style: TextButton.styleFrom(
                        minimumSize: Size.zero,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(pdTr('取消')),
                    ),
                  ],
                ),
              ),
            if (_loading)
              LinearProgressIndicator(
                minHeight: 2,
                color: c.accent,
                backgroundColor: Colors.transparent,
              ),
            Expanded(
              child: _error.isNotEmpty
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        EmptyHint(
                          icon: _onPhone
                              ? LucideIcons.folderX300
                              : LucideIcons.wifiOff300,
                          text: _error,
                          action: pdTr('重试'),
                          onAction: _ws == null ? _loadWorkspaces : _load,
                        ),
                        if (!_onPhone) ...[
                          const SizedBox(height: 4),
                          TextButton.icon(
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const OfflineCachePage(),
                              ),
                            ),
                            icon: const Icon(LucideIcons.fileDown300, size: 16),
                            label: Text(pdTr('查看已缓存的离线文件')),
                          ),
                        ],
                      ],
                    )
                  : _ws == null && !_loading
                  ? EmptyHint(
                      icon: LucideIcons.folderX300,
                      text: pdTr('电脑上还没有添加工作区\n请在电脑端设置中添加'),
                    )
                  : shown.isEmpty && !_loading
                  ? EmptyHint(
                      icon: LucideIcons.folderOpen300,
                      text: _results != null
                          ? pdTr('没有找到匹配的文件')
                          : pdTr('这里是空的'),
                    )
                  : RefreshIndicator(
                      color: c.accent,
                      onRefresh: _load,
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: shown.length,
                        itemBuilder: (_, i) => _FileRow(
                          e: shown[i],
                          showPath: _results != null,
                          last: i == shown.length - 1,
                          selecting: _selecting,
                          selected: _selected.contains(shown[i].path),
                          cached: !_onPhone && _cachedNames.contains(shown[i].name),
                          onTap: () => _open(shown[i], shown),
                          onLongPress: () => _longPress(shown[i]),
                          onDownload: !_onPhone && !_selecting
                              ? () => unawaited(_cacheToPhone([shown[i]]))
                              : null,
                          onAgent: !_selecting && shown[i].isDir && !_onPhone
                              ? () => _askFolderAgent(
                                  shown[i].path,
                                  shown[i].name,
                                )
                              : null,
                        ),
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
                          onPressed: shown.isEmpty
                              ? null
                              : () => setState(() {
                                    if (allSelected) {
                                      _selected.clear();
                                    } else {
                                      for (final e in shown) {
                                        _selected.add(e.path);
                                      }
                                    }
                                  }),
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
                          onPressed: _selected.isEmpty || _caching
                              ? null
                              : () {
                                  final targets = [
                                    for (final e in shown)
                                      if (_selected.contains(e.path)) e,
                                  ];
                                  setState(() {
                                    _selecting = false;
                                    _selected.clear();
                                  });
                                  unawaited(_cacheToPhone(targets));
                                },
                          icon: const Icon(LucideIcons.fileDown300, size: 16),
                          label: Text(pdTr('缓存到手机')),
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

/** _GlobalSubmit：全局搜索按钮 */
class _GlobalSubmit extends StatelessWidget {
  const _GlobalSubmit({required this.onSubmit});

  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: TextButton(onPressed: onSubmit, child: Text(pdTr('在整个工作区中搜索'))),
  );
}

/** _Crumb：面包屑中的一段 */
class _Crumb extends StatelessWidget {
  const _Crumb({required this.text, required this.active, required this.onTap});

  final String text;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: active ? null : onTap,
    child: Text(
      text,
      style: TextStyle(
        fontSize: PdFont.summary,
        color: active ? context.pd.text : context.pd.text3,
      ),
    ),
  );
}

/**
 * _FileRow：文件或文件夹一行
 */
class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.e,
    required this.onTap,
    required this.onLongPress,
    required this.last,
    this.onAgent,
    this.onDownload,
    this.selecting = false,
    this.selected = false,
    this.cached = false,
    this.showPath = false,
  });

  final FileEntry e;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback? onAgent;
  final VoidCallback? onDownload;
  final bool selecting;
  final bool selected;
  final bool cached;
  final bool last;
  final bool showPath;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final sub = showPath
        ? e.path
        : e.isDir
        ? [
            if (e.childCount >= 0) pdTr('ZX0XZ 项', [e.childCount]),
            formatAgo(e.modTime),
          ].where((s) => s.isNotEmpty).join(' · ')
        : '${formatSize(e.size)} · ${formatAgo(e.modTime)}';
    return Material(
      color: c.card,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        child: Column(
          children: [
            SizedBox(
              height: PdSize.fileItem,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: PdSize.gutter),
                child: Row(
                  children: [
                    if (selecting) ...[
                      Icon(
                        selected ? LucideIcons.circleCheck300 : LucideIcons.circle300,
                        size: 20,
                        color: selected ? c.accent : c.text4,
                      ),
                      const SizedBox(width: 10),
                    ],
                    FileIcon(
                      name: e.name,
                      isDir: e.isDir,
                      dateFolder: e.dateFolder,
                    ),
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
                            style: TextStyle(
                              fontSize: PdFont.item,
                              color: c.text,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: PdFont.time,
                              color: c.text3,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (onDownload != null)
                      IconButton(
                        onPressed: onDownload,
                        tooltip: pdTr(cached ? '已缓存（点按更新）' : '缓存到手机'),
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          cached ? LucideIcons.circleCheck300 : LucideIcons.download300,
                          size: 18,
                          color: cached ? c.accent : c.text3,
                        ),
                      ),
                    if (onAgent != null)
                      IconButton(
                        onPressed: onAgent,
                        tooltip: pdTr('用 Agent 提问此文件夹'),
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          LucideIcons.messageSquarePlus300,
                          size: 20,
                          color: c.text2,
                        ),
                      ),
                    if (e.isDir && !selecting)
                      Icon(
                        LucideIcons.chevronRight300,
                        size: 18,
                        color: c.text4,
                      ),
                  ],
                ),
              ),
            ),
            if (!last)
              Padding(
                padding: const EdgeInsets.only(left: 68),
                child: Container(height: PdSize.divider, color: c.divider),
              ),
          ],
        ),
      ),
    );
  }
}
