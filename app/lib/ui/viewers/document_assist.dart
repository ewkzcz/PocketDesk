/**
 * 文档阅读增强组件：
 * 1、AI 增强阅读（术语光点、悬浮聚合面板、上一个/下一个批注、两段点击解答、按需生成追问、缓存与会话记录同步）
 * 2、悬浮边缘自动隐藏按钮（可拖拽移动、松手贴边、闲置自动收起）
 * 3、右侧悬浮大纲目录（直达跳转，无慢速逐像素滚动）
 * 4、左侧问 AI 小弹窗（高层级覆盖在文档上、可拖拽移动、可缩放尺寸、现代动画）
 * 5、AI 历史悬浮导航（对话轮次预览与跳转）
 */
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/app_state.dart';
import '../../core/settings.dart';
import '../../data/models.dart';
import '../../l10n/app_locale.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
import 'package:provider/provider.dart';
import '../chat/items.dart' show TypingDots;
import '../chat/markdown.dart';
import '../pages/annotation_settings_page.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'fetch.dart' show isPhoneWs;

/* ---------- AI 增强阅读数据与控制器 ---------- */

class DocAnnoFollowUp {
  DocAnnoFollowUp({required this.question, this.answer = ''});
  final String question;
  String answer;

  factory DocAnnoFollowUp.fromJson(Map<String, dynamic> j) => DocAnnoFollowUp(
    question: Json.str(j['question']),
    answer: Json.str(j['answer']),
  );

  Map<String, dynamic> toJson() => {
    'question': question,
    if (answer.isNotEmpty) 'answer': answer,
  };
}

class DocAnnoPos {
  const DocAnnoPos({required this.page, required this.nx, required this.ny});

  final int page;
  final double nx;
  final double ny;

  factory DocAnnoPos.fromJson(Map<String, dynamic> j) => DocAnnoPos(
    page: (j['page'] as num?)?.toInt() ?? 0,
    nx: (j['nx'] as num?)?.toDouble() ?? 0,
    ny: (j['ny'] as num?)?.toDouble() ?? 0,
  );
}

class DocAnnotationItem {
  DocAnnotationItem({
    required this.id,
    required this.scopeKey,
    required this.kind,
    required this.anchorText,
    required this.question,
    this.answer = '',
    this.chatId = '',
    List<DocAnnoFollowUp>? followUps,
    List<DocAnnoPos>? positions,
  }) : followUps = followUps ?? [],
       positions = positions ?? const [];

  final String id;
  final String scopeKey;
  final String kind;
  final String anchorText;
  final String question;
  String answer;
  String chatId;
  List<DocAnnoFollowUp> followUps;
  List<DocAnnoPos> positions;

  factory DocAnnotationItem.fromJson(Map<String, dynamic> j) =>
      DocAnnotationItem(
        id: Json.str(j['id']),
        scopeKey: Json.str(j['scopeKey']),
        kind: Json.str(j['kind'], 'doc'),
        anchorText: Json.str(j['anchorText']),
        question: Json.str(j['question']),
        answer: Json.str(j['answer']),
        chatId: Json.str(j['chatId']),
        followUps: [
          for (final x in Json.list(j['followUps']).map(Json.map))
            DocAnnoFollowUp.fromJson(x),
        ],
        positions: [
          for (final x in Json.list(j['positions']).map(Json.map))
            DocAnnoPos.fromJson(x),
        ],
      );
}

class DocumentAnnotationController extends ChangeNotifier {
  DocumentAnnotationController({
    required this.api,
    required this.ws,
    required this.path,
  });

  static const String _markdownListGuide =
      '排版与格式强制要求（用于 Markdown 渲染展示，严禁输出大段连续文字）：'
      '尽可能使用 Markdown 无序列表「- **关键词**：内容」分条作答；不限制在单个列表内，内容涉及多个方面时，鼓励用「##### **小节标题**」分成多组无序列表'
      '（例如：\n##### **核心机制**\n- **统一加偏移**：...\n\n##### **易错点**\n- 注意事项...\n），'
      '每条简明扼要、方便快速扫读。';

  final PdApi api;
  final Workspace ws;
  final String path;

  final List<DocAnnotationItem> items = [];
  final Map<String, int> stages = {}; // id -> 0(collapsed) | 1(q) | 2(answer)
  final Set<String> busyKeys = {};
  bool scanned = false;
  bool loading = false;
  bool showDots = true;
  String generatingAnchor = '';
  String contentHash = '';
  bool _disposed = false;

  bool get isExtracting => busyKeys.contains('extract') || busyKeys.contains('extractVisible');
  bool get isContextGenerating => busyKeys.any((k) => k.startsWith('ctx:'));
  bool get isAnyGenerating => busyKeys.isNotEmpty;

  void _notifyBusy(BuildContext? context, String msg) {
    if (context != null && context.mounted) {
      toast(context, pdTr(msg));
    }
  }

  /// formatAnswerMarkdown：规范化回答文本为标准的关键词加粗 + Markdown 有序/无序列表
  static String formatAnswerMarkdown(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    if (!s.contains('\n') && s.contains(r'\n')) {
      s = s.replaceAll(r'\n', '\n');
    }
    s = s.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    // 统一常见项目符号与中文编号，确保 Markdown 解析为列表与小节标题
    s = s.replaceAllMapped(
      RegExp(r'([^\n#])[ \t]*(#{2,6}[ \t]+\*\*)'),
      (m) => '${m.group(1)}\n\n${m.group(2)}',
    );
    s = s.replaceAllMapped(
      RegExp(r'^(#{2,6}[ \t]+[^\n]+?)[ \t]+([-*]|\d+\.)[ \t]+(\*\*)', multiLine: true),
      (m) => '${m.group(1)}\n\n${m.group(2)} ${m.group(3)}',
    );
    s = s.replaceAll(RegExp(r'^[\s]*[•·▪◦]\s*', multiLine: true), '- ');
    s = s.replaceAllMapped(
      RegExp(r'^(\s*\d+)[、\)）]\s*', multiLine: true),
      (m) => '${m.group(1)}. ',
    );
    // 将同一行内连写的多个 `- **关键词**` 拆成独立列表行，避免渲染成整段话
    s = s.replaceAllMapped(
      RegExp(r'([。；！?？;])\s+([-*]|\d+\.)\s+(\*\*)'),
      (m) => '${m.group(1)}\n${m.group(2)} ${m.group(3)}',
    );
    return s;
  }

  void toggleDots() {
    showDots = !showDots;
    if (!showDots) {
      _autoTimer?.cancel();
      _autoTimer = null;
    }
    _notify();
  }

  /// config：AI 增强阅读设置（侧重模式与密度）
  DocumentAnnotationConfig config = const DocumentAnnotationConfig();

  String get _cfgSig => '${config.activeModeId}|${config.density}';

  String get _base => '/api/ws/${Uri.encodeComponent(ws.id)}';
  Map<String, String> get _query => {'path': path};

  static final Map<String, List<DocAnnotationItem>> _memCache = {};
  static final Map<String, bool> _memScanned = {};
  static final Map<String, String> _memSig = {};

  static const int maxVisibleWindows = 5;
  static const int longDocThresholdChars = 18000;
  static const int directSnippetMaxChars = 12000;
  static const int directSnippetRetryChars = 4000;

  final Set<int> _scannedVisiblePages = {};
  final Set<String> _scannedVisibleWinHashes = {};
  String _scannedVisSig = '';
  Timer? _autoTimer;

  String get _memKey => '${ws.id}\x00$path';

  void clearVisibleHistory() {
    _scannedVisiblePages.clear();
    _scannedVisibleWinHashes.clear();
    _scannedVisSig = _cfgSig;
  }

  /// candidatePdfPages：计算以 centerPage 为基准的最多 5 个待增强页码；若前方页面（center-2..center-1）已有批注则自动后移补满 5 页，前方均未批注时保持上下各 2 页
  static List<int> candidatePdfPages(
    int centerPage,
    int? totalPages, {
    Set<int> skipPages = const {},
  }) {
    final total = (totalPages != null && totalPages > 0) ? totalPages : centerPage + 4;
    final center = centerPage.clamp(1, total);
    var start = center - 2;
    var end = center + 2;
    if (start < 1) {
      end += 1 - start;
      start = 1;
    }
    if (end > total) {
      start -= end - total;
      end = total;
    }
    if (start < 1) start = 1;

    var skippedBefore = 0;
    for (var p = start; p < center; p++) {
      if (skipPages.contains(p)) skippedBefore++;
    }
    final maxEnd = math.min(total, end + skippedBefore);
    final picked = <int>[];
    for (var p = start; p <= maxEnd && picked.length < maxVisibleWindows; p++) {
      if (!skipPages.contains(p)) picked.add(p);
    }
    if (picked.length < maxVisibleWindows && maxEnd >= total) {
      for (var p = start - 1; p >= 1 && picked.length < maxVisibleWindows; p--) {
        if (!skipPages.contains(p)) picked.add(p);
      }
      picked.sort();
    }
    return picked;
  }

  static String _winHash(String w) => '${w.length}:${collapseHash(w)}';

  static int collapseHash(String s) =>
      s.replaceAll(RegExp(r'\s+'), ' ').trim().hashCode;

  /** buildVisibleWindows：将当前可见范围切分或归并成最多 5 个并发增强窗口 */
  static List<String> buildVisibleWindows(
    String visibleText, {
    List<String> segments = const [],
    int maxWindows = maxVisibleWindows,
    int maxPerWindow = 6000,
  }) {
    final cleaned = <String>[
      for (final s in segments)
        if (s.trim().isNotEmpty) s.trim(),
    ];
    List<String> parts = cleaned;
    if (parts.isEmpty) {
      final raw = visibleText.trim();
      if (raw.isEmpty) return const [];
      var partMax = maxPerWindow;
      if (raw.length > 800) {
        final est = (raw.length + maxWindows - 1) ~/ maxWindows;
        partMax = est.clamp(600, maxPerWindow);
      }
      parts = _splitExtractChunks(raw, partMax);
    }
    if (parts.isEmpty) return const [];
    final out = <String>[];
    if (parts.length > maxWindows) {
      for (var g = 0; g < maxWindows; g++) {
        final start = (g * parts.length) ~/ maxWindows;
        final end = ((g + 1) * parts.length) ~/ maxWindows;
        if (end <= start) continue;
        final joined = parts.sublist(start, end).join('\n\n').trim();
        if (joined.isNotEmpty) out.add(joined);
      }
    } else {
      out.addAll(parts);
    }
    return [
      for (final w in out)
        w.length > maxPerWindow ? w.substring(0, maxPerWindow).trim() : w,
    ];
  }

  /** snippetAround：截取锚点附近的上下文片段，防止解答或追问因全文过长超出模型上下文窗口 */
  static String snippetAround(
    String source, {
    String anchor = '',
    String before = '',
    String after = '',
    int maxChars = directSnippetMaxChars,
  }) {
    final src = source.trim();
    final a = anchor.trim();
    final b = before.trim();
    final af = after.trim();
    if (src.length <= maxChars &&
        (a.isEmpty || src.toLowerCase().contains(a.toLowerCase()))) {
      return src;
    }
    final headings = _headingsHint(src);
    final header = headings.isEmpty || headings == '（无显式标题）'
        ? ''
        : '[目录参考] ${headings.length > 300 ? headings.substring(0, 300) : headings}\n';
    final budget = math.max(600, maxChars - header.length);
    var body = '';
    if (src.isNotEmpty && a.isNotEmpty) {
      final lowerSrc = src.toLowerCase();
      final lowerA = a.toLowerCase();
      var idx = lowerSrc.indexOf(lowerA);
      if (idx < 0) {
        for (final tok in lowerA.split(RegExp(r'\s+'))) {
          if (tok.length >= 2) {
            idx = lowerSrc.indexOf(tok);
            if (idx >= 0) break;
          }
        }
      }
      if (idx >= 0) {
        final half = budget ~/ 2;
        final start = math.max(0, idx - half);
        final end = math.min(src.length, start + budget);
        final adjStart = math.max(0, end - budget);
        final buf = StringBuffer();
        if (adjStart > 0) buf.write('...[前文省略]...\n');
        buf.write(src.substring(adjStart, end));
        if (end < src.length) buf.write('\n...[后文省略]...');
        body = buf.toString();
      }
    }
    if (body.isEmpty) {
      final buf = StringBuffer();
      if (src.isNotEmpty) {
        final headLen = math.min(1200, budget ~/ 4);
        if (headLen > 0) {
          buf.write('[文档开头]\n${src.substring(0, math.min(src.length, headLen))}\n\n');
        }
      }
      if (b.isNotEmpty || a.isNotEmpty || af.isNotEmpty) {
        buf.write('[当前片段上下文]\n');
        if (b.isNotEmpty) buf.writeln(b);
        if (a.isNotEmpty) buf.writeln(a);
        if (af.isNotEmpty) buf.writeln(af);
      }
      body = buf.toString();
    }
    final combined = '$header$body'.trim();
    if (combined.isEmpty) {
      return src.length <= maxChars ? src : src.substring(0, maxChars);
    }
    return combined.length <= maxChars ? combined : combined.substring(0, maxChars);
  }

