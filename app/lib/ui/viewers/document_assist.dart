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

import '../../data/models.dart';
import '../../l10n/app_locale.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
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
  }) : followUps = followUps ?? [];

  final String id;
  final String scopeKey;
  final String kind;
  final String anchorText;
  final String question;
  String answer;
  String chatId;
  List<DocAnnoFollowUp> followUps;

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
      );
}

class DocumentAnnotationController extends ChangeNotifier {
  DocumentAnnotationController({
    required this.api,
    required this.ws,
    required this.path,
  });

  final PdApi api;
  final Workspace ws;
  final String path;

  final List<DocAnnotationItem> items = [];
  final Map<String, int> stages = {}; // id -> 0(collapsed) | 1(q) | 2(answer)
  final Set<String> busyKeys = {};
  bool scanned = false;
  bool loading = false;
  String contentHash = '';
  bool _disposed = false;

  /// config：AI 增强阅读设置（侧重模式与密度）
  DocumentAnnotationConfig config = const DocumentAnnotationConfig();

  String get _cfgSig => '${config.activeModeId}|${config.density}';

  String get _base => '/api/ws/${Uri.encodeComponent(ws.id)}';
  Map<String, String> get _query => {'path': path};

  static final Map<String, List<DocAnnotationItem>> _memCache = {};
  static final Map<String, bool> _memScanned = {};
  static final Map<String, String> _memSig = {};

