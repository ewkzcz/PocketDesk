/**
 * 查看用下载：把电脑上的文件下载到手机缓存（带进度），返回本地文件与 ETag；手机本地文件直接读取。
 */
library;

import '../../l10n/app_locale.dart';
import 'dart:async';
import 'dart:io';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../../net/api.dart';

/** 手机本地目录作为只读工作区时的编号前缀，后接目录的完整路径 */
const _phonePrefix = '@phone:';

/** phoneWorkspace：把手机上的目录包装成工作区，供文件页管理、App 内查看器打开本地文件 */
Workspace phoneWorkspace(String dir, {bool readOnly = true}) => Workspace(id: '$_phonePrefix$dir', name: pdTr('手机'), rootPath: dir, readOnly: readOnly);

/** isPhoneWs：是否为手机本地工作区 */
bool isPhoneWs(String wsId) => wsId.startsWith(_phonePrefix);

/** _phoneFile：手机本地工作区中的文件 */
File _phoneFile(String wsId, String relPath) => File('${wsId.substring(_phonePrefix.length)}${Platform.pathSeparator}${relPath.split('/').join(Platform.pathSeparator)}');

/** Fetched：下载结果 */
typedef Fetched = ({File file, String etag});

/**
 * fetchToFile：下载到指定文件
 *
 * 处理流程：
 * 1、带令牌请求，非 200 转为 ApiException
 * 2、先写临时文件，完成后改名，避免留下半个文件
 */
Future<Fetched> fetchToFile(HostScope scope, Uri url, File dest, {void Function(int got, int total)? onProgress}) async {
  final api = scope.conn.api;
  final client = scope.conn.httpClient();
  try {
    // 1、请求
    final HttpClientResponse res;
    try {
      final req = await client.getUrl(url).timeout(const Duration(seconds: 30));
      api.headers().forEach(req.headers.set);
      res = await req.close().timeout(const Duration(minutes: 5));
    } on TimeoutException {
      throw ApiException(0, 'timeout', pdTr('网络有点慢，连接电脑超时了，请稍后重试'));
    } on SocketException {
      throw ApiException(0, 'offline', pdTr('暂时连不上电脑，请检查网络后重试'));
    } on HandshakeException {
      throw ApiException(0, 'cert', pdTr('电脑证书与配对时不一致'));
    }
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw ApiException(res.statusCode, 'http_${res.statusCode}', res.statusCode == 404 ? pdTr('文件不存在') : pdTr('下载失败（ZX0XZ）', [res.statusCode]));
    }
    // 2、写入
    await dest.parent.create(recursive: true);
    final tmp = File('${dest.path}.part');
    final sink = tmp.openWrite();
    var got = 0;
    final total = res.contentLength;
    try {
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        onProgress?.call(got, total);
      }
      await sink.close();
    } catch (e) {
      await sink.close();
      if (await tmp.exists()) await tmp.delete();
      throw ApiException(0, 'offline', pdTr('下载中断，请重试'));
    }
    if (await dest.exists()) await dest.delete();
    await tmp.rename(dest.path);
    return (file: dest, etag: res.headers.value('etag') ?? '');
  } finally {
    client.close();
  }
}

/** cacheFileFor：工作区文件在手机缓存中的位置（手机本地文件就是它本身） */
File cacheFileFor(AppState app, String wsId, String relPath, {String sub = 'view'}) {
  if (isPhoneWs(wsId)) return _phoneFile(wsId, relPath);
  final safe = relPath.split('/').where((p) => p.isNotEmpty && p != '..' && p != '.').join(Platform.pathSeparator);
  return File('${app.paths.temp.path}${Platform.pathSeparator}$sub${Platform.pathSeparator}$wsId${Platform.pathSeparator}$safe');
}

/** _etagFile：缓存文件的 ETag 旁路文件 */
File _etagFile(File dest) => File('${dest.path}.etag');

Future<String> _cachedEtag(File dest) async {
  try {
    return (await _etagFile(dest).readAsString()).trim();
  } catch (_) {
    return '';
  }
}

Future<void> _saveEtag(File dest, String etag) async {
  try {
    if (etag.isEmpty) {
      final f = _etagFile(dest);
      if (await f.exists()) await f.delete();
    } else {
      await _etagFile(dest).writeAsString(etag);
    }
  } catch (_) {}
}

/**
 * fetchWsFile：取工作区文件到手机
 *
 * 处理流程：
 * 1、手机本地文件直接读原文件
 * 2、电脑文件优先用缓存；有 ETag 时发 HEAD 校验，没变就不再下载
 * 3、文件变化、缓存缺失或 force 时才真正下载，并刷新 ETag
 */
Future<Fetched> fetchWsFile(HostScope? scope, String wsId, String relPath, File dest, {void Function(int got, int total)? onProgress, bool force = false}) async {
  if (isPhoneWs(wsId)) {
    final f = _phoneFile(wsId, relPath);
    if (!await f.exists()) throw ApiException(404, 'not_found', pdTr('文件不存在'));
    return (file: f, etag: '');
  }
  if (scope == null) {
    if (await dest.exists() && await dest.length() > 0) {
      return (file: dest, etag: await _cachedEtag(dest));
    }
    throw ApiException(0, 'offline', pdTr('暂时连不上电脑，请先连接后缓存到手机'));
  }
  final url = scope.conn.api.fileUrl(wsId, relPath);
  final cached = dest;
  if (!force && await cached.exists() && await cached.length() > 0) {
    final etag = await _cachedEtag(cached);
    if (etag.isEmpty) return (file: cached, etag: '');
    final client = scope.conn.httpClient();
    try {
      final req = await client.headUrl(url).timeout(const Duration(seconds: 30));
      scope.conn.api.headers().forEach(req.headers.set);
      req.headers.set(HttpHeaders.ifNoneMatchHeader, etag);
      final res = await req.close().timeout(const Duration(seconds: 30));
      await res.drain<void>();
      if (res.statusCode == HttpStatus.notModified) return (file: cached, etag: etag);
      if (res.statusCode == HttpStatus.ok) {
        final next = res.headers.value('etag') ?? '';
        if (next.isNotEmpty && next == etag) return (file: cached, etag: etag);
      }
    } catch (_) {
      // 离线或电脑暂时不可达时先看缓存
      return (file: cached, etag: etag);
    } finally {
      client.close();
    }
  }
  final fetched = await fetchToFile(scope, url, dest, onProgress: onProgress);
  await _saveEtag(dest, fetched.etag);
  return fetched;
}

/** readWsFile：读取工作区文件内容 */
Future<({List<int> bytes, String etag})> readWsFile(HostScope? scope, String wsId, String relPath) async {
  if (!isPhoneWs(wsId)) {
    if (scope == null) throw ApiException(0, 'offline', pdTr('暂时连不上电脑，请先连接后缓存到手机'));
    return scope.conn.api.readFile(wsId, relPath);
  }
  final f = _phoneFile(wsId, relPath);
  if (!await f.exists()) throw ApiException(404, 'not_found', pdTr('文件不存在'));
  return (bytes: await f.readAsBytes(), etag: '');
}