  static bool _isContextLimitError(Object e) {
    final m = '$e'.toLowerCase();
    return m.contains('context') ||
        m.contains('token') ||
        m.contains('too long') ||
        m.contains('maximum') ||
        m.contains('length') ||
        m.contains('413') ||
        m.contains('过长') ||
        m.contains('上下文');
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _autoTimer = null;
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> sync({
    required bool extractIfNeeded,
    String? sourceText,
    bool force = false,
    bool allowStaleRegenerate = false,
    bool isLong = false,
    List<String> Function()? visibleWindowsBuilder,
    int Function()? visiblePageBuilder,
  }) async {
    if (isPhoneWs(ws.id) || loading) return;
    if (items.isEmpty && _memCache[_memKey] != null && _memCache[_memKey]!.isNotEmpty) {
      items.addAll(_memCache[_memKey]!);
      if (_memScanned[_memKey] == true) scanned = true;
      _notify();
    } else if (_memScanned[_memKey] == true && !scanned) {
      scanned = true;
      _notify();
    }
    final storedSig = await _readStoredSig();
    final stale = storedSig != null && storedSig != _cfgSig;
    final hasBefore = scanned || items.isNotEmpty;
    if (hasBefore && !force && (!extractIfNeeded || !allowStaleRegenerate || !stale)) {
      if (scanned && storedSig == null) unawaited(_writeStoredSig());
      _notify();
      return;
    }
    if (hasBefore && !extractIfNeeded && !force) return;

    loading = true;
    _notify();
    try {
      if (!scanned || force) {
        final res = Json.map(
          await api.json('GET', '$_base/document-annotations', query: _query),
        );
        _applyServerList(res);
      }
      final hasNow = scanned || items.isNotEmpty;
      if (extractIfNeeded && (force || !hasNow || (allowStaleRegenerate && stale))) {
        final docTooLong =
            isLong || (sourceText != null && sourceText.length > longDocThresholdChars);
        if (!force && docTooLong && (visibleWindowsBuilder != null || visiblePageBuilder != null)) {
          final wins = visibleWindowsBuilder?.call() ?? const <String>[];
          final pg = visiblePageBuilder?.call();
          if (wins.isNotEmpty || (pg != null && pg > 0)) {
            await extractVisible(
              null,
              windows: wins,
              page: pg,
              sourceText: sourceText,
              silent: true,
            );
            return;
          }
        }
        await _extract(sourceText: sourceText, force: force || (allowStaleRegenerate && stale));
      }
    } catch (_) {
      // 静默容错
    } finally {
      loading = false;
      _notify();
    }
  }

  /// refreshFromServer：其他端更新批注后重新拉取当前文档的批注并刷新界面
  Future<void> refreshFromServer() async {
    if (isPhoneWs(ws.id)) return;
    try {
      final res = Json.map(await api.json('GET', '$_base/document-annotations', query: _query));
      _applyServerList(res);
    } catch (_) {}
  }

  /// regenerate：按当前侧重模式与密度重新生成全文词条（强制刷新缓存）
  Future<void> regenerate({BuildContext? context, String? sourceText}) async {
    if (isPhoneWs(ws.id)) return;
    if (loading || busyKeys.contains('extract')) {
      _notifyBusy(context, '正在生成 AI 增强阅读，请勿重复点击');
      return;
    }
    await _extract(context: context, sourceText: sourceText, force: true);
  }

  /// ensureAnswer：展开解答（列表页点击时使用）
  Future<void> ensureAnswer(BuildContext context, DocAnnotationItem item, {String? sourceText}) async {
    stages[item.id] = 2;
    _notify();
    if (item.answer.isEmpty) {
      if (busyKeys.contains(item.id)) {
        _notifyBusy(context, '正在生成解答，请勿重复点击');
        return;
      }
      await _fetchAnswer(context, item, sourceText: sourceText);
    }
  }

  /// setStage：外部面板或光点设置某条词条的展示阶段
  void setStage(String id, int stage) {
    stages[id] = stage;
    _notify();
  }

  /// openItem：首次点开某条词条时展示问题
  void openItem(String id) {
    if ((stages[id] ?? 0) == 0) {
      var answered = false;
      for (final it in items) {
        if (it.id == id) {
          answered = it.answer.trim().isNotEmpty;
          break;
        }
      }
      stages[id] = answered ? 2 : 1;
      _notify();
    }
  }

  void _applyServerList(Map<String, dynamic> res) {
    contentHash = Json.str(res['contentHash'], contentHash);
    scanned = Json.boolean(res['scanned']);
    final docName = path.split('/').last;
    final next = [
      for (final m in Json.list(res['items']).map(Json.map))
        DocAnnotationItem.fromJson(m),
    ].where((it) {
      if (it.kind == 'doc' || it.kind == 'visible') {
        return !isNonKnowledgeAnchor(docName, it.anchorText);
      }
      return true;
    }).toList();
    items
      ..clear()
      ..addAll(next);
    _memCache[_memKey] = List.of(items);
    _memScanned[_memKey] = scanned;
    if (scanned) _memSig[_memKey] = _cfgSig;
    _notify();
  }

  void _upsert(DocAnnotationItem updated) {
    final idx = items.indexWhere(
      (x) =>
          x.id == updated.id ||
          (updated.scopeKey.isNotEmpty && x.scopeKey == updated.scopeKey),
    );
    if (idx >= 0) {
      items[idx] = updated;
    } else {
      items.add(updated);
    }
    _memCache[_memKey] = List.of(items);
    _notify();
  }

  bool _windowAlreadyAnnotated(String win) {
    final normWin = _normAnchorText(win);
    if (normWin.isEmpty) return false;
    for (final it in items) {
      if (it.kind != 'doc' && it.kind != 'visible') continue;
      final a = _normAnchorText(it.anchorText);
      if (a.isNotEmpty && normWin.contains(a)) return true;
    }
    return false;
  }

  /// scheduleAutoVisible：开启自动生成时，在用户停止滚动或翻页后异步为未增强的可见区域生成批注
  void scheduleAutoVisible(
    BuildContext context, {
    Duration delay = const Duration(milliseconds: 900),
    FutureOr<List<String>> Function()? visibleWindows,
    int Function()? visiblePage,
    int Function()? totalPages,
    String? Function()? sourceText,
  }) {
    _autoTimer?.cancel();
    if (isPhoneWs(ws.id) || scanned) return;
    _autoTimer = Timer(delay, () async {
      if (_disposed || !context.mounted || scanned) return;
      var autoOn = config.autoOnFirstOpen;
      try {
        autoOn = context.read<AppSettings>().autoAnnotation;
      } catch (_) {}
      if (!autoOn || !showDots) return;
      if (busyKeys.contains('extract') || loading) return;
      var wins = const <String>[];
      if (visibleWindows != null) {
        try {
          wins = await visibleWindows();
        } catch (_) {}
      }
      final pg = visiblePage?.call();
      final tp = totalPages?.call();
      final src = sourceText?.call();
      await extractVisible(
        null,
        windows: wins,
        page: pg,
        totalPages: tp,
        sourceText: src,
        silent: true,
      );
    });
  }

  Future<void> extractVisible(
    BuildContext? context, {
    List<String> windows = const [],
    String visibleText = '',
    int? page,
    int? totalPages,
    String? sourceText,
    bool silent = false,
  }) async {
    if (isPhoneWs(ws.id)) return;
    if (busyKeys.contains('extract')) {
      if (!silent) _notifyBusy(context, '正在生成 AI 增强阅读，请勿重复点击');
      return;
    }
    if (_scannedVisSig != _cfgSig) {
      clearVisibleHistory();
    }
    var visWins = buildVisibleWindows(visibleText, segments: windows);
    if (visWins.isEmpty && (page == null || page <= 0) && sourceText != null && sourceText.trim().isNotEmpty) {
      visWins = buildVisibleWindows(sourceText);
    }
    if (visWins.isEmpty && (page == null || page <= 0)) {
      final fetched = await _fetchSourceText();
      if (fetched.trim().isNotEmpty) {
        visWins = buildVisibleWindows(fetched);
      }
    }
    if (visWins.isEmpty && (page == null || page <= 0)) {
      if (!silent && context != null && context.mounted) {
        toast(context, pdTr('当前可见范围没有可增强的文本'));
      }
      return;
    }
    List<int> targetPages = const [];
    if (visWins.isEmpty && page != null && page > 0) {
      final annotatedPages = <int>{
        ..._scannedVisiblePages,
        for (final it in items)
          for (final pos in it.positions)
            if (pos.page > 0) pos.page,
      };
      if (silent && annotatedPages.contains(page)) {
        return;
      }
      targetPages = candidatePdfPages(page, totalPages, skipPages: annotatedPages);
      if (targetPages.isEmpty) {
        if (!silent && context != null && context.mounted) {
          toast(context, pdTr('当前可见范围页码已增强，翻页后可继续增强'));
        }
        return;
      }
    } else if (visWins.isNotEmpty) {
      final fresh = [
        for (final w in visWins)
          if (!_scannedVisibleWinHashes.contains(_winHash(w)) &&
              (!silent || !_windowAlreadyAnnotated(w)))
            w,
      ];
      if (fresh.isEmpty) {
        if (!silent && context != null && context.mounted) {
          toast(context, pdTr('当前可见范围已增强，滚动到新区域后可继续增强'));
        }
        return;
      }
      visWins = fresh;
    }

    busyKeys.add('extract');
    busyKeys.add('extractVisible');
    _notify();
    if (!silent && context != null && context.mounted) {
      toast(context, pdTr('正在生成 AI 增强阅读…'));
    }
    try {
      final mode = config.activeMode;
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/extract',
          query: _query,
          body: <String, dynamic>{
            'mode': 'visible',
            if (visWins.isNotEmpty) 'windows': visWins,
            if (page != null && page > 0) 'page': page,
            if (targetPages.isNotEmpty) 'pages': targetPages,
            'density': config.density,
            'modeId': config.activeModeId,
            'modeName': mode.name,
            'modePrompt': mode.prompt,
          },
          wait: const Duration(seconds: 110),
        ),
      );
      _applyServerList(res);
      if (targetPages.isNotEmpty) _scannedVisiblePages.addAll(targetPages);
      for (final w in visWins) {
        _scannedVisibleWinHashes.add(_winHash(w));
      }
    } on ApiException catch (e) {
      if (e.code == 'document_ai_not_configured') {
        final ok = await _extractVisibleDirect(
          windows: visWins,
          page: page,
          pages: targetPages,
          sourceText: sourceText,
        );
        if (ok) {
          if (targetPages.isNotEmpty) _scannedVisiblePages.addAll(targetPages);
          for (final w in visWins) {
            _scannedVisibleWinHashes.add(_winHash(w));
          }
        } else if (context != null && context.mounted) {
          toast(context, e.message);
        }
      } else if (context != null && context.mounted) {
        toast(context, e.message);
      }
    } catch (e) {
      if (context != null && context.mounted) toast(context, pdError('$e'));
    } finally {
      busyKeys.remove('extractVisible');
      busyKeys.remove('extract');
      _notify();
    }
  }

  Future<void> _extract({
    BuildContext? context,
    String? sourceText,
    bool force = false,
  }) async {
    if (scanned && !force) return;
    if (busyKeys.contains('extract')) {
      _notifyBusy(context, '正在生成 AI 增强阅读，请勿重复点击');
      return;
    }
    if (force) clearVisibleHistory();
    busyKeys.add('extract');
    _notify();
    _notifyBusy(context, '正在生成 AI 增强阅读…');
    try {
      final mode = config.activeMode;
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/extract',
          query: _query,
          body: <String, dynamic>{
            'force': force,
            'density': config.density,
            'modeId': config.activeModeId,
            'modeName': mode.name,
            'modePrompt': mode.prompt,
          },
          wait: const Duration(seconds: 110),
        ),
      );
      _applyServerList(res);
      _memSig[_memKey] = _cfgSig;
      unawaited(_writeStoredSig());
    } on ApiException catch (e) {
      if (e.code == 'document_ai_not_configured') {
        await _extractDirect(sourceText: sourceText);
      }
    } catch (_) {
    } finally {
      busyKeys.remove('extract');
      _notify();
    }
  }

  /// _splitExtractChunks：按行/段边界把文档拆成适合并发生成的若干段（单行过大时按字符切分）
  static List<String> _splitExtractChunks(String source, [int maxUnits = 6000]) {
    final text = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final chunks = <String>[];
    final cur = StringBuffer();
    var curLen = 0;
    void flush() {
      final v = cur.toString().trim();
      if (v.isNotEmpty) chunks.add(v);
      cur.clear();
      curLen = 0;
    }

    for (final line in text.split('\n')) {
      final runes = line.runes.toList();
      if (runes.length > maxUnits) {
        flush();
        for (var i = 0; i < runes.length; i += maxUnits) {
          final end = math.min(runes.length, i + maxUnits);
          final part = String.fromCharCodes(runes.sublist(i, end)).trim();
          if (part.isNotEmpty) chunks.add(part);
        }
        continue;
      }
      if (curLen > 0 && curLen + runes.length + 1 > maxUnits) {
        flush();
      }
      if (curLen > 0) {
        cur.write('\n');
        curLen++;
      }
      cur.write(line);
      curLen += runes.length;
    }
    flush();
    if (chunks.isEmpty && source.trim().isNotEmpty) chunks.add(source.trim());
    return chunks;
  }

  static String _headingsHint(String source) {
    final hs = <String>[];
    for (final line in source.replaceAll('\r\n', '\n').split('\n')) {
      final t = line.trim();
      if (t.startsWith('#')) {
        final h = t.replaceFirst(RegExp(r'^#+'), '').trim();
        if (h.isNotEmpty) hs.add(h);
      }
      if (hs.length >= 10) break;
    }
    return hs.isEmpty ? '（无显式标题）' : hs.join(' / ');
  }

  static List<Map<String, String>> _parseExtractItems(String raw) {
    final out = <Map<String, String>>[];
    void add(Object? item) {
      if (item is! Map) return;
      final m = Json.map(item);
      var anchor = Json.str(m['anchor']).trim();
      final q = Json.str(m['question']).trim();
      anchor = anchor.replaceAll(RegExp(r'^[`"“”‘’*_]+|[`"“”‘’*_]+$'), '').trim();
      if (anchor.isEmpty || q.isEmpty) return;
      out.add({'anchor': anchor, 'question': q.replaceAll(RegExp(r'\s+'), ' ')});
    }

    final s = raw.trim();
    try {
      final a = s.indexOf('[');
      final b = s.lastIndexOf(']');
      final decoded = jsonDecode(a >= 0 && b > a ? s.substring(a, b + 1) : s);
      if (decoded is List) {
        for (final item in decoded) {
          add(item);
        }
        if (out.isNotEmpty) return out;
      }
    } catch (_) {}
    // 兜底：逐个解析平衡的对象片段，避免模型输出夹杂说明文字时整体解析失败
    for (final m in RegExp(r'\{[^{}]*\}', dotAll: true).allMatches(s)) {
      try {
        add(jsonDecode(m.group(0)!));
      } catch (_) {}
    }
    return out;
  }

  static String _normAnchorText(String v) => v.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

  static const Set<String> _uiControlAnchors = {
    '上一题', '下一题', '上一页', '下一页', '第一题', '最后一题',
    '隐藏答案', '显示答案', '查看答案', '收起答案', '查看解析', '隐藏解析',
    '加入复习', '移出复习', '取消复习', '需复习', '待复习', '已复习',
    '加入错题', '加入错题本', '移出错题', '已掌握', '未掌握', '已做', '未做',
    '标记', '已标记', '收藏', '取消收藏', '已收藏', '错题', '错题本',
    '答题卡', '背题模式', '刷题模式', '顺序练习', '随机练习', '随机抽题',
    '提交答案', '交卷', '重新开始', '重置进度', '清空记录',
    '筛选', '全部', '全部题目', '重置筛选', '全选', '反选', '取消全选',
    '确认', '取消', '确定', '关闭', '返回', '返回顶部',
    '展开', '收起', '更多', '设置', '搜索', '刷新',
    '复制', '粘贴', '导出', '导入', '保存', '编辑', '删除', '新增', '新建',
    '目录', '大纲', '文档名称', '文件名',
    'previous', 'next', 'filter', 'review', 'hide answer', 'show answer',
    'add to review', 'needs review', 'submit', 'reset', 'close', 'back',
  };

  /// isNonKnowledgeAnchor：过滤文档文件名、页面按钮、状态标签、筛选与翻页控件等非实质知识点锚点
  static bool isNonKnowledgeAnchor(String docName, String anchor) {
    var s = anchor
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'\s*[\(\[（【]\s*\d+\s*[\)\]）】]\s*$'), '')
        .trim()
        .replaceAll(RegExp(r'^[「」『』\[\]()【】<>"\x27`“”‘’：:。.!?？,，、·]+|[「」『』\[\]()【】<>"\x27`“”‘’：:。.!?？,，、·]+$'), '');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.isEmpty) return true;
    if (RegExp(r'^[qQ#第]?\d+[.、题页个条项]?$').hasMatch(s)) return true;
    final low = s.toLowerCase();
    if (_uiControlAnchors.contains(low)) return true;
    final base = docName.split('/').last.trim().toLowerCase();
    if (base.isNotEmpty) {
      final dot = base.lastIndexOf('.');
      final stem = dot > 0 ? base.substring(0, dot) : '';
      if (low == base || (stem.isNotEmpty && low == stem)) return true;
    }
    return false;
  }

  Future<void> _extractDirect({String? sourceText}) async {
    final model = await DirectDocumentModel.load();
    if (model == null) return;
    final src = sourceText ?? await _fetchSourceText();
    if (src.isEmpty) return;
    final client = http.Client();
    try {
      final mode = config.activeMode;
      final minN = config.densityMin;
      final maxN = config.densityMax;
      final chunks = _splitExtractChunks(src);
      if (chunks.isEmpty) return;
      final total = chunks.length;
      final headings = _headingsHint(src);
      final docName = path.split('/').last;
      final results = List<List<Map<String, String>>>.generate(total, (_) => const []);
      var next = 0;
      Future<void> worker() async {
        while (true) {
          final i = next++;
          if (i >= total) break;
          var minC = minN ~/ total;
          if (minN % total > i) minC++;
          if (minC < 1) minC = 1;
          var maxC = maxN ~/ total;
          if (maxN % total > i) maxC++;
          if (maxC < minC) maxC = minC;
          final question =
              '请执行「AI 增强阅读」全文“你可能想问”词条挖掘（分段并行生成）。\n'
              '文档名称：$docName\n'
              '文档基础信息：共 $total 段，当前只处理第 ${i + 1} 段；当前段内容在下方上下文中，请只针对当前段提取，不要臆造其他段落的词条。\n'
              '文档标题参考：$headings\n'
              '当前模式：【${mode.name}】\n'
              '侧重要求：${mode.prompt}\n\n'
              '本段数量目标：从当前段中充分提取 $minC 到 $maxC 个关键批注位置（遇到密集技术文档务必尽可能覆盖其中陌生的专有名词、缩写、寄存器、协议、API、命令、核心术语，不要漏掉重点词条）。\n'
              '严格遵守以下锚点规范：\n'
              '1. anchor 必须是当前段中【精确逐字出现】的词或极短术语（建议 2~24 个字符，如 "W25Q64"、"MISO"、"Page Program"、"GPIO_Init"），严禁照搬整句、严禁对章节标题写大段总结！\n'
              '2. 只提取实质性的正文知识内容（如教程概念、题目考点、解析与答案中的专业知识点）；严禁批注文档名称/文件名、网页标题、以及界面按钮/状态标签/筛选与翻页控件（如“上一题”“下一题”“隐藏答案”“加入复习”“需复习”“筛选”“确认”“返回”等交互文字）。\n'
              '3. 代码块（如函数名、宏定义、寄存器名、命令行参数）、表格、列表、题干与解析里的专有名词均可提取。\n'
              '4. question 要直击本质，围绕该名词提出 1 到 3 个连贯问题：优先问“是什么？”，再搭配“怎么样？为什么？怎么做？在本实验或本文里有什么用？”等补充问法；允许包含多个问号（例如“USB TTL 是什么？在本实验里有什么用？”），写成一段简短提问（总字数不超过 80 字），同一个名词的多个问法放在同一个 question 里，不要拆成多个词条。\n\n'
              '严格只输出 JSON 数组，不要输出任何额外说明或 Markdown 包装：\n'
              '[{"anchor":"当前段中精确专有名词","question":"可含 1～3 个连贯问题（优先是什么，可接为什么/怎么做/有什么用），不超过80字"}]';
          try {
            final turn = await model.ask(
              client: client,
              name: docName,
              source: chunks[i],
              history: const [],
              question: question,
              chatSystemPrompt: '你是一个精准高密度的文档增强阅读助手。只针对实质性知识正文批注，绝不提取文件名或页面按钮/标签控件。只输出合法 JSON 数组。',
              onDelta: (_, _) {},
            );
            final items = _parseExtractItems(Json.str(turn['answer']));
            final normChunk = _normAnchorText(chunks[i]);
            final kept = <Map<String, String>>[];
            for (final m in items) {
              final rawAnchor = m['anchor'] ?? '';
              final a = _normAnchorText(rawAnchor);
              if (a.isEmpty || isNonKnowledgeAnchor(docName, rawAnchor) || !normChunk.contains(a)) continue;
              kept.add({'anchor': m['anchor']!, 'question': m['question']!});
              if (kept.length >= maxC) break;
            }
            results[i] = kept;
          } catch (_) {
            // 单段失败不影响其他段
          }
        }
      }

      final workers = math.min(5, total);
      await Future.wait(List.generate(workers, (_) => worker()));
      // 按轮转顺序交替合并各段结果，避免只截断末尾段
      final toSave = <Map<String, dynamic>>[];
      final seen = <String>{};
      for (var round = 0; toSave.length < maxN; round++) {
        var added = false;
        for (var i = 0; i < total && toSave.length < maxN; i++) {
          if (round >= results[i].length) continue;
          added = true;
          final m = results[i][round];
          final anchor = m['anchor'] ?? '';
          final q = m['question'] ?? '';
          final key = _normAnchorText(anchor);
          if (key.isEmpty || !seen.add(key)) continue;
          toSave.add({
            'kind': 'doc',
            'anchorText': anchor,
            'question': q,
          });
        }
        if (!added) break;
      }
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/save',
          query: _query,
          body: {'scanned': true, 'contentHash': contentHash, 'items': toSave},
        ),
      );
      _applyServerList(res);
      _memSig[_memKey] = _cfgSig;
      unawaited(_writeStoredSig());
    } catch (_) {
    } finally {
      client.close();
    }
  }

  Future<bool> _extractVisibleDirect({
    List<String> windows = const [],
    int? page,
    List<int> pages = const [],
    String? sourceText,
  }) async {
    final model = await DirectDocumentModel.load();
    if (model == null) return false;
    var winList = buildVisibleWindows('', segments: windows);
    if (winList.isEmpty && (pages.isNotEmpty || (page != null && page > 0))) {
      try {
        final query = <String, String>{'path': path};
        if (pages.isNotEmpty) {
          query['pages'] = pages.join(',');
        } else {
          query['page'] = '$page';
          query['radius'] = '2';
        }
        final res = Json.map(
          await api.json('GET', '$_base/document-source', query: query),
        );
        winList = buildVisibleWindows(
          Json.str(res['text']),
          segments: [for (final w in Json.list(res['windows'])) '$w'],
        );
      } catch (_) {}
    }
    if (winList.isEmpty && sourceText != null && sourceText.trim().isNotEmpty) {
      winList = buildVisibleWindows(sourceText);
    }
    if (winList.isEmpty) return false;

    final client = http.Client();
    try {
      final mode = config.activeMode;
      final minN = config.densityMin;
      final maxN = config.densityMax;
      final total = winList.length;
      final headings = _headingsHint(sourceText ?? winList.join('\n'));
      final docName = path.split('/').last;
      final results = List<List<Map<String, String>>>.generate(total, (_) => const []);
      var next = 0;
      Future<void> worker() async {
        while (true) {
          final i = next++;
          if (i >= total) break;
          var minC = minN ~/ total;
          if (minN % total > i) minC++;
          if (minC < 1) minC = 1;
          var maxC = maxN ~/ total;
          if (maxN % total > i) maxC++;
          if (maxC < minC) maxC = minC;
          final existingInWin = [
            for (final it in items)
              if (it.anchorText.trim().isNotEmpty &&
                  _normAnchorText(winList[i]).contains(_normAnchorText(it.anchorText)))
                it.anchorText.trim(),
          ];
          final skipHint = existingInWin.isEmpty
              ? ''
              : '\n已存在批注的词条（请跳过，优先提取附近尚未增强的新专有名词与关键概念）：${existingInWin.take(24).join('、')}';
          final question =
              '请执行「AI 增强阅读」当前可见范围“你可能想问”词条挖掘（窗口并行生成）。\n'
              '文档名称：$docName\n'
              '窗口范围：共 $total 个可见窗口，当前只处理第 ${i + 1} 个窗口；请只针对下方窗口文本提取，不要臆造其他区域的词条。\n'
              '文档标题参考：$headings\n'
              '当前模式：【${mode.name}】\n'
              '侧重要求：${mode.prompt}$skipHint\n\n'
              '本窗口目标：提取 $minC 到 $maxC 个关键批注位置。\n'
              '严格遵守以下锚点规范：\n'
              '1. anchor 必须是当前窗口中【精确逐字出现】的词或极短术语（2~24个字符），严禁照搬整句。\n'
              '2. 只提取实质性的正文知识内容（如题目考点、核心概念、解析与答案）；严禁批注文档名称/文件名、网页标题、以及界面按钮/状态标签/筛选与翻页控件（如“上一题”“下一题”“隐藏答案”“加入复习”“需复习”“筛选”等）。\n'
              '3. question 围绕该名词提 1~3 个连贯问题（优先是什么，可接为什么/怎么做/有什么用），不超过 80 字。\n'
              '严格只输出 JSON 数组：[{"anchor":"精确专有名词","question":"不超过80字的问题"}]';
          try {
            final turn = await model.ask(
              client: client,
              name: docName,
              source: winList[i],
              history: const [],
              question: question,
              chatSystemPrompt: '你是一个精准高密度的文档增强阅读助手。只针对实质性知识正文批注，绝不提取文件名或页面按钮/标签控件。只输出合法 JSON 数组。',
              onDelta: (_, _) {},
            );
            final parsed = _parseExtractItems(Json.str(turn['answer']));
            final normWin = _normAnchorText(winList[i]);
            final kept = <Map<String, String>>[];
            for (final m in parsed) {
              final anchor = m['anchor'] ?? '';
              final a = _normAnchorText(anchor);
              if (a.isEmpty || isNonKnowledgeAnchor(docName, anchor) || !normWin.contains(a)) continue;
              kept.add({
                'anchor': anchor,
                'question': m['question'] ?? '',
                'context': winList[i].length > 800
                    ? snippetAround(winList[i], anchor: anchor, maxChars: 800)
                    : winList[i],
              });
              if (kept.length >= maxC) break;
            }
            results[i] = kept;
          } catch (_) {}
        }
      }

      final workers = math.min(maxVisibleWindows, total);
      await Future.wait(List.generate(workers, (_) => worker()));
      final toSave = <Map<String, dynamic>>[];
      final seen = <String>{
        for (final it in items)
          if (_normAnchorText(it.anchorText).isNotEmpty) _normAnchorText(it.anchorText),
      };
      for (var round = 0; toSave.length < maxN; round++) {
        var added = false;
        for (var i = 0; i < total && toSave.length < maxN; i++) {
          if (round >= results[i].length) continue;
          added = true;
          final m = results[i][round];
          final anchor = m['anchor'] ?? '';
          final q = m['question'] ?? '';
          final key = _normAnchorText(anchor);
          if (key.isEmpty || !seen.add(key)) continue;
          toSave.add({
            'kind': 'visible',
            'anchorText': anchor,
            'contextBefore': m['context'] ?? '',
            'question': q,
          });
        }
        if (!added) break;
      }
      if (toSave.isEmpty) return true;
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/save',
          query: _query,
          body: {'scanned': false, 'contentHash': contentHash, 'items': toSave},
        ),
      );
      _applyServerList(res);
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> _askDirectWithSnippet({
    required DirectDocumentModel model,
    required http.Client client,
    required String source,
    required String anchor,
    String before = '',
    String after = '',
    required String question,
    required String chatSystemPrompt,
  }) async {
    final snippet = snippetAround(
      source,
      anchor: anchor,
      before: before,
      after: after,
      maxChars: directSnippetMaxChars,
    );
    try {
      return await model.ask(
        client: client,
        name: path.split('/').last,
        source: snippet,
        history: const [],
        question: question,
        chatSystemPrompt: chatSystemPrompt,
        onDelta: (_, _) {},
      );
    } catch (e) {
      if (_isContextLimitError(e) && snippet.length > directSnippetRetryChars) {
        final smaller = snippetAround(
          source,
          anchor: anchor,
          before: before,
          after: after,
          maxChars: directSnippetRetryChars,
        );
        return model.ask(
          client: client,
          name: path.split('/').last,
          source: smaller,
          history: const [],
          question: question,
          chatSystemPrompt: chatSystemPrompt,
          onDelta: (_, _) {},
        );
      }
      rethrow;
    }
  }

  String get _storedSigKey => 'pd.annoSig.${ws.id}/$path';

  Future<String?> _readStoredSig() async {
    try {
      final p = await SharedPreferences.getInstance();
      return p.getString(_storedSigKey);
    } catch (_) {
      return _memSig[_memKey];
    }
  }

  Future<void> _writeStoredSig() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_storedSigKey, _cfgSig);
    } catch (_) {}
  }

  Future<void> tapDot(
    BuildContext context,
    DocAnnotationItem item, {
    String? sourceText,
  }) async {
    final hasAnswer = item.answer.trim().isNotEmpty;
    final busyAns = busyKeys.contains(item.id);
    final stage = stages[item.id] ?? 0;
    if (stage == 0) {
      // 已生成过解答或正在生成中，点一次直接展示解答/加载状态
      stages[item.id] = (hasAnswer || busyAns) ? 2 : 1;
      _notify();
      if (!hasAnswer && busyAns) {
        _notifyBusy(context, '正在生成解答，请勿重复点击');
      }
      return;
    }
    if (stage == 1) {
      stages[item.id] = 2;
      _notify();
      if (!hasAnswer) {
        if (busyAns) {
          _notifyBusy(context, '正在生成解答，请勿重复点击');
        } else {
          await _fetchAnswer(context, item, sourceText: sourceText);
        }
      }
      return;
    }
    if (busyAns && !hasAnswer) {
      stages[item.id] = 2;
      _notify();
      _notifyBusy(context, '正在生成解答，请勿重复点击');
      return;
    }
    stages[item.id] = 0;
    _notify();
  }

  void collapse(String id) {
    stages[id] = 0;
    _notify();
  }

  Future<void> _fetchAnswer(
    BuildContext context,
    DocAnnotationItem item, {
    String? sourceText,
  }) async {
    busyKeys.add(item.id);
    _notify();
    try {
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/answer',
          query: _query,
          body: {'id': item.id},
          wait: const Duration(seconds: 90),
        ),
      );
      _upsert(DocAnnotationItem.fromJson(res));
    } on ApiException catch (e) {
      if (e.code == 'document_ai_not_configured') {
        final ok = await _answerDirect(item, sourceText: sourceText);
        if (!ok && context.mounted) {
          stages[item.id] = 1;
          toast(context, e.message);
        }
      } else if (context.mounted) {
        stages[item.id] = 1;
        toast(context, e.message);
      }
    } catch (e) {
      if (context.mounted) {
        stages[item.id] = 1;
        toast(context, pdError('$e'));
      }
    } finally {
      busyKeys.remove(item.id);
      _notify();
    }
  }

  Future<bool> _answerDirect(
    DocAnnotationItem item, {
    String? sourceText,
  }) async {
    final model = await DirectDocumentModel.load();
    if (model == null) return false;
    final src = sourceText ?? await _fetchSourceText();
    if (src.isEmpty) return false;
    final client = http.Client();
    try {
      final turn = await _askDirectWithSnippet(
        model: model,
        client: client,
        source: src,
        anchor: item.anchorText,
        question:
            '针对文档中的专有名词/片段：「${item.anchorText}」\n问题：${item.question}\n请按增强阅读模式【${config.activeMode.name}】（${config.activeMode.prompt}）直击要点给出解答（总字数控制在360字以内），讲清它是什么、原理或在此文档中的作用，不要空泛套话；\n$_markdownListGuide\n再给出2个可继续追问的问题标题。\n严格只输出 JSON（answer 内用 \\n 换行区分 Markdown 小节标题与无序列表）：{"answer":"##### **核心理解**\\n\\n- **核心含义**：...\\n- **文档作用**：...\\n\\n##### **易错点**\\n\\n- ...","followUps":["追问1","追问2"]}',
        chatSystemPrompt:
            '你是一个精准凝练的文档学习助手。answer 必须尽可能使用无序列表「- **关键词**：内容」分条作答，禁止大段纯文本，只输出合法 JSON。',
      );
      final parsed = _parseAnswerJson(Json.str(turn['answer']));
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/save',
          query: _query,
          body: {
            'contentHash': contentHash,
            'items': [
              {
                'id': item.id,
                'scopeKey': item.scopeKey,
                'kind': item.kind,
                'anchorText': item.anchorText,
                'question': item.question,
                'answer': parsed.answer,
                'followUps': [
                  for (final f in parsed.followUps) {'question': f},
                ],
              },
            ],
            'turn': {
              'question': '【AI增强阅读】${item.anchorText}\n${item.question}',
              'answer': parsed.answer,
              'reasoning': Json.str(turn['reasoning']),
            },
          },
        ),
      );
      _applyServerList(res);
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  Future<void> triggerContext(
    BuildContext context, {
    required String anchorText,
    String before = '',
    String after = '',
    String? sourceText,
  }) async {
    final anchor = anchorText.trim();
    if (anchor.isEmpty || isPhoneWs(ws.id)) return;
    final normAnchor = _norm(anchor);
    final existing = items
        .where((x) => _norm(x.anchorText) == normAnchor && x.answer.isNotEmpty)
        .firstOrNull;
    if (existing != null) {
      stages[existing.id] = 2;
      _notify();
      return;
    }
    if (busyKeys.contains('ctx:$normAnchor')) {
      _notifyBusy(context, '正在解读该内容，请勿重复点击');
      return;
    }
    if (isContextGenerating) {
      _notifyBusy(context, '正在解读其他片段，请勿重复点击');
      return;
    }
    busyKeys.add('ctx:$normAnchor');
    generatingAnchor = anchor.length > 28 ? '${anchor.substring(0, 28)}…' : anchor;
    _notify();
    _notifyBusy(context, '正在生成 AI 解读…');
    try {
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/context',
          query: _query,
          body: {
            'anchorText': anchor,
            'contextBefore': before,
            'contextAfter': after,
          },
          wait: const Duration(seconds: 90),
        ),
      );
      final item = DocAnnotationItem.fromJson(res);
      _upsert(item);
      stages[item.id] = 2;
    } on ApiException catch (e) {
      if (e.code == 'document_ai_not_configured') {
        final created = await _contextDirect(
          anchor: anchor,
          before: before,
          after: after,
          sourceText: sourceText,
        );
        if (created == null && context.mounted) {
          toast(context, e.message);
        }
      } else if (context.mounted) {
        toast(context, e.message);
      }
    } catch (e) {
      if (context.mounted) toast(context, pdError('$e'));
    } finally {
      busyKeys.remove('ctx:$normAnchor');
      if (!isContextGenerating) generatingAnchor = '';
      _notify();
    }
  }

  Future<DocAnnotationItem?> _contextDirect({
    required String anchor,
    required String before,
    required String after,
    String? sourceText,
  }) async {
    final model = await DirectDocumentModel.load();
    if (model == null) return null;
    final src = sourceText ?? await _fetchSourceText();
    if (src.isEmpty) return null;
    final client = http.Client();
    try {
      final turn = await _askDirectWithSnippet(
        model: model,
        client: client,
        source: src,
        anchor: anchor,
        before: before,
        after: after,
        question:
            '【上文】\n$before\n\n【重点片段】\n$anchor\n\n【下文】\n$after\n\n请结合上下文，按增强阅读模式【${config.activeMode.name}】（${config.activeMode.prompt}）对「重点片段」中的关键专有名词或难点进行快速解读：\n1. 围绕核心名词提炼 1 到 3 个连贯问题（优先“是什么？”，可搭配“怎么样？为什么？怎么做？在这里有什么用？”，允许包含多个问号，总字数不超过80字）；\n2. 给出结构化解读答案（总字数控制在360字以内）。$_markdownListGuide\n3. 再给出2个可能追问的问题标题（仅标题）。\n严格只输出 JSON（answer 内用 \\n 换行区分 Markdown 小节标题与无序列表）：{"question":"问题","answer":"##### **核心理解**\\n\\n- **核心定义**：...\\n- **文档作用**：...","followUps":["追问1","追问2"]}',
        chatSystemPrompt:
            '你是一个精准凝练的文档学习助手。answer 必须尽可能使用无序列表「- **关键词**：内容」分条作答，禁止大段纯文本，只输出合法 JSON。',
      );
      final parsed = _parseAnswerJson(Json.str(turn['answer']));
      final q = parsed.question.isNotEmpty ? parsed.question : '这段内容的核心含义是什么？';
      final scope = 'line:${anchor.hashCode.toUnsigned(32).toRadixString(16)}';
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/save',
          query: _query,
          body: {
            'contentHash': contentHash,
            'items': [
              {
                'scopeKey': scope,
                'kind': 'line',
                'anchorText': anchor,
                'question': q,
                'answer': parsed.answer,
                'followUps': [
                  for (final f in parsed.followUps) {'question': f},
                ],
              },
            ],
            'turn': {
              'question': '【定点解读】$anchor\n$q',
              'answer': parsed.answer,
              'reasoning': Json.str(turn['reasoning']),
            },
          },
        ),
      );
      _applyServerList(res);
      final hit = items.where((x) => x.scopeKey == scope).firstOrNull;
      if (hit != null) stages[hit.id] = 2;
      return hit;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> triggerFollowUp(
    BuildContext context,
    DocAnnotationItem item,
    int index, {
    String? sourceText,
  }) async {
    if (index < 0 || index >= item.followUps.length) return;
    if (item.followUps[index].answer.isNotEmpty) return;
    final key = '${item.id}:fu:$index';
    if (busyKeys.contains(key)) {
      _notifyBusy(context, '正在生成追问回答，请勿重复点击');
      return;
    }
    busyKeys.add(key);
    _notify();
    try {
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/followup',
          query: _query,
          body: {'id': item.id, 'index': index},
          wait: const Duration(seconds: 90),
        ),
      );
      _upsert(DocAnnotationItem.fromJson(res));
    } on ApiException catch (e) {
      if (e.code == 'document_ai_not_configured') {
        final ok = await _followUpDirect(item, index, sourceText: sourceText);
        if (!ok && context.mounted) toast(context, e.message);
      } else if (context.mounted) {
        toast(context, e.message);
      }
    } catch (e) {
      if (context.mounted) toast(context, pdError('$e'));
    } finally {
      busyKeys.remove(key);
      _notify();
    }
  }

  /// askCustom：用户自己输入问题，针对当前批注继续提问并生成回答
  Future<void> askCustom(
    BuildContext context,
    DocAnnotationItem item,
    String question, {
    String? sourceText,
  }) async {
    final q = question.trim();
    if (q.isEmpty) return;
    final key = '${item.id}:fu:new';
    if (busyKeys.contains(key)) {
      _notifyBusy(context, '正在生成追问回答，请勿重复点击');
      return;
    }
    busyKeys.add(key);
    stages[item.id] = 2;
    _notify();
    try {
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/followup',
          query: _query,
          body: {'id': item.id, 'index': item.followUps.length, 'question': q},
          wait: const Duration(seconds: 90),
        ),
      );
      _upsert(DocAnnotationItem.fromJson(res));
    } on ApiException catch (e) {
      if (e.code == 'document_ai_not_configured') {
        final idx = item.followUps.length;
        item.followUps.add(DocAnnoFollowUp(question: q));
        final ok = await _followUpDirect(item, idx, sourceText: sourceText);
        if (!ok && context.mounted) toast(context, e.message);
      } else if (context.mounted) {
        toast(context, e.message);
      }
    } catch (e) {
      if (context.mounted) toast(context, pdError('$e'));
    } finally {
      busyKeys.remove(key);
      _notify();
    }
  }

  Future<bool> _followUpDirect(
    DocAnnotationItem item,
    int index, {
    String? sourceText,
  }) async {
    final model = await DirectDocumentModel.load();
    if (model == null) return false;
    final src = sourceText ?? await _fetchSourceText();
    if (src.isEmpty) return false;
    final fuQ = item.followUps[index].question;
    final client = http.Client();
    try {
      final turn = await _askDirectWithSnippet(
        model: model,
        client: client,
        source: src,
        anchor: item.anchorText,
        question:
            '针对文档片段「${item.anchorText}」：\n原问题：${item.question}\n原回答：${item.answer}\n\n用户继续追问：$fuQ\n请直接用 Markdown 列表回答这个追问（总字数控制在360字以内）。\n$_markdownListGuide',
        chatSystemPrompt:
            '你是一个精准凝练的文档学习助手。回答必须尽可能使用无序列表「- **关键词**：内容」分条呈现，禁止大段纯文本。',
      );
      final ans = Json.str(turn['answer']).trim();
      item.followUps[index].answer = ans;
      final res = Json.map(
        await api.json(
          'POST',
          '$_base/document-annotations/save',
          query: _query,
          body: {
            'contentHash': contentHash,
            'items': [
              {
                'id': item.id,
                'scopeKey': item.scopeKey,
                'kind': item.kind,
                'anchorText': item.anchorText,
                'question': item.question,
                'answer': item.answer,
                'followUps': [for (final f in item.followUps) f.toJson()],
              },
            ],
            'turn': {
              'question': '【AI增强阅读追问】$fuQ',
              'answer': ans,
              'reasoning': Json.str(turn['reasoning']),
            },
          },
        ),
      );
      _applyServerList(res);
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  Future<String> _fetchSourceText() async {
    try {
      final res = Json.map(
        await api.json('GET', '$_base/document-source', query: _query),
      );
      return Json.str(res['text']);
    } catch (_) {
      return '';
    }
  }

  static String _norm(String s) =>
      s.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

  static ({String question, String answer, List<String> followUps})
  _parseAnswerJson(String raw) {
    final s = raw.trim();
    final a = s.indexOf('{');
    final b = s.lastIndexOf('}');
    if (a >= 0 && b > a) {
      try {
        final m = Json.map(jsonDecode(s.substring(a, b + 1)));
        final ans = Json.str(m['answer']);
        if (ans.isNotEmpty) {
          return (
            question: Json.str(m['question']),
            answer: ans,
            followUps: [
              for (final f in Json.list(m['followUps']).take(2))
                if ('$f'.trim().isNotEmpty) '$f'.trim(),
            ],
          );
        }
      } catch (_) {}
    }
    return (question: '', answer: s, followUps: const []);
  }
}

/* ---------- 动画光点 + 两段展开批注卡片 ---------- */

class GlowingAnnoDot extends StatefulWidget {
  const GlowingAnnoDot({
    super.key,
    required this.answered,
    required this.open,
    this.busy = false,
    required this.onTap,
  });

  final bool answered;
  final bool open;
  final bool busy;
  final VoidCallback onTap;

  @override
  State<GlowingAnnoDot> createState() => _GlowingAnnoDotState();
}

class _GlowingAnnoDotState extends State<GlowingAnnoDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  @override
  void initState() {
    super.initState();
    if (!widget.answered || widget.busy) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(GlowingAnnoDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    final shouldAnim = !widget.answered || widget.busy;
    final wasAnim = !oldWidget.answered || oldWidget.busy;
    if (shouldAnim != wasAnim) {
      if (shouldAnim) {
        _ctrl.repeat();
      } else {
        _ctrl.stop();
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final color = widget.answered ? const Color(0xFFF59E0B) : c.accent;
    final core = Container(
      width: widget.open ? 9 : 7,
      height: widget.open ? 9 : 7,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.48),
            blurRadius: 5,
          ),
        ],
      ),
    );
    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 24,
        height: 24,
        child: widget.busy
            ? SizedBox(
                width: 16,
                height: 16,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.7,
                        color: c.accent,
                      ),
                    ),
                    core,
                  ],
                ),
              )
            : widget.answered
                ? Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: 13,
                    height: 13,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: color.withValues(alpha: 0.28), width: 1.2),
                    ),
                  ),
                  core,
                ],
              )
            : AnimatedBuilder(
                animation: _ctrl,
                builder: (_, _) {
                  final t = _ctrl.value;
                  // 平滑正弦透明度包络（起点与终点均为 0），避免循环回跳抖动
                  final wave = math.sin(math.pi * t);
                  final scale = 0.72 + 0.62 * Curves.easeOut.transform(t);
                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      Transform.scale(
                        scale: scale,
                        child: Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: color.withValues(alpha: wave * 0.48),
                              width: 1.3,
                            ),
                          ),
                        ),
                      ),
                      core,
                    ],
                  );
                },
              ),
      ),
    );
  }
}