  String get _memKey => '${ws.id}\x00$path';

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> sync({required bool extractIfNeeded, String? sourceText, bool force = false}) async {
    if (isPhoneWs(ws.id) || loading) return;
    if (_memScanned[_memKey] == true && items.isEmpty && _memCache[_memKey] != null) {
      items.addAll(_memCache[_memKey]!);
      scanned = true;
      _notify();
    }
    final storedSig = await _readStoredSig();
    final stale = storedSig != null && storedSig != _cfgSig;
    if (scanned && !force && (!extractIfNeeded || !stale)) {
      if (scanned && storedSig == null) unawaited(_writeStoredSig());
      _notify();
      return;
    }
    if (scanned && !extractIfNeeded) return;

    loading = true;
    _notify();
    try {
      if (!scanned || force) {
        final res = Json.map(
          await api.json('GET', '$_base/document-annotations', query: _query),
        );
        _applyServerList(res);
      }
      if (extractIfNeeded && (!scanned || stale || force)) {
        await _extract(sourceText: sourceText, force: stale || force);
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
  Future<void> regenerate({String? sourceText}) async {
    if (isPhoneWs(ws.id) || loading) return;
    await _extract(sourceText: sourceText, force: true);
  }

  /// ensureAnswer：展开解答（列表页点击时使用）
  Future<void> ensureAnswer(BuildContext context, DocAnnotationItem item, {String? sourceText}) async {
    stages[item.id] = 2;
    _notify();
    if (item.answer.isEmpty && !busyKeys.contains(item.id)) {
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
    final next = [
      for (final m in Json.list(res['items']).map(Json.map))
        DocAnnotationItem.fromJson(m),
    ];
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

  Future<void> _extract({String? sourceText, bool force = false}) async {
    if ((scanned && !force) || busyKeys.contains('extract')) return;
    busyKeys.add('extract');
    _notify();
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
              '2. 代码块（如函数名、宏定义、寄存器名、命令行参数）、表格、列表、正文里的专有名词均可提取，不要限制区域。\n'
              '3. question 要直击本质，围绕该名词提出 1 到 3 个连贯问题：优先问“是什么？”，再搭配“怎么样？为什么？怎么做？在本实验或本文里有什么用？”等补充问法；允许包含多个问号（例如“USB TTL 是什么？在本实验里有什么用？”），写成一段简短提问（总字数不超过 80 字），同一个名词的多个问法放在同一个 question 里，不要拆成多个词条。\n\n'
              '严格只输出 JSON 数组，不要输出任何额外说明或 Markdown 包装：\n'
              '[{"anchor":"当前段中精确专有名词","question":"可含 1～3 个连贯问题（优先是什么，可接为什么/怎么做/有什么用），不超过80字"}]';
          try {
            final turn = await model.ask(
              client: client,
              name: docName,
              source: chunks[i],
              history: const [],
              question: question,
              chatSystemPrompt: '你是一个精准高密度的文档增强阅读助手。只输出合法 JSON 数组。',
              onDelta: (_, _) {},
            );
            final items = _parseExtractItems(Json.str(turn['answer']));
            final normChunk = _normAnchorText(chunks[i]);
            final kept = <Map<String, String>>[];
            for (final m in items) {
              final a = _normAnchorText(m['anchor'] ?? '');
              if (a.isEmpty || !normChunk.contains(a)) continue;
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
    final stage = stages[item.id] ?? 0;
    if (stage == 0) {
      // 已生成过解答的词条点一次直接展示解答，不再要求点两次
      stages[item.id] = hasAnswer ? 2 : 1;
      _notify();
      return;
    }
    if (stage == 1) {
      stages[item.id] = 2;
      _notify();
      if (!hasAnswer && !busyKeys.contains(item.id)) {
        await _fetchAnswer(context, item, sourceText: sourceText);
      }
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
      final turn = await model.ask(
        client: client,
        name: path.split('/').last,
        source: src,
        history: const [],
        question:
            '针对文档中的专有名词/片段：「${item.anchorText}」\n问题：${item.question}\n请按增强阅读模式【${config.activeMode.name}】（${config.activeMode.prompt}）用简短有力、直击要点的方式解答（不超过220字），讲清它是什么以及在此文档中的作用，不要空泛套话；再给出2个可继续追问的问题标题。\n严格只输出 JSON：{"answer":"简短解答","followUps":["追问1","追问2"]}',
        chatSystemPrompt: '你是一个精准凝练的文档学习助手。回答必须简短有力，只输出合法 JSON。',
        onDelta: (_, _) {},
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
    if (busyKeys.contains('ctx:$normAnchor')) return;
    busyKeys.add('ctx:$normAnchor');
    _notify();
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
      final turn = await model.ask(
        client: client,
        name: path.split('/').last,
        source: src,
        history: const [],
        question:
            '【上文】\n$before\n\n【重点片段】\n$anchor\n\n【下文】\n$after\n\n请结合上下文，按增强阅读模式【${config.activeMode.name}】（${config.activeMode.prompt}）对「重点片段」中的关键专有名词或难点进行快速解读：围绕核心名词提炼 1 到 3 个连贯问题（优先“是什么？”，可搭配“怎么样？为什么？怎么做？在这里有什么用？”，允许包含多个问号，总字数不超过80字），给出简短有力的解读答案（不超过220字），再给出2个可能追问的问题标题（仅标题）。\n严格只输出 JSON：{"question":"问题","answer":"简短解读","followUps":["追问1","追问2"]}',
        chatSystemPrompt: '你是一个精准凝练的文档学习助手。输出必须简短有力，只输出合法 JSON。',
        onDelta: (_, _) {},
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
    if (busyKeys.contains(key)) return;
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
    if (busyKeys.contains(key)) return;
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
      final turn = await model.ask(
        client: client,
        name: path.split('/').last,
        source: src,
        history: const [],
        question:
            '针对文档片段「${item.anchorText}」：\n原问题：${item.question}\n原回答：${item.answer}\n\n用户同意追问：$fuQ\n请用简短有力的语言直接回答（不超过260字）。',
        chatSystemPrompt: '你是一个精准凝练的文档学习助手。回答必须简短有力、重点突出。',
        onDelta: (_, _) {},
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
    required this.onTap,
  });

  final bool answered;
  final bool open;
  final VoidCallback onTap;

  @override
  State<GlowingAnnoDot> createState() => _GlowingAnnoDotState();
}

class _GlowingAnnoDotState extends State<GlowingAnnoDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1900),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final color = widget.answered ? const Color(0xFFF59E0B) : c.accent;
    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 24,
        height: 24,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, _) {
            final t = _ctrl.value;
            return Stack(
              alignment: Alignment.center,
              children: [
                Transform.scale(
                  scale: 0.7 + 0.9 * t,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color.withValues(alpha: (1 - t) * 0.75),
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
                AnimatedContainer(
                  duration: PdMotion.fast,
                  width: widget.open ? 10 : 8,
                  height: widget.open ? 10 : 8,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: color.withValues(alpha: 0.65),
                        blurRadius: 7,
                      ),
                    ],
                  ),
                ),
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
                MdText(item.answer, fontSize: 13.5),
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
                            MdText(fu.answer, fontSize: 13.5),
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
      onTap: loading ? null : onTap,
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
          behavior: HitTestBehavior.translucent,
          onTap: onTap,
          child: const SizedBox.expand(),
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
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool defaultRight;
  final double defaultTopFraction;
  final bool active;
  final VoidCallback onTap;

  @override
  State<FloatingEdgeFab> createState() => _FloatingEdgeFabState();
}

class _FloatingEdgeFabState extends State<FloatingEdgeFab> {
  static const double _size = 42;
  late bool _dockRight = widget.defaultRight;
  double? _top;
  double? _dragLeft;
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
    if (widget.active) {
      _hideTimer?.cancel();
      if (_edgeHidden) setState(() => _edgeHidden = false);
    } else if (oldWidget.active && !widget.active) {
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
    if (widget.active || _dragging) return;
    _hideTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted && !widget.active && !_dragging) {
        setState(() => _edgeHidden = true);
      }
    });
  }

  void _wake() {
    _hideTimer?.cancel();
    if (_edgeHidden) setState(() => _edgeHidden = false);
    _scheduleHide();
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
        final dockedLeft = _dockRight ? maxW - _size - 8.0 : 8.0;
        final leftVal = _dragging && _dragLeft != null
            ? _dragLeft!
                .clamp(6.0, math.max(6.0, maxW - _size - 6.0))
                .toDouble()
            : dockedLeft;
        final hideShift = (!_dragging && _edgeHidden && !widget.active)
            ? (_dockRight ? 22.0 : -22.0)
            : 0.0;

        return Stack(
          children: [
            AnimatedPositioned(
              duration: _dragging ? Duration.zero : PdMotion.normal,
              curve: PdMotion.curve,
              left: leftVal + hideShift,
              top: topVal,
              child: AnimatedOpacity(
                duration: PdMotion.normal,
                opacity: (!_dragging && _edgeHidden && !widget.active)
                    ? 0.55
                    : 1.0,
                child: GestureDetector(
                  onTap: () {
                    _wake();
                    widget.onTap();
                  },
                  onPanStart: (_) {
                    _hideTimer?.cancel();
                    setState(() {
                      _dragging = true;
                      _edgeHidden = false;
                      _dragLeft = dockedLeft;
                      _top = topVal;
                    });
                  },
                  onPanUpdate: (d) {
                    setState(() {
                      _dragLeft = ((_dragLeft ?? dockedLeft) + d.delta.dx)
                          .clamp(6.0, math.max(6.0, maxW - _size - 6.0));
                      _top = ((_top ?? topVal) + d.delta.dy)
                          .clamp(12.0, math.max(12.0, maxH - _size - 16.0));
                    });
                  },
                  onPanEnd: (_) {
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
                      borderRadius: BorderRadius.circular(14),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                        child: AnimatedContainer(
                          duration: PdMotion.fast,
                          width: _size,
                          height: _size,
                          decoration: BoxDecoration(
                            color: widget.active
                                ? c.accent
                                : c.card.withValues(alpha: 0.86),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: widget.active
                                  ? Colors.transparent
                                  : c.divider,
                              width: 0.9,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.16),
                                blurRadius: 14,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Icon(
                            widget.icon,
                            size: 19,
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
    final raw = (quickPrompt ?? _input.text).trim();
    if ((raw.isEmpty && _quote.isEmpty) || _busy) return;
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
        final w = (_width ?? math.min(maxW - 24, 360.0))
            .clamp(250.0, math.max(250.0, maxW - 16.0))
            .toDouble();
        final h = (_height ?? math.min(maxH * 0.48, 420.0))
            .clamp(230.0, math.max(230.0, maxH - 20.0))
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
                                                  const SizedBox(height: 8),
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
                                                    Text(
                                                      ans,
                                                      style: TextStyle(
                                                        fontSize: 13.5,
                                                        color: c.text,
                                                      ),
                                                    )
                                                  else ...[
                                                    MdText(ans, fontSize: 13.5),
                                                    Align(
                                                      alignment:
                                                          Alignment.centerRight,
                                                      child: TextButton.icon(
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
                                      .clamp(230.0, math.max(230.0, maxH - top - 8));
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
    final q = _ctrl.text.trim();
    if (q.isEmpty || widget.busy) return;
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
            Padding(
              padding: const EdgeInsets.all(6),
              child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent)),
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
    required this.onClose,
    this.onOpenSettings,
    this.onOpenAll,
    this.onAsk,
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
  final VoidCallback onClose;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenAll;
  final void Function(DocAnnotationItem item, String question)? onAsk;

  String get _densityLabel => switch (config.density) {
        'low' => pdTr('精简'),
        'medium' => pdTr('适中'),
        _ => pdTr('密集'),
      };

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final size = MediaQuery.sizeOf(context);
    final w = math.min(360.0, math.max(200.0, size.width - 24));
    final maxH = math.min(540.0, math.max(120.0, size.height - 84 - 16));
    var idx = items.indexWhere((x) => x.id == activeId);
    if (idx < 0) idx = items.isNotEmpty ? 0 : -1;
    final item = idx >= 0 ? items[idx] : null;
    final extracting = busyKeys.contains('extract');
    final mode = config.activeMode;

    Widget headerBtn(IconData ic, String tip, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(ic, size: 15, color: c.text3),
          ),
        );

    final list = Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        children: [
          Text(
            extracting ? pdTr('正在生成 AI 增强阅读…') : pdTr('这篇文档还没有 AI 增强阅读词条'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: PdFont.summary, color: c.text3),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: extracting ? null : onRegenerate,
            icon: const Icon(LucideIcons.sparkles300, size: 15),
            label: Text(pdTr('生成 AI 增强阅读')),
          ),
        ],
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
                      MdText(item.answer, fontSize: 13.5),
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
                                  MdText(fu.answer, fontSize: 13.5),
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
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              constraints: BoxConstraints(maxHeight: maxH),
              decoration: pdFloatingPanelDecoration(c, radius: 14),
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
                          Padding(
                            padding: const EdgeInsets.all(5),
                            child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent)),
                          )
                        else
                          headerBtn(LucideIcons.refreshCw300, pdTr('重新生成'), onRegenerate),
                        headerBtn(LucideIcons.x300, pdTr('关闭'), onClose),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: c.divider),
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
            ),
          ),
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
  const DocAnnotationListPage({super.key, required this.controller, this.sourceText});

  final DocumentAnnotationController controller;
  final String? sourceText;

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
          PdIconButton(
            icon: controller.busyKeys.contains('extract') ? LucideIcons.loader300 : LucideIcons.refreshCw300,
            tooltip: pdTr('重新生成'),
            onTap: controller.busyKeys.contains('extract')
                ? null
                : () {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(content: Text(pdTr('正在重新生成 AI 增强阅读…')), duration: const Duration(seconds: 2)));
                    unawaited(controller.regenerate(sourceText: sourceText));
                  },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final items = controller.items;
          final extracting = controller.busyKeys.contains('extract');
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
                      extracting ? pdTr('正在生成 AI 增强阅读…') : pdTr('这篇文档还没有 AI 增强阅读词条'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: PdFont.summary, color: c.text3),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: extracting
                          ? null
                          : () {
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(SnackBar(content: Text(pdTr('正在重新生成 AI 增强阅读…')), duration: const Duration(seconds: 2)));
                              unawaited(controller.regenerate(sourceText: sourceText));
                            },
                      icon: const Icon(LucideIcons.sparkles300, size: 16),
                      label: Text(pdTr('生成 AI 增强阅读')),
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
                            onPressed: busy ? null : () => unawaited(controller.ensureAnswer(context, item, sourceText: sourceText)),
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
                      MdText(ans, fontSize: 13.5),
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
                                  MdText(fu.answer, fontSize: 13.5),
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
