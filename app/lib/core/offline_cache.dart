/**
 * 手机端离线文件缓存：从电脑工作区下载单个文件或整套文件夹到 App 专属本地目录，离线时也能随时打开、查找与单选/多选删除。
 */
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/models.dart';
import '../ui/viewers/fetch.dart';
import 'app_state.dart';

/** OfflineEntry：离线缓存列表中的一行（顶层为工作区文件夹，内层为具体目录或文件） */
class OfflineEntry {
  const OfflineEntry({
    required this.name,
    required this.relPath,
    required this.absPath,
    required this.isDir,
    required this.size,
    required this.modTime,
    this.childCount = -1,
    this.isWorkspaceRoot = false,
  });

  final String name;
  final String relPath;
  final String absPath;
  final bool isDir;
  final int size;
  final int modTime;
  final int childCount;
  final bool isWorkspaceRoot;

  FileEntry toFileEntry() => FileEntry(
        name: name,
        path: relPath,
        isDir: isDir,
        size: size,
        modTime: modTime,
        childCount: childCount,
      );
}

/** OfflineSummary：离线缓存整体用量统计 */
class OfflineSummary {
  const OfflineSummary({required this.fileCount, required this.totalBytes});

  final int fileCount;
  final int totalBytes;
}

/**
 * OfflineCache：App 专属离线文件夹管理器
 */
class OfflineCache {
  OfflineCache(this.root);

  final Directory root;

  /** 全局变更通知：下载或删除离线文件后通知「发现」与文件列表刷新 */
  static final ChangeNotifier changes = _OfflineChanges();

  static void notifyChanged() => (changes as _OfflineChanges).bump();

  static String wsFolderKey(String wsId) =>
      wsId.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

  File get _metaFile => File('${root.path}${Platform.pathSeparator}.pd_meta.json');

  static bool _isMetaOrTemp(String name) =>
      name == '.pd_meta.json' || name.endsWith('.part') || name.endsWith('.etag');

  Future<Map<String, String>> _loadMeta() async {
    try {
      if (!await _metaFile.exists()) return {};
      final raw = jsonDecode(await _metaFile.readAsString());
      if (raw is Map) {
        return {
          for (final e in raw.entries) '${e.key}': '${e.value}',
        };
      }
    } catch (_) {}
    return {};
  }

  Future<void> _saveMeta(Map<String, String> meta) async {
    try {
      await root.create(recursive: true);
      await _metaFile.writeAsString(jsonEncode(meta));
    } catch (_) {}
  }

  Future<void> _recordWorkspaceName(Workspace ws) async {
    final meta = await _loadMeta();
    final k = wsFolderKey(ws.id);
    if (meta[k] == ws.name) return;
    meta[k] = ws.name;
    await _saveMeta(meta);
  }

  String _safeResolve(String relPath) {
    final parts = relPath
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    return parts.isEmpty
        ? root.path
        : '${root.path}${Platform.pathSeparator}${parts.join(Platform.pathSeparator)}';
  }

  File fileFor(String wsId, String wsRelPath) {
    final wsKey = wsFolderKey(wsId);
    final clean = wsRelPath
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .join('/');
    return File(_safeResolve(clean.isEmpty ? wsKey : '$wsKey/$clean'));
  }

  Directory dirFor(String wsId, String wsRelPath) {
    final wsKey = wsFolderKey(wsId);
    final clean = wsRelPath
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .join('/');
    return Directory(_safeResolve(clean.isEmpty ? wsKey : '$wsKey/$clean'));
  }

  /** cachedChildNames：查询电脑某个工作区目录下，已缓存到本机的直接子文件或子目录名集合 */
  Future<Set<String>> cachedChildNames(String wsId, String parentRelPath) async {
    final dir = dirFor(wsId, parentRelPath);
    if (!await dir.exists()) return const {};
    final out = <String>{};
    await for (final entity in dir.list(followLinks: false)) {
      final name = entity.path.split(Platform.pathSeparator).last;
      if (_isMetaOrTemp(name)) continue;
      if (entity is File) {
        if (await entity.length() >= 0) out.add(name);
      } else if (entity is Directory) {
        out.add(name);
      }
    }
    return out;
  }