class DocAnnotationCard extends StatelessWidget {
  const DocAnnotationCard({
    super.key,
    required this.item,
    required this.stage,
    required this.busyKeys,
    required this.onTapQuestion,
    required this.onCollapse,
    required this.onFollowUp,
  });

  final DocAnnotationItem item;
  final int stage;
  final Set<String> busyKeys;
  final VoidCallback onTapQuestion;
  final VoidCallback onCollapse;
  final void Function(int index) onFollowUp;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final loadingAns = busyKeys.contains(item.id) && item.answer.isEmpty;
    return AnimatedSize(
      duration: PdMotion.normal,
      curve: PdMotion.curve,
      alignment: Alignment.topCenter,
      child: Container(
        margin: const EdgeInsets.only(top: 6, bottom: 10),
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        decoration: BoxDecoration(
          color: Color.lerp(c.card, c.accentSoft, 0.35),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: c.accent.withValues(alpha: 0.32),
            width: 0.9,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(LucideIcons.sparkles300, size: 13, color: c.accent),
                const SizedBox(width: 5),
                Text(
                  pdTr('你可能想问'),
                  style: TextStyle(
                    fontSize: PdFont.tiny,
                    fontWeight: FontWeight.w600,
                    color: c.accent,
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: onCollapse,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(LucideIcons.x300, size: 14, color: c.text3),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            InkWell(
              onTap: onTapQuestion,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        item.question,
                        style: TextStyle(
                          fontSize: PdFont.summary,
                          fontWeight: FontWeight.w600,
                          color: c.text,
                          height: 1.4,
                        ),
                      ),
                    ),
                    if (stage == 1) ...[
                      const SizedBox(width: 8),
                      Text(
                        pdTr('再次点击查看解答'),
                        style: TextStyle(
                          fontSize: PdFont.tiny,
                          color: c.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (stage >= 2) ...[
              const SizedBox(height: 8),
              Divider(height: 1, color: c.divider),
              const SizedBox(height: 8),
              if (loadingAns)
                Row(
                  children: [
                    const TypingDots(),
                    const SizedBox(width: 8),
                    Text(
                      pdTr('正在提炼简短解答…'),
                      style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                    ),
                  ],
                )
              else ...[
                MdText(DocumentAnnotationController.formatAnswerMarkdown(item.answer), fontSize: 13.5),
                if (item.followUps.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    pdTr('可能追问（点击后生成）：'),
                    style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var i = 0; i < item.followUps.length; i++)
                        _FollowUpChip(
                          followUp: item.followUps[i],
                          loading: busyKeys.contains('${item.id}:fu:$i'),
                          onTap: () => onFollowUp(i),
                        ),
                    ],
                  ),
                  for (final fu in item.followUps)
                    if (fu.answer.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                        decoration: BoxDecoration(
                          color: c.page,
                          borderRadius: BorderRadius.circular(8),
                          border: Border(
                            left: BorderSide(color: c.accent, width: 2.5),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              fu.question,
                              style: TextStyle(
                                fontSize: PdFont.tiny,
                                fontWeight: FontWeight.w600,
                                color: c.text2,
                              ),
                            ),
                            const SizedBox(height: 4),
                            MdText(DocumentAnnotationController.formatAnswerMarkdown(fu.answer), fontSize: 13.5),
                          ],
                        ),
                      ),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _FollowUpChip extends StatelessWidget {
  const _FollowUpChip({
    required this.followUp,
    required this.loading,
    required this.onTap,
  });

  final DocAnnoFollowUp followUp;
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final done = followUp.answer.isNotEmpty;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: done ? c.accentSoft : c.card,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: done ? c.accent.withValues(alpha: 0.45) : c.divider,
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading)
              SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: c.accent,
                ),
              )
            else
              Icon(
                done ? LucideIcons.check300 : LucideIcons.sparkles300,
                size: 12,
                color: done ? c.accent : c.text3,
              ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                followUp.question,
                style: TextStyle(
                  fontSize: PdFont.tiny,
                  color: done ? c.accent : c.text2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/* ---------- 悬浮边缘自动隐藏可拖拽图标按钮 ---------- */

/** pdFloatingPanelDecoration：悬浮弹窗统一样式，亮色发光边框提升与正文的边界区分度 */
BoxDecoration pdFloatingPanelDecoration(PdColors c, {double radius = 16}) => BoxDecoration(
      color: c.card.withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: c.accent.withValues(alpha: 0.62), width: 1.2),
      boxShadow: [
        BoxShadow(color: c.accent.withValues(alpha: 0.30), blurRadius: 30, spreadRadius: 1),
        BoxShadow(color: c.accent.withValues(alpha: 0.14), blurRadius: 12),
        BoxShadow(color: Colors.black.withValues(alpha: 0.24), blurRadius: 26, offset: const Offset(0, 10)),
      ],
    );

/** FloatingDismissBarrier：悬浮弹窗打开时铺一层透明点击层，点击外面任意位置自动关闭 */
class FloatingDismissBarrier extends StatelessWidget {
  const FloatingDismissBarrier({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: const ColoredBox(color: Colors.transparent),
        ),
      );
}

class FloatingEdgeFab extends StatefulWidget {
  const FloatingEdgeFab({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.defaultRight,
    this.defaultTopFraction = 0.7,
    this.active = false,
    this.busy = false,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool defaultRight;
  final double defaultTopFraction;
  final bool active;
  final bool busy;
  final VoidCallback onTap;

  @override
  State<FloatingEdgeFab> createState() => _FloatingEdgeFabState();
}

class _FloatingEdgeFabState extends State<FloatingEdgeFab> {
  static const double _size = 38;
  late bool _dockRight = widget.defaultRight;
  double? _top;
  double? _dragLeft;
  Offset _dragOrigin = Offset.zero;
  double _startLeft = 0;
  double _startTop = 0;
  bool _dragging = false;
  bool _edgeHidden = false;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void didUpdateWidget(covariant FloatingEdgeFab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active || widget.busy) {
      _hideTimer?.cancel();
      if (_edgeHidden) _edgeHidden = false;
    } else if (!oldWidget.active && !oldWidget.busy ? _hideTimer == null : true) {
      _scheduleHide();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (widget.active || widget.busy || _dragging) {
      if (_edgeHidden && mounted) setState(() => _edgeHidden = false);
      return;
    }
    _hideTimer = Timer(const Duration(milliseconds: 2200), () {
      if (!mounted || widget.active || widget.busy || _dragging) return;
      setState(() => _edgeHidden = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return LayoutBuilder(
      builder: (context, box) {
        final maxW = box.maxWidth;
        final maxH = box.maxHeight;
        final topVal = (_top ?? (maxH * widget.defaultTopFraction))
            .clamp(12.0, math.max(12.0, maxH - _size - 16.0))
            .toDouble();
        final tucked = _edgeHidden && !widget.active && !_dragging && !widget.busy;
        final dockedLeft = tucked
            ? (_dockRight ? maxW - _size * 0.62 : -_size * 0.38)
            : (_dockRight ? maxW - _size - 8.0 : 8.0);
        final leftVal = _dragging && _dragLeft != null
            ? _dragLeft!
                .clamp(6.0, math.max(6.0, maxW - _size - 6.0))
                .toDouble()
            : dockedLeft;

        return Stack(
          children: [
            AnimatedPositioned(
              duration: _dragging ? Duration.zero : PdMotion.normal,
              curve: PdMotion.curve,
              left: leftVal,
              top: topVal,
              child: AnimatedOpacity(
                duration: PdMotion.fast,
                opacity: (widget.active || _dragging || widget.busy)
                    ? 1.0
                    : (tucked ? 0.48 : 0.78),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _hideTimer?.cancel();
                    if (_edgeHidden) setState(() => _edgeHidden = false);
                    widget.onTap();
                    _scheduleHide();
                  },
                  // 只有刻意长按图标才可拖动位置，避免快速滑动/轻扫屏幕边缘时误拖或自动弹出
                  onLongPressStart: (d) {
                    _hideTimer?.cancel();
                    final curAnchored = _dockRight ? maxW - _size - 8.0 : 8.0;
                    setState(() {
                      _edgeHidden = false;
                      _dragging = true;
                      _dragOrigin = d.globalPosition;
                      _startLeft = curAnchored;
                      _startTop = topVal;
                      _dragLeft = curAnchored;
                      _top = topVal;
                    });
                  },
                  onLongPressMoveUpdate: (d) {
                    final delta = d.globalPosition - _dragOrigin;
                    setState(() {
                      _dragLeft = (_startLeft + delta.dx)
                          .clamp(6.0, math.max(6.0, maxW - _size - 6.0))
                          .toDouble();
                      _top = (_startTop + delta.dy)
                          .clamp(12.0, math.max(12.0, maxH - _size - 16.0))
                          .toDouble();
                    });
                  },
                  onLongPressEnd: (_) {
                    final curLeft = _dragLeft ?? dockedLeft;
                    setState(() {
                      _dragging = false;
                      _dockRight = (curLeft + _size / 2) >= maxW / 2;
                      _dragLeft = null;
                    });
                    _scheduleHide();
                  },
                  child: Tooltip(
                    message: widget.tooltip,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                        child: AnimatedContainer(
                          duration: PdMotion.fast,
                          width: _size,
                          height: _size,
                          decoration: BoxDecoration(
                            color: widget.active
                                ? c.accent
                                : c.card.withValues(alpha: 0.84),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: widget.active
                                  ? Colors.transparent
                                  : c.divider,
                              width: 0.9,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.14),
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: widget.busy
                              ? Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.0,
                                        color: widget.active ? Colors.white : c.accent,
                                      ),
                                    ),
                                    Icon(
                                      widget.icon,
                                      size: 15,
                                      color: widget.active ? Colors.white : c.accent,
                                    ),
                                  ],
                                )
                              : Icon(
                                  widget.icon,
                                  size: 18,
                                  color: widget.active ? Colors.white : c.text2,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/* ---------- 右侧悬浮大纲目录 ---------- */

class FloatingOutlineEntry {
  const FloatingOutlineEntry({
    required this.title,
    required this.level,
    required this.active,
    required this.onTap,
  });

  final String title;
  final int level;
  final bool active;
  final VoidCallback onTap;
}

class FloatingOutlineOverlay extends StatelessWidget {
  const FloatingOutlineOverlay({
    super.key,
    required this.entries,
    required this.onClose,
    this.alignLeft = false,
    this.headingText = '',
    this.headingIcon,
  });

  final List<FloatingOutlineEntry> entries;
  final VoidCallback onClose;
  final bool alignLeft;
  final String headingText;
  final IconData? headingIcon;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final size = MediaQuery.sizeOf(context);
    final w = math.min(264.0, size.width - 32);
    final h = math.min(360.0, size.height * 0.5);
    return Positioned(
      right: alignLeft ? null : 16,
      left: alignLeft ? 16 : null,
      bottom: 84,
      width: w,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.92, end: 1),
        duration: PdMotion.fast,
        curve: PdMotion.curve,
        builder: (_, scale, child) => Transform.scale(
          scale: scale,
          alignment: alignLeft ? Alignment.bottomLeft : Alignment.bottomRight,
          child: child,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              constraints: BoxConstraints(maxHeight: h),
              decoration: pdFloatingPanelDecoration(c, radius: 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
                    child: Row(
                      children: [
                        Icon(
                          headingIcon ?? LucideIcons.listTree300,
                          size: 15,
                          color: c.accent,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          headingText.isEmpty ? pdTr('大纲目录') : headingText,
                          style: TextStyle(
                            fontSize: PdFont.summary,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          pdTr('ZX0XZ 节', [entries.length]),
                          style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                        ),
                        const Spacer(),
                        InkWell(
                          onTap: onClose,
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              LucideIcons.x300,
                              size: 15,
                              color: c.text3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: c.divider),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: entries.length,
                      itemBuilder: (_, i) {
                        final e = entries[i];
                        return InkWell(
                          onTap: e.onTap,
                          child: Container(
                            padding: EdgeInsets.fromLTRB(
                              14.0 + e.level * 12,
                              8,
                              14,
                              8,
                            ),
                            color: e.active ? c.accentSoft : null,
                            child: Text(
                              e.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: e.level == 0
                                    ? PdFont.summary
                                    : PdFont.tiny + 1,
                                fontWeight: e.level == 0
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: e.active
                                    ? c.accent
                                    : (e.level == 0 ? c.text : c.text2),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/* ---------- 左侧同屏可拖拽可缩放 AI 问答浮窗 ---------- */

class FloatingQuickAiWindow extends StatefulWidget {
  const FloatingQuickAiWindow({
    super.key,
    required this.api,
    required this.ws,
    required this.path,
    this.initialQuote = '',
    required this.onClose,
    this.onOpenFull,
  });

  final PdApi api;
  final Workspace ws;
  final String path;
  final String initialQuote;
  final VoidCallback onClose;
  final VoidCallback? onOpenFull;

  @override
  State<FloatingQuickAiWindow> createState() => _FloatingQuickAiWindowState();
}

class _FloatingQuickAiWindowState extends State<FloatingQuickAiWindow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..forward();

  final _input = TextEditingController();
  final _scroll = ScrollController();

  double? _left;
  double? _top;
  double? _width;
  double? _height;

  Map<String, dynamic>? _chat;
  Map<String, dynamic>? _pending;
  bool _busy = false;
  String _error = '';
  String _quote = '';
  http.Client? _client;
  Timer? _uiTimer;

  String get _name => widget.path.split('/').last;
  String get _base => '/api/ws/${Uri.encodeComponent(widget.ws.id)}';
  Map<String, String> get _query => {'path': widget.path};
  String get _listUrl => '$_base/document-chats';
  String get _activeUrl =>
      '$_listUrl/${Uri.encodeComponent(Json.str(_chat?['id']))}';

  @override
  void initState() {
    super.initState();
    _quote = widget.initialQuote.trim();
    _loadLatest();
  }

  @override
  void didUpdateWidget(covariant FloatingQuickAiWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuote.trim().isNotEmpty &&
        widget.initialQuote.trim() != oldWidget.initialQuote.trim()) {
      setState(() => _quote = widget.initialQuote.trim());
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    _uiTimer?.cancel();
    _client?.close();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadLatest() async {
    try {
      final list = Json.list(
        await widget.api.json('GET', _listUrl, query: _query),
      ).map(Json.map).toList();
      if (!mounted || list.isEmpty) return;
      final chat = Json.map(
        await widget.api.json(
          'GET',
          '$_listUrl/${Uri.encodeComponent(Json.str(list.first['id']))}',
          query: _query,
        ),
      );
      if (!mounted) return;
      setState(() => _chat = chat);
      _scrollToBottom();
    } catch (_) {}
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _scheduleStreamUi() {
    if (_uiTimer != null) return;
    _uiTimer = Timer(const Duration(milliseconds: 50), () {
      _uiTimer = null;
      if (!mounted) return;
      setState(() {});
      _scrollToBottom();
    });
  }

  Future<void> _send([String? quickPrompt]) async {
    if (_busy) {
      toast(context, pdTr('正在生成回答，请勿重复点击'));
      return;
    }
    final raw = (quickPrompt ?? _input.text).trim();
    if (raw.isEmpty && _quote.isEmpty) return;
    final question = _quote.isEmpty ? raw : '【引用原文】\n$_quote\n\n问题：$raw';
    setState(() {
      _busy = true;
      _error = '';
      _pending = {'question': question, 'answer': '', 'reasoning': ''};
      if (quickPrompt == null) _input.clear();
      _quote = '';
    });
    _scrollToBottom();

    void add(String kind, String text) {
      if (!mounted || _pending == null) return;
      if (kind == 'tool') {
        _pending!['tool'] = text;
      } else {
        _pending![kind] = Json.str(_pending![kind]) + text;
      }
      _scheduleStreamUi();
    }

    try {
      if (_chat == null) {
        final created = Json.map(
          await widget.api.json(
            'POST',
            _listUrl,
            query: _query,
            body: const {'maxTurns': 50},
          ),
        );
        if (mounted) _chat = created;
      }
      final model = await DirectDocumentModel.load();
      if (model == null) {
        final res = await askSharedDocument(
          widget.api,
          '$_activeUrl/turns',
          _query,
          question,
          add,
        );
        if (mounted) _chat = res;
      } else {
        final source = Json.str(
          Json.map(
            await widget.api.json(
              'GET',
              '$_base/document-source',
              query: _query,
            ),
          )['text'],
        );
        final client = _client = http.Client();
        final dir = widget.path.contains('/')
            ? widget.path.substring(0, widget.path.lastIndexOf('/'))
            : '';
        var siblingReads = 0;
        final turn = await model.ask(
          client: client,
          name: _name,
          source: source,
          history: Json.list(_chat?['turns']),
          question: question,
          chatSystemPrompt: Json.str(_chat?['systemPrompt']),
          onDelta: add,
          onToolCall: (toolName, args) async {
            if (toolName == 'list_sibling_documents') {
              final listed = await widget.api.list(widget.ws.id, dir);
              return jsonEncode({
                'directory': dir.isEmpty ? '.' : dir,
                'files': [
                  for (final e in listed.entries)
                    if (!e.isDir && e.path != widget.path)
                      {'name': e.name, 'size': e.size},
                ].take(80).toList(),
              });
            }
            if (toolName == 'read_sibling_document') {
              var fn = Json.str(args['filename'], Json.str(args['path'])).trim();
              fn = fn.replaceFirst(RegExp(r'^\.[/\\]'), '');
              if (fn.isEmpty || fn.contains('/') || fn.contains('\\')) {
                return jsonEncode({'error': '仅支持读取同目录下的文件名'});
              }
              if (siblingReads >= 6) return jsonEncode({'error': '已达读取上限'});
              siblingReads++;
              final rel = dir.isEmpty ? fn : '$dir/$fn';
              final sib = Json.map(
                await widget.api.json(
                  'GET',
                  '$_base/document-source',
                  query: {'path': rel},
                ),
              );
              return jsonEncode({'filename': fn, 'content': Json.str(sib['text'])});
            }
            return jsonEncode({'error': '未知工具'});
          },
        );
        final count = Json.list(_chat?['turns']).length;
        final saved = Json.map(
          await widget.api.json(
            'POST',
            '$_activeUrl/direct-turns',
            query: _query,
            body: {...turn, 'expectedTurns': count},
          ),
        );
        if (mounted) _chat = saved;
      }
    } catch (e) {
      if (mounted) _error = pdError('$e');
    } finally {
      _client?.close();
      _client = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _pending = null;
        });
        _scrollToBottom();
      }
    }
  }

  Future<void> _interrupt() async {
    _client?.close();
    if (_chat != null) {
      unawaited(
        widget.api
            .json('POST', '$_activeUrl/interrupt', query: _query)
            .catchError((_) => null),
      );
    }
  }

  Future<void> _deleteTurn(int index) async {
    if (_busy || _chat == null) return;
    final ok = await confirm(
      context,
      title: pdTr('删除这轮问答？'),
      message: pdTr('删除后提问与回答会一并移除。'),
      ok: pdTr('删除'),
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      final updated = Json.map(
        await widget.api.json('DELETE', '$_activeUrl/turns/$index', query: _query),
      );
      if (mounted) {
        setState(() => _chat = updated);
        toast(context, pdTr('已删除'));
      }
    } catch (e) {
      if (mounted) toast(context, pdError('$e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final thinkColor = dark ? Color.lerp(c.text3, c.page, 0.08)! : c.text3;
    final turns = [...Json.list(_chat?['turns']).map(Json.map), ?_pending];

    return LayoutBuilder(
      builder: (context, box) {
        final maxW = box.maxWidth;
        final maxH = box.maxHeight;
        final isLandscape = maxW >= 640 && maxW >= maxH;
        final defaultW = (isLandscape ? math.min(640.0, maxW * 0.68) : math.max(260.0, maxW - 24.0)).toDouble();
        final w = (_width ?? defaultW)
            .clamp(250.0, math.max(250.0, maxW - 16.0))
            .toDouble();
        final defaultH = isLandscape
            ? math.min(maxH - 88.0, math.max(210.0, w * 9 / 16)).toDouble()
            : math.min(maxH - 110.0, math.max(400.0, maxH * 0.58)).toDouble();
        final h = (_height ?? defaultH)
            .clamp(190.0, math.max(190.0, maxH - 20.0))
            .toDouble();
        final left = (_left ?? 12.0)
            .clamp(8.0, math.max(8.0, maxW - w - 8.0))
            .toDouble();
        final top = (_top ?? math.max(12.0, maxH - h - 76.0))
            .clamp(8.0, math.max(8.0, maxH - h - 8.0))
            .toDouble();

        return Stack(
          children: [
            Positioned(
              left: left,
              top: top,
              width: w,
              height: h,
              child: FadeTransition(
                opacity: CurvedAnimation(parent: _anim, curve: Curves.easeOut),
                child: ScaleTransition(
                  scale: Tween(begin: 0.94, end: 1.0).animate(
                    CurvedAnimation(parent: _anim, curve: PdMotion.curve),
                  ),
                  alignment: Alignment.bottomLeft,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                      child: Container(
                        decoration: pdFloatingPanelDecoration(c, radius: 16),
                        child: Stack(
                          children: [
                            Column(
                              children: [
                                // 可拖拽标题栏
                                GestureDetector(
                                  onPanUpdate: (d) => setState(() {
                                    _left = (left + d.delta.dx)
                                        .clamp(8.0, math.max(8.0, maxW - w - 8));
                                    _top = (top + d.delta.dy)
                                        .clamp(8.0, math.max(8.0, maxH - h - 8));
                                  }),
                                  child: Container(
                                    padding: const EdgeInsets.fromLTRB(
                                      12,
                                      8,
                                      6,
                                      8,
                                    ),
                                    decoration: BoxDecoration(
                                      border: Border(
                                        bottom: BorderSide(
                                          color: c.divider,
                                          width: 0.8,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          LucideIcons.sparkles300,
                                          size: 15,
                                          color: c.accent,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          pdTr('问 AI'),
                                          style: TextStyle(
                                            fontSize: PdFont.summary,
                                            fontWeight: FontWeight.w600,
                                            color: c.text,
                                          ),
                                        ),
                                        const Spacer(),
                                        IconButton(
                                          icon: const Icon(
                                            LucideIcons.plus300,
                                            size: 16,
                                          ),
                                          tooltip: pdTr('新建对话'),
                                          visualDensity: VisualDensity.compact,
                                          onPressed: _busy
                                              ? null
                                              : () => setState(() {
                                                  _chat = null;
                                                  _error = '';
                                                }),
                                        ),
                                        if (widget.onOpenFull != null)
                                          IconButton(
                                            icon: const Icon(
                                              LucideIcons.maximize300,
                                              size: 15,
                                            ),
                                            tooltip: pdTr('打开完整问答页'),
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: widget.onOpenFull,
                                          ),
                                        IconButton(
                                          icon: const Icon(
                                            LucideIcons.x300,
                                            size: 16,
                                          ),
                                          tooltip: pdTr('关闭'),
                                          visualDensity: VisualDensity.compact,
                                          onPressed: widget.onClose,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                // 问答区域
                                Expanded(
                                  child: turns.isEmpty
                                      ? Center(
                                          child: SingleChildScrollView(
                                            padding: const EdgeInsets.all(12),
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  LucideIcons.sparkles300,
                                                  size: 22,
                                                  color: c.accent,
                                                ),
                                                const SizedBox(height: 6),
                                                Text(
                                                  pdTr('对照原文随时提问'),
                                                  style: TextStyle(
                                                    fontSize: PdFont.summary,
                                                    color: c.text2,
                                                  ),
                                                ),
                                                const SizedBox(height: 10),
                                                Wrap(
                                                  spacing: 6,
                                                  runSpacing: 6,
                                                  alignment:
                                                      WrapAlignment.center,
                                                  children: [
                                                    for (final p in [
                                                      (
                                                        '总结要点',
                                                        '请用几句话总结这份文档的核心要点',
                                                      ),
                                                      (
                                                        '梳理结构',
                                                        '梳理这份文档的逻辑结构',
                                                      ),
                                                      (
                                                        '关键细节',
                                                        '有哪些值得深入思考或容易忽略的细节？',
                                                      ),
                                                    ])
                                                      ActionChip(
                                                        label: Text(
                                                          pdTr(p.$1),
                                                          style: TextStyle(
                                                            fontSize:
                                                                PdFont.tiny,
                                                            color: c.text2,
                                                          ),
                                                        ),
                                                        onPressed: () =>
                                                            _send(p.$2),
                                                      ),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        )
                                      : ListView.builder(
                                          controller: _scroll,
                                          padding: const EdgeInsets.all(12),
                                          itemCount: turns.length,
                                          itemBuilder: (_, i) {
                                            final t = turns[i];
                                            final isPend = t == _pending;
                                            final reas = Json.str(
                                              t['reasoning'],
                                            );
                                            final ans = Json.str(t['answer']);
                                            return Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 12,
                                              ),
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.stretch,
                                                children: [
                                                  Align(
                                                    alignment: Alignment.centerRight,
                                                    child: Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 10,
                                                            vertical: 7,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: c.bubbleMine,
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              10,
                                                            ),
                                                      ),
                                                      child: Text(
                                                        Json.str(t['question']),
                                                        style: TextStyle(
                                                          fontSize: 13,
                                                          color:
                                                              c.bubbleMineText,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  if (!isPend)
                                                    Row(
                                                      mainAxisAlignment:
                                                          MainAxisAlignment.end,
                                                      children: [
                                                        TextButton.icon(
                                                          onPressed: () async {
                                                            await Clipboard.setData(
                                                              ClipboardData(
                                                                text: Json.str(t['question']),
                                                              ),
                                                            );
                                                            if (mounted) {
                                                              toast(this.context, pdTr('已复制'));
                                                            }
                                                          },
                                                          icon: const Icon(LucideIcons.copy300, size: 12.5),
                                                          label: Text(pdTr('复制'), style: const TextStyle(fontSize: 11.5)),
                                                        ),
                                                        TextButton.icon(
                                                          onPressed: _busy ? null : () => _deleteTurn(i),
                                                          icon: const Icon(LucideIcons.trash2300, size: 12.5),
                                                          label: Text(pdTr('删除'), style: const TextStyle(fontSize: 11.5)),
                                                        ),
                                                      ],
                                                    ),
                                                  const SizedBox(height: 6),
                                                  if (reas.isNotEmpty)
                                                    Container(
                                                      margin:
                                                          const EdgeInsets.only(
                                                            bottom: 6,
                                                          ),
                                                      padding:
                                                          const EdgeInsets.fromLTRB(
                                                            8,
                                                            5,
                                                            8,
                                                            5,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: c.tool,
                                                        border: Border(
                                                          left: BorderSide(
                                                            color: c.accent
                                                                .withValues(
                                                                  alpha: 0.35,
                                                                ),
                                                            width: 2,
                                                          ),
                                                        ),
                                                      ),
                                                      child: Text(
                                                        reas,
                                                        maxLines: 6,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: PdFont.tiny,
                                                          color: thinkColor,
                                                        ),
                                                      ),
                                                    ),
                                                  if (isPend && ans.isEmpty)
                                                    Row(
                                                      children: [
                                                        const TypingDots(),
                                                        const SizedBox(
                                                          width: 8,
                                                        ),
                                                        Expanded(
                                                          child: Text(
                                                            Json.str(
                                                                  t['tool'],
                                                                ).isNotEmpty
                                                                ? '${pdTr('正在查阅同目录文档：')}${Json.str(t['tool'])}…'
                                                                : pdTr(
                                                                    '正在思考并生成回答…',
                                                                  ),
                                                            style: TextStyle(
                                                              fontSize:
                                                                  PdFont.tiny,
                                                              color: c.text3,
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    )
                                                  else if (isPend)
                                                    MdText(
                                                      DocumentAnnotationController.formatAnswerMarkdown(ans),
                                                      fontSize: 13.5,
                                                    )
                                                  else ...[
                                                    MdText(
                                                      DocumentAnnotationController.formatAnswerMarkdown(ans),
                                                      fontSize: 13.5,
                                                    ),
                                                    Row(
                                                      mainAxisAlignment:
                                                          MainAxisAlignment.end,
                                                      children: [
                                                        TextButton.icon(
                                                          onPressed: () async {
                                                            await Clipboard.setData(
                                                              ClipboardData(
                                                                text: ans,
                                                              ),
                                                            );
                                                            if (mounted) {
                                                              toast(
                                                                this.context,
                                                                pdTr('已复制'),
                                                              );
                                                            }
                                                          },
                                                          icon: const Icon(
                                                            LucideIcons.copy300,
                                                            size: 13,
                                                          ),
                                                          label: Text(
                                                            pdTr('复制'),
                                                            style:
                                                                const TextStyle(
                                                                  fontSize: 12,
                                                                ),
                                                          ),
                                                        ),
                                                        TextButton.icon(
                                                          onPressed: _busy ? null : () => _deleteTurn(i),
                                                          icon: const Icon(
                                                            LucideIcons.trash2300,
                                                            size: 13,
                                                          ),
                                                          label: Text(
                                                            pdTr('删除'),
                                                            style:
                                                                const TextStyle(
                                                                  fontSize: 12,
                                                                ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            );
                                          },
                                        ),
                                ),
                                if (_error.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    child: Text(
                                      _error,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: PdFont.tiny,
                                        color: c.danger,
                                      ),
                                    ),
                                  ),
                                if (_quote.isNotEmpty)
                                  Container(
                                    margin: const EdgeInsets.fromLTRB(
                                      10,
                                      0,
                                      10,
                                      4,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: c.input,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border(
                                        left: BorderSide(
                                          color: c.accent,
                                          width: 2.5,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            _quote,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: PdFont.tiny,
                                              color: c.text2,
                                            ),
                                          ),
                                        ),
                                        InkWell(
                                          onTap: () =>
                                              setState(() => _quote = ''),
                                          child: Icon(
                                            LucideIcons.x300,
                                            size: 13,
                                            color: c.text3,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                // 输入框
                                Container(
                                  padding: const EdgeInsets.fromLTRB(
                                    10,
                                    6,
                                    14,
                                    10,
                                  ),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      top: BorderSide(
                                        color: c.divider,
                                        width: 0.8,
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _input,
                                          minLines: 1,
                                          maxLines: 3,
                                          style: const TextStyle(fontSize: 13),
                                          decoration: InputDecoration(
                                            hintText: pdTr('直接针对原文提问…'),
                                            isDense: true,
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                  horizontal: 10,
                                                  vertical: 8,
                                                ),
                                          ),
                                          onSubmitted: (_) => _send(),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      if (_busy)
                                        IconButton(
                                          icon: Icon(
                                            LucideIcons.square300,
                                            size: 16,
                                            color: c.danger,
                                          ),
                                          onPressed: _interrupt,
                                        )
                                      else
                                        FilledButton(
                                          onPressed: () => _send(),
                                          style: FilledButton.styleFrom(
                                            minimumSize: const Size(38, 36),
                                            padding: EdgeInsets.zero,
                                          ),
                                          child: const Icon(
                                            LucideIcons.send300,
                                            size: 16,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            // 右下角拖拽缩放手柄
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: GestureDetector(
                                onPanUpdate: (d) => setState(() {
                                  _width = (w + d.delta.dx)
                                      .clamp(250.0, math.max(250.0, maxW - left - 8));
                                  _height = (h + d.delta.dy)
                                      .clamp(190.0, math.max(190.0, maxH - top - 8));
                                }),
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: Icon(
                                    LucideIcons.scaling300,
                                    size: 12,
                                    color: c.text3,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/** _AnnoAskBox：AI 增强阅读里的自由提问输入框 */
class _AnnoAskBox extends StatefulWidget {
  const _AnnoAskBox({required this.busy, required this.onSubmit});

  final bool busy;
  final ValueChanged<String> onSubmit;

  @override
  State<_AnnoAskBox> createState() => _AnnoAskBoxState();
}

class _AnnoAskBoxState extends State<_AnnoAskBox> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.busy) {
      toast(context, pdTr('正在生成追问回答，请勿重复点击'));
      return;
    }
    final q = _ctrl.text.trim();
    if (q.isEmpty) return;
    _ctrl.clear();
    widget.onSubmit(q);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
      decoration: BoxDecoration(
        color: c.page,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.accent.withValues(alpha: 0.28), width: 0.9),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _ctrl,
              minLines: 1,
              maxLines: 3,
              style: TextStyle(fontSize: PdFont.summary, color: c.text),
              decoration: InputDecoration(
                hintText: pdTr('继续追问，输入你的问题…'),
                hintStyle: TextStyle(fontSize: PdFont.summary, color: c.text4),
                isDense: true,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ),
          const SizedBox(width: 4),
          if (widget.busy)
            InkWell(
              onTap: _submit,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent)),
              ),
            )
          else
            InkWell(
              onTap: _submit,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(8)),
                child: Icon(LucideIcons.send300, size: 15, color: c.accent),
              ),
            ),
        ],
      ),
    );
  }
}

/* ---------- AI 增强阅读悬浮聚合面板（与大纲、问 AI 一致的悬浮窗口） ---------- */

class FloatingAnnotationPanel extends StatelessWidget {
  const FloatingAnnotationPanel({
    super.key,
    required this.items,
    required this.activeId,
    required this.stages,
    required this.busyKeys,
    required this.config,
    required this.onSelect,
    required this.onTapQuestion,
    required this.onFollowUp,
    required this.onRegenerate,
    this.onExtractVisible,
    required this.onClose,
    this.onOpenSettings,
    this.onOpenAll,
    this.onAsk,
    this.generatingAnchor = '',
    this.useBlur = true,
  });

  final List<DocAnnotationItem> items;
  final String activeId;
  final Map<String, int> stages;
  final Set<String> busyKeys;
  final DocumentAnnotationConfig config;
  final ValueChanged<String> onSelect;
  final ValueChanged<DocAnnotationItem> onTapQuestion;
  final void Function(DocAnnotationItem item, int index) onFollowUp;
  final VoidCallback onRegenerate;
  final VoidCallback? onExtractVisible;
  final VoidCallback onClose;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenAll;
  final void Function(DocAnnotationItem item, String question)? onAsk;
  final String generatingAnchor;
  final bool useBlur;

  String get _densityLabel => switch (config.density) {
        'low' => pdTr('精简'),
        'medium' => pdTr('适中'),
        _ => pdTr('密集'),
      };

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width >= 640 && size.width >= size.height;
    final w = (isLandscape ? math.min(640.0, size.width * 0.68) : math.max(240.0, size.width - 24.0)).toDouble();
    final maxH = isLandscape
        ? math.min(size.height - 100.0, math.max(280.0, w * 3 / 4)).toDouble()
        : math.min(size.height - 110.0, math.max(420.0, size.height * 0.64)).toDouble();
    var idx = items.indexWhere((x) => x.id == activeId);
    if (idx < 0) idx = items.isNotEmpty ? 0 : -1;
    final item = idx >= 0 ? items[idx] : null;
    final extracting = busyKeys.contains('extract');
    final extractingVisible = busyKeys.contains('extractVisible');
    final generatingContext = busyKeys.any((k) => k.startsWith('ctx:'));
    final mode = config.activeMode;

    void notifyDuplicate() => toast(context, pdTr('正在生成 AI 增强阅读，请勿重复点击'));

    Widget headerBtn(IconData ic, String tip, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(ic, size: 15, color: c.text3),
          ),
        );

    final list = Flexible(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
          Text(
            generatingContext
                ? (generatingAnchor.isNotEmpty
                    ? '${pdTr('正在解读：')}$generatingAnchor'
                    : pdTr('正在生成 AI 解读…'))
                : extractingVisible
                    ? pdTr('正在增强可见范围…')
                    : extracting
                        ? pdTr('正在生成 AI 增强阅读…')
                        : pdTr('这篇文档还没有 AI 增强阅读词条'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: PdFont.summary, color: c.text3),
          ),
          if (generatingContext || extracting) ...[
            const SizedBox(height: 8),
            const TypingDots(),
          ],
          const SizedBox(height: 10),
          if (onExtractVisible != null) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: extracting ? notifyDuplicate : onExtractVisible,
                  icon: extractingVisible
                      ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.8, color: Colors.white))
                      : const Icon(LucideIcons.sparkles300, size: 15),
                  label: Text(pdTr(extractingVisible ? '正在生成中…' : '增强可见范围')),
                ),
                OutlinedButton.icon(
                  onPressed: extracting ? notifyDuplicate : onRegenerate,
                  icon: (extracting && !extractingVisible)
                      ? SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent))
                      : const Icon(LucideIcons.refreshCw300, size: 14),
                  label: Text(pdTr((extracting && !extractingVisible) ? '正在生成中…' : '扫描全文')),
                ),
              ],
            ),
          ] else
            FilledButton.icon(
              onPressed: extracting ? notifyDuplicate : onRegenerate,
              icon: extracting
                  ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.8, color: Colors.white))
                  : const Icon(LucideIcons.sparkles300, size: 15),
              label: Text(pdTr(extracting ? '正在生成中…' : '生成 AI 增强阅读')),
            ),
          ],
        ),
      ),
    );

    final stage = item != null ? (stages[item.id] ?? (item.answer.trim().isNotEmpty ? 2 : 0)) : 0;
    final loadingAns = item != null && busyKeys.contains(item.id) && item.answer.isEmpty;
    final detail = item == null
        ? const SizedBox.shrink()
        : Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: c.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            item.anchorText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: PdFont.tiny, fontWeight: FontWeight.w600, color: c.accent),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${idx + 1} / ${items.length}',
                        style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(LucideIcons.sparkles300, size: 13, color: c.accent),
                      const SizedBox(width: 5),
                      Text(
                        pdTr('你可能想问'),
                        style: TextStyle(fontSize: PdFont.tiny, fontWeight: FontWeight.w600, color: c.accent),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  InkWell(
                    onTap: () => onTapQuestion(item),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              item.question,
                              style: TextStyle(fontSize: PdFont.body, fontWeight: FontWeight.w600, color: c.text, height: 1.4),
                            ),
                          ),
                          if (stage < 2) ...[
                            const SizedBox(width: 8),
                            Text(
                              stage == 0 ? pdTr('点击查看解答') : pdTr('再次点击查看解答'),
                              style: TextStyle(fontSize: PdFont.tiny, color: c.accent),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (stage >= 2) ...[
                    const SizedBox(height: 8),
                    Divider(height: 1, color: c.divider),
                    const SizedBox(height: 8),
                    if (loadingAns)
                      Row(
                        children: [
                          const TypingDots(),
                          const SizedBox(width: 8),
                          Text(
                            pdTr('正在提炼简短解答…'),
                            style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                          ),
                        ],
                      )
                    else ...[
                      MdText(DocumentAnnotationController.formatAnswerMarkdown(item.answer), fontSize: 13.5),
                      if (item.followUps.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          pdTr('可能追问（点击后生成）：'),
                          style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (var i = 0; i < item.followUps.length; i++)
                              _FollowUpChip(
                                followUp: item.followUps[i],
                                loading: busyKeys.contains('${item.id}:fu:$i'),
                                onTap: () => onFollowUp(item, i),
                              ),
                          ],
                        ),
                        for (final fu in item.followUps)
                          if (fu.answer.isNotEmpty)
                            Container(
                              margin: const EdgeInsets.only(top: 8),
                              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                              decoration: BoxDecoration(
                                color: c.page,
                                borderRadius: BorderRadius.circular(8),
                                border: Border(left: BorderSide(color: c.accent, width: 2.5)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    fu.question,
                                    style: TextStyle(fontSize: PdFont.tiny, fontWeight: FontWeight.w600, color: c.text2),
                                  ),
                                  const SizedBox(height: 4),
                                  MdText(DocumentAnnotationController.formatAnswerMarkdown(fu.answer), fontSize: 13.5),
                                ],
                              ),
                            ),
                      ],
                    ],
                  ],
                  if (onAsk != null)
                    _AnnoAskBox(
                      busy: busyKeys.contains('${item.id}:fu:new'),
                      onSubmit: (q) => onAsk!(item, q),
                    ),
                ],
              ),
            ),
          );

    final panelBody = Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: useBlur
          ? pdFloatingPanelDecoration(c, radius: 14)
          : BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.divider, width: 0.8),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.16),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 6, 8),
                    child: Row(
                      children: [
                        Icon(LucideIcons.sparkles300, size: 15, color: c.accent),
                        const SizedBox(width: 6),
                        Text(
                          pdTr('AI 增强阅读'),
                          style: TextStyle(fontSize: PdFont.summary, fontWeight: FontWeight.w600, color: c.text),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${mode.name} · $_densityLabel · ${items.length}${pdTr(' 条')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                          ),
                        ),
                        if (onOpenAll != null) headerBtn(LucideIcons.bookMarked300, pdTr('查看全部批注'), onOpenAll),
                        if (onOpenSettings != null) headerBtn(LucideIcons.settings300, pdTr('AI 增强阅读设置'), onOpenSettings),
                        if (extracting)
                          InkWell(
                            onTap: notifyDuplicate,
                            borderRadius: BorderRadius.circular(6),
                            child: Padding(
                              padding: const EdgeInsets.all(5),
                              child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent)),
                            ),
                          )
                        else
                          headerBtn(LucideIcons.refreshCw300, pdTr('重新生成'), onRegenerate),
                        headerBtn(LucideIcons.x300, pdTr('关闭'), onClose),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: c.divider),
                  if (item != null && (extracting || generatingContext))
                    Container(
                      width: double.infinity,
                      color: c.accentSoft.withValues(alpha: 0.65),
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                      child: Row(
                        children: [
                          SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              generatingContext
                                  ? (generatingAnchor.isNotEmpty
                                      ? '${pdTr('正在解读：')}$generatingAnchor'
                                      : pdTr('正在生成 AI 解读…'))
                                  : extractingVisible
                                      ? pdTr('正在增强可见范围…')
                                      : pdTr('正在生成 AI 增强阅读…'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: PdFont.tiny, fontWeight: FontWeight.w600, color: c.accent),
                            ),
                          ),
                          const SizedBox(width: 6),
                          const TypingDots(),
                        ],
                      ),
                    ),
                  if (item != null && onExtractVisible != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                      child: Row(
                        children: [
                          InkWell(
                            onTap: extracting ? notifyDuplicate : onExtractVisible,
                            borderRadius: BorderRadius.circular(999),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: c.accentSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (extractingVisible)
                                    SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.5, color: c.accent))
                                  else
                                    Icon(LucideIcons.sparkles300, size: 12, color: c.accent),
                                  const SizedBox(width: 5),
                                  Text(
                                    pdTr(extractingVisible ? '正在增强可见范围…' : '增强可见范围'),
                                    style: TextStyle(fontSize: PdFont.tiny, fontWeight: FontWeight.w600, color: c.accent),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '${idx + 1} / ${items.length}',
                            style: TextStyle(fontSize: PdFont.tiny, color: c.text4),
                          ),
                        ],
                      ),
                    ),
                  if (item == null) list,
                  if (item != null) ...[
                    Divider(height: 1, color: c.divider),
                    detail,
                    Divider(height: 1, color: c.divider),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                      child: Row(
                        children: [
                          InkWell(
                            onTap: idx > 0 ? () => onSelect(items[idx - 1].id) : null,
                            borderRadius: BorderRadius.circular(999),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(LucideIcons.chevronLeft300, size: 14, color: idx > 0 ? c.text2 : c.text4),
                                  const SizedBox(width: 3),
                                  Text(pdTr('上一个批注'), style: TextStyle(fontSize: PdFont.tiny, color: idx > 0 ? c.text2 : c.text4)),
                                ],
                              ),
                            ),
                          ),
                          const Spacer(),
                          InkWell(
                            onTap: idx >= 0 && idx < items.length - 1 ? () => onSelect(items[idx + 1].id) : null,
                            borderRadius: BorderRadius.circular(999),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(pdTr('下一个批注'), style: TextStyle(fontSize: PdFont.tiny, color: idx < items.length - 1 ? c.text2 : c.text4)),
                                  const SizedBox(width: 3),
                                  Icon(LucideIcons.chevronRight300, size: 14, color: idx < items.length - 1 ? c.text2 : c.text4),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            );
    return Positioned(
      right: 16,
      bottom: 84,
      width: w,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.94, end: 1),
        duration: PdMotion.fast,
        curve: PdMotion.curve,
        builder: (_, scale, child) => Transform.scale(scale: scale, alignment: Alignment.bottomRight, child: child),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: useBlur
              ? BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                  child: panelBody,
                )
              : panelBody,
        ),
      ),
    );
  }
}

/* ---------- AI 历史悬浮列表（App 点击出现） ---------- */

class FloatingHistoryEntry {
  const FloatingHistoryEntry({
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.meta = '',
    this.active = false,
  });

  final String title;
  final String subtitle;
  final String meta;
  final bool active;
  final VoidCallback onTap;
}

class FloatingHistoryOverlay extends StatelessWidget {
  const FloatingHistoryOverlay({super.key, required this.entries, required this.onClose});

  final List<FloatingHistoryEntry> entries;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final size = MediaQuery.sizeOf(context);
    final w = math.min(300.0, math.max(200.0, size.width - 32));
    final h = math.min(420.0, math.max(120.0, size.height - 84 - 16));
    return Positioned(
      left: 16,
      bottom: 84,
      width: w,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            constraints: BoxConstraints(maxHeight: h),
            decoration: pdFloatingPanelDecoration(c, radius: 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
                  child: Row(
                    children: [
                      Icon(LucideIcons.history300, size: 15, color: c.accent),
                      const SizedBox(width: 6),
                      Text(
                        pdTr('AI 历史'),
                        style: TextStyle(fontSize: PdFont.summary, fontWeight: FontWeight.w600, color: c.text),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        pdTr('ZX0XZ 条', ['${entries.length}']),
                        style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                      ),
                      const Spacer(),
                      InkWell(
                        onTap: onClose,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(LucideIcons.x300, size: 15, color: c.text3),
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: c.divider),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: entries.length,
                    itemBuilder: (_, i) {
                      final e = entries[i];
                      return InkWell(
                        onTap: e.onTap,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
                          color: e.active ? c.accentSoft : null,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      e.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: PdFont.summary, fontWeight: FontWeight.w600, color: e.active ? c.accent : c.text),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    e.meta.isNotEmpty ? e.meta : '${i + 1} / ${entries.length}',
                                    style: TextStyle(fontSize: PdFont.tiny, color: c.text3),
                                  ),
                                ],
                              ),
                              if (e.subtitle.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  e.subtitle,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: PdFont.tiny, color: c.text2, height: 1.4),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/* ---------- AI 增强阅读完整列表页（独立的整页浏览，虚拟滚动支持大量批注） ---------- */

class DocAnnotationListPage extends StatelessWidget {
  const DocAnnotationListPage({
    super.key,
    required this.controller,
    this.sourceText,
    this.onExtractVisible,
  });

  final DocumentAnnotationController controller;
  final String? sourceText;
  final VoidCallback? onExtractVisible;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Scaffold(
      appBar: PdBar(
        title: pdTr('AI 增强阅读'),
        subtitle: controller.path.split('/').last,
        actions: [
          PdIconButton(
            icon: LucideIcons.settings300,
            tooltip: pdTr('AI 增强阅读设置'),
            onTap: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => AnnotationSettingsPage(api: controller.api)),
              );
              if (context.mounted) {
                unawaited(controller.sync(extractIfNeeded: false));
              }
            },
          ),
          if (onExtractVisible != null)
            PdIconButton(
              icon: LucideIcons.sparkles300,
              tooltip: pdTr('增强可见范围'),
              onTap: () {
                if (controller.busyKeys.contains('extract')) {
                  toast(context, pdTr('正在生成 AI 增强阅读，请勿重复点击'));
                  return;
                }
                Navigator.of(context).pop();
                onExtractVisible!();
              },
            ),
          ListenableBuilder(
            listenable: controller,
            builder: (_, _) => PdIconButton(
              icon: controller.busyKeys.contains('extract') ? LucideIcons.loader300 : LucideIcons.refreshCw300,
              tooltip: pdTr('重新生成'),
              onTap: () => unawaited(controller.regenerate(context: context, sourceText: sourceText)),
            ),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final items = controller.items;
          final extracting = controller.busyKeys.contains('extract');
          final extractingVisible = controller.busyKeys.contains('extractVisible');
          Widget content;
          if (items.isEmpty) {
            content = Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.bookMarked300, size: 40, color: c.text4),
                    const SizedBox(height: 12),
                    if (extracting) ...[
                      SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: c.accent)),
                      const SizedBox(height: 12),
                    ],
                    Text(
                      extractingVisible
                          ? pdTr('正在增强可见范围…')
                          : extracting
                              ? pdTr('正在生成 AI 增强阅读…')
                              : pdTr('这篇文档还没有 AI 增强阅读词条'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: PdFont.summary, color: c.text3),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        if (onExtractVisible != null)
                          FilledButton.icon(
                            onPressed: () {
                              if (extracting) {
                                toast(context, pdTr('正在生成 AI 增强阅读，请勿重复点击'));
                                return;
                              }
                              Navigator.of(context).pop();
                              onExtractVisible!();
                            },
                            icon: extractingVisible
                                ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.8, color: Colors.white))
                                : const Icon(LucideIcons.sparkles300, size: 16),
                            label: Text(pdTr(extractingVisible ? '正在生成中…' : '增强可见范围')),
                          ),
                        FilledButton.icon(
                          onPressed: () => unawaited(controller.regenerate(context: context, sourceText: sourceText)),
                          icon: (extracting && !extractingVisible)
                              ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.8, color: Colors.white))
                              : const Icon(LucideIcons.refreshCw300, size: 16),
                          label: Text(pdTr((extracting && !extractingVisible) ? '正在生成中…' : (onExtractVisible != null ? '扫描全文' : '生成 AI 增强阅读'))),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          } else {
            content = ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            itemCount: items.length + (extracting ? 1 : 0),
            itemBuilder: (context, i) {
              if (extracting && i == 0) {
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(10)),
                  child: Row(
                    children: [
                      SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          pdTr('正在重新生成 AI 增强阅读…'),
                          style: TextStyle(fontSize: PdFont.summary, fontWeight: FontWeight.w600, color: c.accent),
                        ),
                      ),
                    ],
                  ),
                );
              }
              final itemIndex = i - (extracting ? 1 : 0);
              final item = items[itemIndex];
              final ans = item.answer.trim();
              final busy = controller.busyKeys.contains(item.id);
              final dens = controller.config.density;
              final densLabel = dens == 'low' ? pdTr('精简') : (dens == 'medium' ? pdTr('适中') : pdTr('密集'));
              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.divider, width: 0.7),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          margin: const EdgeInsets.only(top: 1),
                          width: 22,
                          height: 22,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: c.page, shape: BoxShape.circle),
                          child: Text('${itemIndex + 1}', style: TextStyle(fontSize: PdFont.tiny, color: c.text3)),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
                                decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(999)),
                                child: Text(
                                  item.anchorText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: PdFont.tiny, fontWeight: FontWeight.w600, color: c.accent),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                item.question,
                                style: TextStyle(fontSize: PdFont.body, fontWeight: FontWeight.w600, color: c.text, height: 1.45),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (ans.isNotEmpty)
                          Icon(LucideIcons.circleCheck300, size: 18, color: c.accent)
                        else
                          TextButton.icon(
                            onPressed: () => unawaited(controller.ensureAnswer(context, item, sourceText: sourceText)),
                            icon: busy
                                ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6))
                                : const Icon(LucideIcons.sparkles300, size: 14),
                            label: Text(pdTr(busy ? '生成中…' : '生成解答')),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                      ],
                    ),
                    if (ans.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Divider(height: 1, color: c.divider),
                      const SizedBox(height: 8),
                      MdText(DocumentAnnotationController.formatAnswerMarkdown(ans), fontSize: 13.5),
                      if (item.followUps.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (var k = 0; k < item.followUps.length; k++)
                              _FollowUpChip(
                                followUp: item.followUps[k],
                                loading: controller.busyKeys.contains('${item.id}:fu:$k'),
                                onTap: () => unawaited(controller.triggerFollowUp(context, item, k, sourceText: sourceText)),
                              ),
                          ],
                        ),
                        for (final fu in item.followUps)
                          if (fu.answer.isNotEmpty)
                            Container(
                              margin: const EdgeInsets.only(top: 8),
                              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                              decoration: BoxDecoration(
                                color: c.page,
                                borderRadius: BorderRadius.circular(8),
                                border: Border(left: BorderSide(color: c.accent, width: 2.5)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(fu.question, style: TextStyle(fontSize: PdFont.tiny, fontWeight: FontWeight.w600, color: c.text2)),
                                  const SizedBox(height: 4),
                                  MdText(DocumentAnnotationController.formatAnswerMarkdown(fu.answer), fontSize: 13.5),
                                ],
                              ),
                            ),
                      ],
                    ] else if (busy) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const TypingDots(),
                          const SizedBox(width: 8),
                          Text(pdTr('正在提炼简短解答…'), style: TextStyle(fontSize: PdFont.tiny, color: c.text3)),
                        ],
                      ),
                    ],
                    const SizedBox(height: 2),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        '${controller.config.activeMode.name} · $densLabel',
                        style: TextStyle(fontSize: PdFont.tiny, color: c.text4),
                      ),
                    ),
                  ],
                ),
              );
            },
            );
          }
          return Column(
            children: [
              AnimatedSize(
                duration: PdMotion.fast,
                curve: PdMotion.curve,
                child: extracting
                    ? SizedBox(
                        height: 2,
                        child: LinearProgressIndicator(minHeight: 2, color: c.accent, backgroundColor: c.accentSoft),
                      )
                    : const SizedBox(width: double.infinity, height: 0),
              ),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }
}

/* ---------- 通用文档 AI 增强阅读会话与浮层（供各格式阅读器复用） ---------- */

/**
 * DocAnnotationSession：集中管理 AI 增强阅读控制器、事件同步、悬浮窗开关与当前可见范围增强触发
 */
class DocAnnotationSession extends ChangeNotifier {
  DocumentAnnotationController? controller;
  bool panelOpen = false;
  String activeId = '';

