/**
 * Markdown 图片组件：支持工作区相对路径、网络与 data URI 图片渲染；
 * 默认左对齐，可调整左/中/右对齐、显示尺寸（记住调整结果）并点击放大看图。
 */
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_state.dart';
import '../../data/models.dart';
import '../../l10n/app_locale.dart';
import '../../net/api.dart';
import '../tokens.dart';
import '../viewers/fetch.dart';
import '../viewers/image_viewer.dart';

/// MdImagePref：单张 Markdown 图片的展示偏好（对齐方式与宽度百分比）
class MdImagePref {
  const MdImagePref({this.align = 'left', this.widthPct});

  final String align;
  final int? widthPct;

  MdImagePref copyWith({
    String? align,
    int? widthPct,
    bool clearWidth = false,
  }) => MdImagePref(
    align: align ?? this.align,
    widthPct: clearWidth ? null : (widthPct ?? this.widthPct),
  );
}

/// MdImagePrefsStore：Markdown 图片尺寸与对齐的持久化缓存
abstract final class MdImagePrefsStore {
  static const _storageKey = 'mdImgPrefs';
  static const _maxEntries = 500;
  static Map<String, MdImagePref>? _cache;
  static Future<void>? _loading;

  static Future<void> ensureLoaded() {
    if (_cache != null) return Future.value();
    return _loading ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_storageKey);
        final map = <String, MdImagePref>{};
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            for (final entry in decoded.entries) {
              final v = entry.value;
              if (v is Map) {
                final a = v['a'] == 'center' || v['a'] == 'right'
                    ? '${v['a']}'
                    : 'left';
                final wRaw = v['w'];
                final w = wRaw is num && wRaw >= 20 && wRaw <= 100
                    ? wRaw.round()
                    : null;
                if (a != 'left' || w != null) {
                  map['${entry.key}'] = MdImagePref(align: a, widthPct: w);
                }
              }
            }
          }
        }
        _cache = map;
      } catch (_) {
        _cache ??= <String, MdImagePref>{};
      }
    }();
  }

  static MdImagePref? getSync(String key) => _cache?[key];

  static Future<void> setPref(
    String key, {
    String? align,
    int? widthPct,
    bool clearWidth = false,
  }) async {
    await ensureLoaded();
    final map = _cache!;
    final next = (map[key] ?? const MdImagePref()).copyWith(
      align: align,
      widthPct: widthPct?.clamp(20, 100),
      clearWidth: clearWidth,
    );
    if (next.align == 'left' && next.widthPct == null) {
      map.remove(key);
    } else {
      map[key] = next;
    }
    while (map.length > _maxEntries) {
      map.remove(map.keys.first);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey,
        jsonEncode({
          for (final e in map.entries)
            e.key: {
              if (e.value.align != 'left') 'a': e.value.align,
              if (e.value.widthPct != null) 'w': e.value.widthPct,
            },
        }),
      );
    } catch (_) {
      // 忽略写入异常，保留内存态
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _cache = null;
    _loading = null;
  }
}

/// PdMdImage：Markdown 内的图片渲染、对齐调整、尺寸缩放缓存与全屏放大查看
class PdMdImage extends StatefulWidget {
  const PdMdImage({
    super.key,
    this.ws,
    this.docPath = 'msg',
    this.dir = '',
    required this.url,
    this.alt = '',
    this.defaultAlign = 'left',
    this.occIndex = 0,
  });

  final Workspace? ws;
  final String docPath;
  final String dir;
  final String url;
  final String alt;
  final String defaultAlign;
  final int occIndex;

  @override
  State<PdMdImage> createState() => _PdMdImageState();
}

class _PdMdImageState extends State<PdMdImage> {
  Future<Uint8List?>? _bytesFuture;
  Uint8List? _loadedBytes;
  late String _align;
  int? _widthPct;

  String get _prefKey =>
      '${widget.ws?.id ?? 'chat'}::${widget.docPath}::${widget.url}#${widget.occIndex}';

  bool get _isRemote =>
      widget.url.startsWith('http://') || widget.url.startsWith('https://');

  bool get _isData => widget.url.startsWith('data:image/');