  /** summary：统计离线缓存的文件总数与总字节数 */
  Future<OfflineSummary> summary() async {
    if (!await root.exists()) {
      return const OfflineSummary(fileCount: 0, totalBytes: 0);
    }
    var count = 0;
    var bytes = 0;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.path.split(Platform.pathSeparator).last;
      if (_isMetaOrTemp(name)) continue;
      count++;
      try {
        bytes += await entity.length();
      } catch (_) {}
    }
    return OfflineSummary(fileCount: count, totalBytes: bytes);
  }

  /** list：列出离线缓存某一层的目录与文件；relPath 为空时列出顶层工作区文件夹 */
  Future<List<OfflineEntry>> list(
    String relPath, {
    String sort = '',
    bool desc = false,
  }) async {
    if (!await root.exists()) return const [];
    final cleanRel = relPath
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .join('/');
    final dir = Directory(_safeResolve(cleanRel));
    if (!await dir.exists()) return const [];

    final meta = cleanRel.isEmpty ? await _loadMeta() : const <String, String>{};
    final out = <OfflineEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      final rawName = entity.path.split(Platform.pathSeparator).last;
      if (_isMetaOrTemp(rawName)) continue;
      final isDir = entity is Directory;
      final st = await entity.stat();
      var childCount = -1;
      var size = isDir ? 0 : st.size;
      if (isDir) {
        var c = 0;
        var dirBytes = 0;
        await for (final sub in entity.list(recursive: cleanRel.isEmpty, followLinks: false)) {
          final subName = sub.path.split(Platform.pathSeparator).last;
          if (_isMetaOrTemp(subName)) continue;
          if (cleanRel.isEmpty) {
            if (sub is File) {
              c++;
              try {
                dirBytes += await sub.length();
              } catch (_) {}
            }
          } else {
            c++;
          }
        }
        childCount = c;
        if (cleanRel.isEmpty) size = dirBytes;
      }
      final displayName = cleanRel.isEmpty ? (meta[rawName] ?? rawName) : rawName;
      out.add(
        OfflineEntry(
          name: displayName,
          relPath: cleanRel.isEmpty ? rawName : '$cleanRel/$rawName',
          absPath: entity.path,
          isDir: isDir,
          size: size,
          modTime: st.modified.millisecondsSinceEpoch,
          childCount: childCount,
          isWorkspaceRoot: cleanRel.isEmpty,
        ),
      );
    }

    out.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      final cmp = switch (sort) {
        'time' => a.modTime.compareTo(b.modTime),
        'size' => a.size.compareTo(b.size),
        _ => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      };
      return desc ? -cmp : cmp;
    });
    return out;
  }

  /**
   * downloadBatch：把选中的文件与文件夹递归下载到 App 离线缓存目录
   *
   * 文件夹按广度优先列出子目录并并发下载（最大 3 并发），目录上限 2000 个文件以防超大目录阻塞。
   */
  Future<({int done, int failed, int total})> downloadBatch({
    required HostScope scope,
    required Workspace ws,
    required List<FileEntry> entries,
    bool hidden = false,
    void Function(int done, int total, String currentName)? onProgress,
    bool Function()? isCanceled,
  }) async {
    if (entries.isEmpty) return (done: 0, failed: 0, total: 0);
    await root.create(recursive: true);
    await _recordWorkspaceName(ws);

    final files = <FileEntry>[];
    final dirQueue = <String>[];
    for (final e in entries) {
      if (isCanceled?.call() == true) break;
      if (e.isDir) {
        await dirFor(ws.id, e.path).create(recursive: true);
        dirQueue.add(e.path);
      } else {
        files.add(e);
      }
    }

    const maxFiles = 2000;
    while (dirQueue.isNotEmpty && files.length < maxFiles) {
      if (isCanceled?.call() == true) break;
      final cur = dirQueue.removeAt(0);
      try {
        final listing = await scope.conn.api.list(ws.id, cur, hidden: hidden);
        for (final item in listing.entries) {
          if (item.isDir) {
            await dirFor(ws.id, item.path).create(recursive: true);
            dirQueue.add(item.path);
          } else {
            files.add(item);
            if (files.length >= maxFiles) break;
          }
        }
      } catch (_) {
        // 单个子目录列举失败时继续下载已发现的文件
      }
    }

    final total = files.length;
    if (total == 0) {
      notifyChanged();
      return (done: 0, failed: 0, total: 0);
    }

    var done = 0;
    var failed = 0;
    var next = 0;

    Future<void> worker() async {
      while (true) {
        if (isCanceled?.call() == true) break;
        final i = next++;
        if (i >= total) break;
        final f = files[i];
        onProgress?.call(done, total, f.name);
        try {
          final dest = fileFor(ws.id, f.path);
          await fetchWsFile(scope, ws.id, f.path, dest);
          done++;
        } catch (_) {
          failed++;
        }
        onProgress?.call(done + failed, total, f.name);
      }
    }

    final workers = total < 3 ? total : 3;
    await Future.wait(List.generate(workers, (_) => worker()));
    notifyChanged();
    return (done: done, failed: failed, total: total);
  }

  /** deletePaths：删除选中的一个或多个缓存文件或文件夹 */
  Future<int> deletePaths(List<String> relPaths) async {
    var removed = 0;
    for (final rel in relPaths) {
      final path = _safeResolve(rel);
      if (path == root.path) continue;
      final f = File(path);
      final d = Directory(path);
      if (await f.exists()) {
        await f.delete();
        final etag = File('$path.etag');
        if (await etag.exists()) await etag.delete();
        removed++;
      } else if (await d.exists()) {
        await d.delete(recursive: true);
        removed++;
      }
    }
    await _pruneEmptyWorkspaces();
    notifyChanged();
    return removed;
  }

  Future<void> _pruneEmptyWorkspaces() async {
    if (!await root.exists()) return;
    final meta = await _loadMeta();
    var metaChanged = false;
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      var hasVisible = false;
      await for (final sub in entity.list(recursive: true, followLinks: false)) {
        final name = sub.path.split(Platform.pathSeparator).last;
        if (!_isMetaOrTemp(name)) {
          hasVisible = true;
          break;
        }
      }
      if (!hasVisible) {
        await entity.delete(recursive: true);
        final key = entity.path.split(Platform.pathSeparator).last;
        if (meta.remove(key) != null) metaChanged = true;
      }
    }
    if (metaChanged) await _saveMeta(meta);
  }

  /** clearAll：清空全部离线缓存 */
  Future<void> clearAll() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
    notifyChanged();
  }
}

class _OfflineChanges extends ChangeNotifier {
  void bump() => notifyListeners();
}