  HostScope? _scope;
  StreamSubscription<PdEvent>? _sub;
  String _boundKey = '';

  bool get attached => controller != null;
  List<DocAnnotationItem> get items => controller?.items ?? const [];

  void unbind() {
    _sub?.cancel();
    _sub = null;
    controller?.removeListener(_onCtrl);
    controller?.dispose();
    controller = null;
    _boundKey = '';
    activeId = '';
    panelOpen = false;
    notifyListeners();
  }

  void bind(BuildContext context, {required Workspace ws, required String path}) {
    final key = '${ws.id}\x00$path';
    if (_boundKey == key && controller != null) return;
    _sub?.cancel();
    _sub = null;
    controller?.removeListener(_onCtrl);
    controller?.dispose();
    controller = null;
    _boundKey = key;
    activeId = '';
    panelOpen = false;

    final scope = context.read<AppState>().scope;
    _scope = scope;
    if (scope == null || isPhoneWs(ws.id) || path.isEmpty) {
      notifyListeners();
      return;
    }
    final settings = context.read<AppSettings>();
    controller = DocumentAnnotationController(
      api: scope.conn.api,
      ws: ws,
      path: path,
    )..config = settings.annotationConfig;
    controller!.addListener(_onCtrl);
    _sub = scope.conn.events.listen((e) {
      if (e.type == 'doc.annotations') {
        final d = Json.map(e.data);
        if (Json.str(d['workspaceId']) == ws.id && Json.str(d['path']) == path) {
          unawaited(controller?.refreshFromServer());
        }
      }
    });
    notifyListeners();
  }