  String get _title => widget.alt.isNotEmpty
      ? widget.alt
      : widget.url.split('/').last.split('?').first;

  String get _resolvedPath {
    var u = Uri.decodeFull(widget.url.split('?').first.split('#').first);
    if (u.startsWith('./')) u = u.substring(2);
    final parts = [
      if (!u.startsWith('/') && widget.dir.isNotEmpty) ...widget.dir.split('/'),
      ...u.split('/'),
    ];
    final out = <String>[];
    for (final p in parts) {
      if (p == '..') {
        if (out.isNotEmpty) out.removeLast();
      } else if (p.isNotEmpty && p != '.') {
        out.add(p);
      }
    }
    return out.join('/');
  }

  @override
  void initState() {
    super.initState();
    _align = widget.defaultAlign == 'center' || widget.defaultAlign == 'right'
        ? widget.defaultAlign
        : 'left';
    _syncPrefs();
    _initSource();
  }

  @override
  void didUpdateWidget(covariant PdMdImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.ws?.id != widget.ws?.id ||
        oldWidget.docPath != widget.docPath ||
        oldWidget.occIndex != widget.occIndex) {
      _loadedBytes = null;
      _syncPrefs();
      _initSource();
    }
  }

  void _syncPrefs() {
    final cached = MdImagePrefsStore.getSync(_prefKey);
    if (cached != null) {
      _align = cached.align;
      _widthPct = cached.widthPct;
      return;
    }
    MdImagePrefsStore.ensureLoaded().then((_) {
      if (!mounted) return;
      final loaded = MdImagePrefsStore.getSync(_prefKey);
      if (loaded != null) {
        setState(() {
          _align = loaded.align;
          _widthPct = loaded.widthPct;
        });
      }
    });
  }

  void _initSource() {
    if (_isData) {
      try {
        final data = UriData.parse(widget.url).contentAsBytes();
        _loadedBytes = data;
        _bytesFuture = Future.value(data);
      } catch (_) {
        _bytesFuture = Future.value(null);
      }
      return;
    }
    if (_isRemote) {
      _bytesFuture = null;
      return;
    }
    final ws = widget.ws;
    final scope = Provider.of<AppState?>(context, listen: false)?.scope;
    if (ws == null || scope == null) {
      _bytesFuture = Future.value(null);
      return;
    }
    _bytesFuture = () async {
      try {
        final r = await readWsFile(scope, ws.id, _resolvedPath);
        final bytes = Uint8List.fromList(r.bytes);
        _loadedBytes = bytes;
        return bytes;
      } on ApiException {
        return null;
      }
    }();
  }

  Alignment get _alignment => switch (_align) {
    'center' => Alignment.center,
    'right' => Alignment.centerRight,
    _ => Alignment.centerLeft,
  };

  void _openZoom() {
    final bytes = _loadedBytes;
    if (!_isRemote && bytes == null) return;
    if (_isSvg && bytes != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SvgBytesViewerPage(
            bytes: bytes,
            title: _title.isEmpty ? 'SVG' : _title,
          ),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageGalleryPage(
          count: 1,
          index: 0,
          titleOf: (_) => _title.isEmpty ? pdTr('图片') : _title,
          loader: (_) async =>
              _isRemote ? NetworkImage(widget.url) : MemoryImage(bytes!),
        ),
      ),
    );
  }

  bool get _isSvg => widget.url.toLowerCase().split('?').first.endsWith('.svg');

  Future<void> _openControls() async {
    final c = context.pd;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void updatePref({
            String? align,
            int? widthPct,
            bool clearWidth = false,
          }) {
            setState(() {
              if (align != null) _align = align;
              if (clearWidth) {
                _widthPct = null;
              } else if (widthPct != null) {
                _widthPct = widthPct.clamp(20, 100);
              }
            });
            setSheet(() {});
            MdImagePrefsStore.setPref(
              _prefKey,
              align: align,
              widthPct: widthPct,
              clearWidth: clearWidth,
            );
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          pdTr('图片显示设置'),
                          style: TextStyle(
                            fontSize: PdFont.listTitle,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _openZoom();
                        },
                        icon: const Icon(LucideIcons.maximize300, size: 16),
                        label: Text(pdTr('放大查看')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    pdTr('对齐方式'),
                    style: TextStyle(fontSize: 12, color: c.text3),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (final opt in [
                        ('left', pdTr('左对齐'), LucideIcons.textAlignStart300),
                        ('center', pdTr('居中'), LucideIcons.textAlignCenter300),
                        ('right', pdTr('右对齐'), LucideIcons.textAlignEnd300),
                      ]) ...[
                        if (opt.$1 != 'left') const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => updatePref(align: opt.$1),
                            style: OutlinedButton.styleFrom(
                              backgroundColor: _align == opt.$1
                                  ? c.accentSoft
                                  : null,
                              foregroundColor: _align == opt.$1
                                  ? c.accent
                                  : c.text2,
                              side: BorderSide(
                                color: _align == opt.$1 ? c.accent : c.divider,
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            icon: Icon(opt.$3, size: 15),
                            label: Text(
                              opt.$2,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text(
                        pdTr('显示尺寸'),
                        style: TextStyle(fontSize: 12, color: c.text3),
                      ),
                      const Spacer(),
                      Text(
                        _widthPct == null ? pdTr('自适应') : '$_widthPct%',
                        style: TextStyle(
                          fontSize: 12,
                          color: c.accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: (_widthPct ?? 100).toDouble(),
                    min: 20,
                    max: 100,
                    divisions: 16,
                    label: '${_widthPct ?? 100}%',
                    onChanged: (v) => updatePref(widthPct: v.round()),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final pct in [25, 50, 75, 100])
                        ChoiceChip(
                          label: Text('$pct%'),
                          selected: _widthPct == pct,
                          onSelected: (_) => updatePref(widthPct: pct),
                        ),
                      ChoiceChip(
                        label: Text(pdTr('自适应')),
                        selected: _widthPct == null,
                        onSelected: (_) => updatePref(clearWidth: true),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _broken(PdColors c) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(LucideIcons.imageOff300, size: 18, color: c.text3),
      if (widget.alt.isNotEmpty)
        Flexible(
          child: Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Text(
              widget.alt,
              style: TextStyle(fontSize: PdFont.summary, color: c.text3),
            ),
          ),
        ),
    ],
  );

  Widget _frame(BuildContext context, Widget image) {
    final c = context.pd;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : (MediaQuery.sizeOf(context).width - 36).clamp(120.0, 1200.0);
        final targetW = _widthPct != null ? maxW * (_widthPct! / 100.0) : null;
        return SizedBox(
          width: maxW,
          child: Align(
            alignment: _alignment,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: _align == 'center'
                    ? CrossAxisAlignment.center
                    : (_align == 'right'
                          ? CrossAxisAlignment.end
                          : CrossAxisAlignment.start),
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _openZoom,
                    onLongPress: _openControls,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 24,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(width: targetW, child: image),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Material(
                      color: c.tool,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        onTap: _openControls,
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.slidersHorizontal300,
                                size: 12,
                                color: c.text3,
                              ),
                              if (_widthPct != null) ...[
                                const SizedBox(width: 4),
                                Text(
                                  '$_widthPct%',
                                  style: TextStyle(
                                    color: c.text2,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    if (_isRemote) {
      return _frame(
        context,
        _isSvg
            ? SvgPicture.network(
                widget.url,
                fit: BoxFit.contain,
                placeholderBuilder: (_) => const SizedBox(height: 80),
                errorBuilder: (_, _, _) => _broken(c),
              )
            : Image.network(
                widget.url,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => _broken(c),
              ),
      );
    }
    return FutureBuilder<Uint8List?>(
      future: _bytesFuture,
      builder: (context, snap) {
        final b = snap.data;
        if (snap.connectionState != ConnectionState.done) {
          return const SizedBox(height: 120);
        }
        if (b == null) return _broken(c);
        return _frame(
          context,
          _isSvg
              ? SvgPicture.memory(
                  b,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => _broken(c),
                )
              : Image.memory(
                  b,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => _broken(c),
                ),
        );
      },
    );
  }
}