  void _onCtrl() {
    final list = controller?.items ?? const <DocAnnotationItem>[];
    if (list.isNotEmpty && (activeId.isEmpty || !list.any((x) => x.id == activeId))) {
      activeId = list.first.id;
    }
    notifyListeners();
  }

  Future<void> sync(
    BuildContext context, {
    String? sourceText,
    bool isLong = false,
    bool allowStaleRegenerate = false,
    FutureOr<List<String>> Function()? visibleWindows,
    int Function()? visiblePage,
  }) async {
    final ctrl = controller;
    if (ctrl == null) return;
    final settings = context.read<AppSettings>();
    final api = _scope?.conn.api;
    if (api != null) {
      try {
        final cfg = await loadDocumentAnnotationConfig(api);
        ctrl.config = cfg;
        settings.annotationConfig = cfg;
      } catch (_) {
        ctrl.config = settings.annotationConfig;
      }
    } else {
      ctrl.config = settings.annotationConfig;
    }
    final docLong = isLong || (sourceText != null && sourceText.length > DocumentAnnotationController.longDocThresholdChars);
    final hasBefore = ctrl.scanned || ctrl.items.isNotEmpty;
    if (settings.autoAnnotation && !hasBefore && docLong && visibleWindows != null) {
      await ctrl.sync(extractIfNeeded: false, sourceText: sourceText);
      if (!ctrl.scanned && ctrl.items.isEmpty && context.mounted) {
        await triggerVisible(
          context,
          visibleWindows: visibleWindows,
          page: visiblePage?.call(),
          sourceText: sourceText,
          silentEmpty: true,
        );
      }
      return;
    }
    await ctrl.sync(
      extractIfNeeded: settings.autoAnnotation,
      allowStaleRegenerate: allowStaleRegenerate,
      sourceText: sourceText,
      isLong: docLong,
      visiblePageBuilder: visiblePage,
    );
  }

  void scheduleAutoVisible(
    BuildContext context, {
    Duration delay = const Duration(milliseconds: 900),
    FutureOr<List<String>> Function()? visibleWindows,
    int Function()? visiblePage,
    int Function()? totalPages,
    String? Function()? sourceText,
  }) {
    controller?.scheduleAutoVisible(
      context,
      delay: delay,
      visibleWindows: visibleWindows,
      visiblePage: visiblePage,
      totalPages: totalPages,
      sourceText: sourceText,
    );
  }

  Future<void> triggerVisible(
    BuildContext context, {
    FutureOr<List<String>> Function()? visibleWindows,
    int? page,
    String? sourceText,
    bool silentEmpty = false,
  }) async {
    final ctrl = controller;
    if (ctrl == null) return;
    List<String> wins = const [];
    if (visibleWindows != null) {
      try {
        wins = await visibleWindows();
      } catch (_) {}
    }
    if (wins.isEmpty && (page == null || page <= 0) && sourceText != null && sourceText.trim().isNotEmpty) {
      wins = DocumentAnnotationController.buildVisibleWindows(sourceText);
    }
    await ctrl.extractVisible(
      silentEmpty ? null : context,
      windows: wins,
      page: page,
      sourceText: sourceText,
      silent: silentEmpty,
    );
    if (ctrl.items.isNotEmpty) {
      activeId = ctrl.items.last.id;
      notifyListeners();
    }
  }

  Future<void> explainContext(
    BuildContext context, {
    required String anchorText,
    String before = '',
    String after = '',
    String? sourceText,
  }) async {
    final ctrl = controller;
    if (ctrl == null) return;
    final anchor = anchorText.trim();
    if (anchor.isEmpty || isPhoneWs(ctrl.ws.id)) return;
    panelOpen = true;
    notifyListeners();
    await ctrl.triggerContext(
      context,
      anchorText: anchor,
      before: before,
      after: after,
      sourceText: sourceText,
    );
    final hit = ctrl.items.where((x) => x.anchorText.trim() == anchor).firstOrNull ??
        (ctrl.items.isNotEmpty ? ctrl.items.last : null);
    if (hit != null) {
      activeId = hit.id;
      panelOpen = true;
      notifyListeners();
    }
  }

  void togglePanel() {
    panelOpen = !panelOpen;
    if (panelOpen && items.isNotEmpty && (activeId.isEmpty || !items.any((x) => x.id == activeId))) {
      activeId = items.first.id;
    }
    notifyListeners();
  }

  void closePanel() {
    if (!panelOpen) return;
    panelOpen = false;
    notifyListeners();
  }

  void selectItem(String id) {
    activeId = id;
    controller?.openItem(id);
    panelOpen = true;
    notifyListeners();
  }

  Future<void> openAll(
    BuildContext context, {
    String? sourceText,
    VoidCallback? onExtractVisible,
  }) async {
    final ctrl = controller;
    if (ctrl == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DocAnnotationListPage(
          controller: ctrl,
          sourceText: sourceText,
          onExtractVisible: onExtractVisible,
        ),
      ),
    );
  }

  Future<void> openSettings(BuildContext context, {String? sourceText}) async {
    final ctrl = controller;
    if (ctrl == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AnnotationSettingsPage(api: ctrl.api)),
    );
    if (context.mounted) {
      await sync(context, sourceText: sourceText, allowStaleRegenerate: true);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    controller?.removeListener(_onCtrl);
    controller?.dispose();
    super.dispose();
  }
}

/**
 * DocAnnotationBarButton：阅读器顶栏通用的“AI 增强阅读”开关按钮
 */
class DocAnnotationBarButton extends StatelessWidget {
  const DocAnnotationBarButton({super.key, required this.session, this.color});

  final DocAnnotationSession session;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        if (!session.attached) return const SizedBox.shrink();
        final c = context.pd;
        final busy = session.controller?.isAnyGenerating ?? false;
        return PdIconButton(
          icon: busy ? LucideIcons.loader300 : LucideIcons.bookMarked300,
          color: session.panelOpen ? c.accent : color,
          tooltip: pdTr('AI 增强阅读'),
          onTap: session.togglePanel,
        );
      },
    );
  }
}

/**
 * showAnnotationQuickMenu：点击侧边悬浮按钮时弹出的快捷菜单（显示/隐藏光点、增强附近内容、AI 增强阅读）
 */
Future<void> showAnnotationQuickMenu(
  BuildContext context, {
  required bool showDots,
  required VoidCallback onToggleDots,
  VoidCallback? onExtractVisible,
  required VoidCallback onOpenEnhance,
}) async {
  final actions = <(SheetAction, VoidCallback)>[
    (
      SheetAction(
        pdTr(showDots ? '隐藏光点' : '显示光点'),
        icon: showDots ? LucideIcons.eyeOff300 : LucideIcons.eye300,
      ),
      onToggleDots,
    ),
    if (onExtractVisible != null)
      (
        SheetAction(pdTr('增强附近内容'), icon: LucideIcons.sparkles300),
        onExtractVisible,
      ),
    (
      SheetAction(pdTr('AI 增强阅读'), icon: LucideIcons.bookMarked300),
      onOpenEnhance,
    ),
  ];
  final idx = await actionSheet(context, [for (final a in actions) a.$1]);
  if (idx == null || !context.mounted) return;
  actions[idx].$2();
}

/**
 * DocAnnotationOverlay：挂载在阅读器 Stack 上的边缘悬浮按钮 + AI 增强阅读悬浮聚合面板
 */
class DocAnnotationOverlay extends StatelessWidget {
  const DocAnnotationOverlay({
    super.key,
    required this.session,
    this.sourceTextBuilder,
    this.onExtractVisible,
    this.defaultTopFraction = 0.34,
    this.showEdgeFab = true,
    this.useBlur = true,
  });

  final DocAnnotationSession session;
  final String? Function()? sourceTextBuilder;
  final VoidCallback? onExtractVisible;
  final double defaultTopFraction;
  final bool showEdgeFab;
  final bool useBlur;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final ctrl = session.controller;
        if (ctrl == null) return const SizedBox.shrink();
        final items = ctrl.items;
        final src = sourceTextBuilder?.call();
        return Positioned.fill(
          child: Material(
            type: MaterialType.transparency,
            child: Stack(
              children: [
                if (showEdgeFab)
                  FloatingEdgeFab(
                    icon: LucideIcons.bookMarked300,
                    tooltip: pdTr('AI 增强阅读'),
                    defaultRight: true,
                    defaultTopFraction: defaultTopFraction,
                    active: session.panelOpen,
                    busy: ctrl.isAnyGenerating,
                    onTap: () => unawaited(
                      showAnnotationQuickMenu(
                        context,
                        showDots: ctrl.showDots,
                        onToggleDots: ctrl.toggleDots,
                        onExtractVisible: onExtractVisible,
                        onOpenEnhance: session.togglePanel,
                      ),
                    ),
                  ),
                if (session.panelOpen)
                  FloatingDismissBarrier(onTap: session.closePanel),
                if (session.panelOpen)
                  FloatingAnnotationPanel(
                    items: items,
                    activeId: session.activeId,
                    stages: ctrl.stages,
                    busyKeys: ctrl.busyKeys,
                    generatingAnchor: ctrl.generatingAnchor,
                    config: ctrl.config,
                    useBlur: useBlur,
                    onSelect: session.selectItem,
                    onTapQuestion: (it) => unawaited(ctrl.tapDot(context, it, sourceText: src)),
                    onFollowUp: (it, k) => unawaited(ctrl.triggerFollowUp(context, it, k, sourceText: src)),
                    onAsk: (it, q) => unawaited(ctrl.askCustom(context, it, q, sourceText: src)),
                    onExtractVisible: onExtractVisible,
                    onRegenerate: () => unawaited(ctrl.regenerate(context: context, sourceText: src)),
                    onOpenAll: () {
                      session.closePanel();
                      unawaited(session.openAll(context, sourceText: src, onExtractVisible: onExtractVisible));
                    },
                    onOpenSettings: () {
                      session.closePanel();
                      unawaited(session.openSettings(context, sourceText: src));
                    },
                    onClose: session.closePanel,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
